mod cache;
pub mod module;
mod pipeline;
pub mod record;
mod scheduler;
mod verify;

use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::{Value, json};

use crate::canonical::sha256_file;
use crate::map_input::bundle_key::bake_sources_rows;
use crate::map_input::inputs::MapInput;
use crate::map_input::kit_identity::kit_identity;
use crate::map_input::staging::MANIFEST_FILE as MANIFEST;
use crate::map_input::units::{UnitEvents, plan_units};
use crate::process::Cancellation;
use crate::stage::{
    self, BakeRun, MapsToolchain, RunOptions, StageError, StageOptions, StageSource,
};

pub use cache::cache_dir;
pub use scheduler::{ScheduleModel, Widths, execution_model};

pub const PACK_NAME: &str = "mapdata.pck";
pub const RECORD_NAME: &str = "bake_record.json";
pub const PACK_PATH: &str = "maps/mapdata.pck";
pub const RECORD_PATH: &str = "maps/bake_record.json";
const NAVIGATION_LANE: &str = "assets/_restricted_derivatives/map_navigation";
const STORE_PREFIX: &str = "assets/_restricted_derivatives/map_bundles/textures/";
const MOVEMENT_CONFIG: &[u8] = include_bytes!("../../../config/movement.cfg");

pub type UnitSink<'a> = dyn Fn(Value) + Sync + 'a;
pub type ProgressSink<'a> = dyn Fn(&str, usize, usize, &str) + Sync + 'a;

pub struct BuildOptions<'a> {
    pub vendor_dir: &'a Path,
    pub map_ids: Option<&'a [String]>,
    pub widths: Widths,
    pub keep_root: bool,
    pub doors: bool,
    pub unit_cache_dir: Option<&'a Path>,
    pub unit_node: Option<&'a Value>,
    pub unit_code_digest: Option<&'a str>,
    pub progress: Option<&'a ProgressSink<'a>>,
    pub units: Option<&'a UnitSink<'a>>,
    pub cancel: Option<&'a (dyn Cancellation + Sync)>,
    pub timeouts: BTreeMap<&'static str, Duration>,
}

impl<'a> BuildOptions<'a> {
    #[must_use]
    pub fn new(vendor_dir: &'a Path) -> Self {
        Self {
            vendor_dir,
            map_ids: None,
            widths: Widths::default(),
            keep_root: false,
            doors: true,
            unit_cache_dir: None,
            unit_node: None,
            unit_code_digest: None,
            progress: None,
            units: None,
            cancel: None,
            timeouts: BTreeMap::new(),
        }
    }

    fn expired(&self) -> bool {
        self.cancel.is_some_and(Cancellation::is_cancelled)
    }

    fn run_options(&self, step: &str) -> RunOptions<'_> {
        let fallback = match step {
            "collision" | "prune" => 600,
            "pack" | "load" => 1800,
            "trace" => 3600,
            _ => 900,
        };
        RunOptions {
            timeout: self
                .timeouts
                .get(step)
                .copied()
                .unwrap_or(Duration::from_secs(fallback)),
            cancel: self.cancel.map(|cancel| cancel as &dyn Cancellation),
        }
    }
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct StepRecord {
    pub name: &'static str,
    pub seconds: f64,
    pub runs: usize,
    pub failures: Vec<String>,
    pub detail: Value,
}

#[derive(Debug)]
pub struct MapSetResult {
    pub work_dir: PathBuf,
    pub out_dir: PathBuf,
    pub pack_path: PathBuf,
    pub pack_size: u64,
    pub pack_sha256: String,
    pub pack_files: usize,
    pub record_path: PathBuf,
    pub record: Value,
    pub steps: Vec<StepRecord>,
    pub facts: BTreeMap<String, Value>,
    pub shared_keys: Vec<String>,
    pub survey: Value,
    pub root: Option<PathBuf>,
    pub listing: Value,
    pub seconds: f64,
}

#[derive(Debug, thiserror::Error)]
#[error("{reason}")]
pub struct MapSetError {
    pub reason: String,
    pub step: &'static str,
    pub failure: String,
    pub failures: Vec<String>,
    pub root: Option<PathBuf>,
    pub steps: Vec<StepRecord>,
    pub rejected: Option<PathBuf>,
    pub cancelled: bool,
}

#[derive(Debug)]
struct Failure {
    reasons: Vec<String>,
    runs: usize,
}

impl Failure {
    fn one(reason: impl Into<String>) -> Self {
        Self {
            reasons: vec![reason.into()],
            runs: 0,
        }
    }

    fn run(run: &BakeRun) -> Result<(), Self> {
        if run.ok {
            return Ok(());
        }
        let mut reasons = run.failures.clone();
        if reasons.is_empty() {
            reasons.push(run.failure.clone());
        }
        if run.cancelled && !reasons.iter().any(|reason| reason == "cancelled") {
            reasons.insert(0, "cancelled".into());
        }
        Err(Self { reasons, runs: 1 })
    }
}

impl From<io::Error> for Failure {
    fn from(error: io::Error) -> Self {
        Self::one(error.to_string())
    }
}

impl From<StageError> for Failure {
    fn from(error: StageError) -> Self {
        Self::one(error.reason)
    }
}

impl From<serde_json::Error> for Failure {
    fn from(error: serde_json::Error) -> Self {
        Self::one(error.to_string())
    }
}

struct Run<'a> {
    work: &'a Path,
    options: &'a BuildOptions<'a>,
    events: UnitEvents<'a>,
    steps: Vec<StepRecord>,
}

impl Run<'_> {
    fn tell(&self, name: &str, done: usize, total: usize, detail: &str) {
        if let Some(progress) = self.options.progress {
            progress(name, done, total, detail);
        }
    }

    fn step<T>(
        &mut self,
        name: &'static str,
        work: impl FnOnce() -> Result<(T, usize, Value), Failure>,
    ) -> Result<T, Box<MapSetError>> {
        let started = Instant::now();
        if name != "stage" {
            self.tell(name, 0, 1, "");
        }
        let response = if self.options.expired() {
            Err(Failure::one("cancelled"))
        } else {
            self.events.running(name);
            work()
        };
        let seconds = elapsed(started);
        match response {
            Ok((value, runs, detail)) => {
                self.steps.push(StepRecord {
                    name,
                    seconds,
                    runs,
                    detail,
                    ..StepRecord::default()
                });
                self.events.done(name, Some(seconds));
                self.tell(name, 1, 1, "");
                Ok(value)
            }
            Err(failure) => {
                self.events.failed(name, Some(seconds));
                self.steps.push(StepRecord {
                    name,
                    seconds,
                    runs: failure.runs,
                    failures: failure.reasons,
                    detail: Value::Null,
                });
                Err(self.failed())
            }
        }
    }

    fn failed(&mut self) -> Box<MapSetError> {
        let mut steps = std::mem::take(&mut self.steps);
        if steps.is_empty() {
            steps.push(StepRecord {
                name: "stage",
                failures: vec!["missing_step_record".into()],
                ..StepRecord::default()
            });
        }
        let index = steps.len() - 1;
        let step = &mut steps[index];
        step.failures.sort_by_key(|reason| !cancelled(reason));
        let mut rejected = None;
        if ["verify", "spawn_survey", "record", "load"].contains(&step.name) {
            match reject(self.work) {
                Ok(path) => rejected = path,
                Err(error) => step.failures.push(format!("rejected_not_moved:{error}")),
            }
        }
        let reasons = step.failures.clone();
        let first = reasons
            .first()
            .cloned()
            .unwrap_or_else(|| "failed".to_owned());
        let root = self.work.join("root");
        Box::new(MapSetError {
            reason: format!("{}:{first}", step.name),
            step: step.name,
            cancelled: cancelled(&first),
            failure: first,
            failures: reasons,
            root: root.exists().then_some(root),
            steps,
            rejected,
        })
    }
}

fn cancelled(reason: &str) -> bool {
    reason == "cancelled" || reason.ends_with(":cancelled")
}

fn reject(work: &Path) -> io::Result<Option<PathBuf>> {
    let directory = work.join("rejected");
    let mut moved = false;
    for name in [PACK_NAME, RECORD_NAME] {
        let file = work.join("pending").join(name);
        if file.is_file() {
            fs::create_dir_all(&directory)?;
            fs::rename(&file, directory.join(name))?;
            moved = true;
        }
    }
    Ok(moved.then_some(directory))
}

fn elapsed(started: Instant) -> f64 {
    (started.elapsed().as_secs_f64() * 1000.0).round() / 1000.0
}

fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
}

fn relative_is_safe(path: &str) -> bool {
    crate::source::is_normalized_rel_path(path)
}

fn string_map(value: &Value) -> Vec<String> {
    value
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|entry| entry.as_str().map(str::to_owned))
        .collect()
}

struct Prepared {
    staged: stage::StagedRoot,
    check: stage::StagedRoot,
    kit: String,
    movement: String,
}

fn prepare_stage(
    work: &Path,
    tool: &MapsToolchain,
    source: &dyn StageSource,
    maps: &[MapInput],
    options: &BuildOptions<'_>,
    ids: &[String],
) -> Result<(Prepared, usize, Value), Failure> {
    if !work.is_absolute() {
        return Err(Failure::one("work_dir_not_absolute"));
    }
    match fs::read_dir(work).map(|mut entries| entries.next().is_none()) {
        Ok(true) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        _ => return Err(Failure::one("work_dir_not_empty")),
    }
    if !options.widths.valid() {
        return Err(Failure::one("bake_workers_invalid"));
    }
    stage::check_set_kit(&tool.kit_dir, &stage::toolchain::KIT_ENTRIES)?;
    module::check_path_budget(work, tool, maps, source)
        .map_err(|error| Failure::one(error.reason))?;
    let kit = kit_identity(&tool.kit_dir)
        .map_err(|error| Failure::one(format!("kit_identity:{}", error.reason)))?;
    if kit != tool.kit_identity {
        return Err(Failure::one("kit_identity_mismatch"));
    }
    if sha256_file(&tool.template_exe)?.1 != tool.template_sha256 {
        return Err(Failure::one("template_sha256_mismatch"));
    }
    let movement = fs::read(tool.kit_dir.join("config/movement.cfg"))?;
    if movement != MOVEMENT_CONFIG {
        return Err(Failure::one("movement_cfg_mismatch"));
    }
    let mut settings = StageOptions::new(options.vendor_dir);
    settings.map_ids = Some(ids);
    let mut staged = stage::stage_root(
        &work.join("root"),
        &tool.kit_dir,
        &tool.template_exe,
        source,
        maps,
        &settings,
    )?;
    staged.map_ids.sort_unstable();
    let check = stage::link_root(&staged, &work.join("root_check"))?;
    let detail = json!({"maps": staged.map_ids.len(), "input_files": staged.input_files,
        "dependency_files": staged.dependency_files, "extra_files": staged.extra_files,
        "exe": staged.exe_how, "kit_links": staged.kit_how});
    Ok((
        Prepared {
            staged,
            check,
            kit,
            movement: crate::canonical::sha256_bytes(&movement),
        },
        0,
        detail,
    ))
}

pub fn build_map_set(
    work: &Path,
    tool: &MapsToolchain,
    source: &dyn StageSource,
    maps: &[MapInput],
    options: &BuildOptions<'_>,
) -> Result<MapSetResult, Box<MapSetError>> {
    let started = Instant::now();
    let mut ids = options.map_ids.map_or_else(
        || maps.iter().map(|entry| entry.map_id.clone()).collect(),
        <[String]>::to_vec,
    );
    ids.sort_unstable();
    ids.dedup();
    let mut run = Run {
        work,
        options,
        events: UnitEvents::new(&plan_units(&ids), None, options.units),
        steps: Vec::new(),
    };
    run.events.planned();
    let prepared = run.step("stage", || {
        prepare_stage(work, tool, source, maps, options, &ids)
    })?;
    let pipeline = pipeline::run(
        &mut run,
        &prepared.staged,
        &prepared.check,
        maps,
        tool,
        &prepared.movement,
    )?;
    finish_set(run, prepared, pipeline, tool, &ids, started)
}

fn finish_set(
    mut run: Run<'_>,
    prepared: Prepared,
    pipeline: pipeline::Produced,
    tool: &MapsToolchain,
    ids: &[String],
    started: Instant,
) -> Result<MapSetResult, Box<MapSetError>> {
    let Prepared {
        staged,
        check,
        kit,
        movement,
    } = prepared;
    let work = run.work;
    let options = run.options;
    let mut facts = pipeline.facts;
    let scratch_pack = work.join("pending").join(PACK_NAME);
    let scratch_record = work.join("pending").join(RECORD_NAME);
    let (packed, verified) = pack_and_verify(&mut run, &staged, ids, &scratch_pack)?;
    let consumer_dir = work.join("consumer");
    let (consumer, spawns) = run.step("spawn_survey", || {
        let consumer =
            stage::stage_consumer_root(&consumer_dir, &tool.kit_dir, &tool.template_exe)?;
        if let Some(spawns) = verify::packed_spawns(&scratch_pack, &verified.table, ids) {
            let detail = json!({"loads": 0, "bundle_counts": spawns.len()});
            return Ok(((consumer, spawns), 0, detail));
        }
        let load = stage::run_load(
            &consumer,
            &scratch_pack,
            ids,
            &["collision"],
            None,
            options.run_options("spawn_survey"),
        )?;
        let spawns = verify::spawn_rows(&load, ids, &mut facts)?;
        let detail = json!({"loads": spawns.len(), "wall_seconds": load.wall_seconds});
        Ok(((consumer, spawns), 1, detail))
    })?;
    let document = run.step("record", || {
        let sources =
            bake_sources_rows(&tool.kit_dir).map_err(|error| Failure::one(error.to_string()))?;
        let lightgrid = verify::lightgrid_headers(&staged.root, ids)?;
        let record = record::make(&record::Facts {
            headers: &pipeline.headers,
            graphs: &pipeline.graphs,
            staged: &staged,
            files: &verified.files,
            spawns: &spawns,
            code: &verified.code,
            sources: &sources,
            table: &verified.table,
            kit_identity: &kit,
            builder_digest: &pipeline.builder_digest,
            movement_digest: &movement,
            lightgrid: &lightgrid,
            sharing_keys: pipeline.keys.len(),
        })?;
        let bytes =
            record::record_bytes(&record).map_err(|error| Failure::one(error.to_string()))?;
        fs::write(&scratch_record, bytes)?;
        Ok((record, 0, Value::Null))
    })?;
    let out_dir = work.join("out/maps");
    let (pack_size, pack_sha256) = run.step("load", || {
        let load = stage::run_load(
            &consumer,
            &scratch_pack,
            ids,
            &stage::PROFILES,
            Some(&scratch_record),
            options.run_options("load"),
        )?;
        let detail = verify::final_rows(&load, ids, &spawns, &pipeline.invalid_grids, &mut facts)?;
        let identity = sha256_file(&scratch_pack)?;
        if options.expired() {
            return Err(Failure::one("cancelled"));
        }
        fs::create_dir_all(work.join("out"))?;
        fs::rename(work.join("pending"), &out_dir)?;
        Ok((identity, 1, detail))
    })?;
    for path in [&consumer_dir, &check.root] {
        let _ = crate::cleanup::remove_tree(path);
    }
    let root = if options.keep_root || crate::cleanup::remove_tree(&staged.root).is_err() {
        Some(staged.root)
    } else {
        None
    };
    Ok(MapSetResult {
        work_dir: work.into(),
        pack_path: out_dir.join(PACK_NAME),
        record_path: out_dir.join(RECORD_NAME),
        out_dir,
        pack_size,
        pack_sha256,
        pack_files: verified.table.entries.len(),
        record: document,
        steps: run.steps,
        facts,
        shared_keys: pipeline.keys,
        survey: pipeline.survey,
        root,
        listing: packed.listing,
        seconds: elapsed(started),
    })
}

fn pack_and_verify(
    run: &mut Run<'_>,
    staged: &stage::StagedRoot,
    ids: &[String],
    scratch_pack: &Path,
) -> Result<(stage::PackRun, verify::VerifiedPack), Box<MapSetError>> {
    let work = run.work;
    let options = run.options;
    let packed = run.step("pack", || {
        let packed = stage::run_pack(
            staged,
            ids,
            scratch_pack,
            &work.join("pack_listing.json"),
            &stage::PROFILES,
            options.run_options("pack"),
        )?;
        Failure::run(&packed.run)?;
        Ok((packed, 1, Value::Null))
    })?;
    let verified = run.step("verify", || {
        let result = verify::verify_pack(staged, &packed, ids)?;
        let detail = json!({
            "entries": result.table.entries.len(), "format": result.table.header.format_version,
            "engine": result.table.header.engine_version.map(|n| n.to_string()).join("."),
            "code_dependencies": result.code.len(),
        });
        Ok((result, 0, detail))
    })?;

    Ok((packed, verified))
}
