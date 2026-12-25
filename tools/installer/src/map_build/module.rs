use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io;
use std::path::Path;

use serde::Serialize;
use serde_json::{Value, json};

use crate::map_input::inputs::{self, MapInput, MapInputError};
use crate::map_input::staging::{MAP_TESTER, PAK_LANE};
use crate::members::{AssetEntry, OutputFile};
use crate::records::graph::{ModuleDescription, NodeSpec};
use crate::source::{SourceSnapshot, lanes};
use crate::stage::{self, MapsToolchain, StageSource};

use super::verify::files_below;
use super::{MapSetResult, PACK_PATH, RECORD_PATH, STORE_PREFIX};

pub const MODULE_ID: &str = "maps";
pub const NODE_ID: &str = "set";
pub const WORK_NAME: &str = "m";
pub const RECIPE_ID: &str = "navgraph_spacing";
pub const OUTPUT_SCHEMA: &str = "sg.maps/1";
pub const CAPABILITIES: &[&str] = &["client", "server"];
const PATH_LIMIT: usize = 259;
const BASE_ARCHIVE: &str = "smokinguns/sg_pak0.pk3";

#[derive(Debug, thiserror::Error)]
#[error("{reason}: {message}")]
pub struct Error {
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

impl Error {
    fn new(reason: &'static str, message: impl Into<String>, details: Value) -> Self {
        Self {
            reason,
            message: message.into(),
            details,
        }
    }
}

impl From<io::Error> for Error {
    fn from(error: io::Error) -> Self {
        Self::new("maps_io", error.to_string(), Value::Null)
    }
}

impl From<MapInputError> for Error {
    fn from(error: MapInputError) -> Self {
        Self::new(
            "maps_inputs_invalid",
            error.to_string(),
            json!({"map_id": error.map_id, "member": error.member, "archive": error.archive}),
        )
    }
}

#[must_use]
pub fn description(implementation_files: Vec<String>) -> ModuleDescription {
    ModuleDescription {
        module_id: MODULE_ID.into(),
        module_version: 1,
        output_schema: OUTPUT_SCHEMA.into(),
        implementation_files,
        recipe_ids: vec![RECIPE_ID.into()],
        uses_godot_worker: true,
        depends_on: Vec::new(),
    }
}

pub fn select(source: &SourceSnapshot, map_ids: Option<&[String]>) -> Result<Vec<MapInput>, Error> {
    let mut maps = inputs::select_snapshot(source, None)?;
    if let Some(ids) = map_ids {
        let known: BTreeSet<_> = maps.iter().map(|map| map.map_id.as_str()).collect();
        let wanted: BTreeSet<_> = ids.iter().map(String::as_str).collect();
        let unknown: Vec<_> = wanted.difference(&known).copied().collect();
        if !unknown.is_empty() {
            return Err(Error::new(
                "maps_unknown",
                format!("not maps of the source archives: {}", unknown.join(", ")),
                json!({"map_ids": unknown}),
            ));
        }
        maps.retain(|map| wanted.contains(map.map_id.as_str()));
    }
    if maps.is_empty() {
        return Err(Error::new(
            "maps_none",
            "the source archives hold no map",
            Value::Null,
        ));
    }
    Ok(maps)
}

pub fn plan(
    source: &SourceSnapshot,
    tool: Option<&MapsToolchain>,
    map_ids: Option<&[String]>,
) -> Result<Option<NodeSpec>, Error> {
    let Some(tool) = tool.filter(|_| source.profile.profile_id() == "sg11") else {
        return Ok(None);
    };
    let mut ids: Vec<_> = select(source, map_ids)?
        .into_iter()
        .map(|map| map.map_id)
        .collect();
    ids.sort_unstable();
    Ok(Some(NodeSpec {
        node_id: NODE_ID.into(),
        depends_on: Vec::new(),
        capabilities: CAPABILITIES.iter().map(|cap| (*cap).into()).collect(),
        options: json!({"maps": ids, "kit_identity": tool.kit_identity, "template_sha256": tool.template_sha256}),
    }))
}

pub fn check_toolchain(tool: &MapsToolchain, options: &Value) -> Result<(), Error> {
    let kit = crate::map_input::kit_identity::kit_identity(&tool.kit_dir).map_err(|error| {
        Error::new(
            "maps_kit_mismatch",
            error.to_string(),
            json!({"kit_reason": error.reason}),
        )
    })?;
    if options["kit_identity"] != kit {
        return Err(Error::new(
            "maps_kit_mismatch",
            "the staged kit differs from the planned kit",
            json!({"kit_identity": kit, "planned": options["kit_identity"]}),
        ));
    }
    let (_, sha) = crate::canonical::sha256_file(&tool.template_exe).map_err(|error| {
        Error::new(
            "maps_template_mismatch",
            error.to_string(),
            json!({"planned": options["template_sha256"]}),
        )
    })?;
    if options["template_sha256"] != sha {
        return Err(Error::new(
            "maps_template_mismatch",
            "the staged template differs from the planned template",
            json!({"template_sha256": sha, "planned": options["template_sha256"]}),
        ));
    }
    Ok(())
}

pub fn check_path_budget(
    work: &Path,
    tool: &MapsToolchain,
    maps: &[MapInput],
    source: &dyn StageSource,
) -> Result<(), Error> {
    let manifest = crate::map_input::kit_identity::read_manifest(&tool.kit_dir)
        .map_err(|error| Error::new("maps_kit_mismatch", error.to_string(), Value::Null))?;
    let mut paths = vec![
        format!(
            "root/{STORE_PREFIX}00/{}.{}.tmp.res",
            "0".repeat(64),
            u32::MAX
        ),
        "root/.user/Godot/app_userdata/SG Content Map Worker/logs/godot2026-10-10T10.10.10.log"
            .into(),
        format!("out/{PACK_PATH}"),
        format!("pending/{}", super::PACK_NAME),
    ];
    for name in manifest["files"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|row| row["path"].as_str())
        .chain([stage::KIT_MANIFEST])
    {
        for prefix in ["root", "root_check", "consumer"] {
            paths.push(format!("{prefix}/{name}"));
        }
    }
    for id in maps.iter().map(|map| &map.map_id) {
        paths.extend([
            format!("root/{MAP_TESTER}/{id}.bsp"),
            format!("root/{MAP_TESTER}/{id}.tex"),
            format!("root/{}/{id}.collision.scene.res", stage::BUNDLE_LANE),
            format!("root/{}/{id}.navgraph", super::NAVIGATION_LANE),
            format!("root_check/{}/{id}.engine.json", stage::NAV_DIR),
            format!("navigation/{id}/{id}.raw.navgraph"),
        ]);
    }
    for (archive, member) in inputs::all_dependency_members(maps) {
        if let Some(lane) = inputs::archive_lane(archive) {
            paths.push(format!("root/{MAP_TESTER}/{lane}/{member}"));
        }
    }
    if source
        .archive_paths()
        .iter()
        .any(|archive| archive == BASE_ARCHIVE)
    {
        let members = source
            .members(BASE_ARCHIVE)
            .map_err(|error| Error::new("maps_inputs_invalid", error.to_string(), Value::Null))?;
        for member in members {
            let lower = member.to_ascii_lowercase();
            if inputs::IMAGE_EXTENSIONS
                .iter()
                .any(|extension| lower.ends_with(extension))
            {
                paths.push(format!("root/{PAK_LANE}/{}", inputs::entry_name(&member)?));
            }
        }
    }
    if let Some((length, path)) = paths
        .into_iter()
        .map(|path| (path_length(&work.join(&path)), path))
        .max()
        && length > PATH_LIMIT
    {
        return Err(Error::new(
            "maps_path_budget",
            format!("the map set needs {length} characters for {path}; the limit is {PATH_LIMIT}"),
            json!({"path": path, "length": length, "limit": PATH_LIMIT, "work": work}),
        ));
    }
    Ok(())
}

fn path_length(path: &Path) -> usize {
    path.to_string_lossy().encode_utf16().count()
}

#[derive(Debug, Serialize)]
pub struct ModuleOutputs {
    pub outputs: Vec<OutputFile>,
    pub assets: Vec<AssetEntry>,
    pub metrics: BTreeMap<String, u64>,
}

pub fn stage_outputs(
    staging: &Path,
    result: &MapSetResult,
    ids: &[String],
) -> Result<ModuleOutputs, Error> {
    let mut outputs = Vec::new();
    let mut assets = Vec::new();
    for (path, kind) in [(PACK_PATH, "map_pack"), (RECORD_PATH, "map_record")] {
        outputs.push(OutputFile {
            path: path.into(),
            kind,
        });
        let id = lanes::derived_asset_id(path)
            .map_err(|error| Error::new(error.reason, error.to_string(), Value::Null))?;
        assets.push(asset(id, kind, path));
    }
    for id in ids {
        let id = lanes::map_asset_id(id)
            .map_err(|error| Error::new(error.reason, error.to_string(), Value::Null))?;
        assets.push(asset(id, "map", PACK_PATH));
    }
    assets.sort_by(|a, b| a.asset_id.cmp(&b.asset_id));
    let pack = staging.join(PACK_PATH);
    let record = staging.join(RECORD_PATH);
    if pack.exists() || record.exists() {
        return Err(Error::new(
            "maps_output_exists",
            "a staged map output already exists",
            Value::Null,
        ));
    }
    fs::create_dir_all(staging.join("maps"))?;
    fs::rename(&result.pack_path, &pack)?;
    if let Err(error) = fs::rename(&result.record_path, &record) {
        if let Err(rollback) = fs::rename(pack, &result.pack_path) {
            return Err(Error::new(
                "maps_io",
                format!("{error}; rollback failed: {rollback}"),
                Value::Null,
            ));
        }
        return Err(error.into());
    }
    let deepest = files_below(&result.work_dir, "")
        .unwrap_or_default()
        .iter()
        .map(|path| path_length(&result.work_dir.join(path)))
        .max()
        .unwrap_or_else(|| path_length(&result.work_dir));
    let mut metrics = BTreeMap::from([
        ("work_deepest_path".into(), deepest as u64),
        ("pack_bytes".into(), result.pack_size),
        ("pack_files".into(), result.pack_files as u64),
        ("maps".into(), ids.len() as u64),
    ]);
    for step in &result.steps {
        let seconds =
            num_traits::ToPrimitive::to_u64(&step.seconds.round_ties_even()).unwrap_or_default();
        metrics.insert(format!("seconds_{}", step.name), seconds);
    }
    Ok(ModuleOutputs {
        outputs,
        assets,
        metrics,
    })
}

fn asset(id: String, kind: &'static str, path: &str) -> AssetEntry {
    AssetEntry {
        asset_id: id,
        kind,
        capabilities: CAPABILITIES,
        outputs: [path.into()],
        depends_on: [],
    }
}
