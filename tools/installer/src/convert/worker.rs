use std::ffi::OsStr;
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Value, json};

use crate::canonical::sha256_file;
use crate::cli::{self, Context, Error};
use crate::directories;
use crate::kit::{WORKER_EXE, WORKER_PACK};
use crate::process::{self, CancelToken, ChildOptions, Environment, TextWatcher};
use crate::stage::MapsToolchain;

use super::audio::Audio;
use super::{basename, io_error, push, subdirectory};

#[cfg(not(target_os = "linux"))]
const HELPER: &str = "runtime/godot/sg-content-worker.exe + sg-content-worker.pck";
#[cfg(target_os = "linux")]
const HELPER: &str = "runtime/godot/sg-content-worker + sg-content-worker.pck";
const SCHEMA: &str = "sg.content.worker_result/1";
const MAX_RESULT_BYTES: u64 = 1024 * 1024;
const MAX_LOG_BYTES: u64 = 8 * 1024 * 1024;
const TIMEOUT: Duration = Duration::from_secs(180);
const ENGINE_FIELDS: [&str; 5] = ["version", "hash", "physics", "platform", "arch"];

pub(super) struct Worker {
    exe: PathBuf,
    _paths: Vec<directories::Directory>,
    _files: [File; 2],
}

fn package_paths(tool: Option<&MapsToolchain>) -> Result<(PathBuf, PathBuf), Error> {
    if let Some(tool) = tool {
        return Ok((
            tool.template_exe.clone(),
            tool.template_exe.with_extension("pck"),
        ));
    }
    let exe = std::env::current_exe()
        .map_err(|error| Error::new(8, "worker_path_unreadable", error.to_string()))?;
    let root = exe.parent().ok_or_else(|| {
        Error::new(
            8,
            "worker_path_unreadable",
            "the launcher has no parent directory",
        )
    })?;
    Ok((root.join(WORKER_EXE), root.join(WORKER_PACK)))
}

fn open_source(path: &Path) -> std::io::Result<File> {
    let metadata = fs::symlink_metadata(path)?;
    if !metadata.is_file() || directories::reparse(&metadata) {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "worker path is not a regular file",
        ));
    }
    #[cfg(windows)]
    {
        process::winfs::open_deny_write(path)
    }
    #[cfg(not(windows))]
    {
        File::open(path)
    }
}

impl Worker {
    pub(super) fn open(tool: Option<&MapsToolchain>, report: &mut Value) -> Result<Self, Error> {
        let (exe, pck) = package_paths(tool)?;
        let missing: Vec<_> = [(&exe, WORKER_EXE), (&pck, WORKER_PACK)]
            .into_iter()
            .filter(|(path, _)| !path.is_file())
            .map(|(_, name)| basename(name))
            .collect();
        let parent = exe.parent().ok_or_else(|| {
            Error::new(
                8,
                "worker_path_unreadable",
                "the worker has no parent directory",
            )
        })?;
        if !missing.is_empty() {
            return Err(Error::new(
                3,
                "godot_worker_missing",
                format!("missing from {}: {}", parent.display(), missing.join(", ")),
            )
            .with_details(json!({"missing": missing})));
        }
        let paths = directories::pin_absolute(parent, false)
            .map_err(|error| io_error("worker_path_unreadable", parent, error))?;
        let exe_file =
            open_source(&exe).map_err(|error| io_error("worker_path_unreadable", &exe, error))?;
        let pck_file =
            open_source(&pck).map_err(|error| io_error("worker_path_unreadable", &pck, error))?;
        let exe_size = exe_file
            .metadata()
            .map_err(|error| io_error("worker_path_unreadable", &exe, error))?
            .len();
        let pck_size = pck_file
            .metadata()
            .map_err(|error| io_error("worker_path_unreadable", &pck, error))?
            .len();
        report["worker"] = json!({"exe": WORKER_EXE, "exe_size": exe_size, "pck": WORKER_PACK, "pck_size": pck_size, "modes": []});
        Ok(Self {
            exe,
            _paths: paths,
            _files: [exe_file, pck_file],
        })
    }

    pub(super) fn run(
        &self,
        ctx: &Context<'_>,
        staging: &Path,
        glb: &Path,
        audio: &Audio,
        report: &mut Value,
    ) -> Result<(), Error> {
        ctx.checkpoint()?;
        cli::validate_run_id(ctx.run_id())?;
        let (worker, _worker_held) = subdirectory(staging, "worker")?;
        let work = worker.join(ctx.run_id());
        fs::create_dir(&work).map_err(|error| {
            if error.kind() == std::io::ErrorKind::AlreadyExists {
                path_reused(&work)
            } else {
                io_error("worker_path_unwritable", &work, error)
            }
        })?;
        let _work = directories::pin_to(&worker, &work, false)
            .map_err(|error| io_error("worker_path_unreadable", &work, error))?;
        let out = work.join("probe");
        let identity = self.call(ctx, report, &work, 0, "identity", &json!({}))?;
        report["engine"] = identity["engine"].clone();
        let serialized = self.call(
            ctx,
            report,
            &work,
            1,
            "serialize-probe",
            &json!({"out_dir": forward(&out)?}),
        )?;
        let pack = probe_pack(&out, &serialized)?;
        let mut request = json!({"pack": forward(&pack)?, "expect": serialized["metrics"], "glb": forward(glb)?, "wav": forward(&audio.wav)?});
        if let Some(ogg) = &audio.ogg {
            request["ogg"] = json!(forward(ogg)?);
        }
        let consumed = self.call(ctx, report, &work, 2, "consume-probe", &request)?;
        report["consume"] = json!({"engine": consumed["engine"], "metrics": consumed["metrics"], "outputs": consumed["outputs"]});
        Ok(())
    }

    fn call(
        &self,
        ctx: &Context<'_>,
        report: &mut Value,
        work: &Path,
        sequence: usize,
        mode: &'static str,
        request: &Value,
    ) -> Result<Value, Error> {
        ctx.checkpoint()?;
        ctx.emit("worker", json!({"module_id": "godot", "reason": mode}))?;
        let files = WorkFiles::new(work, sequence, mode)?;
        files.write_request(request)?;
        let result = self.launch(&ctx.cancel, &files, work, mode)?;
        push(
            &mut report["worker"],
            "modes",
            json!({"mode": mode, "seconds": result.seconds,
            "exit_code": result.exit_code, "outputs": result.document["outputs"], "metrics": result.document["metrics"]}),
        );
        push(
            report,
            "steps",
            json!({"name": format!("godot-{mode}"), "seconds": result.seconds,
            "exit_code": result.exit_code, "helper": HELPER}),
        );
        Ok(result.document)
    }

    fn launch(
        &self,
        cancel: &CancelToken,
        files: &WorkFiles,
        work: &Path,
        mode: &'static str,
    ) -> Result<Completed, Error> {
        let argv: [&OsStr; 13] = [
            self.exe.as_os_str(),
            "--headless".as_ref(),
            "--audio-driver".as_ref(),
            "Dummy".as_ref(),
            "--log-file".as_ref(),
            files.log.as_os_str(),
            "--".as_ref(),
            "--mode".as_ref(),
            mode.as_ref(),
            "--request".as_ref(),
            files.request.as_os_str(),
            "--result".as_ref(),
            files.result.as_os_str(),
        ];
        let user = work.join(".user");
        let overlay = Environment::from([
            ("APPDATA".into(), user.as_os_str().to_owned()),
            ("XDG_DATA_HOME".into(), user.as_os_str().to_owned()),
        ]);
        let env = process::child_environment(Some(&overlay));
        let mut options = ChildOptions::new(work, TIMEOUT);
        options.env = Some(&env);
        options.stdout_path = Some(&files.stdout);
        options.stderr_path = Some(&files.stderr);
        options.cancel = Some(cancel);
        let result = process::run_child(&argv, &options).map_err(|error| {
            Error::new(
                4,
                "worker_failed",
                format!("worker mode {mode} could not start: {error}"),
            )
            .with_details(json!({"mode": mode}))
        })?;
        if result.cancelled {
            return Err(Error::cancelled().with_details(json!({"mode": mode})));
        }
        if result.timed_out {
            return Err(Error::new(
                4,
                "worker_timeout",
                format!(
                    "worker mode {mode} did not finish in {} s",
                    TIMEOUT.as_secs()
                ),
            )
            .with_details(json!({"mode": mode})));
        }
        let document = files.read_result(mode, result.returncode)?;
        let document = classify(mode, result.returncode, document, files)?;
        Ok(Completed {
            document,
            seconds: result.seconds,
            exit_code: 0,
        })
    }
}

struct Completed {
    document: Value,
    seconds: f64,
    exit_code: u32,
}

pub(super) fn identity(tool: &MapsToolchain, cancel: &CancelToken) -> Result<Value, Error> {
    if cancel.is_cancelled() {
        return Err(Error::cancelled());
    }
    let worker = Worker::open(Some(tool), &mut json!({}))?;
    let work = tempfile::Builder::new()
        .prefix("sg-engine-")
        .tempdir()
        .map_err(|error| Error::new(8, "worker_path_unwritable", error.to_string()))?;
    let _held = directories::pin_absolute(work.path(), false)
        .map_err(|error| io_error("worker_path_unreadable", work.path(), error))?;
    let files = WorkFiles::new(work.path(), 0, "identity")?;
    files.write_request(&json!({}))?;
    let result = worker.launch(cancel, &files, work.path(), "identity")?;
    engine_fields(&result.document["engine"])
}

fn engine_fields(engine: &Value) -> Result<Value, Error> {
    let mut fields = serde_json::Map::new();
    let mut missing = Vec::new();
    for name in ENGINE_FIELDS {
        if let Some(value) = engine[name].as_str().filter(|value| !value.is_empty()) {
            fields.insert(name.to_owned(), json!(value));
        } else {
            missing.push(name);
        }
    }
    if !missing.is_empty() {
        return Err(Error::new(
            8,
            "engine_identity_missing",
            format!("the Godot worker's identity lacks {}", missing.join(", ")),
        )
        .with_details(json!({"missing": missing})));
    }
    Ok(Value::Object(fields))
}

struct WorkFiles {
    request: PathBuf,
    result: PathBuf,
    log: PathBuf,
    stdout: PathBuf,
    stderr: PathBuf,
}

impl WorkFiles {
    fn new(work: &Path, sequence: usize, mode: &str) -> Result<Self, Error> {
        let stem = format!("{sequence:02}-{mode}");
        let path = |suffix: &str| work.join(format!("{stem}.{suffix}"));
        let files = Self {
            request: path("request.json"),
            result: path("result.json"),
            log: path("godot.log"),
            stdout: path("stdout.txt"),
            stderr: path("stderr.txt"),
        };
        for path in [
            &files.request,
            &files.result,
            &files.log,
            &files.stdout,
            &files.stderr,
            &files.result.with_extension("json.tmp"),
        ] {
            match fs::symlink_metadata(path) {
                Ok(_) => return Err(path_reused(path)),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => return Err(io_error("worker_path_unreadable", path, error)),
            }
        }
        Ok(files)
    }

    fn write_request(&self, request: &Value) -> Result<(), Error> {
        let bytes = cli::report_bytes(request)
            .map_err(|error| io_error("worker_request_unwritable", &self.request, error))?;
        let mut file = File::create_new(&self.request)
            .map_err(|error| io_error("worker_request_unwritable", &self.request, error))?;
        file.write_all(&bytes)
            .map_err(|error| io_error("worker_request_unwritable", &self.request, error))
    }

    fn read_result(&self, mode: &str, exit: Option<u32>) -> Result<Option<Value>, Error> {
        let invalid = |why: &str| invalid_result(mode, exit, why);
        let metadata = match fs::symlink_metadata(&self.result) {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(invalid(&error.to_string())),
        };
        if !metadata.is_file() || directories::reparse(&metadata) {
            return Err(invalid("the result is not a regular file"));
        }
        let mut data = Vec::new();
        File::open(&self.result)
            .and_then(|file| file.take(MAX_RESULT_BYTES + 1).read_to_end(&mut data))
            .map_err(|error| invalid(&error.to_string()))?;
        if data.len() as u64 > MAX_RESULT_BYTES {
            return Err(invalid("the result exceeds the worker result byte limit"));
        }
        serde_json::from_slice(&data)
            .map(Some)
            .map_err(|error| invalid(&error.to_string()))
    }
}

fn path_reused(path: &Path) -> Error {
    Error::new(
        8,
        "worker_path_reused",
        format!(
            "{} already exists; worker paths must be fresh",
            path.display()
        ),
    )
}

fn invalid_result(mode: &str, exit: Option<u32>, why: &str) -> Error {
    Error::new(
        4,
        "worker_result_invalid",
        format!("worker mode {mode} wrote an unreadable result: {why}"),
    )
    .with_details(json!({"mode": mode, "worker_exit": exit}))
}

fn classify(
    mode: &str,
    exit: Option<u32>,
    document: Option<Value>,
    files: &WorkFiles,
) -> Result<Value, Error> {
    let token = document
        .as_ref()
        .map_or(&Value::Null, |result| &result["error"]);
    let token_text = token.as_str().unwrap_or("None");
    let status = exit.map_or_else(|| "None".into(), |code| code.to_string());
    let tail = || process::tail_text(Some(&files.log), 1500).unwrap_or_default();
    if exit == Some(2) {
        return Err(Error::new(
            8,
            "worker_rejected_request",
            format!("worker mode {mode} exit 2 ({token_text}): the coordinator sent a bad request"),
        )
        .with_details(json!({"mode": mode, "worker_error": token, "worker_exit": 2})));
    }
    let Some(ref result) = document else {
        let stderr = process::tail_text(Some(&files.stderr), 4000).unwrap_or_default();
        return Err(Error::new(
            4,
            "worker_result_missing",
            format!("worker mode {mode} exited {status} without a result file"),
        )
        .with_details(
            json!({"mode": mode, "worker_exit": exit, "log_tail": tail(), "stderr_tail": stderr}),
        ));
    };
    if result["schema"] != SCHEMA || result["mode"] != mode {
        return Err(invalid_result(
            mode,
            exit,
            "the schema or mode does not identify this request",
        ));
    }
    if result["ok"] != true || exit != Some(0) {
        return Err(Error::new(
            4,
            failure_reason(token.as_str(), exit),
            format!("worker mode {mode} failed: {token_text} (worker exit {status})"),
        )
        .with_details(json!({"mode": mode, "worker_error": token, "worker_exit": exit})));
    }
    if !result["engine"].is_object()
        || !result["outputs"].is_array()
        || !result["metrics"].is_object()
    {
        return Err(invalid_result(
            mode,
            exit,
            "the engine, outputs or metrics field has the wrong type",
        ));
    }
    if files
        .log
        .metadata()
        .is_ok_and(|metadata| metadata.len() > MAX_LOG_BYTES)
    {
        return Err(invalid_result(
            mode,
            exit,
            "the worker log exceeds its verification byte limit",
        ));
    }
    if TextWatcher::new(std::slice::from_ref(&files.log), "SCRIPT ERROR").seen() {
        return Err(Error::new(
            4,
            "worker_script_error",
            format!("worker mode {mode} logged SCRIPT ERROR although its result says ok"),
        )
        .with_details(json!({"mode": mode, "log_tail": tail()})));
    }
    document.ok_or_else(|| invalid_result(mode, exit, "worker result missing"))
}

fn failure_reason(token: Option<&str>, status: Option<u32>) -> &'static str {
    match token {
        Some("out_dir_unavailable") => "worker_failed:out_dir_unavailable",
        Some("scene_pack_failed") => "worker_failed:scene_pack_failed",
        Some("scene_save_failed") => "worker_failed:scene_save_failed",
        Some("pck_start_failed") => "worker_failed:pck_start_failed",
        Some("pck_add_file_failed") => "worker_failed:pck_add_file_failed",
        Some("pck_flush_failed") => "worker_failed:pck_flush_failed",
        Some("pack_mount_failed") => "worker_failed:pack_mount_failed",
        Some("scene_not_in_pack") => "worker_failed:scene_not_in_pack",
        Some("scene_load_failed") => "worker_failed:scene_load_failed",
        Some("scene_instantiate_failed") => "worker_failed:scene_instantiate_failed",
        Some("face_count_mismatch") => "worker_failed:face_count_mismatch",
        Some("vertex_count_mismatch") => "worker_failed:vertex_count_mismatch",
        Some("node_count_mismatch") => "worker_failed:node_count_mismatch",
        Some("collision_face_count_mismatch") => "worker_failed:collision_face_count_mismatch",
        Some("collision_sha256_mismatch") => "worker_failed:collision_sha256_mismatch",
        Some("metadata_mismatch") => "worker_failed:metadata_mismatch",
        Some("raycast_missed_collision") => "worker_failed:raycast_missed_collision",
        Some("glb_load_failed") => "worker_failed:glb_load_failed",
        Some("glb_generate_failed") => "worker_failed:glb_generate_failed",
        Some("glb_has_no_meshes") => "worker_failed:glb_has_no_meshes",
        Some("wav_not_found") => "worker_failed:wav_not_found",
        Some("wav_unreadable") => "worker_failed:wav_unreadable",
        Some("wav_load_failed") => "worker_failed:wav_load_failed",
        Some("ogg_not_found") => "worker_failed:ogg_not_found",
        Some("ogg_load_failed") => "worker_failed:ogg_load_failed",
        None | Some("") if status == Some(4) => "worker_failed:exit_4",
        _ => "worker_failed",
    }
}

fn probe_pack(directory: &Path, result: &Value) -> Result<PathBuf, Error> {
    let outputs = result["outputs"].as_array().map_or(&[][..], Vec::as_slice);
    if !outputs.iter().any(|row| row["path"] == "probe.pck") {
        return Err(Error::new(
            4,
            "worker_failed",
            "serialize-probe reported no probe.pck output",
        ));
    }
    if outputs.len() != 2 || !outputs.iter().any(|row| row["path"] == "scene.scn") {
        return Err(Error::new(
            4,
            "worker_result_invalid",
            "serialize-probe did not report the expected output set",
        ));
    }
    let _held = directories::pin_absolute(directory, false)
        .map_err(|error| io_error("worker_output_unreadable", directory, error))?;
    for row in outputs {
        let path = directory.join(row["path"].as_str().unwrap_or_default());
        let file = open_source(&path)
            .map_err(|error| io_error("worker_output_unreadable", &path, error))?;
        let (size, sha256) = sha256_file(&path)
            .map_err(|error| io_error("worker_output_unreadable", &path, error))?;
        drop(file);
        if row["size"] != size || row["sha256"] != sha256 {
            return Err(Error::new(
                4,
                "worker_result_invalid",
                format!(
                    "serialize-probe reported the wrong identity for {}",
                    path.display()
                ),
            ));
        }
    }
    Ok(directory.join("probe.pck"))
}

fn forward(path: &Path) -> Result<String, Error> {
    let path = std::path::absolute(path)
        .map_err(|error| io_error("worker_path_unreadable", path, error))?;
    let text = path
        .to_str()
        .ok_or_else(|| Error::new(8, "worker_path_unreadable", "the worker path is not UTF-8"))?;
    let text = if let Some(unc) = text.strip_prefix(r"\\?\UNC\") {
        format!("\\\\{unc}")
    } else {
        text.strip_prefix(r"\\?\").unwrap_or(text).to_owned()
    };
    Ok(text.replace('\\', "/"))
}

#[cfg(test)]
mod tests {
    use super::*;

    type TestResult = Result<(), Box<dyn std::error::Error>>;

    fn success() -> Value {
        json!({"schema": SCHEMA, "mode": "identity", "ok": true, "error": null,
            "engine": {}, "outputs": [], "metrics": {}})
    }

    #[test]
    fn worker_exit_and_script_error_override_a_success_result() -> TestResult {
        let directory = tempfile::tempdir()?;
        let files = WorkFiles::new(directory.path(), 0, "identity")?;
        assert!(
            matches!(classify("identity", Some(2), Some(success()), &files),
            Err(error) if error.reason == "worker_rejected_request")
        );
        assert!(matches!(classify("identity", Some(0), None, &files),
            Err(error) if error.reason == "worker_result_missing"));
        let mut wrong = success();
        wrong["mode"] = json!("consume-probe");
        assert!(matches!(classify("identity", Some(0), Some(wrong), &files),
            Err(error) if error.reason == "worker_result_invalid"));
        fs::write(&files.log, "SCRIPT ERROR: a failed fixture")?;
        assert!(
            matches!(classify("identity", Some(0), Some(success()), &files),
            Err(error) if error.reason == "worker_script_error")
        );
        Ok(())
    }

    #[test]
    fn incomplete_engine_metadata_never_forms_a_key() -> TestResult {
        let error = engine_fields(&json!({"version": "4.7.2", "hash": "", "physics": "Jolt Physics", "platform": "Windows"}))
        .err().ok_or("incomplete engine identity was accepted")?;
        assert_eq!(error.reason, "engine_identity_missing");
        assert_eq!(error.details["missing"], json!(["hash", "arch"]));
        Ok(())
    }
}
