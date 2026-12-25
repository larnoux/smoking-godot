//! Release only this installation's verified 1.1 download. A completed game
//! launch, a prior successful report or an active store alone is insufficient.
use super::*;
use serde_json::Value;

const MARKER: &str = "Cache/original/unpack-complete.json";

fn checked_document(root: &File, path: &str, expected: &str) -> Option<Value> {
    let (parents, name) = open_parent(root, path).ok()?;
    let mut file = open_child(
        parents.last()?,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )
    .ok()?;
    checked_info(&file, false).ok()?;
    let result = document(&mut file).ok()?;
    verifies(&mut file, None, expected).ok()?.then_some(result)
}

fn completed(app: &Path, root: &File, report: &OwnedFile) -> Option<Value> {
    let r = checked_document(root, &report.path, &report.sha256)?;
    let request = &r["request"];
    let result = &r["result"];
    if r["schema"] != "sg.content.report/1"
        || r["command"] != "import"
        || r["status"] != "ok"
        || r["exit_code"] != 0
        || request["profile"] != "client"
        || Path::new(request["source_root"].as_str()?) != app.join("Cache/original")
        || Path::new(request["store_root"].as_str()?) != app.join("Content")
        || !(result["activated"] == true || result["generation_reused"] == true)
    {
        return None;
    }

    let active = selection(root, ACTIVE)?;
    if result["generation_id"] != active.generation
        || result["registration_sha256"] != active.registration_sha256
    {
        return None;
    }
    let path = format!(
        "Content/generations/{}/registration.json",
        &active.generation[..GENERATION_DIR_CHARS]
    );
    let registration = checked_document(root, &path, &active.registration_sha256)?;
    let source = &r["source"];
    if registration["schema"] != "sg.content.registration/1"
        || registration["generation_id"] != active.generation
        || source["profile_id"] != "sg11"
        || !hex(source["source_digest"].as_str()?, 64)
        || registration["source"]["source_digest"] != source["source_digest"]
    {
        return None;
    }
    Some(source.clone())
}

// Pin all files before committing any deletion. A changed or locked member
// leaves the entire unpack available for another import. Paths come only
// from the launcher's inventory, never directly from the report.
struct Member {
    parents: Vec<File>,
    name: std::ffi::OsString,
    file: File,
}

impl Member {
    fn open(root: &File, entry: &OwnedFile) -> Option<Self> {
        let (parents, name) = open_parent(root, &entry.path).ok()?;
        let mut file = open_child(
            parents.last()?,
            name,
            FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
            0,
        )
        .ok()?;
        let info = checked_info(&file, false).ok()?;
        if info.nNumberOfLinks != 1
            || FileId::from(&info) != entry.id
            || !verifies(&mut file, Some(entry.bytes), &entry.sha256).ok()?
        {
            return None;
        }
        Some(Self {
            parents,
            name: name.to_owned(),
            file,
        })
    }
}

pub(super) fn release(app: &Path, root: &File, report: &OwnedFile, streams: bool) -> Option<()> {
    let source = completed(app, root, report)?;
    let mut ledger = open_child(
        root,
        OsStr::new(JOURNAL),
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ,
    )
    .ok()?;
    check_journal(root, &ledger, streams).ok()?;
    let (owned, _) = read_journal(&mut ledger).ok()?;
    let marker = owned.get(&MARKER.to_lowercase())?;
    let manifest = checked_document(root, MARKER, &marker.sha256)?;
    if manifest["schema"] != "sg.original_download/1" {
        return None;
    }
    let mut pending = Vec::new();
    let marker_file = Member::open(root, marker)?;
    // Recheck inventory scope as well as the source hashes from the importer.
    let archives = source["archives"].as_array()?;
    if archives.is_empty() {
        return None;
    }
    let members = manifest["files"].as_array()?;
    for archive in archives {
        let path = archive["path"].as_str()?;
        if !members.iter().any(|item| {
            item["path"]
                .as_str()
                .is_some_and(|name| name.eq_ignore_ascii_case(path))
                && item["size"] == archive["size"]
        }) {
            return None;
        }
        let key = format!("Cache/original/{path}");
        let entry = owned.get(&key.to_lowercase())?;
        if !entry.path.eq_ignore_ascii_case(&key)
            || !matches!(scope(&key), Some(Scope::Listed { .. }))
            || archive["sha256"] != entry.sha256
            || archive["size"] != entry.bytes
        {
            return None;
        }
    }
    // Some releases include additional .pk3 files ignored by the importer.
    // They must also be named by the download marker and match the ledger.
    for item in members {
        let key = format!("Cache/original/{}", item["path"].as_str()?);
        let entry = owned.get(&key.to_lowercase())?;
        if entry.path != key
            || !matches!(scope(&key), Some(Scope::Listed { .. }))
            || item["size"] != entry.bytes
        {
            return None;
        }
        pending.push(Member::open(root, entry)?);
    }
    pending.push(marker_file);
    // Reject unknown streams anywhere in the set before the first deletion.
    // mark_verified_file checks again immediately before each disposition.
    if streams {
        for member in &pending {
            check_streams(member.parents.last()?, &member.name, &member.file).ok()?;
        }
    }
    for (n, member) in pending.iter().enumerate() {
        if mark_verified_file(
            member.parents.last()?,
            &member.name,
            &member.file,
            streams,
            1,
        )
        .is_err()
        {
            for prior in &pending[..n] {
                let _ = crate::maintenance::set_disposition(&prior.file, false);
            }
            return None;
        }
    }
    drop(pending);
    // Normally the downloader has already removed the compressed transfer.
    // A transient lock can leave a separate, ledger-owned copy behind.
    if let Some(entry) = owned.get("cache/original.download")
        && !entry.directory
        && let Some(archive) = Member::open(root, entry)
    {
        let _ = mark_verified_file(
            archive.parents.last()?,
            &archive.name,
            &archive.file,
            streams,
            1,
        );
    }
    for key in [
        "cache/original/smokinguns",
        "cache/original/baseq3",
        "cache/original",
        "cache",
    ] {
        if let Some(dir) = owned.get(key).filter(|entry| entry.directory) {
            let _ = remove_file(root, dir, streams);
        }
    }
    Some(())
}
