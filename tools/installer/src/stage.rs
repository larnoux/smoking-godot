mod filesystem;
mod invocation;
mod results;
mod survey;
pub mod toolchain;

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, SystemTime};

use serde::Serialize;
use serde_json::Value;
use thiserror::Error;

use crate::map_input::staging::TextureInventory;
use crate::process::Cancellation;

pub(crate) use filesystem::write_tree;
pub use filesystem::{StageOptions, StageSource, link_root, stage_consumer_root, stage_root};
pub use invocation::{
    BakeOptions, CompareOptions, NavCheckOptions, PackRun, run_bake, run_compare, run_light_grid,
    run_load, run_nav_check, run_pack, run_probe,
};
pub use results::{
    BakeRun, Classification, NavOutput, NavState, ToolLine, bake_textures, classify,
    expected_outputs, load_rows, parse_tool_lines, read_bundle_header, record_failure,
    record_lines, survey_keys_path,
};
pub use survey::{
    MapSurveyRun, SurveyUnion, key_list_problem, run_map_survey, survey_union, survey_union_from,
};
pub use toolchain::{MapsToolchain, check_set_kit};

#[cfg(not(target_os = "linux"))]
pub const EXE_NAME: &str = "sg-map-worker.exe";
#[cfg(target_os = "linux")]
pub const EXE_NAME: &str = "sg-map-worker";
#[cfg(not(target_os = "linux"))]
pub const CONSUMER_EXE_NAME: &str = "sg-map-consumer.exe";
#[cfg(target_os = "linux")]
pub const CONSUMER_EXE_NAME: &str = "sg-map-consumer";
pub const WORKER_DIR: &str = "sg_map_worker";
pub const KIT_MANIFEST: &str = "sg_map_worker/kit.json";
pub const TEMPLATE_FILE: &str = "sg_map_worker/bsp_test_reader.gd.template";
pub const BUNDLE_LANE: &str = "assets/_restricted_derivatives/map_bundles";
pub const SHARED_KEYS: &str = "assets/_restricted_derivatives/map_bundles/shared_keys.json";
pub const SURVEY_FILE: &str = "assets/_restricted_derivatives/map_bundles/texture_survey.json";
pub const USER_DIR: &str = ".user";
pub const NAV_DIR: &str = "navcheck";
pub const PROFILES: [&str; 2] = ["collision", "play"];

#[derive(Debug, Error)]
#[error("{reason}: {message}")]
pub struct StageError {
    pub reason: String,
    pub message: String,
}

impl StageError {
    #[must_use]
    pub fn new(reason: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            reason: reason.into(),
            message: message.into(),
        }
    }

    fn io(path: &Path, error: impl std::fmt::Display) -> Self {
        Self::new("io", format!("{}: {error}", path.display()))
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
pub struct StageCounts {
    pub hardlink: usize,
    pub copy: usize,
}

impl StageCounts {
    fn record(&mut self, how: LinkMethod) {
        match how {
            LinkMethod::Hardlink => self.hardlink += 1,
            LinkMethod::Copy => self.copy += 1,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum LinkMethod {
    Hardlink,
    Copy,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct OutputFile {
    pub size: u64,
    pub sha256: String,
}

struct CachedOutput {
    modified: SystemTime,
    file: OutputFile,
}

#[derive(Default)]
struct ActiveRuns {
    class: String,
    count: usize,
    parallel: bool,
    outputs: BTreeSet<PathBuf>,
}

pub struct StagedRoot {
    pub root: PathBuf,
    pub exe: PathBuf,
    pub exe_how: LinkMethod,
    pub kit_how: StageCounts,
    pub map_ids: Vec<String>,
    pub kit_manifest: Value,
    pub input_files: usize,
    pub input_bytes: u64,
    pub dependency_files: usize,
    pub dependency_bytes: u64,
    pub derived_files: usize,
    pub manifest: Value,
    pub extra_files: usize,
    pub extra_bytes: u64,
    pub inventory: BTreeMap<String, TextureInventory>,
    pub seconds: f64,
    hash_cache: Mutex<BTreeMap<String, CachedOutput>>,
    active: Mutex<ActiveRuns>,
}

impl StagedRoot {
    fn new(
        root: PathBuf,
        executable: &str,
        exe_how: LinkMethod,
        map_ids: Vec<String>,
        kit_manifest: Value,
    ) -> Self {
        let exe = root.join(executable);
        Self {
            root,
            exe,
            exe_how,
            map_ids,
            kit_manifest,
            kit_how: StageCounts::default(),
            input_files: 0,
            input_bytes: 0,
            dependency_files: 0,
            dependency_bytes: 0,
            derived_files: 0,
            manifest: serde_json::json!({}),
            extra_files: 0,
            extra_bytes: 0,
            inventory: BTreeMap::new(),
            seconds: 0.0,
            hash_cache: Mutex::default(),
            active: Mutex::default(),
        }
    }
}

#[derive(Clone, Copy)]
pub struct RunOptions<'a> {
    pub timeout: Duration,
    pub cancel: Option<&'a dyn Cancellation>,
}

impl RunOptions<'_> {
    #[must_use]
    pub fn new(timeout: Duration) -> Self {
        Self {
            timeout,
            cancel: None,
        }
    }
}

fn valid_map_id(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}

fn seconds(duration: Duration) -> f64 {
    format!("{:.3}", duration.as_secs_f64())
        .parse()
        .unwrap_or(duration.as_secs_f64())
}
