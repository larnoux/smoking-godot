mod control;
mod events;
mod info;
mod parse;
mod paths;
mod probe;
mod report;
mod request;

use std::ffi::OsString;
use std::io::{self, Read, Write};
use std::panic::{AssertUnwindSafe, catch_unwind};

use serde::Serialize;
use serde_json::{Map, Value, json};

use crate::process::CancelToken;

pub use control::{MAX_LINE as MAX_CONTROL_LINE, watch_control};
pub use events::{EVENT_SCHEMA, EventWriter, diagnostic, status_name};
pub use info::IdentityData;
pub use parse::{Invocation, Parsed, parse, validate_run_id};
pub use paths::{is_inside, require_outside, source_profile};
pub use report::{PROOF_REPORT_SCHEMA, REPORT_SCHEMA, Report, report_bytes, write_report};
pub use request::{
    ActivateTarget, BuildArgs, Command, ConvertArgs, InstallProfile, Probe, SourceArgs,
    VerifyTarget,
};

const MAX_RECORD_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Debug, thiserror::Error, Serialize)]
#[error("{message}")]
pub struct Error {
    pub exit_code: u8,
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

impl Error {
    #[must_use]
    pub fn new(exit_code: u8, reason: &'static str, message: impl Into<String>) -> Self {
        Self {
            exit_code,
            reason,
            message: message.into(),
            details: json!({}),
        }
    }

    #[must_use]
    pub fn with_details(mut self, details: Value) -> Self {
        self.details = details;
        self
    }

    #[must_use]
    pub fn cancelled() -> Self {
        Self::new(7, "cancelled", "the operation was cancelled")
    }

    fn arguments(message: impl Into<String>) -> Self {
        Self::new(2, "invalid_arguments", message)
    }

    fn unhandled(message: impl Into<String>) -> Self {
        Self::new(8, "unhandled_exception", message)
    }
}

impl From<crate::source::SourceError> for Error {
    fn from(error: crate::source::SourceError) -> Self {
        Self {
            exit_code: error.exit_code,
            reason: error.reason,
            message: error.message,
            details: error.details,
        }
    }
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct Package {
    pub packaged: bool,
    pub digest: Option<String>,
    pub launcher: Option<String>,
}

pub trait Events: Sync {
    fn run_id(&self) -> &str;
    fn emit(&self, phase: &str, fields: Value) -> io::Result<()>;
}

impl Events for EventWriter<'_> {
    fn run_id(&self) -> &str {
        self.run_id()
    }

    fn emit(&self, phase: &str, fields: Value) -> io::Result<()> {
        self.emit(phase, fields)
    }
}

pub struct Context<'a> {
    pub events: &'a dyn Events,
    pub cancel: CancelToken,
    pub package: &'a Package,
    pub runtime: &'a Value,
    pub fixture_modules: bool,
    pub source_profile: Option<crate::source::SourceProfile>,
    pub extra: Map<String, Value>,
    diagnostics: &'a mut dyn Write,
}

impl Context<'_> {
    #[must_use]
    pub fn run_id(&self) -> &str {
        self.events.run_id()
    }

    pub fn checkpoint(&self) -> Result<(), Error> {
        if self.cancel.is_cancelled() {
            return Err(Error::cancelled());
        }
        Ok(())
    }

    pub fn emit(&self, phase: &str, fields: Value) -> Result<(), Error> {
        self.events
            .emit(phase, fields)
            .map_err(|error| Error::unhandled(error.to_string()))
    }

    pub fn diagnostic(&mut self, message: &str) {
        diagnostic(self.diagnostics, message);
    }

    pub fn merge_extra(&mut self, fields: Value) {
        if let Value::Object(fields) = fields {
            self.extra.extend(fields);
        }
    }

    pub fn require_package(&self) -> Result<(), Error> {
        if !self.package.packaged {
            return Err(Error::new(
                3,
                "not_packaged",
                "this command needs the assembled package",
            ));
        }
        Ok(())
    }
}

pub trait Handler {
    fn run(
        &mut self,
        command: &Command,
        context: &mut Context<'_>,
        report: Option<&mut Report>,
    ) -> Result<(), Error>;

    fn package(&self) -> Package {
        Package::default()
    }

    fn runtime(&self) -> Value {
        json!({"implementation": "rust", "executable": std::env::current_exe().ok()})
    }

    fn fixture_modules(&self) -> bool {
        false
    }

    fn verify_package(&mut self) -> Result<(), Error> {
        Err(Error::unhandled("package verification is unavailable"))
    }

    fn identity(&mut self) -> Result<IdentityData, Error> {
        Err(Error::unhandled(
            "package identity verification is unavailable",
        ))
    }

    fn isolation(&self, names: &[String]) -> Value {
        let imported: Map<String, Value> = names
            .iter()
            .map(|name| (name.clone(), Value::Bool(false)))
            .collect();
        let mut python_vars: Vec<_> = std::env::vars_os()
            .map(|(key, _)| key.to_string_lossy().into_owned())
            .filter(|key| {
                key.as_bytes()
                    .get(..6)
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"PYTHON"))
            })
            .collect();
        python_vars.sort_unstable();
        let executable = std::env::current_exe().ok();
        json!({
            "sys_path": [], "isolated": true, "no_site": true, "ignore_environment": true,
            "user_site": true, "executable": executable, "prefix": executable.as_deref().and_then(std::path::Path::parent),
            "imported": imported, "env_python_vars": python_vars,
        })
    }
}

pub fn run(
    args: &[OsString],
    handler: &mut impl Handler,
    output: &mut (dyn Write + Send),
    diagnostics: &mut dyn Write,
    cancel: CancelToken,
    control: Option<Box<dyn Read + Send>>,
) -> u8 {
    let parsed = parse(args);
    let run_id = parsed
        .as_ref()
        .ok()
        .and_then(|parsed| match parsed {
            Parsed::Run(invocation) => invocation.run_id.clone(),
            Parsed::Help(_) => None,
        })
        .map_or_else(random_hex, Ok);
    let run_id = match run_id {
        Ok(id) => id,
        Err(error) => {
            let text = format!("cannot generate a run id: {error}");
            diagnostic(diagnostics, &text);
            let fallback = format!("{:016x}", std::process::id());
            let events = EventWriter::new(output, fallback);
            let _result = events.result(8, Some("unhandled_exception"), json!({"message": text}));
            return 8;
        }
    };
    match parsed {
        Ok(Parsed::Help(help)) => {
            let _printed = output
                .write_all(help.as_bytes())
                .and_then(|()| output.flush());
            let events = EventWriter::new(output, run_id);
            let _result = events.result(0, None, json!({}));
            0
        }
        Ok(Parsed::Run(invocation)) => run_invocation(
            invocation,
            &EventWriter::new(output, run_id),
            handler,
            diagnostics,
            cancel,
            control,
        ),
        Err(error) => emit_result(
            &EventWriter::new(output, run_id),
            diagnostics,
            Err(error),
            Map::new(),
        ),
    }
}

fn run_invocation(
    mut invocation: Invocation,
    events: &EventWriter<'_>,
    handler: &mut impl Handler,
    diagnostics: &mut dyn Write,
    cancel: CancelToken,
    control: Option<Box<dyn Read + Send>>,
) -> u8 {
    let watcher = if invocation.control_stdin {
        match control::Watcher::start(cancel.clone(), control) {
            Ok(watcher) => Some(watcher),
            Err(error) => {
                return emit_result(
                    events,
                    diagnostics,
                    Err(Error::unhandled(error.to_string())),
                    Map::new(),
                );
            }
        }
    } else {
        None
    };
    let mut extra = Map::new();
    let result = caught(|| {
        let package = handler.package();
        let runtime = handler.runtime();
        let mut context = Context {
            events,
            cancel,
            package: &package,
            runtime: &runtime,
            fixture_modules: handler.fixture_modules(),
            source_profile: None,
            extra: Map::new(),
            diagnostics: &mut *diagnostics,
        };
        let result = execute(handler, &mut invocation.command, &mut context);
        extra = context.extra;
        result
    });
    drop(watcher);
    emit_result(events, diagnostics, result, extra)
}

fn execute(
    handler: &mut impl Handler,
    command: &mut Command,
    context: &mut Context<'_>,
) -> Result<(), Error> {
    context.emit("start", json!({"command": command.name()}))?;
    if let Command::Identity { report } = command {
        return info::identity(handler, context, report);
    }
    if context.package.packaged {
        handler.verify_package()?;
    }
    if let Command::Probe(probe) = command {
        return probe::probe(probe, context, handler);
    }
    paths::guard(command)?;
    if let Some(args) = command.source_args() {
        context.source_profile = Some(source_profile(args, context.fixture_modules)?);
    }
    match command {
        Command::Activate { .. } => handler.run(command, context, None),
        Command::ProofConvert(_) | Command::ProofE2e(_) => {
            context.require_package()?;
            let report = Report::proof(
                command.name(),
                context.run_id(),
                context.package,
                context.runtime,
            );
            drive(handler, command, context, report, true)
        }
        _ => {
            let request = paths::request_section(command)?;
            let report = Report::new(
                command.name(),
                context.run_id(),
                context.package,
                context.runtime,
                &request,
            );
            drive(handler, command, context, report, false)
        }
    }
}

fn drive(
    handler: &mut impl Handler,
    command: &Command,
    context: &mut Context<'_>,
    mut report: Report,
    proof: bool,
) -> Result<(), Error> {
    let outcome = caught(|| handler.run(command, context, Some(&mut report)));
    report.finish(&outcome);
    if let Some(path) = command.report_path()
        && let Err(error) = write_report(path, &report.document)
    {
        let message = format!("cannot write the report {}: {error}", path.display());
        if proof {
            return Err(Error::unhandled(message));
        }
        if outcome.is_ok() {
            return Err(Error::new(2, "report_unwritable", message));
        }
        context.diagnostic(&message);
    }
    if outcome.is_ok() {
        context.merge_extra(summary(command, &report.document));
    }
    outcome
}

fn summary(command: &Command, document: &Value) -> Value {
    match command {
        Command::Inspect { .. } => {
            let source = &document["source"];
            json!({
                "profile_id": source["profile_id"], "source_digest": source["source_digest"],
                "archives": array_len(&source["archives"]), "ignored_archives": array_len(&source["ignored_archives"]),
            })
        }
        Command::Plan(_) => {
            let nodes = document["plan"]["nodes"].as_array();
            let count = |action| {
                nodes
                    .into_iter()
                    .flatten()
                    .filter(|node| node["action"] == action)
                    .count()
            };
            json!({"nodes": nodes.map(Vec::len), "build": nodes.map(|_| count("build")), "reuse": nodes.map(|_| count("reuse"))})
        }
        Command::Import { .. } => {
            let result = &document["result"];
            json!({
                "generation_id": result["generation_id"], "activated": result["activated"],
                "generation_reused": result["generation_reused"], "built": array_len(&result["built"]),
                "reused": array_len(&result["reused"]), "builder_invocations": result["builder_invocations"],
            })
        }
        Command::Verify { .. } => {
            json!({"generation_id": document["verification"]["generation_id"], "findings": 0})
        }
        Command::Prune { .. } => {
            let prune = &document["prune"];
            let bytes: u64 = prune["removed"]
                .as_object()
                .into_iter()
                .flatten()
                .filter_map(|(_, item)| item["bytes"].as_u64())
                .sum();
            json!({"dry_run": prune["dry_run"], "generations_removed": prune["removed"]["generations"]["count"], "bytes_removed": bytes})
        }
        Command::ProofConvert(_) => json!({"outputs": array_len(&document["outputs"])}),
        Command::ProofE2e(_) => json!({"engine_version": document["engine"]["version"]}),
        _ => json!({}),
    }
}

fn array_len(value: &Value) -> Option<usize> {
    value.as_array().map(Vec::len)
}

fn caught(body: impl FnOnce() -> Result<(), Error>) -> Result<(), Error> {
    catch_unwind(AssertUnwindSafe(body))
        .unwrap_or_else(|_| Err(Error::unhandled("the command panicked")))
}

fn emit_result(
    events: &EventWriter<'_>,
    diagnostics: &mut dyn Write,
    outcome: Result<(), Error>,
    mut extra: Map<String, Value>,
) -> u8 {
    match outcome {
        Ok(()) => {
            let _result = events.result(0, None, Value::Object(extra));
            0
        }
        Err(error) => {
            diagnostic(diagnostics, &format!("{}: {}", error.reason, error.message));
            if let Value::Object(details) = error.details {
                extra.extend(details);
            }
            extra.insert("message".to_owned(), json!(error.message));
            let _result = events.result(error.exit_code, Some(error.reason), Value::Object(extra));
            error.exit_code
        }
    }
}

fn random_hex() -> io::Result<String> {
    let mut bytes = [0u8; 8];
    getrandom::fill(&mut bytes).map_err(|error| io::Error::other(error.to_string()))?;
    Ok(hex::encode(bytes))
}
