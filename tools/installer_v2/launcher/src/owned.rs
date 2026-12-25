//! Ownership for files produced below an installed copy's Content and Cache folders.
//! The launcher serializes child sessions and removal with its launch guard.

mod download_cache;
pub(crate) mod shared;

use crate::maintenance::{
    check_streams, checked_info, mark_empty_directory, mark_verified_file, open_application,
    open_child, open_directory, open_parent, relative_parts, verifies, volume_has_named_streams,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsStr;
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::os::windows::fs::MetadataExt;
use std::path::Path;
use windows_sys::Win32::Storage::FileSystem::{
    BY_HANDLE_FILE_INFORMATION, DELETE, FILE_ATTRIBUTE_REPARSE_POINT, FILE_READ_ATTRIBUTES,
    FILE_READ_DATA, FILE_SHARE_READ, FILE_WRITE_DATA,
};

const JOURNAL: &str = "smoking-owned-data.jsonl";
const HEADER: &[u8] = b"SG-OWNED-DATA-1\n";
const RECORD_LIMIT: u64 = 16 * 1024 * 1024;
const JOURNAL_LIMIT: u64 = 64 * 1024 * 1024;
const MAX_DEPTH: usize = 32;
const GENERATION_DIR_CHARS: usize = 16;
const ACTIVE: &str = "Content/active.json";
const PREVIOUS: &str = "Content/previous.json";

#[derive(Debug, Deserialize, Serialize, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct FileId {
    volume: u32,
    index: u64,
    created: u64,
}

impl From<&BY_HANDLE_FILE_INFORMATION> for FileId {
    fn from(info: &BY_HANDLE_FILE_INFORMATION) -> Self {
        Self {
            volume: info.dwVolumeSerialNumber,
            index: words(info.nFileIndexHigh, info.nFileIndexLow),
            created: words(
                info.ftCreationTime.dwHighDateTime,
                info.ftCreationTime.dwLowDateTime,
            ),
        }
    }
}

fn words(high: u32, low: u32) -> u64 {
    (u64::from(high) << 32) | u64::from(low)
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct OwnedFile {
    path: String,
    id: FileId,
    bytes: u64,
    sha256: String,
    #[serde(default)]
    directory: bool,
}

pub(crate) struct Snapshot {
    app_id: FileId,
    contents: Inventory,
    active: Option<Selection>,
    previous: Option<Selection>,
}

#[derive(Default)]
struct Inventory {
    names: BTreeMap<String, String>,
    opaque: BTreeSet<String>,
    directories: BTreeSet<String>,
    files: usize,
}

pub(crate) fn before(app: &Path) -> Result<Snapshot, String> {
    let directories = open_application(app).map_err(folder_error)?;
    let directory = directories.last().unwrap();
    Ok(Snapshot {
        app_id: FileId::from(&checked_info(directory, true).map_err(folder_error)?),
        contents: inventory(app, directory).map_err(folder_error)?,
        active: selection(directory, ACTIVE),
        previous: selection(directory, PREVIOUS),
    })
}

pub(crate) fn after(app: &Path, snapshot: Snapshot, exit: Option<i32>) -> Result<(), String> {
    let directories = open_application(app).map_err(folder_error)?;
    let directory = directories.last().unwrap();
    if FileId::from(&checked_info(directory, true).map_err(folder_error)?) != snapshot.app_id {
        return Err("The application folder changed during the session.".into());
    }
    let current = inventory(app, directory).map_err(folder_error)?;
    let has_download = current
        .names
        .contains_key("cache/original/unpack-complete.json");
    let mut new = BTreeSet::new();
    for (key, name) in current.names {
        if !snapshot.contents.names.contains_key(&key)
            && !snapshot.contents.opaque.contains(&key)
            && !key
                .match_indices('/')
                .any(|(end, _)| snapshot.contents.opaque.contains(&key[..end]))
            && scope(&name).is_some()
        {
            new.insert(name);
        }
    }
    if new.is_empty() {
        return Ok(());
    }

    let updated = updated_selections(directory, &snapshot, &new);
    new.extend(updated.keys().map(|path| (*path).to_owned()));
    let mut manifests = BTreeMap::new();
    let mut fingerprints: BTreeMap<(FileId, u64, u64), String> = BTreeMap::new();
    let mut batch = Vec::new();
    let mut new_directories = BTreeMap::new();
    let named_streams = volume_has_named_streams(directory).map_err(folder_error)?;
    for path in &new {
        let expected = match scope(path).unwrap() {
            Scope::Empty => Expected {
                size: Some(0),
                ..Expected::default()
            },
            Scope::Archive => Expected::default(),
            Scope::Document(schema) => Expected {
                schema: Some(schema),
                ..Expected::default()
            },
            Scope::Object(digest) => Expected {
                sha256: Some(digest.to_owned()),
                ..Expected::default()
            },
            Scope::Listed { manifest, name } => {
                // A pre-existing manifest cannot establish provenance for a new file.
                if !new.contains(&manifest) {
                    continue;
                }
                let files = manifests
                    .entry(manifest.clone())
                    .or_insert_with(|| manifest_entries(directory, &manifest));
                let Some(entry) = files.get(name) else {
                    continue;
                };
                entry.clone()
            }
        };
        let Ok((parents, name)) = open_parent(directory, path) else {
            continue;
        };
        let parent = parents.last().unwrap_or(directory);
        let Ok(mut file) = open_child(
            parent,
            name,
            FILE_READ_DATA | FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ,
        ) else {
            continue;
        };
        let Ok(info) = checked_info(&file, false) else {
            continue;
        };
        if named_streams && check_streams(parent, name, &file).is_err() {
            continue;
        }
        if let Some(schema) = expected.schema
            && !document(&mut file).is_ok_and(|record| record["schema"] == schema)
        {
            continue;
        }
        let id = FileId::from(&info);
        let bytes = words(info.nFileSizeHigh, info.nFileSizeLow);
        if expected.size.is_some_and(|size| size != bytes) {
            continue;
        }
        // Store objects and installed generations can be hard links to the same data.
        let time = words(
            info.ftLastWriteTime.dwHighDateTime,
            info.ftLastWriteTime.dwLowDateTime,
        );
        let fingerprint = fingerprints.entry((id, bytes, time));
        let sha256: String = match fingerprint {
            std::collections::btree_map::Entry::Occupied(found) => found.get().clone(),
            std::collections::btree_map::Entry::Vacant(slot) => {
                let mut hash = Sha256::new();
                if io::copy(&mut file, &mut hash).ok() != Some(bytes) {
                    continue;
                }
                slot.insert(format!("{:x}", hash.finalize())).clone()
            }
        };
        if expected.sha256.is_none_or(|digest| digest == sha256)
            && updated
                .get(path.as_str())
                .is_none_or(|digest| *digest == sha256)
        {
            batch.push(OwnedFile {
                path: path.clone(),
                id,
                bytes,
                sha256,
                directory: false,
            });
            for ((end, _), pin) in path.match_indices('/').zip(&parents) {
                let relative = &path[..end];
                if !snapshot
                    .contents
                    .directories
                    .contains(&relative.to_lowercase())
                    && let Ok(info) = checked_info(pin, true)
                {
                    new_directories
                        .entry(relative)
                        .or_insert_with(|| OwnedFile {
                            path: relative.to_owned(),
                            id: FileId::from(&info),
                            bytes: 0,
                            sha256: String::new(),
                            directory: true,
                        });
                }
            }
        }
    }
    if new_directories.contains_key("Content") {
        for path in [
            "Content/quarantine",
            "Content/staging",
            "Content/cache/units",
        ] {
            if !snapshot.contents.directories.contains(&path.to_lowercase())
                && let Ok((parents, name)) = open_parent(directory, path)
                && let Ok(dir) = open_directory(parents.last().unwrap_or(directory), name)
                && let Ok(info) = checked_info(&dir, true)
            {
                new_directories.entry(path).or_insert_with(|| OwnedFile {
                    path: path.to_owned(),
                    id: FileId::from(&info),
                    bytes: 0,
                    sha256: String::new(),
                    directory: true,
                });
            }
        }
    }
    batch.extend(new_directories.into_values());
    if batch.is_empty() {
        return Ok(());
    }
    // Both Exit and Play Now can follow a successful import. The child
    // status is just a guard. Only reports created by this run are evidence.
    append(app, directory, &batch).map_err(journal_error)?;
    if matches!(exit, Some(0 | 40)) && has_download {
        for report in batch
            .iter()
            .filter(|item| item.path.starts_with("Content/reports/") && !item.directory)
        {
            if download_cache::release(app, directory, report, named_streams).is_some() {
                break;
            }
        }
    }
    Ok(())
}

// A retained import keeps its ledger for the next install. Count existing
// names once per file ID, even if a map and its cached object are hard links.
pub(crate) fn imported_bytes(app: &Path) -> Result<u64, String> {
    let dirs = open_application(app).map_err(folder_error)?;
    let root = dirs.last().unwrap();
    let mut file = match open_child(
        root,
        OsStr::new(JOURNAL),
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    ) {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(0),
        Err(e) => return Err(journal_error(e)),
    };
    check_journal(
        root,
        &file,
        volume_has_named_streams(root).map_err(folder_error)?,
    )
    .map_err(journal_error)?;
    let (owned, _) = read_journal(&mut file).map_err(journal_error)?;
    let mut counted = BTreeSet::new();
    let mut size = 0u64;
    for entry in owned.values() {
        if entry.directory || !entry.path.starts_with("Content/") || counted.contains(&entry.id) {
            continue;
        }
        let Ok((parents, name)) = open_parent(root, &entry.path) else {
            continue;
        };
        let Ok(file) = open_child(
            parents.last().unwrap_or(root),
            name,
            FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ,
        ) else {
            continue;
        };
        if let Ok(info) = checked_info(&file, false)
            && entry.id == FileId::from(&info)
            && entry.bytes == words(info.nFileSizeHigh, info.nFileSizeLow)
        {
            counted.insert(entry.id);
            size = size.saturating_add(entry.bytes);
        }
    }
    Ok(size)
}

// Do not treat arbitrary pre-existing game folders as a retained installation.
// Nothing here grants deletion rights. Each deletion still needs the matching
// ledger entry, live file identity, stream and content verification.
pub(crate) fn retained(app: &Path, verify: bool) -> bool {
    if !app.join(JOURNAL).is_file() {
        return false;
    }
    let Ok(children) = fs::read_dir(app) else {
        return false;
    };
    for child in children {
        let Ok(entry) = child else { return false };
        let Ok(meta) = entry.metadata() else {
            return false;
        };
        if meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
            || !matches!(
                (entry.file_name().to_str(), meta.is_dir()),
                (Some(JOURNAL), false) | (Some("Content"), true)
            )
        {
            return false;
        }
    }
    let Ok(dirs) = open_application(app) else {
        return false;
    };
    let root = dirs.last().unwrap();
    let Ok(mut journal) = open_child(
        root,
        OsStr::new(JOURNAL),
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    ) else {
        return false;
    };
    let Ok(streams) = volume_has_named_streams(root) else {
        return false;
    };
    if check_journal(root, &journal, streams).is_err() {
        return false;
    }
    let Ok((mut owned, _)) = read_journal(&mut journal) else {
        return false;
    };
    if !verify {
        // The window only checks whether to offer the destination. The
        // background install verifies every retained file before writing.
        return owned
            .values()
            .any(|entry| !entry.directory && entry.path.starts_with("Content/"));
    }
    refresh_stamp(root, &mut owned);
    let Ok(contents) = inventory(app, root) else {
        return false;
    };
    if contents.names.is_empty()
        || !contents.opaque.is_empty()
        || !contents.directories.iter().all(|dir| {
            matches!(
                dir.as_str(),
                "content" | "content/generations" | "content/leases"
            ) || owned.get(dir).is_some_and(|entry| entry.directory)
        })
    {
        return false;
    }
    contents.names.iter().all(|(key, path)| {
        let Some(entry) = owned.get(key) else {
            return false;
        };
        if entry.directory || entry.path != *path {
            return false;
        }
        let Ok((pins, name)) = open_parent(root, path) else {
            return false;
        };
        let parent = pins.last().unwrap_or(root);
        let Ok(mut f) = open_child(
            parent,
            name,
            FILE_READ_DATA | FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ,
        ) else {
            return false;
        };
        checked_info(&f, false).is_ok_and(|info| FileId::from(&info) == entry.id)
            && (!streams || check_streams(parent, name, &f).is_ok())
            && verifies(&mut f, Some(entry.bytes), &entry.sha256).unwrap_or(false)
    })
}

pub(crate) fn remove(app: &Path) -> Result<usize, String> {
    remove_selected(app, true)
}

pub(crate) fn remove_selected(app: &Path, remove_imports: bool) -> Result<usize, String> {
    let directories = open_application(app).map_err(folder_error)?;
    let directory = directories.last().unwrap();
    let named_streams = volume_has_named_streams(directory).map_err(folder_error)?;
    let name = OsStr::new(JOURNAL);
    match open_child(
        directory,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
        0,
    ) {
        Ok(mut journal) => {
            check_journal(directory, &journal, named_streams).map_err(journal_error)?;
            let (mut owned, _) = read_journal(&mut journal).map_err(journal_error)?;
            refresh_stamp(directory, &mut owned);
            // A manually emptied store must not leave a stale ledger blocking reinstall.
            let keep_content = !remove_imports
                && inventory(app, directory)
                    .map_err(folder_error)?
                    .names
                    .keys()
                    .any(|k| k.starts_with("content/") && owned.contains_key(k));
            let mut kept_owned = false;
            // Child paths sort after their parents. Remove the files and empty
            // directories from the leaves up while preserving unlisted entries.
            for entry in owned.values().rev() {
                if keep_content && (entry.path == "Content" || entry.path.starts_with("Content/")) {
                    kept_owned |= !entry.directory;
                    continue;
                }
                // Nonempty owned directories can contain personal files. A
                // remaining directory only needs the ledger if owned files remain.
                kept_owned |=
                    remove_file(directory, entry, named_streams).is_err() && !entry.directory;
            }
            if !kept_owned {
                mark_verified_file(directory, name, &journal, named_streams, 1)?;
            }
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(journal_error(error)),
    }
    // Count files actually kept, including files that were never in the ledger.
    // An unreadable or redirected directory is counted once without opening its target.
    Ok(inventory(app, directory).map_err(folder_error)?.files)
}

fn remove_file(directory: &File, entry: &OwnedFile, named_streams: bool) -> Result<(), String> {
    let (parents, name) = match open_parent(directory, &entry.path) {
        Ok(opened) => opened,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error.to_string()),
    };
    let parent = parents.last().unwrap_or(directory);
    let access = if entry.directory {
        FILE_READ_ATTRIBUTES | DELETE
    } else {
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE
    };
    let mut file = match open_child(parent, name, access, 0) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error.to_string()),
    };
    let info = checked_info(&file, entry.directory).map_err(|error| error.to_string())?;
    if FileId::from(&info) != entry.id {
        return Err("The imported item was replaced.".into());
    }
    if entry.directory {
        return mark_empty_directory(&file, named_streams);
    }
    if !verifies(&mut file, Some(entry.bytes), &entry.sha256).map_err(|e| e.to_string())? {
        return Err("The imported file has changed.".into());
    }
    // This removes only the verified directory entry. Other hard-link names survive.
    mark_verified_file(parent, name, &file, named_streams, info.nNumberOfLinks)
}

fn inventory(app: &Path, directory: &File) -> io::Result<Inventory> {
    let mut result = Inventory::default();
    for lane in ["Content", "Cache"] {
        match open_directory(directory, OsStr::new(lane)) {
            Ok(pin) => walk(&app.join(lane), &pin, lane, 0, &mut result)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(_) => result.protect(lane),
        }
    }
    Ok(result)
}

impl Inventory {
    fn protect(&mut self, name: &str) {
        self.opaque.insert(name.to_lowercase());
        self.files += 1;
    }
}

fn walk(
    path: &Path,
    directory: &File,
    relative: &str,
    depth: usize,
    out: &mut Inventory,
) -> io::Result<()> {
    let entries = match fs::read_dir(path) {
        Ok(entries) if depth < MAX_DEPTH => entries,
        _ => {
            out.protect(relative);
            return Ok(());
        }
    };
    out.directories.insert(relative.to_lowercase());
    for child in entries {
        let child = child?;
        let os_name = child.file_name();
        let Some(name) = os_name.to_str() else {
            out.files += 1;
            continue;
        };
        let relative = format!("{relative}/{name}");
        if relative_parts(&relative).is_err() {
            out.protect(&relative);
            continue;
        }
        // The parent remains pinned against rename/deletion. Reparse points are
        // skipped and any descent pins the next directory before enumeration.
        match child.metadata() {
            Ok(metadata) if metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0 => {
                if metadata.is_dir() {
                    match open_directory(directory, &os_name) {
                        Ok(pin) => walk(&child.path(), &pin, &relative, depth + 1, out)?,
                        Err(_) => out.protect(&relative),
                    }
                } else if metadata.is_file() {
                    out.names.insert(relative.to_lowercase(), relative);
                    out.files += 1;
                } else {
                    out.protect(&relative);
                }
            }
            _ => out.protect(&relative),
        }
    }
    Ok(())
}

fn folder_error(error: io::Error) -> String {
    format!("The application data folder could not be checked. {error}")
}

fn journal_error(error: io::Error) -> String {
    format!("The imported asset inventory could not be checked. {error}")
}
#[derive(Clone, Default)]
struct Expected {
    size: Option<u64>,
    sha256: Option<String>,
    schema: Option<&'static str>,
}

enum Scope<'a> {
    Empty,
    Archive,
    Document(&'static str),
    Object(&'a str),
    Listed { manifest: String, name: &'a str },
}

fn scope(path: &str) -> Option<Scope<'_>> {
    relative_parts(path).ok()?;
    let parts: Vec<_> = path.split('/').collect();
    match parts.as_slice() {
        ["Content", "store.lock" | ".gdignore"] => Some(Scope::Empty),
        ["Content", "README.txt"] => Some(Scope::Object(
            "5936596edb7da8584055db43df8f1db1b81d922eff71639a2779738d59d27747",
        )),
        ["Content", "reports", name] if name.ends_with(".json") => {
            Some(Scope::Document("sg.content.report/1"))
        }
        ["Content", "active.json" | "previous.json"] => {
            Some(Scope::Document("sg.content.selection/1"))
        }
        ["Content", "objects", "sha256", key] if hex(key, 64) => Some(Scope::Object(key)),
        ["Content", "artifacts", name] if hex_file(name, ".json", 64) => {
            Some(Scope::Document("sg.content.artifact/1"))
        }
        ["Content", "leases", name] if hex_file(name, ".lock", 64) => Some(Scope::Empty),
        ["Content", "checked", name] if hex_file(name, ".json", 16) => {
            Some(Scope::Document("sg.content.checked/1"))
        }
        ["Content", "generations", key, "registration.json"] if hex(key, GENERATION_DIR_CHARS) => {
            Some(Scope::Document("sg.content.registration/1"))
        }
        ["Content", "generations", key, "files", _, _, _, ..] if hex(key, GENERATION_DIR_CHARS) => {
            let prefix = format!("Content/generations/{key}/");
            Some(Scope::Listed {
                name: path.strip_prefix(&prefix)?,
                manifest: format!("{prefix}registration.json"),
            })
        }
        ["Content", "cache", "unit_locks", key] if hex(key, 2) => Some(Scope::Empty),
        ["Content", "cache", "units", key, "unit.json"] if hex(key, 64) => {
            Some(Scope::Document("sg.maps.unit/1"))
        }
        ["Content", "cache", "units", key, "outputs", number]
            if hex(key, 64) && number.parse::<u32>().is_ok() =>
        {
            let prefix = format!("Content/cache/units/{key}/");
            Some(Scope::Listed {
                name: path.strip_prefix(&prefix)?,
                manifest: format!("{prefix}unit.json"),
            })
        }
        ["Cache", "original.download"] => Some(Scope::Archive),
        ["Cache", "original", "unpack-complete.json"] => {
            Some(Scope::Document("sg.original_download/1"))
        }
        ["Cache", "original", "smokinguns" | "baseq3", name]
            if name.to_ascii_lowercase().ends_with(".pk3") =>
        {
            Some(Scope::Listed {
                name: path.strip_prefix("Cache/original/")?,
                manifest: "Cache/original/unpack-complete.json".into(),
            })
        }
        _ => None,
    }
}

struct Selection {
    id: FileId,
    sha256: String,
    generation: String,
    registration_sha256: String,
}

fn selection(directory: &File, path: &str) -> Option<Selection> {
    let (parents, name) = open_parent(directory, path).ok()?;
    let mut file = open_child(
        parents.last().unwrap_or(directory),
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )
    .ok()?;
    let id = FileId::from(&checked_info(&file, false).ok()?);
    let mut bytes = Vec::new();
    Read::by_ref(&mut file)
        .take(4097)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() > 4096 {
        return None;
    }
    let record: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    let generation = record["generation_id"].as_str()?;
    let registration = record["registration_sha256"].as_str()?;
    if record["schema"] != "sg.content.selection/1"
        || !hex(generation, 64)
        || !hex(registration, 64)
    {
        return None;
    }
    Some(Selection {
        id,
        sha256: format!("{:x}", Sha256::digest(bytes)),
        generation: generation.to_owned(),
        registration_sha256: registration.to_owned(),
    })
}

// The game's fast check atomically replaces an imported stamp on first play
// (including in older previews). Reconcile only the existing ledger slot for
// the registered active generation. Never adopt a new path. Removal still
// verifies the exact identity, bytes and streams again on the deletion handle.
fn refresh_stamp(root: &File, owned: &mut BTreeMap<String, OwnedFile>) -> Option<()> {
    let active = selection(root, ACTIVE)?;
    let original = owned.get("content/active.json")?;
    let key = &active.generation[..GENERATION_DIR_CHARS];
    let registration = owned.get(&format!("content/generations/{key}/registration.json"))?;
    if original.id != active.id
        || original.sha256 != active.sha256
        || registration.sha256 != active.registration_sha256
    {
        return None;
    }
    let entry = owned.get_mut(&format!("content/checked/{key}.json"))?;
    if entry.directory {
        return None;
    }
    let (parents, name) = open_parent(root, &entry.path).ok()?;
    let mut file = open_child(
        parents.last()?,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )
    .ok()?;
    let info = checked_info(&file, false).ok()?;
    let mut bytes = Vec::new();
    Read::by_ref(&mut file)
        .take(4097)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() > 4096 || info.nNumberOfLinks != 1 {
        return None;
    }
    let stamp: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    if stamp.as_object()?.len() != 6
        || stamp["schema"] != "sg.content.checked/1"
        || stamp["generation_id"] != active.generation
        || stamp["registration_sha256"] != active.registration_sha256
        || stamp["files"].as_u64().is_none()
        || !hex(stamp["stat_sha256"].as_str()?, 64)
        || !stamp["store"].as_str()?.ends_with("/Content")
    {
        return None;
    }
    entry.id = FileId::from(&info);
    entry.bytes = bytes.len() as u64;
    entry.sha256 = format!("{:x}", Sha256::digest(&bytes));
    Some(())
}

fn updated_selections(
    directory: &File,
    snapshot: &Snapshot,
    new: &BTreeSet<String>,
) -> BTreeMap<&'static str, String> {
    fn after_verified_activation(
        directory: &File,
        snapshot: &Snapshot,
        new: &BTreeSet<String>,
    ) -> Option<BTreeMap<&'static str, String>> {
        let before = snapshot.active.as_ref()?;
        let active = selection(directory, ACTIVE)?;
        let generation = format!(
            "Content/generations/{}/registration.json",
            &active.generation[..GENERATION_DIR_CHARS]
        );
        if before.sha256 == active.sha256 || !new.contains(&generation) {
            return None;
        }
        let (parents, name) = open_parent(directory, &generation).ok()?;
        let mut registration = open_child(
            parents.last().unwrap_or(directory),
            name,
            FILE_READ_DATA | FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ,
        )
        .ok()?;
        checked_info(&registration, false).ok()?;
        if registration.metadata().ok()?.len() > RECORD_LIMIT
            || !verifies(&mut registration, None, &active.registration_sha256).ok()?
        {
            return None;
        }
        let mut journal = open_child(
            directory,
            OsStr::new(JOURNAL),
            FILE_READ_DATA | FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ,
        )
        .ok()?;
        let streams = volume_has_named_streams(directory).ok()?;
        check_journal(directory, &journal, streams).ok()?;
        let (owned, _) = read_journal(&mut journal).ok()?;
        let previously_owned = |path: &str, prior: &Selection| {
            owned
                .get(&path.to_lowercase())
                .is_some_and(|entry| entry.id == prior.id && entry.sha256 == prior.sha256)
        };
        let mut updated = BTreeMap::new();
        if previously_owned(ACTIVE, before) {
            updated.insert(ACTIVE, active.sha256);
        }
        if let (Some(old), Some(previous)) = (&snapshot.previous, selection(directory, PREVIOUS))
            && previously_owned(PREVIOUS, old)
            && previous.sha256 == before.sha256
        {
            updated.insert(PREVIOUS, previous.sha256);
        }
        Some(updated)
    }

    after_verified_activation(directory, snapshot, new).unwrap_or_default()
}

fn hex(value: &str, length: usize) -> bool {
    value.len() == length
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn hex_file(value: &str, extension: &str, length: usize) -> bool {
    value
        .strip_suffix(extension)
        .is_some_and(|key| hex(key, length))
}

fn document(file: &mut File) -> io::Result<serde_json::Value> {
    if file.metadata()?.len() > RECORD_LIMIT {
        return Err(invalid("An installer record is too large."));
    }
    let result = serde_json::from_reader(io::BufReader::new((&mut *file).take(RECORD_LIMIT + 1)))?;
    file.rewind()?;
    Ok(result)
}

fn manifest_entries(directory: &File, path: &str) -> BTreeMap<String, Expected> {
    fn read(directory: &File, path: &str) -> io::Result<BTreeMap<String, Expected>> {
        let (parents, name) = open_parent(directory, path)?;
        let mut file = open_child(
            parents.last().unwrap_or(directory),
            name,
            FILE_READ_DATA | FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ,
        )?;
        checked_info(&file, false)?;
        let record = document(&mut file)?;
        let expected_schema = match scope(path) {
            Some(Scope::Document(schema)) => schema,
            _ => return Err(invalid("Unexpected installer record.")),
        };
        if record["schema"] != expected_schema {
            return Err(invalid("The installer record has an unexpected schema."));
        }
        let (list, key, needs_hash) = match expected_schema {
            "sg.content.registration/1" => ("files", "path", true),
            "sg.maps.unit/1" => ("outputs", "file", true),
            "sg.original_download/1" => ("files", "path", false),
            _ => return Err(invalid("The installer record does not describe files.")),
        };
        let rows = record[list]
            .as_array()
            .ok_or_else(|| invalid("Missing file records."))?;
        let mut files = BTreeMap::new();
        for row in rows {
            let name = row[key]
                .as_str()
                .ok_or_else(|| invalid("Missing file path."))?;
            relative_parts(name)?;
            let size = row["size"]
                .as_u64()
                .ok_or_else(|| invalid("Missing file size."))?;
            let sha256 = row["sha256"].as_str().filter(|digest| hex(digest, 64));
            if needs_hash && sha256.is_none() {
                return Err(invalid("Missing file digest."));
            }
            let expected = Expected {
                size: Some(size),
                sha256: sha256.map(str::to_owned),
                schema: None,
            };
            if files.insert(name.to_owned(), expected).is_some() {
                return Err(invalid("Duplicate file records."));
            }
        }
        Ok(files)
    }
    read(directory, path).unwrap_or_default()
}

fn check_journal(directory: &File, file: &File, streams: bool) -> io::Result<()> {
    if checked_info(file, false)?.nNumberOfLinks != 1 {
        return Err(invalid("The ownership ledger has another hard link."));
    }
    if streams
        && check_streams(directory, OsStr::new(JOURNAL), file)
            .map_err(invalid)?
            .is_some()
    {
        return Err(invalid("The ownership ledger has download metadata."));
    }
    Ok(())
}

fn read_journal(file: &mut File) -> io::Result<(BTreeMap<String, OwnedFile>, usize)> {
    let mut bytes = Vec::new();
    file.take(JOURNAL_LIMIT + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > JOURNAL_LIMIT || !bytes.starts_with(HEADER) {
        return Err(invalid("The ownership ledger header or length is invalid."));
    }
    let mut owned = BTreeMap::new();
    let mut valid_end = HEADER.len();
    for line in bytes[HEADER.len()..].split_inclusive(|&byte| byte == b'\n') {
        if !line.ends_with(b"\n") {
            // A terminated launcher can leave a partial final write. The last
            // complete line remains usable and append replaces the partial tail.
            break;
        }
        let batch: Vec<OwnedFile> = serde_json::from_slice(line)?;
        for entry in batch {
            let valid = if entry.directory {
                relative_parts(&entry.path).is_ok()
                    && matches!(entry.path.split('/').next(), Some("Content" | "Cache"))
                    && entry.bytes == 0
                    && entry.sha256.is_empty()
            } else {
                scope(&entry.path).is_some() && hex(&entry.sha256, 64)
            };
            if !valid {
                return Err(invalid("The ownership ledger contains an invalid entry."));
            }
            owned.insert(entry.path.to_lowercase(), entry);
        }
        valid_end += line.len();
    }
    Ok((owned, valid_end))
}

fn append(app: &Path, directory: &File, batch: &[OwnedFile]) -> io::Result<()> {
    let mut data = serde_json::to_vec(batch)?;
    data.push(b'\n');
    match open_child(
        directory,
        OsStr::new(JOURNAL),
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | FILE_WRITE_DATA,
        0,
    ) {
        Ok(mut file) => {
            check_journal(directory, &file, volume_has_named_streams(directory)?)?;
            let (_, end) = read_journal(&mut file)?;
            if end as u64 + data.len() as u64 > JOURNAL_LIMIT {
                return Err(invalid("The ownership ledger is full."));
            }
            file.set_len(end as u64)?;
            file.seek(SeekFrom::Start(end as u64))?;
            file.write_all(&data)?;
            file.sync_all()
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            if HEADER.len() as u64 + data.len() as u64 > JOURNAL_LIMIT {
                return Err(invalid("The ownership ledger is full."));
            }
            let mut new = tempfile::NamedTempFile::new_in(app)?;
            new.write_all(HEADER)?;
            new.write_all(&data)?;
            new.as_file().sync_all()?;
            new.persist_noclobber(app.join(JOURNAL))?;
            Ok(())
        }
        Err(error) => Err(error),
    }
}

fn invalid(error: impl Into<Box<dyn std::error::Error + Send + Sync>>) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, error)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use tempfile::TempDir;

    fn fixture() -> (TempDir, std::path::PathBuf) {
        let home = tempfile::tempdir().unwrap();
        let app = home.path().join("Smokin' Guns été");
        fs::create_dir(&app).unwrap();
        (home, app)
    }

    fn put(app: &Path, relative: &str, data: &[u8]) -> std::path::PathBuf {
        let path = app.join(relative);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, data).unwrap();
        path
    }

    fn object(app: &Path, data: &[u8]) -> (String, std::path::PathBuf) {
        let sha256 = format!("{:x}", Sha256::digest(data));
        let relative = format!("Content/objects/sha256/{sha256}");
        let path = put(app, &relative, data);
        (sha256, path)
    }

    #[test]
    fn stale_records_do_not_block_reinstallation() {
        let (_home, app) = fixture();
        let snapshot = before(&app).unwrap();
        let (_, payload) = object(&app, b"old");
        after(&app, snapshot, None).unwrap();
        fs::remove_file(payload).unwrap();
        assert_eq!(imported_bytes(&app).unwrap(), 0);
        remove_selected(&app, false).unwrap();
        assert!(!app.join(JOURNAL).exists());
        assert!(!app.join("Content").exists());
    }

    #[test]
    fn retained_imports_survive_uninstall_and_can_be_reused_safely() {
        let (_home, app) = fixture();
        let snapshot = before(&app).unwrap();
        let (_, payload) = object(&app, b"owned bytes");
        let cache = put(&app, "Cache/original.download", b"download");
        after(&app, snapshot, None).unwrap();
        assert_eq!(imported_bytes(&app).unwrap(), 11);
        remove_selected(&app, false).unwrap();
        assert!(!cache.exists());
        assert!(retained(&app, true));
        fs::write(&payload, b"other bytes").unwrap();
        assert!(!retained(&app, true));
        fs::write(&payload, b"owned bytes").unwrap();
        fs::create_dir(app.join("Content/personal")).unwrap();
        assert!(!retained(&app, true));
        fs::remove_dir(app.join("Content/personal")).unwrap();
        let extra = put(&app, "Content/extra", b"personal");
        assert!(!retained(&app, true));
        fs::remove_file(extra).unwrap();
        assert!(retained(&app, true));
        remove(&app).unwrap();
        assert!(!payload.exists());
        assert!(!app.join(JOURNAL).exists());
    }

    #[test]
    fn removes_registered_alias_and_object_and_preserves_preexisting_and_unrelated_data() {
        let (home, app) = fixture();
        let (_, previous) = object(&app, b"existing data");
        let outside = put(
            home.path(),
            "old/Original/smokinguns/sg_pak0.pk3",
            b"originals",
        );
        let snapshot = before(&app).unwrap();
        let (digest, payload) = object(&app, b"imported assets");
        let generation = format!("Content/generations/{}", "a".repeat(GENERATION_DIR_CHARS));
        let registration = put(
            &app,
            &format!("{generation}/registration.json"),
            &serde_json::to_vec(&json!({
                "schema": "sg.content.registration/1",
                "files": [{"path": "files/maps/set/MapData.pck", "size": 15, "sha256": digest}],
            }))
            .unwrap(),
        );
        let alias = app.join(&generation).join("files/maps/set/MapData.pck");
        fs::create_dir_all(alias.parent().unwrap()).unwrap();
        fs::hard_link(&payload, &alias).unwrap();
        let outside_alias = home.path().join("old/reused.pck");
        fs::hard_link(&payload, &outside_alias).unwrap();
        let note = put(
            &app,
            &format!("{generation}/files/maps/set/notes.txt"),
            b"notes",
        );

        after(&app, snapshot, Some(0)).unwrap();
        assert_eq!(remove(&app).unwrap(), 2);
        assert!(!registration.exists() && !payload.exists() && !alias.exists());
        assert!(!app.join(JOURNAL).exists());
        assert!(previous.exists() && note.exists() && outside.exists());
        assert_eq!(fs::read(outside_alias).unwrap(), b"imported assets");
    }

    const PAK: &str = "Cache/original/smokinguns/sg_pak0.pk3";
    const EXTRA: &str = "Cache/original/baseq3/extra.pk3";
    const MARKER: &str = "Cache/original/unpack-complete.json";

    fn download(app: &Path) {
        put(app, PAK, b"first");
        put(app, EXTRA, b"other");
        put(
            app,
            MARKER,
            &serde_json::to_vec(&json!({
                "schema":"sg.original_download/1",
                "files":[{"path":"smokinguns/sg_pak0.pk3","size":5},
                         {"path":"baseq3/extra.pk3","size":5}]
            }))
            .unwrap(),
        );
    }

    fn activated_report(app: &Path) -> serde_json::Value {
        let generation = "a".repeat(64);
        let source = json!({"profile_id":"sg11","source_digest":"b".repeat(64),
            "archives":[{"path":"smokinguns/sg_pak0.pk3","size":5,
            "sha256":format!("{:x}",Sha256::digest(b"first"))}]});
        let registration = serde_json::to_vec(&json!({
            "schema":"sg.content.registration/1","generation_id":generation,
            "source":source,"files":[]
        }))
        .unwrap();
        let hash = format!("{:x}", Sha256::digest(&registration));
        put(
            app,
            &format!(
                "Content/generations/{}/registration.json",
                &generation[..GENERATION_DIR_CHARS]
            ),
            &registration,
        );
        put(
            app,
            ACTIVE,
            &serde_json::to_vec(&json!({
                "schema":"sg.content.selection/1","generation_id":generation,
                "registration_sha256":hash
            }))
            .unwrap(),
        );
        json!({
            "schema":"sg.content.report/1","command":"import","status":"ok","exit_code":0,
            "request":{"profile":"client","source_root":app.join("Cache/original"),
                       "store_root":app.join("Content")},
            "source":source,
            "result":{"generation_id":generation,"registration_sha256":hash,
                      "activated":true,"generation_reused":false}
        })
    }

    fn publish_report(app: &Path, report: &serde_json::Value) {
        put(
            app,
            "Content/reports/import.json",
            &serde_json::to_vec(report).unwrap(),
        );
    }

    #[test]
    fn play_now_releases_only_owned_download_and_leaves_game_and_external_original() {
        let (home, app) = fixture();
        let outside = put(home.path(), "1.1/smokinguns/sg_pak0.pk3", b"first");
        let snap = before(&app).unwrap();
        download(&app);
        let other = put(&app, "Cache/original/smokinguns/custom.pk3", b"third");
        publish_report(&app, &activated_report(&app));
        after(&app, snap, Some(40)).unwrap();
        for name in [PAK, EXTRA, MARKER] {
            assert!(!app.join(name).exists());
        }
        assert!(app.join(ACTIVE).is_file() && outside.is_file() && other.is_file());
    }

    #[test]
    fn cleans_owned_transfer_and_preserves_preexisting_transfer_with_mixed_case_report() {
        for preexisting in [true, false] {
            let (_home, app) = fixture();
            let archive = "Cache/original.download";
            if preexisting {
                put(&app, archive, b"mine");
            }
            let snap = before(&app).unwrap();
            if !preexisting {
                put(&app, archive, b"download");
            }
            download(&app);
            let mut report = activated_report(&app);
            report["source"]["archives"][0]["path"] = json!("smokinguns/SG_PAK0.PK3");
            publish_report(&app, &report);
            after(&app, snap, Some(0)).unwrap();
            assert_eq!(app.join(archive).exists(), preexisting);
            assert!(!app.join("Cache/original").exists());
        }
    }

    #[test]
    fn retry_can_reuse_a_verified_generation_and_release_the_previous_download_on_exit() {
        let (_home, app) = fixture();
        let snap = before(&app).unwrap();
        download(&app);
        let mut report = activated_report(&app);
        let mut failed = report.clone();
        failed["status"] = json!("failed");
        put(
            &app,
            "Content/reports/failed.json",
            &serde_json::to_vec(&failed).unwrap(),
        );
        after(&app, snap, Some(0)).unwrap();
        assert!(app.join(PAK).is_file());
        let retry = before(&app).unwrap();
        report["result"]["activated"] = json!(false);
        report["result"]["generation_reused"] = json!(true);
        publish_report(&app, &report);
        after(&app, retry, Some(0)).unwrap();
        assert!(!app.join("Cache").exists());
        assert!(app.join(ACTIVE).is_file());
        assert_eq!(remove(&app).unwrap(), 0);
    }

    #[test]
    fn cleanup_needs_a_fresh_matching_success_and_owned_intact_files() {
        for case in [
            "local",
            "shared",
            "plan",
            "cancel",
            "crash",
            "stale",
            "changed",
            "busy",
            "link",
            "stream",
            "archive",
            "generation",
            "registration",
            "digest",
            "unowned",
            "inactive",
        ] {
            let (home, app) = fixture();
            if case == "unowned" {
                download(&app);
            }
            let snap = before(&app).unwrap();
            if case != "unowned" {
                download(&app);
            }
            let mut report = activated_report(&app);
            let exit = match case {
                "crash" => None,
                "cancel" => Some(1),
                _ => Some(0),
            };
            match case {
                "local" => report["request"]["source_root"] = json!(home.path().join("1.1")),
                "shared" => report["request"]["store_root"] = json!(home.path().join("compact47")),
                "plan" => report["command"] = json!("plan"),
                "generation" => report["result"]["generation_id"] = json!("e".repeat(64)),
                "registration" => report["result"]["registration_sha256"] = json!("e".repeat(64)),
                "digest" => report["source"]["source_digest"] = json!("e".repeat(64)),
                "archive" => report["source"]["archives"][0]["sha256"] = json!("e".repeat(64)),
                "inactive" => report["result"]["activated"] = json!(false),
                _ => {}
            }
            if case == "stale" {
                publish_report(&app, &report);
            }
            after(&app, snap, None).unwrap();
            let retry = before(&app).unwrap();
            let _lock = match case {
                "busy" => Some(File::open(app.join(EXTRA)).unwrap()),
                _ => None,
            };
            match case {
                "changed" => fs::write(app.join(EXTRA), b"third").unwrap(),
                "link" => fs::hard_link(app.join(EXTRA), home.path().join("link")).unwrap(),
                "stream" => {
                    fs::write(format!("{}:comment", app.join(EXTRA).display()), b"note").unwrap()
                }
                _ => {}
            }
            if case == "stale" {
                object(&app, b"unrelated");
            } else {
                publish_report(&app, &report);
            }
            after(&app, retry, exit).unwrap();
            for name in [PAK, EXTRA, MARKER] {
                assert!(app.join(name).is_file(), "{case}: {name}");
            }
        }
    }

    #[test]
    fn tracks_download_members_and_keeps_changes_streams_and_undeclared_archives() {
        let (_home, app) = fixture();
        let snapshot = before(&app).unwrap();
        let marker = put(
            &app,
            "Cache/original/unpack-complete.json",
            &serde_json::to_vec(&json!({
                "schema": "sg.original_download/1",
                "files": [
                    {"path": "smokinguns/vanilla.pk3", "size": 5},
                    {"path": "smokinguns/changed.pk3", "size": 5},
                    {"path": "baseq3/private.pk3", "size": 5}
                ]
            }))
            .unwrap(),
        );
        let vanilla = put(&app, "Cache/original/smokinguns/vanilla.pk3", b"first");
        let changed = put(&app, "Cache/original/smokinguns/changed.pk3", b"first");
        let unlisted = put(&app, "Cache/original/smokinguns/custom.pk3", b"first");
        let private = put(&app, "Cache/original/baseq3/private.pk3", b"first");
        let backup = put(&app, "Cache/personal/photo.pk3", b"first");
        after(&app, snapshot, Some(0)).unwrap();
        fs::write(&changed, b"other").unwrap();
        let notes = format!("{}:notes", private.display());
        fs::write(&notes, b"personal notes").unwrap();

        assert_eq!(remove(&app).unwrap(), 4);
        assert!(!vanilla.exists() && !marker.exists());
        assert!(changed.exists() && unlisted.exists() && backup.exists() && private.exists());
        assert_eq!(fs::read(notes).unwrap(), b"personal notes");
        assert!(app.join(JOURNAL).is_file());
    }

    #[test]
    fn unchanged_launch_keeps_the_ledger_and_later_import_recovers_partial_tail() {
        let (_home, app) = fixture();
        let snapshot = before(&app).unwrap();
        let (_, first) = object(&app, b"first");
        after(&app, snapshot, Some(0)).unwrap();
        let ledger = app.join(JOURNAL);
        let committed = fs::read(&ledger).unwrap();
        after(&app, before(&app).unwrap(), Some(0)).unwrap();
        assert_eq!(fs::read(&ledger).unwrap(), committed);

        let mut partial = committed.clone();
        partial.extend_from_slice(b"[{\"path\":");
        fs::write(&ledger, partial).unwrap();
        let snapshot = before(&app).unwrap();
        let (_, second) = object(&app, b"second");
        after(&app, snapshot, Some(0)).unwrap();
        let complete = fs::read(&ledger).unwrap();
        assert!(complete.starts_with(&committed));
        assert!(complete.ends_with(b"]\n"));
        assert_eq!(remove(&app).unwrap(), 0);
        assert!(!first.exists() && !second.exists() && !ledger.exists());
        assert!(!app.join("Content").exists());
    }

    #[test]
    fn fast_check_can_replace_only_the_active_generations_owned_stamp() {
        let (_home, app) = fixture();
        let first = before(&app).unwrap();
        let registration = br#"{"schema":"sg.content.registration/1","files":[]}"#;
        let digest = format!("{:x}", Sha256::digest(registration));
        let generation = "a".repeat(64);
        let stamp = "Content/checked/aaaaaaaaaaaaaaaa.json";
        put(
            &app,
            "Content/generations/aaaaaaaaaaaaaaaa/registration.json",
            registration,
        );
        put(
            &app,
            ACTIVE,
            &serde_json::to_vec(&json!({
                "schema": "sg.content.selection/1",
                "generation_id": generation,
                "registration_sha256": digest
            }))
            .unwrap(),
        );
        put(&app, stamp, br#"{"schema":"sg.content.checked/1"}"#);
        after(&app, first, Some(0)).unwrap();
        let replace = |hash: &str| {
            put(
                &app,
                stamp,
                &serde_json::to_vec(&json!({
                    "schema": "sg.content.checked/1", "files": 0,
                    "generation_id": generation, "registration_sha256": hash,
                    "store": "C:/Game/Content", "stat_sha256": "b".repeat(64)
                }))
                .unwrap(),
            );
        };
        replace(&"0".repeat(64));
        assert!(!retained(&app, true));
        replace(&digest);
        assert!(retained(&app, true));
        assert_eq!(remove(&app).unwrap(), 0);
    }

    #[test]
    fn new_verified_generation_refreshes_owned_activation() {
        let (_home, app) = fixture();
        let activate = |key: &str| -> Vec<u8> {
            let registration = br#"{"schema":"sg.content.registration/1","files":[]}"#;
            put(
                &app,
                &format!(
                    "Content/generations/{}/registration.json",
                    &key[..GENERATION_DIR_CHARS]
                ),
                registration,
            );
            let hash = format!("{:x}", Sha256::digest(registration));
            let selection = serde_json::to_vec(&json!({
                "schema": "sg.content.selection/1",
                "generation_id": key,
                "registration_sha256": hash
            }))
            .unwrap();
            put(&app, ACTIVE, &selection);
            selection
        };

        let first = before(&app).unwrap();
        let old = activate(&"a".repeat(64));
        after(&app, first, Some(0)).unwrap();
        let second = before(&app).unwrap();
        put(&app, PREVIOUS, &old);
        activate(&"b".repeat(64));
        after(&app, second, Some(0)).unwrap();

        assert_eq!(remove(&app).unwrap(), 0);
        assert!(!app.join("Content").exists());
    }

    #[test]
    fn corrupt_ledger_and_redirected_store_preserve_untouched_files() {
        let (home, app) = fixture();
        let snapshot = before(&app).unwrap();
        let (digest, payload) = object(&app, b"original bytes");
        after(&app, snapshot, Some(0)).unwrap();
        let ledger = app.join(JOURNAL);
        let complete = fs::read(&ledger).unwrap();
        let mut corrupt = complete.clone();
        corrupt.extend_from_slice(b"broken\n");
        fs::write(&ledger, corrupt).unwrap();
        assert!(remove(&app).is_err());
        assert!(payload.exists());
        fs::write(&ledger, complete).unwrap();

        let content = app.join("Content");
        fs::rename(&content, home.path().join("moved")).unwrap();
        let target = put(
            home.path(),
            &format!("outside/objects/sha256/{digest}"),
            b"original bytes",
        );
        crate::maintenance::tests::create_junction(&content, &home.path().join("outside"));
        let result = remove(&app);
        let retained = fs::symlink_metadata(&content).unwrap().file_attributes();
        fs::remove_dir(&content).unwrap();
        assert_eq!(result.unwrap(), 1);
        assert_ne!(retained & FILE_ATTRIBUTE_REPARSE_POINT, 0);
        assert_eq!(fs::read(target).unwrap(), b"original bytes");
    }
}

#[test]
#[ignore = "Copy a prepared private Alpha 8 profile for integration testing"]
fn real_owned_store() {
    fn copy(from: &Path, into: &Path) {
        fs::create_dir(into).unwrap();
        for item in fs::read_dir(from).unwrap() {
            let item = item.unwrap();
            let meta = item.metadata().unwrap();
            assert_eq!(meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT, 0);
            let target = into.join(item.file_name());
            if meta.is_dir() {
                copy(&item.path(), &target);
            } else {
                fs::copy(item.path(), target).unwrap();
            }
        }
    }
    let base = std::path::PathBuf::from(std::env::var_os("SG_STORE_FIXTURE").unwrap());
    assert!(base.join(".installer-v2-test").is_file());
    let stage = tempfile::Builder::new()
        .prefix("owned-")
        .tempdir_in(&base)
        .unwrap();
    let app = stage.path();
    let before = before(app).unwrap();
    copy(
        &base.join("SmokinGunsGodot/compact47"),
        &app.join("Content"),
    );
    copy(
        &base.join("SmokinGunsGodot/original"),
        &app.join("CacheOriginal"),
    );
    fs::create_dir(app.join("Cache")).unwrap();
    fs::rename(app.join("CacheOriginal"), app.join("Cache/original")).unwrap();
    // Replay the fixture's successful download report against the copy.
    // Only the two absolute request paths change.
    let path = app.join("Content/reports/be54f8.json");
    let mut report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    report["request"]["source_root"] = serde_json::json!(app.join("Cache/original"));
    report["request"]["store_root"] = serde_json::json!(app.join("Content"));
    fs::write(path, serde_json::to_vec(&report).unwrap()).unwrap();
    after(app, before, Some(40)).unwrap();
    assert!(!app.join("Cache").exists());
    assert!(app.join(ACTIVE).is_file());
    let ledger = fs::metadata(app.join(JOURNAL)).unwrap();
    println!("Real private inventory {} bytes.", ledger.len());
    let n = remove(app).unwrap();
    let dirs = open_application(app).unwrap();
    let left = inventory(app, dirs.last().unwrap()).unwrap();
    println!(
        "{n} files retained: {:?}",
        left.names.keys().take(12).collect::<Vec<_>>()
    );
    assert_eq!(n, 0);
    assert!(!app.join(JOURNAL).exists());
    assert!(!app.join("Content").exists());
    assert!(!app.join("Cache").exists());
}
