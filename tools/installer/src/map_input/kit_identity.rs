use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fmt::Write as _;
use std::path::Path;

use serde_json::{Map, Number, Value};
use thiserror::Error;

use crate::canonical::{sha256_bytes, sha256_file};

use super::{compact_ascii, is_sha256};

pub const IDENTITY_SCHEME: &str = "sg.maps.kit_identity/1";
pub const KIT_SCHEMA: &str = "sg.content.map_worker_kit/1";
pub const MANIFEST_PATH: &str = "sg_map_worker/kit.json";
const SETTINGS_KEYS: [&str; 2] = ["default", "consumer"];

#[derive(Debug, Error)]
#[error("{reason}: {message}")]
pub struct KitIdentityError {
    pub reason: &'static str,
    pub message: String,
}

impl KitIdentityError {
    fn new(reason: &'static str, message: impl Into<String>) -> Self {
        Self {
            reason,
            message: message.into(),
        }
    }
}

struct Row<'a> {
    path: &'a str,
    size: &'a Number,
    sha256: &'a str,
}

pub fn kit_identity(kit: &Path) -> Result<String, KitIdentityError> {
    Ok(sha256_bytes(identity_text(kit)?.as_bytes()))
}

pub fn identity_text(kit: &Path) -> Result<String, KitIdentityError> {
    let manifest = read_manifest(kit)?;
    identity_text_from(kit, &manifest)
}

pub fn read_manifest(kit: &Path) -> Result<Value, KitIdentityError> {
    let path = kit.join(MANIFEST_PATH);
    let read = std::fs::read(path)
        .map_err(|error| KitIdentityError::new("kit_unreadable", error.to_string()))?;
    let manifest: Value = serde_json::from_slice(&read)
        .map_err(|error| KitIdentityError::new("kit_unreadable", error.to_string()))?;
    check_schema(&manifest)?;
    Ok(manifest)
}

pub fn identity_text_from(kit: &Path, manifest: &Value) -> Result<String, KitIdentityError> {
    check_schema(manifest)?;
    let (engine, excluded, entries) = identity_fields(manifest)?;
    let settings = hash_group(manifest, "settings_sha256")?;
    let presets = hash_group(manifest, "preset_sha256")?;
    let rows = rows(manifest)?;
    verify_files(kit, &rows)?;
    let mut lines = String::new();
    append_line(&mut lines, &[IDENTITY_SCHEME])?;
    append_line(&mut lines, &["engine_editor", engine])?;
    for (kind, values) in [("settings", settings), ("preset", presets)] {
        for (name, sha256) in SETTINGS_KEYS.into_iter().zip(values) {
            append_line(&mut lines, &[kind, name, sha256])?;
        }
    }
    for (name, entry) in entries.iter().collect::<BTreeMap<_, _>>() {
        let class_name = entry["class_name"].as_str().ok_or_else(|| {
            KitIdentityError::new(
                "kit_manifest_without_identity_keys",
                format!("entry_points.{name} has no class_name"),
            )
        })?;
        append_line(&mut lines, &["entry", name, class_name])?;
    }
    for row in rows {
        if !excluded.contains(row.path) {
            append_line(&mut lines, &["file", row.path, row.sha256])?;
        }
    }
    Ok(lines)
}

type IdentityFields<'a> = (&'a str, HashSet<&'a str>, &'a Map<String, Value>);

fn identity_fields(manifest: &Value) -> Result<IdentityFields<'_>, KitIdentityError> {
    let engine = manifest["engine_editor"]
        .as_str()
        .filter(|value| !value.trim().is_empty());
    let excluded = manifest["not_deterministic"].as_array().and_then(|items| {
        items
            .iter()
            .map(Value::as_str)
            .collect::<Option<HashSet<_>>>()
    });
    let entries = manifest["entry_points"]
        .as_object()
        .filter(|values| !values.is_empty());
    match (engine, excluded, entries) {
        (Some(engine), Some(excluded), Some(entries)) => Ok((engine, excluded, entries)),
        _ => Err(KitIdentityError::new(
            "kit_manifest_without_identity_keys",
            "engine_editor, not_deterministic and entry_points are needed",
        )),
    }
}

fn hash_group<'a>(manifest: &'a Value, key: &str) -> Result<[&'a str; 2], KitIdentityError> {
    let read = || {
        let group = manifest[key]
            .as_object()
            .filter(|value| value.len() == SETTINGS_KEYS.len())?;
        let hash = |name| {
            group
                .get(name)
                .and_then(Value::as_str)
                .filter(|value| is_sha256(value))
        };
        Some([hash("default")?, hash("consumer")?])
    };
    read().ok_or_else(|| {
        KitIdentityError::new(
            "kit_manifest_without_identity_keys",
            format!("{key} must hold default and consumer as 64 lower-case hex digits"),
        )
    })
}

fn rows(manifest: &Value) -> Result<Vec<Row<'_>>, KitIdentityError> {
    let entries = manifest["files"]
        .as_array()
        .filter(|rows| !rows.is_empty())
        .ok_or_else(|| {
            KitIdentityError::new(
                "kit_manifest_without_identity_keys",
                "files must be a non-empty list",
            )
        })?;
    let mut seen = HashSet::new();
    let mut rows = Vec::with_capacity(entries.len());
    for entry in entries {
        let path = entry["path"]
            .as_str()
            .filter(|&path| path != MANIFEST_PATH && valid_kit_path(path));
        let size = entry["size"]
            .as_number()
            .filter(|number| !number.as_str().contains(['.', 'e', 'E']));
        let hash = entry["sha256"].as_str().filter(|hash| is_sha256(hash));
        let (Some(path), Some(size), Some(sha256)) = (path, size, hash) else {
            return Err(KitIdentityError::new("kit_row_invalid", entry.to_string()));
        };
        if !seen.insert(path) {
            return Err(KitIdentityError::new(
                "kit_row_invalid",
                format!("{path} is listed twice"),
            ));
        }
        rows.push(Row { path, size, sha256 });
    }
    rows.sort_by_key(|row| row.path);
    Ok(rows)
}

fn verify_files(kit: &Path, rows: &[Row<'_>]) -> Result<(), KitIdentityError> {
    for row in rows {
        let path = kit.join(row.path);
        if !path.is_file() {
            return Err(KitIdentityError::new("kit_file_missing", row.path));
        }
        let length = path
            .metadata()
            .map_err(|error| KitIdentityError::new("kit_unreadable", error.to_string()))?
            .len();
        if row.size.as_u64() != Some(length) {
            return Err(KitIdentityError::new(
                "kit_file_size",
                format!(
                    "{}: {length} bytes on disk, {} in kit.json",
                    row.path, row.size
                ),
            ));
        }
        let (read, hash) = sha256_file(&path)
            .map_err(|error| KitIdentityError::new("kit_unreadable", error.to_string()))?;
        if hash != row.sha256 || read != length {
            return Err(KitIdentityError::new("kit_file_changed", row.path));
        }
    }
    let listed: BTreeSet<_> = rows.iter().map(|row| row.path.to_owned()).collect();
    let disk = on_disk(kit);
    let unlisted: Vec<_> = disk.difference(&listed).map(String::as_str).collect();
    if !unlisted.is_empty() {
        let mut message = unlisted[..unlisted.len().min(5)].join(", ");
        if unlisted.len() > 5 {
            let _ = write!(message, " and {} more", unlisted.len() - 5);
        }
        return Err(KitIdentityError::new("kit_file_unlisted", message));
    }
    Ok(())
}

fn on_disk(kit: &Path) -> BTreeSet<String> {
    let mut output = BTreeSet::new();
    let mut pending = vec![kit.to_path_buf()];
    while let Some(folder) = pending.pop() {
        let Ok(entries) = folder.read_dir() else {
            continue;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                if entry.file_type().is_ok_and(|kind| !kind.is_symlink()) {
                    pending.push(path);
                }
                continue;
            }
            if let Ok(relative) = path.strip_prefix(kit) {
                let name = relative.to_string_lossy().replace('\\', "/");
                if name != MANIFEST_PATH {
                    output.insert(name);
                }
            }
        }
    }
    output
}

fn check_schema(manifest: &Value) -> Result<(), KitIdentityError> {
    if manifest["schema"].as_str() != Some(KIT_SCHEMA) {
        return Err(KitIdentityError::new(
            "kit_schema",
            manifest["schema"].to_string(),
        ));
    }
    Ok(())
}

fn valid_kit_path(path: &str) -> bool {
    !path.contains(['\\', ':']) && path.split('/').all(|part| !matches!(part, "" | "." | ".."))
}

fn append_line(output: &mut String, line: &[&str]) -> Result<(), KitIdentityError> {
    output.push_str(
        &compact_ascii(&line)
            .map_err(|error| KitIdentityError::new("kit_unreadable", error.to_string()))?,
    );
    output.push('\n');
    Ok(())
}
