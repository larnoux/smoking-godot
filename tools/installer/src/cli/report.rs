use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};

use crate::python_json::{Style, dumps};

use super::{Error, Package, random_hex};

pub const REPORT_SCHEMA: &str = "sg.content.report/1";
pub const PROOF_REPORT_SCHEMA: &str = "sg.content.report.proof/1";

pub struct Report {
    pub document: Value,
    started: Instant,
    durations_ms: Map<String, Value>,
    finished: bool,
    proof: bool,
}

impl Report {
    #[must_use]
    pub fn new(
        command: &str,
        run_id: &str,
        package: &Package,
        runtime: &Value,
        request: &Value,
    ) -> Self {
        Self::build(
            json!({
                "schema": REPORT_SCHEMA, "command": command, "run_id": run_id,
                "package": {"packaged": package.packaged, "digest": package.digest},
                "python": runtime, "request": request,
            }),
            false,
        )
    }

    #[must_use]
    pub fn proof(command: &str, run_id: &str, package: &Package, runtime: &Value) -> Self {
        Self::build(
            json!({
                "schema": PROOF_REPORT_SCHEMA, "command": command, "run_id": run_id, "status": "running",
                "package": {"digest": package.digest, "launcher": package.launcher},
                "python": runtime, "inputs": [], "outputs": [], "steps": [],
            }),
            true,
        )
    }

    fn build(document: Value, proof: bool) -> Self {
        Self {
            document,
            started: Instant::now(),
            durations_ms: Map::new(),
            finished: false,
            proof,
        }
    }

    pub fn update_section(&mut self, section: &str, values: Value) {
        if !self.document[section].is_object() {
            self.document[section] = json!({});
        }
        if let (Some(section), Value::Object(values)) =
            (self.document[section].as_object_mut(), values)
        {
            section.extend(values);
        }
    }

    pub fn add_duration(&mut self, phase: &str, elapsed: Duration) {
        let previous = self
            .durations_ms
            .get(phase)
            .and_then(Value::as_u64)
            .unwrap_or_default();
        let elapsed = u64::try_from(elapsed.as_millis()).unwrap_or(u64::MAX);
        self.durations_ms
            .insert(phase.to_owned(), json!(previous.saturating_add(elapsed)));
    }

    pub fn timed<T>(&mut self, phase: &str, body: impl FnOnce(&mut Self) -> T) -> T {
        let started = Instant::now();
        let result = body(self);
        self.add_duration(phase, started.elapsed());
        result
    }

    pub fn finish(&mut self, outcome: &Result<(), Error>) {
        if self.finished {
            return;
        }
        self.finished = true;
        let error = outcome.as_ref().err();
        let exit_code = error.map_or(0, |error| error.exit_code);
        if self.proof {
            self.finish_proof(exit_code, error);
            return;
        }
        self.document["status"] = json!(match exit_code {
            0 => "ok",
            7 => "cancelled",
            _ => "failed",
        });
        self.document["exit_code"] = json!(exit_code);
        if let Some(error) = error {
            self.document["reason"] = json!(error.reason);
            if self.document.get("message").is_none() {
                self.document["message"] = json!(error.message);
            }
        }
        self.add_duration("total", self.started.elapsed());
        self.document["durations_ms"] = Value::Object(std::mem::take(&mut self.durations_ms));
    }

    fn finish_proof(&mut self, code: u8, error: Option<&Error>) {
        self.document["total_seconds"] =
            json!((self.started.elapsed().as_secs_f64() * 1000.0).round_ties_even() / 1000.0);
        self.document["status"] = json!(if error.is_some() { "failed" } else { "ok" });
        self.document["exit_code"] = json!(code);
        if let Some(error) = error {
            self.document["reason"] = json!(error.reason);
            self.document["message"] = json!(error.message);
            let details: Map<_, _> = error
                .details
                .as_object()
                .into_iter()
                .flatten()
                .filter(|(name, _)| name.as_str() != "steps")
                .map(|(name, value)| (name.clone(), value.clone()))
                .collect();
            self.document["failure_details"] = Value::Object(details);
        }
    }
}

pub fn report_bytes(document: &Value) -> io::Result<Vec<u8>> {
    let style = Style {
        sorted: false,
        ascii: false,
        indent: Some(2),
        compact: false,
    };
    let mut encoded = dumps(document, style)
        .map_err(io::Error::other)?
        .into_bytes();
    encoded.push(b'\n');
    Ok(encoded)
}

pub fn write_report(target: &Path, document: &Value) -> io::Result<()> {
    let data = report_bytes(document)?;
    replace_bytes(target, &data)
}

pub(super) fn replace_bytes(target: &Path, data: &[u8]) -> io::Result<()> {
    replace_bytes_counted(target, data, &mut ReplaceStats::default())
}

#[derive(Default)]
pub(super) struct ReplaceStats {
    pub(super) attempts: u64,
    pub(super) error_codes: BTreeMap<i32, u64>,
}

pub(super) fn replace_bytes_counted(
    target: &Path,
    data: &[u8],
    stats: &mut ReplaceStats,
) -> io::Result<()> {
    let target = std::path::absolute(target)?;
    let parent = target
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "report has no parent"))?;
    let name = target
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "report has no file name"))?
        .to_string_lossy();
    fs::create_dir_all(parent)?;
    let (mut temporary, mut output) = create_temporary(parent, &name)?;
    let result = output.write_all(data).and_then(|()| output.sync_all());
    drop(output);
    result?;
    replace_retrying(&temporary.path, &target, stats)?;
    temporary.owned = false;
    Ok(())
}

struct Temporary {
    path: PathBuf,
    owned: bool,
}

impl Drop for Temporary {
    fn drop(&mut self) {
        if self.owned {
            let _removed = fs::remove_file(&self.path);
        }
    }
}

fn create_temporary(parent: &Path, name: &str) -> io::Result<(Temporary, File)> {
    for _ in 0..16 {
        let path = parent.join(format!(".{name}.{}.tmp", random_hex()?));
        match File::create_new(&path) {
            Ok(file) => return Ok((Temporary { path, owned: true }, file)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::from(io::ErrorKind::AlreadyExists))
}

fn replace_retrying(source: &Path, target: &Path, stats: &mut ReplaceStats) -> io::Result<()> {
    let mut attempts = 0;
    loop {
        attempts += 1;
        stats.attempts += 1;
        match fs::rename(source, target) {
            Err(error) if matches!(error.raw_os_error(), Some(5 | 32 | 33)) => {
                *stats
                    .error_codes
                    .entry(error.raw_os_error().unwrap_or(5))
                    .or_default() += 1;
                if attempts == 400 {
                    return Err(error);
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            result => return result,
        }
    }
}
