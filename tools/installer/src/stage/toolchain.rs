use std::collections::HashSet;
use std::path::{Path, PathBuf};

use serde_json::Value;

use crate::canonical::sha256_file;
use crate::map_input::kit_identity::{self, KIT_SCHEMA};

use super::filesystem::{read_file, relative_path};
use super::{KIT_MANIFEST, StageError};

pub const PACKAGE_KIT_DIR: &str = "runtime/maps/kit";
pub const PACKAGE_TEMPLATE: &str = crate::kit::WORKER_EXE;
pub const KIT_ENTRIES: [&str; 5] = ["bake", "light_grid", "pack", "load", "nav_check"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MapsToolchain {
    pub kit_dir: PathBuf,
    pub template_exe: PathBuf,
    pub editor_version: String,
    pub kit_identity: String,
    pub template_sha256: String,
}

pub fn from_paths(kit: &Path, template: &Path) -> Result<MapsToolchain, StageError> {
    let kit = absolute(kit)?;
    let template = absolute(template)?;
    if !template.is_file() {
        return Err(StageError::new(
            "template_missing",
            template.display().to_string(),
        ));
    }
    let manifest = held_kit(&kit)?;
    let identity = kit_digest(&kit, &manifest)?;
    let (_, template_sha) = sha256_file(&template).map_err(|error| {
        StageError::new(
            "template_unreadable",
            format!("{}: {error}", template.display()),
        )
    })?;
    Ok(tools(kit, template, &manifest, identity, template_sha))
}

pub fn packaged(root: Option<&Path>) -> Result<Option<MapsToolchain>, StageError> {
    let Some(root) = root else {
        return Ok(None);
    };
    let path = root.join("manifest.json");
    let bytes = read_file(&path)
        .map_err(|error| StageError::new("package_manifest_unreadable", error.message))?;
    let manifest = serde_json::from_slice(&bytes)
        .map_err(|error| StageError::new("package_manifest_unreadable", error.to_string()))?;
    packaged_from_manifest(root, &manifest)
}

pub fn packaged_from_manifest(
    root: &Path,
    manifest: &Value,
) -> Result<Option<MapsToolchain>, StageError> {
    if !manifest.is_object() {
        return Err(StageError::new(
            "package_manifest_unreadable",
            "the manifest is not an object",
        ));
    }
    let Some(claim) = manifest.get("maps_kit") else {
        return Ok(None);
    };
    match claim["included"].as_bool() {
        Some(false) => return Ok(None),
        Some(true) => {}
        None => {
            return Err(StageError::new(
                "package_claim_invalid",
                format!("maps_kit is {claim}"),
            ));
        }
    }
    let claim_error = || {
        StageError::new(
            "package_claim_invalid",
            format!(
                "maps_kit must name {PACKAGE_KIT_DIR} and {PACKAGE_TEMPLATE} with a kit_identity and an engine_editor"
            ),
        )
    };
    if claim["dir"].as_str() != Some(PACKAGE_KIT_DIR)
        || claim["template"].as_str() != Some(PACKAGE_TEMPLATE)
    {
        return Err(claim_error());
    }
    let digest = claim["kit_identity"]
        .as_str()
        .filter(|value| is_sha(value))
        .ok_or_else(claim_error)?;
    let engine = claim["engine_editor"]
        .as_str()
        .filter(|engine| !engine.trim().is_empty())
        .ok_or_else(claim_error)?;
    let root = absolute(root)?;
    let kit = root.join(PACKAGE_KIT_DIR);
    let template = root.join(PACKAGE_TEMPLATE);
    if !kit.is_dir() {
        return Err(StageError::new(
            "package_kit_missing",
            kit.display().to_string(),
        ));
    }
    let template_sha = template_claim(&template, manifest)?;
    let kit_manifest = held_kit(&kit)?;
    let identity = kit_digest(&kit, &kit_manifest)?;
    if identity != digest {
        return Err(StageError::new(
            "kit_identity_mismatch",
            format!("the kit on disk is {identity}, the manifest says {digest}"),
        ));
    }
    if kit_manifest["engine_editor"].as_str() != Some(engine) {
        return Err(StageError::new(
            "kit_engine_mismatch",
            format!(
                "the kit says {}, the manifest says {engine:?}",
                kit_manifest["engine_editor"]
            ),
        ));
    }
    Ok(Some(tools(
        kit,
        template,
        &kit_manifest,
        identity,
        template_sha.to_owned(),
    )))
}

fn template_claim<'a>(template: &Path, manifest: &'a Value) -> Result<&'a str, StageError> {
    let row = manifest["files"]
        .as_array()
        .into_iter()
        .flatten()
        .rev()
        .find(|row| row["path"].as_str() == Some(PACKAGE_TEMPLATE));
    let length = template
        .metadata()
        .ok()
        .filter(std::fs::Metadata::is_file)
        .map(|info| info.len());
    if let Some(row) = row
        && length.is_some()
        && length == row["size"].as_u64()
        && let Some(hash) = row["sha256"].as_str().filter(|value| is_sha(value))
    {
        return Ok(hash);
    }
    Err(StageError::new(
        "package_template_missing",
        format!(
            "{PACKAGE_TEMPLATE}: on disk {}, listed {}",
            length.is_some(),
            row.is_some()
        ),
    ))
}

pub fn check_set_kit(kit: &Path, entries: &[&str]) -> Result<Value, StageError> {
    let manifest = read_kit(kit)?;
    let rows: HashSet<_> = file_rows(&manifest)?.into_iter().collect();
    let consumer = manifest["consumer_binary"].as_str();
    if !consumer.is_some_and(|path| !path.is_empty() && rows.contains(path)) {
        return Err(StageError::new(
            "kit_without_consumer_binary",
            consumer.unwrap_or("None"),
        ));
    }
    for name in entries {
        if manifest["entry_points"].get(name).is_none() {
            return Err(StageError::new(format!("kit_without_{name}_entry"), ""));
        }
    }
    Ok(manifest)
}

pub(super) fn read_kit(kit: &Path) -> Result<Value, StageError> {
    let file = kit.join(KIT_MANIFEST);
    let bytes =
        read_file(&file).map_err(|error| StageError::new("kit_unreadable", error.message))?;
    let manifest: Value = serde_json::from_slice(&bytes).map_err(|error| {
        StageError::new("kit_unreadable", format!("{}: {error}", file.display()))
    })?;
    if manifest["schema"].as_str() != Some(KIT_SCHEMA) {
        return Err(StageError::new(
            "kit_schema",
            manifest["schema"].to_string(),
        ));
    }
    Ok(manifest)
}

pub(super) fn file_rows(manifest: &Value) -> Result<Vec<&str>, StageError> {
    let rows = manifest["files"]
        .as_array()
        .ok_or_else(|| StageError::new("kit_row_invalid", "files must be a list"))?;
    let mut seen = HashSet::new();
    rows.iter()
        .map(|row| {
            let path = row["path"]
                .as_str()
                .ok_or_else(|| StageError::new("kit_row_invalid", row.to_string()))?;
            relative_path(path).map_err(|_| StageError::new("kit_row_invalid", path))?;
            if path == KIT_MANIFEST || !seen.insert(path) {
                return Err(StageError::new("kit_row_invalid", path));
            }
            Ok(path)
        })
        .collect()
}

fn held_kit(kit: &Path) -> Result<Value, StageError> {
    check_set_kit(kit, &KIT_ENTRIES)
        .map_err(|error| StageError::new("kit_unusable", error.to_string()))
}

fn kit_digest(kit: &Path, manifest: &Value) -> Result<String, StageError> {
    kit_identity::identity_text_from(kit, manifest)
        .map(|text| crate::canonical::sha256_bytes(text.as_bytes()))
        .map_err(|error| StageError::new("kit_identity_refused", error.to_string()))
}

fn absolute(path: &Path) -> Result<PathBuf, StageError> {
    std::path::absolute(path).map_err(|error| StageError::io(path, error))
}

fn tools(
    kit_dir: PathBuf,
    template_exe: PathBuf,
    manifest: &Value,
    kit_identity: String,
    template_sha256: String,
) -> MapsToolchain {
    MapsToolchain {
        kit_dir,
        template_exe,
        editor_version: manifest["engine_editor"]
            .as_str()
            .unwrap_or_default()
            .to_owned(),
        kit_identity,
        template_sha256,
    }
}

pub(super) fn is_sha(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}
