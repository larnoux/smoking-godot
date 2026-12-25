use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::Path;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};

use crate::python_json::{Style, dumps};
use crate::{canonical, process::winfs};

use super::report::{ReplaceStats, replace_bytes_counted};
use super::request::Probe;
use super::{Context, Error, Handler, MAX_RECORD_BYTES};

pub(super) fn probe(
    command: &Probe,
    context: &mut Context<'_>,
    handler: &mut impl Handler,
) -> Result<(), Error> {
    let pid = std::process::id();
    match command {
        Probe::Echo(argv) => {
            let argv: Vec<_> = argv.iter().map(|arg| arg.to_string_lossy()).collect();
            let cwd = std::env::current_dir().map_err(unhandled)?;
            let executable = std::env::current_exe().map_err(unhandled)?;
            context.emit(
                "echo",
                json!({"argv": argv, "pid": pid, "executable": executable, "cwd": cwd}),
            )
        }
        Probe::Slow { seconds } => {
            context.emit("slow", json!({"reason": "first", "pid": pid}))?;
            thread::sleep(duration(*seconds)?);
            context.emit("slow", json!({"reason": "second", "pid": pid}))
        }
        Probe::Exit { code } => requested_exit(*code, context),
        Probe::Isolation { names } => context.emit("isolation", handler.isolation(names)),
        Probe::LeaseHold {
            file,
            seconds,
            marker,
        } => lease_hold(file, *seconds, marker, context),
        Probe::LeaseTryExclusive { file } => lease_exclusive(file, context),
        Probe::ReplaceWrite {
            file,
            count,
            truncate,
        } => replace_write(file, *count, *truncate, context),
        Probe::ReplaceRead { file, seconds } => replace_read(file, *seconds, context),
    }
}

fn requested_exit(code: i64, context: &Context<'_>) -> Result<(), Error> {
    context.emit(
        "exit",
        json!({"reason": "requested", "pid": std::process::id()}),
    )?;
    match code {
        0 => Ok(()),
        2..=8 => {
            let code = u8::try_from(code).map_err(|error| Error::unhandled(error.to_string()))?;
            Err(Error::new(
                code,
                "requested_exit",
                format!("exit code {code} requested"),
            ))
        }
        _ => Err(Error::new(
            2,
            "unknown_exit_code",
            format!("{code} is not a plan section 5 exit code"),
        )),
    }
}

fn duration(seconds: f64) -> Result<Duration, Error> {
    Duration::try_from_secs_f64(seconds).map_err(|error| Error::unhandled(error.to_string()))
}

fn ensure_file(file: &Path) -> Result<(), Error> {
    if file.is_file() {
        return Ok(());
    }
    Err(Error::new(
        3,
        "file_missing",
        format!("{} does not exist", file.display()),
    ))
}

fn lease_hold(file: &Path, seconds: f64, marker: &str, context: &Context<'_>) -> Result<(), Error> {
    ensure_file(file)?;
    #[cfg(target_os = "linux")]
    let lease = winfs::open_lease_shared(file).map_err(|error| lease_error(&error, false))?;
    #[cfg(not(target_os = "linux"))]
    let lease = winfs::open_shared_read(file).map_err(|error| lease_error(&error, false))?;
    context.emit(
        "lease",
        json!({"reason": "held", "marker": marker, "pid": std::process::id()}),
    )?;
    thread::sleep(duration(seconds)?);
    drop(lease);
    context.emit("lease", json!({"reason": "released", "marker": marker}))
}

fn lease_exclusive(file: &Path, context: &Context<'_>) -> Result<(), Error> {
    ensure_file(file)?;
    let _lease = exclusive(file).map_err(|error| lease_error(&error, true))?;
    context.emit("lease", json!({"reason": "acquired_exclusive"}))
}

#[cfg(any(windows, target_os = "linux"))]
fn exclusive(file: &Path) -> io::Result<File> {
    winfs::open_exclusive(file)
}

#[cfg(not(any(windows, target_os = "linux")))]
fn exclusive(_file: &Path) -> io::Result<File> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "exclusive lease probing requires Windows",
    ))
}

fn lease_error(error: &io::Error, exclusive: bool) -> Error {
    let code = error.raw_os_error();
    #[cfg(target_os = "linux")]
    let conflict = winfs::lock_conflict(error);
    #[cfg(not(target_os = "linux"))]
    let conflict = code == Some(32);
    let reason = if exclusive && conflict {
        "sharing_violation"
    } else {
        "open_failed"
    };
    Error::new(6, reason, error.to_string()).with_details(json!({"win_error": code}))
}

fn probe_data(counter: i64) -> Result<Vec<u8>, Error> {
    let payload = canonical::sha256_bytes(counter.to_string().as_bytes()).repeat(1000);
    let sha256 = canonical::sha256_bytes(format!("{counter}:{payload}").as_bytes());
    dumps(
        &json!({"counter": counter, "payload": payload, "sha256": sha256}),
        Style {
            sorted: false,
            ascii: true,
            indent: None,
            compact: false,
        },
    )
    .map(String::into_bytes)
    .map_err(|error| Error::unhandled(error.to_string()))
}

fn replace_write(
    file: &Path,
    count: i64,
    truncate: bool,
    context: &mut Context<'_>,
) -> Result<(), Error> {
    if let Some(parent) = file.parent() {
        fs::create_dir_all(parent).map_err(unhandled)?;
    }
    context.emit(
        "replace",
        json!({"reason": "writer_started", "pid": std::process::id(), "unsafe": truncate}),
    )?;
    let mut stats = ReplaceStats::default();
    for counter in 0..count {
        let data = probe_data(counter)?;
        if truncate {
            write_in_place(file, &data).map_err(unhandled)?;
        } else {
            replace_bytes_counted(file, &data, &mut stats).map_err(|error| {
                Error::new(
                    6,
                    "replace_failed",
                    format!("could not replace {}: {error}", file.display()),
                )
                .with_details(json!({"win_error": error.raw_os_error(), "counter": counter}))
            })?;
        }
        if counter == 0 || (counter + 1) % 500 == 0 {
            context.emit("replace", json!({
                "reason": "written", "done": counter + 1, "total": count, "attempts": stats.attempts, "retry_codes": stats.error_codes,
            }))?;
        }
    }
    context.merge_extra(json!({"written": count, "replace_attempts": stats.attempts, "replace_retry_codes": stats.error_codes}));
    Ok(())
}

fn write_in_place(file: &Path, data: &[u8]) -> io::Result<()> {
    let mut output = File::create(file)?;
    for chunk in data.chunks(16384) {
        output.write_all(chunk)?;
        output.flush()?;
    }
    Ok(())
}

#[derive(Default)]
struct ProbeRead {
    complete: u64,
    torn: Map<String, Value>,
    failures: Map<String, Value>,
    last_counter: i64,
}

fn document_counter(data: &[u8]) -> Result<i64, &'static str> {
    if data.is_empty() {
        return Err("empty");
    }
    let document = canonical::parse_document(data).map_err(|_| "parse")?;
    let counter = document["counter"].as_i64().ok_or("parse")?;
    let payload = document["payload"].as_str().ok_or("parse")?;
    let digest = document["sha256"].as_str().ok_or("parse")?;
    if canonical::sha256_bytes(format!("{counter}:{payload}").as_bytes()) == digest {
        Ok(counter)
    } else {
        Err("hash")
    }
}

fn replace_read(file: &Path, seconds: f64, context: &mut Context<'_>) -> Result<(), Error> {
    let started = Instant::now();
    let duration = if seconds < 0.0 {
        Duration::ZERO
    } else {
        duration(seconds)?
    };
    let mut check = ProbeRead {
        last_counter: -1,
        ..ProbeRead::default()
    };
    for kind in ["empty", "parse", "hash"] {
        check.torn.insert(kind.to_owned(), json!(0));
    }
    context.emit(
        "replace",
        json!({"reason": "reader_started", "pid": std::process::id()}),
    )?;
    while started.elapsed() < duration {
        match read_document(file) {
            Ok(data) => match document_counter(&data) {
                Ok(counter) => {
                    check.complete += 1;
                    check.last_counter = counter;
                }
                Err(kind) => increment(&mut check.torn, kind.to_owned()),
            },
            Err(error) => increment(
                &mut check.failures,
                error.raw_os_error().unwrap_or_default().to_string(),
            ),
        }
    }
    let torn_total: u64 = check.torn.values().filter_map(Value::as_u64).sum();
    let summary = json!({
        "complete": check.complete, "torn": torn_total, "torn_by_kind": check.torn,
        "open_failures_by_windows_error": check.failures, "last_counter": check.last_counter,
    });
    context.merge_extra(json!({"summary": summary}));
    if torn_total != 0 {
        return Err(Error::new(
            4,
            "torn_documents",
            format!("{torn_total} torn document(s) seen"),
        )
        .with_details(json!({"summary": summary})));
    }
    Ok(())
}

fn read_document(file: &Path) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    winfs::open_shared_read(file)?
        .take(MAX_RECORD_BYTES + 1)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn increment(map: &mut Map<String, Value>, key: String) {
    let count = map.get(&key).and_then(Value::as_u64).unwrap_or_default();
    map.insert(key, json!(count + 1));
}

fn unhandled(error: impl std::fmt::Display) -> Error {
    Error::unhandled(error.to_string())
}
