use std::collections::HashMap;
use std::ffi::{OsStr, OsString};
use std::path::PathBuf;

use crate::kit::PROGRAM_NAME;
use crate::records::selection::Slot;

use super::Error;
use super::request::{
    ActivateTarget, BuildArgs, Command, ConvertArgs, InstallProfile, Probe, SourceArgs,
    VerifyTarget,
};

const PUBLIC: &str = "activate,identity,import,inspect,plan,proof-convert,proof-e2e,proof-lease,proof-replace,prune,verify";
const COMMANDS: &[&str] = &[
    "identity",
    "inspect",
    "plan",
    "import",
    "verify",
    "activate",
    "prune",
    "proof-convert",
    "proof-e2e",
    "proof-echo",
    "proof-slow",
    "proof-exit",
    "proof-isolation",
    "proof-lease",
    "proof-replace",
];

#[derive(Clone, Debug, PartialEq)]
pub enum Parsed {
    Help(String),
    Run(Invocation),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Invocation {
    pub command: Command,
    pub run_id: Option<String>,
    pub control_stdin: bool,
}

#[derive(Clone, Copy)]
enum Kind {
    Value(&'static str),
    Toggle,
}

#[derive(Clone, Copy)]
struct Flag {
    name: &'static str,
    kind: Kind,
    required: bool,
}

const fn option(name: &'static str, value: &'static str) -> Flag {
    Flag {
        name,
        kind: Kind::Value(value),
        required: false,
    }
}

const fn required(name: &'static str, value: &'static str) -> Flag {
    Flag {
        name,
        kind: Kind::Value(value),
        required: true,
    }
}

const fn toggle(name: &'static str) -> Flag {
    Flag {
        name,
        kind: Kind::Toggle,
        required: false,
    }
}

const SOURCE: &[Flag] = &[
    required("--source", "SOURCE"),
    option("--profile-id", "PROFILE_ID"),
    option("--profile-file", "PROFILE_FILE"),
];
const STORE: &[Flag] = &[required("--store", "STORE")];
const PROFILE: &[Flag] = &[
    required("--profile", "{client,server}"),
    toggle("--replace-profile"),
];
const CONTROL: &[Flag] = &[toggle("--control-stdin")];
const REPORT: &[Flag] = &[option("--report", "REPORT")];
const REPORT_REQUIRED: &[Flag] = &[required("--report", "REPORT")];
const PROOF: &[Flag] = &[
    required("--source", "SOURCE"),
    required("--staging", "STAGING"),
    option("--model-member", "MODEL_MEMBER"),
    option("--sound-member", "SOUND_MEMBER"),
];

pub fn parse(args: &[OsString]) -> Result<Parsed, Error> {
    let Some((name, rest)) = args.split_first() else {
        return Err(Error::arguments(
            "the following arguments are required: command",
        ));
    };
    let name = name.to_string_lossy();
    if matches!(name.as_ref(), "-h" | "--help" | "--hel" | "--he" | "--h") {
        return Ok(Parsed::Help(root_help()));
    }
    if !COMMANDS.contains(&name.as_ref()) {
        let choices = COMMANDS.join("', '");
        return Err(Error::arguments(format!(
            "argument {PUBLIC}: invalid choice: '{name}' (choose from '{choices}')"
        )));
    }
    if name == "proof-echo" {
        return Ok(Parsed::Run(Invocation {
            command: Command::Probe(Probe::Echo(args.to_vec())),
            run_id: None,
            control_stdin: false,
        }));
    }
    let (mode, rest) = parse_mode(&name, rest)?;
    let flags = schema(&name, mode);
    let allow_abbrev = name == "identity" || name.starts_with("proof-");
    let values = match parse_options(rest, &flags, allow_abbrev)? {
        Scanned::Help => return Ok(Parsed::Help(command_help(&name, mode, &flags))),
        Scanned::Values(values) => values,
    };
    let run_id = values.string("--run-id");
    if let Some(run_id) = &run_id {
        validate_run_id(run_id)?;
    }
    let control_stdin = values.has("--control-stdin");
    Ok(Parsed::Run(Invocation {
        command: decode(&name, mode, &values)?,
        run_id,
        control_stdin,
    }))
}

pub fn validate_run_id(id: &str) -> Result<(), Error> {
    let mut bytes = id.bytes();
    if id.len() <= 64
        && bytes
            .next()
            .is_some_and(|byte| byte.is_ascii_alphanumeric())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
    {
        return Ok(());
    }
    Err(Error::new(
        2,
        "invalid_run_id",
        format!("run id '{id}' is not a short token of letters, digits, '_' and '-'"),
    ))
}

fn parse_mode<'a>(
    command: &str,
    args: &'a [OsString],
) -> Result<(Option<&'static str>, &'a [OsString]), Error> {
    let (choices, label) = match command {
        "proof-lease" => (["hold", "try-exclusive"], "lease_mode"),
        "proof-replace" => (["write", "read"], "replace_mode"),
        _ => return Ok((None, args)),
    };
    let Some((mode, rest)) = args.split_first() else {
        return Err(Error::arguments(format!(
            "the following arguments are required: {label}"
        )));
    };
    let mode = mode.to_string_lossy();
    if matches!(mode.as_ref(), "-h" | "--help" | "--hel" | "--he" | "--h") {
        return Ok((None, args));
    }
    let mode = choices
        .into_iter()
        .find(|choice| *choice == mode)
        .ok_or_else(|| {
            Error::arguments(format!(
                "argument {label}: invalid choice: '{mode}' (choose from '{}', '{}')",
                choices[0], choices[1],
            ))
        })?;
    Ok((Some(mode), rest))
}

fn schema(command: &str, mode: Option<&str>) -> Vec<Flag> {
    match (command, mode) {
        ("identity", _) => REPORT_REQUIRED.to_vec(),
        ("inspect", _) => [SOURCE, REPORT, CONTROL].concat(),
        ("plan", _) => [SOURCE, STORE, PROFILE, REPORT, CONTROL].concat(),
        ("import", _) => [
            SOURCE,
            STORE,
            PROFILE,
            &[option("--run-id", "RUN_ID"), toggle("--no-prune")],
            REPORT,
            CONTROL,
        ]
        .concat(),
        ("verify", _) => [
            STORE,
            &[
                option("--generation", "GENERATION"),
                option("--which", "{active,previous}"),
            ],
            REPORT,
            CONTROL,
        ]
        .concat(),
        ("activate", _) => [
            STORE,
            &[option("--generation", "GENERATION"), toggle("--previous")],
            CONTROL,
        ]
        .concat(),
        ("prune", _) => [STORE, &[toggle("--dry-run")], REPORT, CONTROL].concat(),
        ("proof-convert", _) => [PROOF, REPORT_REQUIRED, &[option("--ffmpeg", "FFMPEG")]].concat(),
        ("proof-e2e", _) => [PROOF, REPORT_REQUIRED].concat(),
        ("proof-slow", _) => vec![option("--seconds", "SECONDS")],
        ("proof-exit", _) => vec![required("--code", "CODE")],
        ("proof-isolation", _) => vec![option("--try-import", "TRY_IMPORT")],
        ("proof-lease", Some("hold")) => vec![
            required("--file", "FILE"),
            required("--seconds", "SECONDS"),
            required("--marker", "MARKER"),
        ],
        ("proof-lease", Some("try-exclusive")) => vec![required("--file", "FILE")],
        ("proof-replace", Some("write")) => vec![
            required("--file", "FILE"),
            required("--count", "COUNT"),
            toggle("--unsafe"),
        ],
        ("proof-replace", Some("read")) => {
            vec![required("--file", "FILE"), required("--seconds", "SECONDS")]
        }
        _ => Vec::new(),
    }
}

#[derive(Default)]
struct Options(HashMap<&'static str, Vec<OsString>>);

enum Scanned {
    Help,
    Values(Options),
}

fn parse_options(args: &[OsString], flags: &[Flag], allow_abbrev: bool) -> Result<Scanned, Error> {
    let mut values = Options::default();
    let mut unknown = Vec::new();
    let mut pending = args.iter().peekable();
    while let Some(raw) = pending.next() {
        let shown = raw.to_string_lossy();
        if shown == "-h"
            || shown == "--help"
            || (allow_abbrev && matches!(shown.as_ref(), "--hel" | "--he" | "--h"))
        {
            return Ok(Scanned::Help);
        }
        if shown == "--" {
            unknown.extend(std::iter::once(raw).chain(pending));
            break;
        }
        let (key, attached) = shown
            .split_once('=')
            .map_or((shown.as_ref(), None), |(key, value)| (key, Some(value)));
        let Some(flag) = find_flag(key, flags, allow_abbrev)? else {
            unknown.push(raw);
            continue;
        };
        let value = match (flag.kind, attached) {
            (Kind::Toggle, Some(value)) => {
                return Err(Error::arguments(format!(
                    "argument {}: ignored explicit argument '{value}'",
                    flag.name
                )));
            }
            (Kind::Toggle, None) => OsString::new(),
            (Kind::Value(_), Some(value)) => OsString::from(value),
            (Kind::Value(_), None) => {
                if !pending.peek().is_some_and(|arg| valid_value(arg)) {
                    return Err(Error::arguments(format!(
                        "argument {}: expected one argument",
                        flag.name
                    )));
                }
                pending.next().cloned().unwrap_or_default()
            }
        };
        values.0.entry(flag.name).or_default().push(value);
    }
    let missing: Vec<_> = flags
        .iter()
        .filter(|flag| flag.required && !values.has(flag.name))
        .map(|flag| flag.name)
        .collect();
    if !missing.is_empty() {
        return Err(Error::arguments(format!(
            "the following arguments are required: {}",
            missing.join(", ")
        )));
    }
    if !unknown.is_empty() {
        let text = unknown
            .into_iter()
            .map(|arg| arg.to_string_lossy())
            .collect::<Vec<_>>()
            .join(" ");
        return Err(Error::arguments(format!("unrecognized arguments: {text}")));
    }
    Ok(Scanned::Values(values))
}

fn valid_value(value: &OsStr) -> bool {
    let shown = value.to_string_lossy();
    if let Some(rest) = shown.strip_prefix('-') {
        rest.is_empty()
            || (rest.bytes().any(|byte| byte.is_ascii_digit())
                && rest
                    .bytes()
                    .all(|byte| byte.is_ascii_digit() || byte == b'.')
                && rest.matches('.').count() <= 1)
    } else {
        true
    }
}

fn find_flag(key: &str, flags: &[Flag], allow_abbrev: bool) -> Result<Option<Flag>, Error> {
    let exact = flags.iter().find(|flag| flag.name == key);
    if exact.is_some() || !allow_abbrev || !key.starts_with("--") {
        return Ok(exact.copied());
    }
    let matches: Vec<_> = flags
        .iter()
        .filter(|flag| flag.name.starts_with(key))
        .collect();
    match matches.as_slice() {
        [] => Ok(None),
        [flag] => Ok(Some(**flag)),
        _ => {
            let names = matches
                .into_iter()
                .map(|flag| flag.name)
                .collect::<Vec<_>>()
                .join(", ");
            Err(Error::arguments(format!(
                "ambiguous option: {key} could match {names}"
            )))
        }
    }
}

impl Options {
    fn has(&self, name: &str) -> bool {
        self.0.contains_key(name)
    }

    fn one(&self, name: &str) -> Option<&OsString> {
        self.0.get(name).and_then(|values| values.last())
    }

    fn string(&self, name: &str) -> Option<String> {
        self.one(name)
            .map(|value| value.to_string_lossy().into_owned())
    }

    fn path(&self, name: &str) -> Option<PathBuf> {
        self.one(name).map(PathBuf::from)
    }

    fn required_path(&self, name: &str) -> Result<PathBuf, Error> {
        self.path(name).ok_or_else(|| {
            Error::arguments(format!("the following arguments are required: {name}"))
        })
    }

    fn number<T: std::str::FromStr>(
        &self,
        name: &str,
        label: &str,
        default: Option<T>,
    ) -> Result<T, Error> {
        match self.string(name) {
            Some(value) => value.parse().map_err(|_| {
                Error::arguments(format!("argument {name}: invalid {label} value: '{value}'"))
            }),
            None => default.ok_or_else(|| {
                Error::arguments(format!("the following arguments are required: {name}"))
            }),
        }
    }

    fn source(&self) -> Result<SourceArgs, Error> {
        Ok(SourceArgs {
            root: self.required_path("--source")?,
            profile_id: self.string("--profile-id"),
            profile_file: self.path("--profile-file"),
        })
    }

    fn build(&self) -> Result<BuildArgs, Error> {
        let profile = match self.string("--profile").as_deref() {
            Some("client") => InstallProfile::Client,
            Some("server") => InstallProfile::Server,
            Some(value) => return Err(invalid_choice("--profile", value, "client", "server")),
            None => {
                return Err(Error::arguments(
                    "the following arguments are required: --profile",
                ));
            }
        };
        Ok(BuildArgs {
            source: self.source()?,
            store: self.required_path("--store")?,
            profile,
            replace_profile: self.has("--replace-profile"),
            report: self.path("--report"),
        })
    }

    fn convert(&self) -> Result<ConvertArgs, Error> {
        Ok(ConvertArgs {
            source: self.required_path("--source")?,
            staging: self.required_path("--staging")?,
            report: self.required_path("--report")?,
            model_member: self.string("--model-member"),
            sound_member: self.string("--sound-member"),
            ffmpeg: self.path("--ffmpeg"),
        })
    }
}

fn invalid_choice(name: &str, value: &str, first: &str, second: &str) -> Error {
    Error::arguments(format!(
        "argument {name}: invalid choice: '{value}' (choose from '{first}', '{second}')"
    ))
}

fn decode(command: &str, mode: Option<&str>, opts: &Options) -> Result<Command, Error> {
    match command {
        "identity" => Ok(Command::Identity {
            report: opts.required_path("--report")?,
        }),
        "inspect" => Ok(Command::Inspect {
            source: opts.source()?,
            report: opts.path("--report"),
        }),
        "plan" => Ok(Command::Plan(opts.build()?)),
        "import" => Ok(Command::Import {
            build: opts.build()?,
            no_prune: opts.has("--no-prune"),
        }),
        "verify" => Ok(Command::Verify {
            store: opts.required_path("--store")?,
            target: verify_target(opts)?,
            report: opts.path("--report"),
        }),
        "activate" => Ok(Command::Activate {
            store: opts.required_path("--store")?,
            target: activate_target(opts)?,
        }),
        "prune" => Ok(Command::Prune {
            store: opts.required_path("--store")?,
            dry_run: opts.has("--dry-run"),
            report: opts.path("--report"),
        }),
        "proof-convert" => Ok(Command::ProofConvert(opts.convert()?)),
        "proof-e2e" => Ok(Command::ProofE2e(opts.convert()?)),
        _ => decode_probe(command, mode, opts).map(Command::Probe),
    }
}

fn verify_target(opts: &Options) -> Result<VerifyTarget, Error> {
    match (
        opts.string("--generation"),
        opts.string("--which").as_deref(),
    ) {
        (Some(_), Some(_)) => Err(Error::arguments(
            "argument --which: not allowed with argument --generation",
        )),
        (Some(id), None) => Ok(VerifyTarget::Generation(id)),
        (None, None | Some("active")) => Ok(VerifyTarget::Selection(Slot::Active)),
        (None, Some("previous")) => Ok(VerifyTarget::Selection(Slot::Previous)),
        (None, Some(value)) => Err(invalid_choice("--which", value, "active", "previous")),
    }
}

fn activate_target(opts: &Options) -> Result<ActivateTarget, Error> {
    match (opts.string("--generation"), opts.has("--previous")) {
        (Some(_), true) => Err(Error::arguments(
            "argument --previous: not allowed with argument --generation",
        )),
        (Some(id), false) => Ok(ActivateTarget::Generation(id)),
        (None, true) => Ok(ActivateTarget::Previous),
        (None, false) => Err(Error::arguments(
            "one of the arguments --generation --previous is required",
        )),
    }
}

fn decode_probe(command: &str, mode: Option<&str>, opts: &Options) -> Result<Probe, Error> {
    match (command, mode) {
        ("proof-slow", _) => Ok(Probe::Slow {
            seconds: opts.number("--seconds", "float", Some(2.0))?,
        }),
        ("proof-exit", _) => Ok(Probe::Exit {
            code: opts.number("--code", "int", None)?,
        }),
        ("proof-isolation", _) => Ok(Probe::Isolation {
            names: opts
                .0
                .get("--try-import")
                .into_iter()
                .flatten()
                .map(|value| value.to_string_lossy().into_owned())
                .collect(),
        }),
        ("proof-lease", Some("hold")) => Ok(Probe::LeaseHold {
            file: opts.required_path("--file")?,
            seconds: opts.number("--seconds", "float", None)?,
            marker: opts.string("--marker").unwrap_or_default(),
        }),
        ("proof-lease", Some("try-exclusive")) => Ok(Probe::LeaseTryExclusive {
            file: opts.required_path("--file")?,
        }),
        ("proof-replace", Some("write")) => Ok(Probe::ReplaceWrite {
            file: opts.required_path("--file")?,
            count: opts.number("--count", "int", None)?,
            truncate: opts.has("--unsafe"),
        }),
        ("proof-replace", Some("read")) => Ok(Probe::ReplaceRead {
            file: opts.required_path("--file")?,
            seconds: opts.number("--seconds", "float", None)?,
        }),
        _ => Err(Error::arguments("unrecognized command")),
    }
}

fn root_help() -> String {
    format!(
        "usage: {PROGRAM_NAME} [-h] {{{PUBLIC}}} ...\n\nSmokin' Guns content importer: inspect a source, plan, import into a content store, verify and activate generations\n\noptions:\n  -h, --help  show this help message and exit\n"
    )
}

fn command_help(command: &str, mode: Option<&str>, flags: &[Flag]) -> String {
    let mode = mode.map_or_else(String::new, |mode| format!(" {mode}"));
    let mut usage = format!("usage: {PROGRAM_NAME} {command}{mode} [-h]");
    if flags.is_empty() {
        match command {
            "proof-lease" => usage.push_str(" {hold,try-exclusive} ..."),
            "proof-replace" => usage.push_str(" {write,read} ..."),
            _ => {}
        }
    }
    let mut options = "\n\noptions:\n  -h, --help  show this help message and exit\n".to_owned();
    for flag in flags {
        let option = match flag.kind {
            Kind::Toggle => flag.name.to_owned(),
            Kind::Value(value) => format!("{} {value}", flag.name),
        };
        usage.push(' ');
        if flag.required {
            usage.push_str(&option);
        } else {
            usage.push('[');
            usage.push_str(&option);
            usage.push(']');
        }
        options.push_str("  ");
        options.push_str(&option);
        options.push('\n');
    }
    usage.push_str(&options);
    usage
}
