use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde_json::Value;

use crate::canonical;

use super::Error;
use super::files::{FileEntry, file_entry, open};

include!(concat!(env!("OUT_DIR"), "/reference.rs"));

#[cfg(not(target_os = "linux"))]
pub const WORKER_EXE: &str = "runtime/godot/sg-content-worker.exe";
#[cfg(target_os = "linux")]
pub const WORKER_EXE: &str = "runtime/godot/sg-content-worker";
pub const WORKER_PACK: &str = "runtime/godot/sg-content-worker.pck";

const KIT_DIR: &str = "runtime/maps/kit";
const KIT_PREFIX: &str = "runtime/maps/kit/";
const KIT_MANIFEST: &str = "runtime/maps/kit/sg_map_worker/kit.json";
const REQUIRED_ENTRIES: [&str; 5] = ["bake", "light_grid", "load", "nav_check", "pack"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Toolchain {
    pub kit_dir: PathBuf,
    pub template_exe: PathBuf,
    pub worker_pack: PathBuf,
    pub editor_version: String,
    pub kit_identity: String,
    pub template_sha256: String,
}

pub(super) fn check_claims(document: &Value, rows: &[FileEntry]) -> Result<(), Error> {
    let worker = &document["godot_worker"];
    let maps = &document["maps_kit"];
    if worker["included"] != true
        || worker["exe"] != WORKER_EXE
        || worker["pck"] != WORKER_PACK
        || worker["engine_line"] != ENGINE_LINE
        || maps["included"] != true
        || maps["dir"] != KIT_DIR
        || maps["template"] != WORKER_EXE
        || maps["kit_identity"] != KIT_IDENTITY
        || maps["engine_editor"] != ENGINE_LINE
        || maps["files"] != KIT_FILE_COUNT
        || maps["bytes"] != KIT_BYTES
    {
        return Err(Error::manifest(
            "the Godot worker does not name the pinned engine and native map kit",
        ));
    }
    let indexed: HashMap<_, _> = rows.iter().map(|row| (row.path.as_str(), row)).collect();
    expect_file(&indexed, WORKER_EXE, ENGINE_SIZE, ENGINE_SHA256)?;
    expect_file(&indexed, WORKER_PACK, PACK_SIZE, PACK_SHA256)?;
    expect_file(&indexed, KIT_MANIFEST, KIT_MANIFEST_SIZE, KIT_MANIFEST_SHA)?;
    for path in [
        super::PROGRAM_NAME,
        "licenses/GODOT-LICENSE.txt",
        "licenses/GODOT-COPYRIGHT.txt",
        "licenses/RUST-NOTICES.zip",
    ] {
        if indexed.get(path).is_none_or(|row| row.size == 0) {
            return Err(Error::manifest(format!("{path} must be listed")));
        }
    }
    Ok(())
}

fn expect_file(
    rows: &HashMap<&str, &FileEntry>,
    name: &str,
    size: u64,
    sha256: &str,
) -> Result<(), Error> {
    if rows
        .get(name)
        .is_none_or(|row| row.size != size || row.sha256 != sha256)
    {
        return Err(Error::manifest(format!(
            "{name} does not match the pinned size and digest"
        )));
    }
    Ok(())
}

pub(super) fn verified(
    root: &Path,
    document: &Value,
    rows: &[FileEntry],
) -> Result<Toolchain, Error> {
    let vendor: Vec<_> = rows
        .iter()
        .filter(|row| row.path.starts_with("runtime/maps/vendor/"))
        .cloned()
        .collect();
    if super::package_digest(&vendor) != VENDOR_DIGEST {
        return Err(Error::manifest(
            "the BSP reader inputs differ from the engine reference",
        ));
    }
    let meta_path = root.join(KIT_MANIFEST);
    let mut bytes = Vec::new();
    open(root, KIT_MANIFEST)
        .and_then(|file| file.take(KIT_MANIFEST_SIZE + 1).read_to_end(&mut bytes))
        .map_err(|error| Error::inspect(&meta_path, &error))?;
    if canonical::sha256_bytes(&bytes) != KIT_MANIFEST_SHA {
        return Err(Error::manifest(
            "the native worker kit metadata changed during verification",
        ));
    }
    let meta =
        canonical::parse_document(&bytes).map_err(|error| Error::manifest(error.to_string()))?;
    if meta["schema"] != "sg.content.map_worker_kit/1"
        || meta["engine_editor"] != ENGINE_LINE
        || meta["consumer_binary"] != "project.consumer.binary"
        || meta.get("navtools_dir").is_some()
        || REQUIRED_ENTRIES
            .iter()
            .any(|entry| !meta["entry_points"][entry].is_object())
    {
        return Err(Error::manifest(
            "the native map kit does not provide the required Godot entry points",
        ));
    }
    check_kit_members(&meta, rows)?;
    Ok(Toolchain {
        kit_dir: root.join(KIT_DIR),
        template_exe: root.join(WORKER_EXE),
        worker_pack: root.join(WORKER_PACK),
        editor_version: ENGINE_LINE.to_owned(),
        kit_identity: document["maps_kit"]["kit_identity"]
            .as_str()
            .unwrap_or_default()
            .to_owned(),
        template_sha256: ENGINE_SHA256.to_owned(),
    })
}

fn check_kit_members(meta: &Value, rows: &[FileEntry]) -> Result<(), Error> {
    let kit: HashMap<_, _> = rows
        .iter()
        .filter_map(|row| row.path.strip_prefix(KIT_PREFIX).map(|path| (path, row)))
        .collect();
    let known = meta["files"]
        .as_array()
        .ok_or_else(|| Error::manifest("the map kit has no file listing"))?;
    if kit.len() != known.len() + 1 {
        return Err(Error::manifest(
            "the runtime manifest lists a different set of map-kit files",
        ));
    }
    for value in known {
        let row = file_entry(value)?;
        expect_file(&kit, &row.path, row.size, &row.sha256)?;
    }
    Ok(())
}
