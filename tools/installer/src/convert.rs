mod audio;
mod model;
mod worker;

use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use crate::cli::{Context, ConvertArgs, Error, Report};
use crate::directories;
use crate::stage::MapsToolchain;

pub use model::{GlbError, analyze_glb};

static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

pub fn engine_identity(
    tool: &MapsToolchain,
    cancel: &crate::process::CancelToken,
) -> Result<Value, Error> {
    worker::identity(tool, cancel)
}

pub fn run_with_report(
    args: &ConvertArgs,
    ctx: &mut Context<'_>,
    tool: Option<&MapsToolchain>,
    report: &mut Report,
    e2e: bool,
) -> Result<(), Error> {
    ctx.checkpoint()?;
    let engine = e2e
        .then(|| worker::Worker::open(tool, &mut report.document))
        .transpose()?;
    let _staging = directories::pin_absolute(&args.staging, true)
        .map_err(|error| io_error("staging_unwritable", &args.staging, error))?;
    let model = model::convert(args, ctx, &mut report.document)?;
    let audio = audio::convert(args, ctx, &mut report.document)?;
    if let Some(engine) = engine {
        engine.run(ctx, &args.staging, &model, &audio, &mut report.document)?;
    }
    Ok(())
}

fn emit_asset(
    ctx: &Context<'_>,
    phase: &str,
    asset_id: &str,
    reason: &str,
    progress: Option<usize>,
) -> Result<(), Error> {
    let mut fields = json!({"module_id": phase, "asset_id": asset_id, "reason": reason});
    if let Some(done) = progress {
        fields["done"] = json!(done);
        fields["total"] = json!(2);
    }
    ctx.emit(phase, fields)
}

fn push(report: &mut Value, key: &str, entry: Value) {
    if let Some(rows) = report[key].as_array_mut() {
        rows.push(entry);
    } else {
        report[key] = json!([entry]);
    }
}

fn seconds(started: Instant) -> f64 {
    (started.elapsed().as_secs_f64() * 1000.0).round_ties_even() / 1000.0
}

fn io_error(reason: &'static str, path: &Path, error: impl std::fmt::Display) -> Error {
    Error::new(8, reason, format!("{}: {error}", path.display()))
}

fn basename(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

fn stem(path: &str) -> &str {
    let leaf = basename(path);
    leaf.rsplit_once('.')
        .map_or(leaf, |(stem, _)| if stem.is_empty() { leaf } else { stem })
}

fn subdirectory(root: &Path, name: &str) -> Result<(PathBuf, Vec<directories::Directory>), Error> {
    let path = root.join(name);
    let held = directories::pin_to(root, &path, true)
        .map_err(|error| io_error("staging_unwritable", &path, error))?;
    Ok((path, held))
}

struct Temporary(PathBuf);

impl Drop for Temporary {
    fn drop(&mut self) {
        let _removed = fs::remove_file(&self.0);
    }
}

fn write_output<T>(
    destination: &Path,
    write: impl FnOnce(&mut File) -> Result<T, Error>,
    check: impl FnOnce(&Path, &T) -> Result<(), Error>,
) -> Result<T, Error> {
    let fail = |error| io_error("destination_unwritable", destination, error);
    let suffix = format!(".{}.tmp", temporary_id());
    let leaf = destination
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| {
            Error::new(
                8,
                "destination_unwritable",
                "the output path has no UTF-8 filename",
            )
        })?;
    let temp = destination.with_file_name(format!("{leaf}{suffix}"));
    let mut file = File::create_new(&temp).map_err(fail)?;
    let temp = Temporary(temp);
    let written = write(&mut file)?;
    file.flush().and_then(|()| file.sync_all()).map_err(fail)?;
    drop(file);
    check(&temp.0, &written)?;
    fs::rename(&temp.0, destination).map_err(fail)?;
    Ok(written)
}

fn temporary_id() -> String {
    let clock = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let sequence = TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed);
    format!(
        "{:x}.{:x}.{sequence:x}",
        std::process::id(),
        clock.as_nanos()
    )
}
