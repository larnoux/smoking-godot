use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::PoisonError;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use crate::canonical::{sha256_bytes, sha256_file};
use crate::process::{self, ChildOptions, Environment, StopOn};

use super::filesystem::{copy_new, create_parent, read_file, relative_path};
use super::results::{
    BakeRun, Classification, NavOutput, NavState, bake_textures, classify, expected_outputs,
    load_rows, parse_tool_lines, read_bundle_header, record_failure,
};
use super::{
    BUNDLE_LANE, CachedOutput, NAV_DIR, OutputFile, PROFILES, RunOptions, SHARED_KEYS, SURVEY_FILE,
    StageError, StagedRoot, USER_DIR, seconds, valid_map_id,
};

const STOP_ON: &str = "SCRIPT ERROR";
const SHARE_ENV: &str = "SMOKING_MAP_BUNDLE_SHARE";
const FALLBACK: &str = "not found, creating fallback from texture";
static COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy, Default)]
pub struct BakeOptions<'a> {
    pub share: bool,
    pub isolated: bool,
    pub texture_floors: Option<&'a BTreeMap<String, usize>>,
}

#[derive(Clone, Copy)]
pub struct NavCheckOptions<'a> {
    pub raw_graph: &'a Path,
    pub out_path: &'a Path,
    pub doors: bool,
}

#[derive(Clone, Copy)]
pub struct CompareOptions<'a> {
    pub a: &'a Path,
    pub b: &'a Path,
    pub scene_a: &'a Path,
    pub scene_b: &'a Path,
    pub mask: &'a [String],
    pub sharing_ignore: bool,
    pub auto_names_ignore: bool,
}

#[derive(Debug)]
pub struct PackRun {
    pub run: BakeRun,
    pub listing: Value,
    pub pack_path: PathBuf,
    pub listing_path: PathBuf,
}

pub fn run_bake(
    staged: &StagedRoot,
    maps: &[String],
    profile: &str,
    bake: BakeOptions<'_>,
    options: RunOptions<'_>,
) -> Result<BakeRun, StageError> {
    if !PROFILES.contains(&profile) {
        return Err(StageError::new("unknown_profile", profile));
    }
    staged_maps(staged, maps)?;
    let mut request = Invocation::new("bake", format!("bake-{profile}"), maps, profile);
    request.arguments = args(&["bakeall", &maps.join(","), profile]);
    request.isolated = bake.isolated;
    request.texture_floors = Some(
        bake.texture_floors
            .cloned()
            .unwrap_or_else(|| texture_floors(staged, maps)),
    );
    if bake.share {
        request.set_env(SHARE_ENV, "1");
    }
    let mut result = run(staged, &request, options)?;
    if bake.share
        && result
            .tool_lines
            .iter()
            .find(|line| line.tag == "MAP_BUNDLE_SHARING")
            .and_then(|line| line.integer("keys"))
            .unwrap_or(0)
            == 0
    {
        result.fail("sharing_without_keys");
    }
    Ok(result)
}

pub fn run_light_grid(
    staged: &StagedRoot,
    maps: &[String],
    options: RunOptions<'_>,
) -> Result<BakeRun, StageError> {
    staged_maps(staged, maps)?;
    let mut request = Invocation::new("light_grid", "lightgrid", maps, "");
    request.arguments = args(&["write", &maps.join(",")]);
    run(staged, &request, options)
}

pub fn run_probe(staged: &StagedRoot, options: RunOptions<'_>) -> Result<BakeRun, StageError> {
    let mut result = run(staged, &Invocation::new("probe", "probe", &[], ""), options)?;
    if !result
        .tool_lines
        .iter()
        .any(|line| line.tag == "SG_MAP_WORKER_PROBE")
    {
        result.fail("probe_line_missing");
    }
    Ok(result)
}

pub fn run_compare(
    staged: &StagedRoot,
    compare: CompareOptions<'_>,
    options: RunOptions<'_>,
) -> Result<BakeRun, StageError> {
    let mut request = Invocation::new("compare", "compare", &[], "");
    for (key, path) in [
        ("a=", compare.a),
        ("b=", compare.b),
        ("scene_a=", compare.scene_a),
        ("scene_b=", compare.scene_b),
    ] {
        ensure_absolute(path)?;
        request.arguments.push(path_arg(key, path));
    }
    if !compare.mask.is_empty() {
        request
            .arguments
            .push(format!("mask={}", compare.mask.join(",")).into());
    }
    if compare.sharing_ignore {
        request.arguments.push("sharing=ignore".into());
    }
    if compare.auto_names_ignore {
        request.arguments.push("auto_names=ignore".into());
    }
    let mut result = run(staged, &request, options)?;
    if !result
        .tool_lines
        .iter()
        .any(|line| line.tag == "MAP_COMPARE")
    {
        result.fail("compare_line_missing");
    }
    Ok(result)
}

pub fn run_nav_check(
    staged: &StagedRoot,
    map: &str,
    nav: NavCheckOptions<'_>,
    options: RunOptions<'_>,
) -> Result<BakeRun, StageError> {
    let ids = [map.to_owned()];
    staged_maps(staged, &ids)?;
    ensure_absolute(nav.out_path)?;
    if !nav.raw_graph.is_file() {
        return Err(StageError::new(
            "raw_graph_missing",
            nav.raw_graph.display().to_string(),
        ));
    }
    let mut request = Invocation::new("nav_check", format!("navcheck-{map}"), &ids, "");
    let raw_relative = format!("{NAV_DIR}/{map}.raw.navgraph");
    let engine_relative = format!("{NAV_DIR}/{map}.engine.json");
    let raw_path = staged.root.join(&raw_relative);
    let engine_path = staged.root.join(&engine_relative);
    distinct_files(
        nav.raw_graph,
        [raw_path.as_path(), engine_path.as_path(), nav.out_path],
    )?;
    distinct_files(
        nav.out_path,
        [
            raw_path.as_path(),
            engine_path.as_path(),
            staged.exe.as_path(),
        ],
    )?;
    request.set_env("SMOKING_NAV_MAP", map);
    request.set_env("SMOKING_NAV_GRAPH", &format!("res://{raw_relative}"));
    request.set_env(
        "SMOKING_NAV_ENGINE_OUT",
        &format!("res://{engine_relative}"),
    );
    if !nav.doors {
        request.set_env("SMOKING_NAV_DOORS", "0");
    }
    request.nav_output = Some(engine_relative);
    let guard = begin(staged, &request, &[&raw_path, &engine_path, nav.out_path])?;
    for path in [&raw_path, &engine_path, nav.out_path] {
        clear_file(path)?;
    }
    let _nav = create_parent(nav.out_path)?;
    copy_new(nav.raw_graph, &raw_path)?;
    let run = run_held(staged, &request, options, &guard)?;
    if run.ok {
        copy_new(&engine_path, nav.out_path)?;
    }
    Ok(run)
}

pub fn run_pack(
    staged: &StagedRoot,
    maps: &[String],
    out: &Path,
    listing: &Path,
    profiles: &[&str],
    options: RunOptions<'_>,
) -> Result<PackRun, StageError> {
    staged_maps(staged, maps)?;
    ensure_absolute(out)?;
    ensure_absolute(listing)?;
    distinct_files(out, [listing, staged.exe.as_path()])?;
    distinct_files(listing, [staged.exe.as_path()])?;
    let mut request = Invocation::new("pack", "pack", &[], "");
    request.arguments = vec![
        path_arg("out=", out),
        format!("maps={}", maps.join(",")).into(),
        path_arg("listing=", listing),
        format!("profiles={}", profiles.join(",")).into(),
    ];
    let guard = begin(staged, &request, &[out, listing])?;
    let _parents = [create_parent(out)?, create_parent(listing)?];
    for path in [out, listing] {
        clear_file(path)?;
    }
    let mut run = match run_held(staged, &request, options, &guard) {
        Ok(run) => run,
        Err(error) => {
            clear_file(out)?;
            clear_file(listing)?;
            return Err(error);
        }
    };
    let mut document = json!({});
    if !run
        .tool_lines
        .iter()
        .any(|line| line.tag == "MAP_PACK_FAILURE")
    {
        if let Some(value) = parse_file(listing).filter(Value::is_object) {
            document = value;
        } else {
            run.fail("pack_listing_missing");
        }
        if !out.is_file() {
            run.fail("pack_missing");
        } else if document.as_object().is_some_and(|rows| !rows.is_empty())
            && document["schema"].as_str() != Some("sg.maps.pack_listing/1")
        {
            run.fail(format!(
                "pack_listing_schema:{}",
                document["schema"].as_str().unwrap_or("None")
            ));
        }
    }
    if !run.ok {
        clear_file(out)?;
        clear_file(listing)?;
    }
    Ok(PackRun {
        run,
        listing: document,
        pack_path: out.to_path_buf(),
        listing_path: listing.to_path_buf(),
    })
}

pub fn run_load(
    staged: &StagedRoot,
    pack: &Path,
    maps: &[String],
    profiles: &[&str],
    record: Option<&Path>,
    options: RunOptions<'_>,
) -> Result<BakeRun, StageError> {
    if maps.is_empty() || profiles.is_empty() {
        return Err(StageError::new(
            "nothing_to_load",
            "no map or no profile given",
        ));
    }
    if let Some(id) = maps.iter().find(|id| !valid_map_id(id)) {
        return Err(StageError::new("unsafe_map_id", id.as_str()));
    }
    ensure_absolute(pack)?;
    let mut request = Invocation::new("load", "load", &[], "");
    request.arguments = vec![
        path_arg("pack=", pack),
        format!("maps={}", maps.join(",")).into(),
        format!("profiles={}", profiles.join(",")).into(),
    ];
    if let Some(record) = record {
        ensure_absolute(record)?;
        request.arguments.push(path_arg("record=", record));
    }
    let mut run = run(staged, &request, options)?;
    let mount = run
        .tool_lines
        .iter()
        .find(|line| line.tag == "MAP_LOAD_MOUNT");
    let mount_ok = mount.and_then(|line| line.field("ok")) == Some("true");
    let problem = match mount {
        None => Some("mount_line_missing"),
        Some(_) if !mount_ok => Some("mount_failed"),
        Some(line) if line.field("manifest_before") != Some("false") => {
            Some("consumer_root_not_clean")
        }
        Some(line) if line.field("manifest_after") != Some("true") => Some("manifest_not_in_pack"),
        _ => None,
    };
    if let Some(reason) = problem {
        run.fail(reason);
    } else {
        let wanted = maps.len().saturating_mul(profiles.len());
        let got = load_rows(&run).len();
        if got != wanted {
            run.fail(format!("tool_load_count:{got}/{wanted}"));
        }
    }
    if record.is_some() && mount_ok && !run.cancelled {
        let reason = record_failure(&run);
        if !reason.is_empty() {
            run.fail(reason);
        }
    }
    Ok(run)
}

pub(super) struct Invocation<'a> {
    pub(super) entry: &'a str,
    label: String,
    pub(super) arguments: Vec<OsString>,
    env: Environment,
    maps: &'a [String],
    profile: &'a str,
    pub(super) texture_floors: Option<BTreeMap<String, usize>>,
    nav_output: Option<String>,
    pub(super) isolated: bool,
    pub(super) expected: Vec<String>,
}

impl<'a> Invocation<'a> {
    pub(super) fn new(
        entry: &'a str,
        label: impl Into<String>,
        maps: &'a [String],
        profile: &'a str,
    ) -> Self {
        Self {
            entry,
            label: label.into(),
            arguments: Vec::new(),
            env: Environment::new(),
            maps,
            profile,
            texture_floors: None,
            nav_output: None,
            isolated: false,
            expected: expected_outputs(entry, maps, profile),
        }
    }

    fn set_env(&mut self, key: &str, value: &str) {
        self.env.insert(key.into(), value.into());
    }
}

pub(super) fn run(
    staged: &StagedRoot,
    request: &Invocation<'_>,
    options: RunOptions<'_>,
) -> Result<BakeRun, StageError> {
    let guard = begin(staged, request, &[])?;
    run_held(staged, request, options, &guard)
}

struct RunGuard<'a> {
    staged: &'a StagedRoot,
    paths: BTreeSet<PathBuf>,
}

impl Drop for RunGuard<'_> {
    fn drop(&mut self) {
        let mut active = self
            .staged
            .active
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        active.count -= 1;
        for path in &self.paths {
            active.outputs.remove(path);
        }
    }
}

fn begin<'a>(
    staged: &'a StagedRoot,
    request: &Invocation<'_>,
    external: &[&Path],
) -> Result<RunGuard<'a>, StageError> {
    let class = staged.kit_manifest["entry_points"][request.entry]["class_name"]
        .as_str()
        .ok_or_else(|| StageError::new("unknown_entry", request.entry))?;
    if !valid_class(class) {
        return Err(StageError::new("invalid_entry_class", class));
    }
    let mut paths = BTreeSet::new();
    for relative in &request.expected {
        paths.insert(staged.root.join(relative_path(relative)?));
    }
    paths.extend(external.iter().map(|path| path.to_path_buf()));
    let mut active = staged.active.lock().unwrap_or_else(PoisonError::into_inner);
    let parallel = request.isolated || request.entry == "nav_check";
    if active.count != 0
        && (active.class != class
            || !parallel
            || !active.parallel
            || !active.outputs.is_disjoint(&paths))
    {
        return Err(StageError::new("worker_entry_busy", request.entry));
    }
    if active.count == 0 {
        write_override(staged, class)?;
        class.clone_into(&mut active.class);
        active.parallel = parallel;
    }
    active.count += 1;
    active.outputs.extend(paths.iter().cloned());
    Ok(RunGuard { staged, paths })
}

fn valid_class(class: &str) -> bool {
    let mut bytes = class.bytes();
    bytes
        .next()
        .is_some_and(|byte| byte.is_ascii_alphabetic() || byte == b'_')
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
}

fn write_override(staged: &StagedRoot, class: &str) -> Result<(), StageError> {
    let target = staged.root.join("override.cfg");
    let data = format!("[application]\n\nrun/main_loop_type=\"{class}\"\n");
    if fs::read(&target).is_ok_and(|old| old == data.as_bytes()) {
        return Ok(());
    }
    write_atomically(&target, data.as_bytes())
}

pub(super) fn write_atomically(target: &Path, bytes: &[u8]) -> Result<(), StageError> {
    let _target = create_parent(target)?;
    let name = target
        .file_name()
        .ok_or_else(|| StageError::new("invalid_output_path", target.display().to_string()))?;
    let mut temp_name = name.to_os_string();
    temp_name.push(format!(
        ".{}-{}.tmp",
        std::process::id(),
        COUNTER.fetch_add(1, Ordering::Relaxed)
    ));
    let temporary = target.with_file_name(temp_name);
    let mut stream = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)
        .map_err(|error| StageError::io(&temporary, error))?;
    let result = stream.write_all(bytes).and_then(|()| stream.flush());
    drop(stream);
    if let Err(error) = result.and_then(|()| fs::rename(&temporary, target)) {
        let _removed = fs::remove_file(&temporary);
        return Err(StageError::io(target, error));
    }
    Ok(())
}

fn run_held(
    staged: &StagedRoot,
    request: &Invocation<'_>,
    options: RunOptions<'_>,
    _guard: &RunGuard<'_>,
) -> Result<BakeRun, StageError> {
    let mut run = run_paths(staged, request)?;
    for relative in &request.expected {
        staged
            .hash_cache
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(relative);
        clear_file(&staged.root.join(relative))?;
    }
    let argv = argv(&staged.exe, &run.log_path, &request.arguments);
    let watched = [
        run.log_path.clone(),
        run.stdout_path.clone(),
        run.stderr_path.clone(),
    ];
    let environment = isolated_env(&request.env, &staged.root);
    let child = child_options(&staged.root, options, &environment, &watched);
    let began = Instant::now();
    let result = process::run_child(&argv, &child);
    run.wall_seconds = seconds(began.elapsed());
    match result {
        Ok(result) => collect(staged, request, &mut run, &result)?,
        Err(error) => run.fail(format!("start_failed:{}", io_name(&error))),
    }
    Ok(run)
}

fn collect(
    staged: &StagedRoot,
    request: &Invocation<'_>,
    run: &mut BakeRun,
    child: &process::ChildResult,
) -> Result<(), StageError> {
    let mut text = log_text(run)?;
    run.timed_out = child.timed_out;
    run.cancelled = child.cancelled;
    let stopped_early = !child.stopped.is_empty();
    run.exit_code = if stopped_early || run.cancelled {
        None
    } else {
        child.returncode
    };
    if stopped_early && child.stopped == STOP_ON && !text.contains(STOP_ON) {
        text.push_str("\nSCRIPT ERROR");
    }
    run.outputs = scan_outputs(
        staged,
        request.isolated.then_some(request.expected.as_slice()),
    )?;
    let nav_output = nav_result(staged, request.nav_output.as_deref(), &mut run.outputs)?;
    if run.cancelled {
        run.fail("cancelled");
    }
    let details = Classification {
        entry: request.entry,
        exit_code: run.exit_code,
        timed_out: run.timed_out,
        log_text: &text,
        map_ids: request.maps,
        profile: request.profile,
        outputs: &run.outputs,
        texture_floors: request.texture_floors.as_ref(),
        nav_output,
        expected: Some(&request.expected),
    };
    for reason in classify(&details) {
        run.fail(reason);
    }
    let bad_headers = bundle_headers(staged, &run.outputs, &mut run.headers);
    for reason in bad_headers {
        run.fail(reason);
    }
    run.tool_lines = parse_tool_lines(&text);
    run.textures = bake_textures(&run.tool_lines);
    run.fallback_lines = text.matches(FALLBACK).count();
    run.ok = run.failures.is_empty();
    Ok(())
}

fn run_paths(staged: &StagedRoot, request: &Invocation<'_>) -> Result<BakeRun, StageError> {
    let log_dir = staged.root.join("logs");
    fs::create_dir_all(&log_dir).map_err(|error| StageError::io(&log_dir, error))?;
    let named = if (1..=2).contains(&request.maps.len()) {
        request.maps.join("+")
    } else {
        format!("{}maps", request.maps.len())
    };
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis());
    let serial = COUNTER.fetch_add(1, Ordering::Relaxed);
    let stem = format!("{}-{timestamp}-{named}-{serial}", request.label);
    Ok(BakeRun {
        entry: request.entry.to_owned(),
        log_path: log_dir.join(format!("{stem}.log")),
        stdout_path: log_dir.join(format!("{stem}.stdout.txt")),
        stderr_path: log_dir.join(format!("{stem}.stderr.txt")),
        arguments: request
            .arguments
            .iter()
            .map(|arg| arg.to_string_lossy().into_owned())
            .collect(),
        ..BakeRun::default()
    })
}

fn child_options<'a>(
    cwd: &'a Path,
    run: RunOptions<'a>,
    env: &'a Environment,
    watched: &'a [PathBuf; 3],
) -> ChildOptions<'a> {
    let mut child = ChildOptions::new(cwd, run.timeout);
    child.env = Some(env);
    child.stdout_path = Some(&watched[1]);
    child.stderr_path = Some(&watched[2]);
    child.cancel = run.cancel;
    child.stop_on = Some(StopOn::new(STOP_ON, watched));
    child
}

pub(super) fn argv(exe: &Path, log: &Path, arguments: &[OsString]) -> Vec<OsString> {
    let mut argv = vec![
        exe.as_os_str().to_os_string(),
        "--headless".into(),
        "--audio-driver".into(),
        "Dummy".into(),
        "--log-file".into(),
        log.as_os_str().to_os_string(),
        "--".into(),
    ];
    argv.extend_from_slice(arguments);
    argv
}

fn isolated_env(extra: &Environment, root: &Path) -> Environment {
    let mut env = process::child_environment(None);
    env.retain(|key, _| {
        !key.eq_ignore_ascii_case("APPDATA")
            && !key
                .as_encoded_bytes()
                .get(..8)
                .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"SMOKING_"))
    });
    env.insert("APPDATA".into(), root.join(USER_DIR).into_os_string());
    #[cfg(target_os = "linux")]
    for key in ["XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"] {
        env.insert(key.into(), root.join(USER_DIR).into_os_string());
    }
    env.insert("SMOKING_HIDDEN_RUN".into(), "1".into());
    env.extend(extra.clone());
    env
}

fn log_text(run: &BakeRun) -> Result<String, StageError> {
    let text = read_log(&run.log_path)?;
    if !text.trim().is_empty() {
        return Ok(text);
    }
    Ok(format!(
        "{}\n{}",
        read_log(&run.stdout_path)?,
        read_log(&run.stderr_path)?
    ))
}

fn read_log(path: &Path) -> Result<String, StageError> {
    match fs::read(path) {
        Ok(bytes) => Ok(String::from_utf8_lossy(&bytes).into_owned()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(String::new()),
        Err(error) => Err(StageError::io(path, error)),
    }
}

fn nav_result<'a>(
    staged: &StagedRoot,
    relative: Option<&'a str>,
    outputs: &mut BTreeMap<String, OutputFile>,
) -> Result<Option<NavOutput<'a>>, StageError> {
    let Some(relative) = relative else {
        return Ok(None);
    };
    let path = staged.root.join(relative);
    if !path.is_file() {
        return Ok(Some(NavOutput {
            path: relative,
            state: NavState::Missing,
        }));
    }
    let data = read_file(&path)?;
    outputs.insert(
        relative.to_owned(),
        OutputFile {
            size: data.len() as u64,
            sha256: sha256_bytes(&data),
        },
    );
    let state = match serde_json::from_slice::<Value>(&data) {
        Ok(value) if value.is_object() => NavState::Ok,
        Ok(_) => NavState::NotObject,
        Err(_) => NavState::Unreadable,
    };
    Ok(Some(NavOutput {
        path: relative,
        state,
    }))
}

fn scan_outputs(
    staged: &StagedRoot,
    only: Option<&[String]>,
) -> Result<BTreeMap<String, OutputFile>, StageError> {
    let lane = staged.root.join(BUNDLE_LANE);
    if !lane.is_dir() {
        return Ok(BTreeMap::new());
    }
    let names = if let Some(names) = only {
        names.to_vec()
    } else {
        files_below(&staged.root, lane)?
    };
    let mut found = BTreeMap::new();
    let mut cache = staged
        .hash_cache
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    for name in names {
        if matches!(name.as_str(), SHARED_KEYS | SURVEY_FILE) {
            continue;
        }
        let path = staged.root.join(relative_path(&name)?);
        if !path.is_file() {
            continue;
        }
        let meta = fs::metadata(&path).map_err(|error| StageError::io(&path, error))?;
        let modified = meta.modified().ok();
        let entry = cache
            .get(&name)
            .filter(|cached| Some(cached.modified) == modified && cached.file.size == meta.len());
        let output = if let Some(entry) = entry {
            entry.file.clone()
        } else {
            let (size, sha256) =
                sha256_file(&path).map_err(|error| StageError::io(&path, error))?;
            let file = OutputFile { size, sha256 };
            if let Some(modified) = modified {
                cache.insert(
                    name.clone(),
                    CachedOutput {
                        modified,
                        file: file.clone(),
                    },
                );
            }
            file
        };
        found.insert(name, output);
    }
    Ok(found)
}

fn files_below(root: &Path, lane: PathBuf) -> Result<Vec<String>, StageError> {
    let mut found = Vec::new();
    let mut pending = vec![lane];
    while let Some(folder) = pending.pop() {
        for entry in folder
            .read_dir()
            .map_err(|error| StageError::io(&folder, error))?
        {
            let entry = entry.map_err(|error| StageError::io(&folder, error))?;
            let path = entry.path();
            let kind = entry
                .file_type()
                .map_err(|error| StageError::io(&path, error))?;
            if kind.is_dir() && !kind.is_symlink() {
                pending.push(path);
            } else if kind.is_file() {
                let relative = path
                    .strip_prefix(root)
                    .map_err(|error| StageError::new("unsafe_relative_path", error.to_string()))?;
                found.push(relative.to_string_lossy().replace('\\', "/"));
            }
        }
    }
    found.sort_unstable();
    Ok(found)
}

fn bundle_headers(
    staged: &StagedRoot,
    outputs: &BTreeMap<String, OutputFile>,
    headers: &mut BTreeMap<String, Value>,
) -> Vec<String> {
    let mut failures = Vec::new();
    for relative in outputs.keys() {
        let name = relative.rsplit('/').next().unwrap_or(relative);
        if let Some(stem) = name.strip_suffix(".mapbundle") {
            match read_bundle_header(&staged.root.join(relative)) {
                Ok(header) => {
                    headers.insert(stem.to_owned(), header);
                }
                Err(_) => failures.push(format!("header_unreadable:{relative}")),
            }
        }
    }
    failures
}

pub(super) fn staged_maps(staged: &StagedRoot, maps: &[String]) -> Result<(), StageError> {
    if maps.is_empty() {
        return Err(StageError::new("map_not_staged", "no map given"));
    }
    let missing: Vec<_> = maps
        .iter()
        .map(String::as_str)
        .filter(|map| !staged.map_ids.iter().any(|id| id.as_str() == *map))
        .collect();
    if !missing.is_empty() {
        return Err(StageError::new("map_not_staged", missing.join(", ")));
    }
    if let Some(id) = maps.iter().find(|id| !valid_map_id(id)) {
        return Err(StageError::new("unsafe_map_id", id.as_str()));
    }
    Ok(())
}

pub(super) fn texture_floors(staged: &StagedRoot, maps: &[String]) -> BTreeMap<String, usize> {
    maps.iter()
        .filter_map(|map| {
            staged
                .inventory
                .get(map)
                .map(|value| (map.clone(), value.images.saturating_mul(4) / 5))
        })
        .collect()
}

pub(super) fn parse_file(path: &Path) -> Option<Value> {
    fs::read(path)
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
}

pub(super) fn args(parts: &[&str]) -> Vec<OsString> {
    parts.iter().map(OsString::from).collect()
}

fn path_arg(prefix: &str, path: &Path) -> OsString {
    let mut arg = OsString::from(prefix);
    arg.push(path);
    arg
}

fn ensure_absolute(path: &Path) -> Result<(), StageError> {
    if path.is_absolute() {
        Ok(())
    } else {
        Err(StageError::new(
            "path_not_absolute",
            path.display().to_string(),
        ))
    }
}

fn distinct_files<'a>(
    first: &Path,
    others: impl IntoIterator<Item = &'a Path>,
) -> Result<(), StageError> {
    let key = path_key(first)?;
    for other in others {
        let other_key = path_key(other)?;
        let same = if cfg!(windows) {
            key.as_os_str().eq_ignore_ascii_case(other_key.as_os_str())
        } else {
            key == other_key
        };
        if same {
            return Err(StageError::new(
                "output_is_input",
                first.display().to_string(),
            ));
        }
    }
    Ok(())
}

fn path_key(path: &Path) -> Result<PathBuf, StageError> {
    if let Ok(existing) = fs::canonicalize(path) {
        return Ok(existing);
    }
    if let Some((parent, name)) = path.parent().zip(path.file_name())
        && let Ok(parent) = fs::canonicalize(parent)
    {
        return Ok(parent.join(name));
    }
    std::path::absolute(path).map_err(|error| StageError::io(path, error))
}

fn clear_file(path: &Path) -> Result<(), StageError> {
    let _parent = create_parent(path)?;
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(StageError::io(path, error)),
    }
}

fn io_name(error: &io::Error) -> &'static str {
    match error.kind() {
        io::ErrorKind::NotFound => "FileNotFoundError",
        io::ErrorKind::PermissionDenied => "PermissionError",
        io::ErrorKind::AlreadyExists => "FileExistsError",
        _ => "OSError",
    }
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    #[test]
    fn headless_arguments_keep_the_user_separator_and_dummy_audio() {
        let arguments = super::args(&["bakeall", "br_test,dm_test", "play"]);
        let argv = super::argv(
            Path::new("worker.exe"),
            Path::new("path with spaces.log"),
            &arguments,
        );
        assert_eq!(
            argv,
            [
                "worker.exe",
                "--headless",
                "--audio-driver",
                "Dummy",
                "--log-file",
                "path with spaces.log",
                "--",
                "bakeall",
                "br_test,dm_test",
                "play"
            ]
        );
    }
}
