//! Adapter for the separately packaged content importer.
//! The importer owns conversion, verification, resumption and activation.

pub mod progress;

use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    collections::HashSet,
    env, fs,
    io::{self, BufRead, BufReader, Read, Write},
    path::Path,
    process::Stdio,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const EVENT_SCHEMA: &str = "sg.content.event/1";
const SELECTION_SCHEMA: &str = "sg.content.selection/1";
const REGISTRATION_SCHEMA: &str = "sg.content.registration/1";
const CONTENT_ABI: u64 = 1;
use crate::platform::{NATIVE_VERSION, TARGET_ARCH, TARGET_PLATFORM};
const MAX_REGISTRATION: u64 = 16 * 1024 * 1024;
const MAX_EVENT: usize = 2 * 1024 * 1024;
const MAX_DIAGNOSTIC: usize = 8192;

fn is_hex64(s: &str) -> bool {
    s.len() == 64
        && s.bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn plain_metadata(path: &Path) -> Option<fs::Metadata> {
    let metadata = fs::symlink_metadata(path).ok()?;
    if metadata.file_type().is_symlink() {
        return None;
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        // Reject junctions as well as symbolic links.
        if metadata.file_attributes() & 0x400 != 0 {
            return None;
        }
    }
    Some(metadata)
}

fn small_file(path: &Path, limit: u64) -> Option<Vec<u8>> {
    let metadata = plain_metadata(path)?;
    if !metadata.is_file() || metadata.len() > limit {
        return None;
    }
    let mut bytes = Vec::new();
    fs::File::open(path)
        .ok()?
        .take(limit + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    (bytes.len() as u64 <= limit).then_some(bytes)
}

pub(crate) fn compatible(registration: &Value) -> bool {
    let native = &registration["native_format"];
    let capabilities = registration["capabilities"].as_array();
    registration["schema"] == REGISTRATION_SCHEMA
        && registration["content_abi"].as_u64() == Some(CONTENT_ABI)
        && registration["profile"] == "client"
        && capabilities.is_some_and(|values| {
            values.iter().any(|v| v == "client") && values.iter().any(|v| v == "server")
        })
        && native["version"] == NATIVE_VERSION
        && native["physics"] == "Jolt Physics"
        && native["platform"] == TARGET_PLATFORM
        && native["arch"] == TARGET_ARCH
}

fn relative_output(path: &str) -> bool {
    path.starts_with("files/")
        && !path.contains(['\\', ':', '\0'])
        && path.split('/').all(|part| {
            !part.is_empty() && part != "." && part != ".." && !part.ends_with([' ', '.'])
        })
}

// Cheap preflight for routing a normal launch. The game still carries out its full
// runtime checks and holds the generation lease itself.
fn ready_generation(store: &Path) -> Option<String> {
    if !plain_metadata(store)?.is_dir()
        || !plain_metadata(&store.join("generations"))?.is_dir()
        || !plain_metadata(&store.join("leases"))?.is_dir()
    {
        return None;
    }

    let selection: Value =
        serde_json::from_slice(&small_file(&store.join("active.json"), 65536)?).ok()?;
    let id = selection["generation_id"].as_str()?;
    let digest = selection["registration_sha256"].as_str()?;
    if selection["schema"] != SELECTION_SCHEMA || !is_hex64(id) || !is_hex64(digest) {
        return None;
    }
    let lease = store.join("leases").join(format!("{id}.lock"));
    if !plain_metadata(&lease)?.is_file() || fs::File::open(&lease).is_err() {
        return None;
    }
    let generation = store.join("generations").join(&id[..16]);
    if !plain_metadata(&generation)?.is_dir() {
        return None;
    }
    let bytes = small_file(&generation.join("registration.json"), MAX_REGISTRATION)?;
    if format!("{:x}", Sha256::digest(&bytes)) != digest {
        return None;
    }
    let registration: Value = serde_json::from_slice(&bytes).ok()?;
    if registration["generation_id"] != id || !compatible(&registration) {
        return None;
    }
    let files = registration["files"].as_array()?;
    if files.is_empty() {
        return None;
    }
    let mut directories = HashSet::new();
    for record in files {
        let name = record["path"].as_str()?;
        if !relative_output(name) {
            return None;
        }
        let path = Path::new(name);
        for directory in path
            .ancestors()
            .skip(1)
            .filter(|p| !p.as_os_str().is_empty())
        {
            if directories.insert(directory)
                && !plain_metadata(&generation.join(directory))?.is_dir()
            {
                return None;
            }
        }
        let expected = record["size"].as_u64()?;
        let actual = plain_metadata(&generation.join(path))?;
        if !actual.is_file() || actual.len() != expected {
            return None;
        }
    }
    Some(id.to_owned())
}

pub fn prepared(store: &Path) -> bool {
    ready_generation(store).is_some()
}

fn safe_text(text: &str) -> String {
    text.chars()
        .filter(|c| !c.is_control() || *c == '\n' || *c == '\t')
        .take(400)
        .collect::<String>()
        .trim()
        .to_owned()
}

fn status_name(code: i64) -> Option<&'static str> {
    Some(match code {
        0 => "ok",
        2 => "invalid_request",
        3 => "input_error",
        4 => "conversion_failed",
        5 => "integrity_failure",
        6 => "busy",
        7 => "cancelled",
        8 => "internal_failure",
        _ => return None,
    })
}

struct Stream {
    run_id: Option<String>,
    next: u64,
    terminal: Option<Value>,
}

impl Stream {
    fn new(expected: Option<&str>) -> Self {
        Self {
            run_id: expected.map(str::to_owned),
            next: 0,
            terminal: None,
        }
    }

    fn accept(&mut self, bytes: &[u8]) -> Result<Value, &'static str> {
        if self.terminal.is_some() {
            return Err("An event followed the importer's final result.");
        }
        let event: Value =
            serde_json::from_slice(bytes).map_err(|_| "The importer returned invalid JSON.")?;
        let run = event["run_id"].as_str().filter(|s| !s.is_empty());
        let phase = event["phase"].as_str().filter(|s| !s.is_empty());
        if event["schema"] != EVENT_SCHEMA || run.is_none() || phase.is_none() {
            return Err("The importer returned an incomplete event.");
        }
        let run = run.unwrap();
        if self
            .run_id
            .as_deref()
            .is_some_and(|expected| expected != run)
            || event["sequence"].as_u64() != Some(self.next)
        {
            return Err("The importer returned an unexpected event sequence.");
        }
        if self.run_id.is_none() {
            self.run_id = Some(run.to_owned());
        }
        if phase == Some("result") {
            let expected = event["exit_code"].as_i64().and_then(status_name);
            if expected.is_none() || event["status"].as_str() != expected {
                return Err("The importer returned an invalid final result.");
            }
            self.terminal = Some(event.clone());
        }
        self.next += 1;
        Ok(event)
    }

    fn outcome(self, exit: Option<i32>, diagnostic: &str) -> Result<Value, String> {
        let terminal = self.terminal.ok_or_else(|| {
            let context = safe_text(diagnostic);
            if context.is_empty() {
                "The importer stopped without a final result.".to_owned()
            } else {
                format!("The importer stopped without a final result.\n{context}")
            }
        })?;
        if terminal["exit_code"].as_i64() != exit.map(i64::from) || exit.is_none() {
            return Err("The importer result did not match its exit code.".into());
        }
        match exit {
            Some(0) => Ok(terminal),
            Some(7) => Err("Content preparation was cancelled.".into()),
            _ => {
                let detail = terminal["message"]
                    .as_str()
                    .or_else(|| terminal["reason"].as_str())
                    .unwrap_or(diagnostic);
                let detail = safe_text(detail);
                if detail.is_empty() {
                    Err("The importer could not finish.".into())
                } else {
                    Err(format!("The importer could not finish.\n{detail}"))
                }
            }
        }
    }
}

// Read one bounded event at a time. If a bad line is too large, drain the
// rest of stdout as cancellation proceeds so a blocked pipe cannot stall it.
fn read_output(out: impl Read, sender: mpsc::SyncSender<Result<Vec<u8>, &'static str>>) {
    let mut reader = BufReader::new(out);
    loop {
        let mut line = Vec::new();
        match (&mut reader)
            .take((MAX_EVENT + 1) as u64)
            .read_until(b'\n', &mut line)
        {
            Ok(0) => break,
            Ok(_) if line.len() <= MAX_EVENT => {
                if sender.send(Ok(line)).is_err() {
                    break;
                }
            }
            other => {
                let message = if other.is_err() {
                    "The importer event stream could not be read."
                } else {
                    "The importer returned an oversized event."
                };
                let _ = sender.send(Err(message));
                let _ = io::copy(&mut reader, &mut io::sink());
                break;
            }
        }
    }
}

fn read_diagnostic(mut err: impl Read) -> String {
    let mut retained = Vec::new();
    let mut buffer = [0; 4096];
    while let Ok(count) = err.read(&mut buffer) {
        if count == 0 {
            break;
        }
        retained.extend_from_slice(&buffer[..count]);
        if retained.len() > MAX_DIAGNOSTIC {
            retained.drain(..retained.len() - MAX_DIAGNOSTIC);
        }
    }
    String::from_utf8_lossy(&retained).into_owned()
}

fn run(
    mut command: std::process::Command,
    expected_run: Option<&str>,
    cancel: &AtomicBool,
    mut event_arrived: impl FnMut(&Value),
) -> Result<Value, String> {
    if cancel.load(Ordering::Acquire) {
        return Err("Content preparation was cancelled.".into());
    }
    let mut child = command
        .arg("--control-stdin")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|error| {
            format!(
                "Couldn't start the content importer.\n{}",
                safe_text(&error.to_string())
            )
        })?;

    let mut input = child.stdin.take();
    let output = child.stdout.take().expect("piped stdout");
    let error = child.stderr.take().expect("piped stderr");
    let (sender, receiver) = mpsc::sync_channel(16);
    let output_thread = thread::spawn(move || read_output(output, sender));
    let error_thread = thread::spawn(move || read_diagnostic(error));
    let mut stream = Stream::new(expected_run);
    let mut refusal = None;
    let mut stdout_done = false;
    let mut exit = None;

    // Keep the control pipe open until the process exits. EOF itself is a
    // cancellation request, so using wait_with_output would cancel every run.
    while !stdout_done || exit.is_none() {
        if (cancel.load(Ordering::Acquire) || refusal.is_some())
            && let Some(mut pipe) = input.take()
        {
            let _ = pipe.write_all(b"cancel\n");
            let _ = pipe.flush();
        }
        if stdout_done {
            thread::sleep(Duration::from_millis(50));
        } else {
            match receiver.recv_timeout(Duration::from_millis(50)) {
                Ok(line) if refusal.is_none() => match line.and_then(|bytes| stream.accept(&bytes))
                {
                    Ok(event) => event_arrived(&event),
                    Err(message) => refusal = Some(message),
                },
                Ok(_) | Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => stdout_done = true,
            }
        }
        if exit.is_none() {
            match child.try_wait() {
                Ok(status) => exit = status,
                Err(_) => {
                    refusal = Some("Could not read the importer's exit status.");
                    drop(input.take());
                    let _ = child.kill();
                    exit = child.wait().ok();
                    if exit.is_none() {
                        drop(receiver);
                        return Err(refusal.unwrap().into());
                    }
                }
            }
        }
    }
    drop(input);
    let _ = output_thread.join();
    let diagnostic = error_thread.join().unwrap_or_default();
    if let Some(message) = refusal {
        return Err(message.into());
    }
    stream.outcome(exit.and_then(|status| status.code()), &diagnostic)
}

fn path_key(path: &Path) -> String {
    let normalized = fs::canonicalize(path).unwrap_or_else(|_| path.to_owned());
    let key = normalized.to_string_lossy().replace('/', "\\");
    key.trim_end_matches('\\').to_lowercase()
}

fn inside(path: &Path, root: &Path) -> bool {
    let path = path_key(path);
    let root = path_key(root);
    path == root
        || path
            .strip_prefix(&root)
            .is_some_and(|suffix| suffix.starts_with('\\'))
}

fn report_dir(source: &Path, store: Option<&Path>) -> Result<tempfile::TempDir, String> {
    let base = env::temp_dir();
    if !base.is_absolute() || inside(&base, source) || store.is_some_and(|s| inside(&base, s)) {
        return Err(
            "Couldn't find a report folder outside the original game and content store.".into(),
        );
    }
    tempfile::Builder::new()
        .prefix("sg-report-")
        .tempdir_in(base)
        .map_err(|e| {
            format!(
                "Couldn't create an importer report folder.\n{}",
                safe_text(&e.to_string())
            )
        })
}

fn run_id(store: &Path) -> Result<String, String> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    for _ in 0..64 {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        let salt = NEXT.fetch_add(1, Ordering::Relaxed);
        let hash = Sha256::digest(format!("{now:?}-{}-{salt}", std::process::id()));
        let mut number = u32::from_le_bytes(hash[..4].try_into().unwrap());
        // Six base-36 digits leave extra room in the importer's Windows path budget.
        let mut name = [b'0'; 6];
        for digit in &mut name {
            *digit = b"0123456789abcdefghijklmnopqrstuvwxyz"[(number % 36) as usize];
            number /= 36;
        }
        let id = String::from_utf8(name.to_vec()).unwrap();
        if !store.join("staging").join(&id).exists()
            && !store.join("reports").join(format!("{id}.json")).exists()
        {
            return Ok(id);
        }
    }
    Err("Couldn't allocate a fresh importer run.".into())
}

pub fn inspect(tool: &Path, source: &Path, cancel: &AtomicBool) -> Result<(), String> {
    let report = report_dir(source, None)?;
    let mut command = crate::platform::command(tool);
    command
        .args(["inspect", "--source"])
        .arg(source)
        .arg("--report")
        .arg(report.path().join("inspect.json"));
    let terminal = run(command, None, cancel, |_| {})?;
    if terminal["profile_id"] != "sg11"
        || !terminal["source_digest"].as_str().is_some_and(is_hex64)
        || terminal["archives"].as_u64().is_none_or(|count| count == 0)
    {
        return Err("The importer did not confirm the original Smokin' Guns 1.1 files.".into());
    }
    Ok(())
}

pub fn import(
    tool: &Path,
    source: &Path,
    store: &Path,
    cancel: &AtomicBool,
    progress: &dyn Fn(progress::Progress),
) -> Result<(), String> {
    let report = report_dir(source, Some(store))?;
    let id = run_id(store)?;
    let mut command = crate::platform::command(tool);
    command
        .args(["import", "--source"])
        .arg(source)
        .arg("--store")
        .arg(store)
        .args(["--profile", "client", "--run-id", &id, "--report"])
        .arg(report.path().join("import.json"));

    let mut tracker = progress::Tracker::default();
    let terminal = run(command, Some(&id), cancel, |event| {
        if let Some(update) = tracker.update(event) {
            progress(update);
        }
    })?;
    // Import activation verifies the entire generation before updating active.json,
    // even when reusing an existing generation. Avoid a duplicate full verify.
    let generation = terminal["generation_id"]
        .as_str()
        .filter(|value| is_hex64(value));
    if generation.is_none() || ready_generation(store).as_deref() != generation {
        return Err("The importer finished, but its generation is not ready to play.".into());
    }
    progress(tracker.ready());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn event(sequence: u64, phase: &str) -> Value {
        json!({
            "schema": EVENT_SCHEMA, "run_id": "sample", "sequence": sequence,
            "phase": phase, "exit_code": 0, "status": "ok"
        })
    }

    #[test]
    fn result_requires_a_matching_orderly_stream() {
        let mut stream = Stream::new(Some("sample"));
        assert!(
            stream
                .accept(&event(0, "start").to_string().into_bytes())
                .is_ok()
        );
        assert!(
            stream
                .accept(&event(1, "result").to_string().into_bytes())
                .is_ok()
        );
        assert!(
            stream
                .accept(&event(2, "build").to_string().into_bytes())
                .is_err()
        );
        assert!(stream.outcome(Some(7), "").is_err());

        let mut stream = Stream::new(None);
        assert!(
            stream
                .accept(&event(1, "result").to_string().into_bytes())
                .is_err()
        );
        assert!(stream.outcome(Some(0), "").is_err());

        let mut stream = Stream::new(None);
        let mut terminal = event(0, "result");
        terminal["status"] = json!("cancelled");
        assert!(stream.accept(&terminal.to_string().into_bytes()).is_err());
        let mut stream = Stream::new(None);
        assert!(
            stream
                .accept(&event(0, "result").to_string().into_bytes())
                .is_ok()
        );
        assert!(stream.outcome(Some(0), "").is_ok());
    }

    #[test]
    fn prepared_checks_the_selection_registration_lease_and_output() {
        let folder = tempfile::tempdir().unwrap();
        let store = folder.path();
        let id = "a".repeat(64);
        let generation = store.join("generations").join(&id[..16]);
        fs::create_dir_all(generation.join("files")).unwrap();
        fs::create_dir_all(store.join("leases")).unwrap();
        let lease = store.join("leases").join(format!("{id}.lock"));
        fs::write(&lease, b"").unwrap();
        let output = generation.join("files").join("map.pck");
        fs::write(&output, b"map").unwrap();
        let registration = json!({
            "schema": REGISTRATION_SCHEMA, "generation_id": id, "content_abi": CONTENT_ABI,
            "native_format": { "version": NATIVE_VERSION, "physics": "Jolt Physics",
                "platform": TARGET_PLATFORM, "arch": TARGET_ARCH },
            "profile": "client", "capabilities": ["client", "server"],
            "files": [{"path": "files/map.pck", "size": 3}]
        })
        .to_string();
        fs::write(generation.join("registration.json"), &registration).unwrap();
        fs::write(
            store.join("active.json"),
            json!({
                "schema": SELECTION_SCHEMA, "generation_id": id,
                "registration_sha256": format!("{:x}", Sha256::digest(registration))
            })
            .to_string(),
        )
        .unwrap();

        assert!(prepared(store));
        fs::remove_file(&lease).unwrap();
        assert!(!prepared(store));
        fs::write(&lease, b"").unwrap();
        fs::write(&output, b"wrong size").unwrap();
        assert!(!prepared(store));
        fs::write(&output, b"map").unwrap();
        fs::write(generation.join("registration.json"), b"{}").unwrap();
        assert!(!prepared(store));
    }

    #[test]
    fn fresh_run_ids_fit_the_short_path_budget() {
        let folder = tempfile::tempdir().unwrap();
        let first = run_id(folder.path()).unwrap();
        assert_eq!(first.len(), 6);
        assert!(first.bytes().all(|b| b.is_ascii_alphanumeric()));
        assert_ne!(first, run_id(folder.path()).unwrap());
    }
}
