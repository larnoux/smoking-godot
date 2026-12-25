use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::canonical::sha256_file;
use crate::cli::{Context, ConvertArgs, Error};
use crate::process::{self, ChildOptions};
use crate::source::{normalize_member_path, worker};

use super::{
    Temporary, basename, emit_asset, io_error, push, seconds, subdirectory, temporary_id,
    write_output,
};

const AUDIO_LIMIT: u64 = 128 * 1024 * 1024;
const WAV_HELPER: &str = "Rust PK3 member extraction with SHA-256 verification";
const FFMPEG_HELPER: &str =
    "ffmpeg named by --ffmpeg (developer baseline only, not part of the package)";

pub(super) struct Audio {
    pub wav: PathBuf,
    pub ogg: Option<PathBuf>,
}

pub(super) fn convert(
    args: &ConvertArgs,
    ctx: &Context<'_>,
    report: &mut Value,
) -> Result<Audio, Error> {
    ctx.checkpoint()?;
    let member = worker::find_member(&args.source, args.sound_member.as_deref(), ".wav")?;
    let asset = member.asset_id();
    emit_asset(ctx, "sound", &asset, "selected", None)?;
    let name = basename(&member.name);
    normalize_member_path(name).map_err(|error| {
        Error::new(
            3,
            "member_path_unsafe",
            format!("unsafe WAV output name {name:?}: {error}"),
        )
    })?;
    let (sound, _held) = subdirectory(&args.staging, "sound")?;
    let wav = sound.join(name);
    let started = Instant::now();
    let (size, sha) = write_output(
        &wav,
        |file| {
            Ok(worker::copy_member(
                &args.source,
                &member,
                AUDIO_LIMIT,
                file,
            )?)
        },
        |temp, expected| {
            let actual = sha256_file(temp)
                .map_err(|error| io_error("destination_unreadable", temp, error))?;
            if &actual != expected {
                return Err(Error::new(
                    5,
                    "extract_hash_mismatch",
                    format!(
                        "{} does not match bytes read from the archive",
                        wav.display()
                    ),
                ));
            }
            ctx.checkpoint()
        },
    )?;
    let step =
        json!({"name": "wav-pass-through", "seconds": seconds(started), "helper": WAV_HELPER});
    let input = json!({"role": "sound", "archive": member.archive, "member": member.name,
        "member_size": member.size, "asset_id": asset, "sha256": sha});
    let output = json!({"role": "wav", "path": format!("sound/{name}"), "size": size, "sha256": sha, "helper": WAV_HELPER});
    let ogg = args
        .ffmpeg
        .as_deref()
        .map(|exe| encode(exe, &args.staging, &wav, &asset, ctx))
        .transpose()?;
    push(report, "inputs", input);
    push(report, "outputs", output);
    push(report, "steps", step);
    let ogg = ogg.map(|(path, row, step)| {
        push(report, "outputs", row);
        push(report, "steps", step);
        path
    });
    Ok(Audio { wav, ogg })
}

fn encode(
    exe: &Path,
    staging: &Path,
    wav: &Path,
    asset: &str,
    ctx: &Context<'_>,
) -> Result<(PathBuf, Value, Value), Error> {
    if !exe.is_file() {
        return Err(Error::new(
            3,
            "ffmpeg_missing",
            format!(
                "--ffmpeg {} is not a file; FFmpeg is never looked up on PATH",
                exe.display()
            ),
        ));
    }
    let path = wav.with_extension("ogg");
    if wav
        .extension()
        .is_some_and(|suffix| suffix.eq_ignore_ascii_case("ogg"))
    {
        return Err(Error::new(
            4,
            "ffmpeg_failed",
            "ffmpeg input and output identify the same staged file",
        ));
    }
    let (work, _held) = subdirectory(staging, "work")?;
    let id = temporary_id();
    let log_out = reserve(work.join(format!("{id}.stdout.txt")))?;
    let log_err = reserve(work.join(format!("{id}.stderr.txt")))?;
    emit_asset(ctx, "sound", asset, "ffmpeg_baseline", None)?;
    let started = Instant::now();
    let scratch = reserve(work.join(format!("{id}.ogg")))?;
    let result = encode_ogg(exe, staging, wav, &scratch.0, [&log_out.0, &log_err.0], ctx);
    let _stdout = fs::rename(&log_out.0, work.join("ffmpeg.stdout.txt"));
    let _stderr = fs::rename(&log_err.0, work.join("ffmpeg.stderr.txt"));
    let result = result?;
    ctx.checkpoint()?;
    let (size, digest) = sha256_file(&scratch.0)
        .map_err(|error| io_error("destination_unreadable", &scratch.0, error))?;
    fs::rename(&scratch.0, &path)
        .map_err(|error| io_error("destination_unwritable", &path, error))?;
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or_default();
    let row = json!({"role": "ogg_baseline", "path": format!("sound/{name}"), "size": size,
        "sha256": digest, "helper": FFMPEG_HELPER});
    let step = json!({"name": "ffmpeg-ogg-baseline", "seconds": seconds(started),
        "exit_code": result.returncode, "helper": FFMPEG_HELPER});
    Ok((path, row, step))
}

fn reserve(path: PathBuf) -> Result<Temporary, Error> {
    fs::File::create_new(&path)
        .map_err(|error| io_error("destination_unwritable", &path, error))?;
    Ok(Temporary(path))
}

fn encode_ogg(
    exe: &Path,
    staging: &Path,
    wav: &Path,
    out: &Path,
    logs: [&Path; 2],
    ctx: &Context<'_>,
) -> Result<process::ChildResult, Error> {
    let mut argv = vec![exe.as_os_str().to_owned()];
    argv.extend(["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i"].map(OsString::from));
    argv.push(wav.as_os_str().to_owned());
    argv.extend(["-vn", "-c:a", "libvorbis", "-q:a", "5"].map(OsString::from));
    argv.push(out.as_os_str().to_owned());
    let environment = process::child_environment(None);
    let mut options = ChildOptions::new(staging, Duration::from_secs(300));
    options.stdout_path = Some(logs[0]);
    options.stderr_path = Some(logs[1]);
    options.env = Some(&environment);
    options.cancel = Some(&ctx.cancel);
    let run = process::run_child(&argv, &options).map_err(|error| {
        Error::new(
            4,
            "ffmpeg_failed",
            format!("cannot run {}: {error}", exe.display()),
        )
    })?;
    if run.cancelled {
        return Err(Error::cancelled());
    }
    if run.timed_out
        || run.returncode != Some(0)
        || out.metadata().map_or(true, |info| info.len() == 0)
    {
        let tail = process::tail_text(Some(logs[1]), 4000).unwrap_or_default();
        let status = run
            .returncode
            .map_or_else(|| "None".into(), |code| code.to_string());
        return Err(Error::new(
            4,
            "ffmpeg_failed",
            format!("ffmpeg exited {status}: {tail}"),
        ));
    }
    Ok(run)
}
