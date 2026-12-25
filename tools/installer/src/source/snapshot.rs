use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

use crate::process::{CancelToken, Cancellation};
use serde::Serialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use super::archive::{self, Directory, Member, TransferError};
use super::{
    BUSY, CHUNK, INPUT, INTERNAL, INVALID_REQUEST, Limits, ProfileArchive, SNAPSHOT_SCHEMA,
    SourceError, SourceProfile, compute_source_digest, normalize_member_path,
};

#[cfg(windows)]
const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
#[cfg(windows)]
const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000;
#[cfg(windows)]
const FILE_SHARE_READ: u32 = 1;

pub type Progress<'a> = dyn FnMut(&str, u64, u64) + 'a;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Occurrence {
    pub archive: String,
    pub member: String,
    pub original_name: String,
    pub size: u64,
    pub crc32: u32,
}

impl Occurrence {
    #[must_use]
    pub fn asset_id(&self) -> String {
        format!("pkg:{}::{}", self.archive, self.member)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Resolution {
    pub member: String,
    pub chosen: Option<Occurrence>,
    pub candidates: Vec<Occurrence>,
}

struct Accepted {
    occurrence: Occurrence,
    raw: Member,
    next_offset: u64,
}

struct Pinned {
    path: String,
    file: Mutex<BufReader<File>>,
    entries: BTreeMap<String, Accepted>,
    members_digest: String,
    #[cfg(windows)]
    _parents: Vec<File>,
}

pub struct SourceSnapshot {
    pub profile: SourceProfile,
    pub record: Value,
    pub source_digest: String,
    pub ignored_archives: Vec<String>,
    root: PathBuf,
    pinned: Option<Vec<Pinned>>,
}

impl SourceSnapshot {
    pub fn close(&mut self) {
        self.pinned = None;
    }

    pub fn occurrence(&self, archive: &str, member: &str) -> Result<&Occurrence, SourceError> {
        let pinned = self.archive(archive, self.pinned()?)?;
        let normalized = normalized(member, None)?;
        pinned
            .entries
            .get(&normalized)
            .map(|entry| &entry.occurrence)
            .ok_or_else(|| {
                SourceError::new(
                    INPUT,
                    "member_not_found",
                    format!("{normalized} is not in {archive}"),
                    json!({"archive": archive, "member": normalized}),
                )
            })
    }

    pub fn resolve(&self, member: &str) -> Result<Resolution, SourceError> {
        let pinned = self.pinned()?;
        let member = normalized(member, None)?;
        let candidates: Vec<_> = pinned
            .iter()
            .filter_map(|item| {
                item.entries
                    .get(&member)
                    .map(|entry| entry.occurrence.clone())
            })
            .collect();
        Ok(Resolution {
            member,
            chosen: candidates.first().cloned(),
            candidates,
        })
    }

    pub fn members(
        &self,
        archive: Option<&str>,
    ) -> Result<impl Iterator<Item = &Occurrence>, SourceError> {
        let pinned = self.pinned()?;
        let selected = if let Some(path) = archive {
            std::slice::from_ref(self.archive(path, pinned)?)
        } else {
            pinned
        };
        Ok(selected
            .iter()
            .flat_map(|item| item.entries.values().map(|entry| &entry.occurrence)))
    }

    pub fn read(
        &self,
        occurrence: &Occurrence,
        max_bytes: Option<u64>,
    ) -> Result<Vec<u8>, SourceError> {
        let (pinned, entry) = self.accepted(occurrence)?;
        if let Some(limit) = max_bytes.filter(|&limit| occurrence.size > limit) {
            return Err(member_limit(occurrence, limit));
        }
        let mut bytes = Vec::new();
        transfer(pinned, entry, |block| {
            bytes.try_reserve(block.len()).map_err(io::Error::other)?;
            bytes.extend_from_slice(block);
            Ok(())
        })?;
        Ok(bytes)
    }

    pub fn extract(
        &self,
        occurrence: &Occurrence,
        destination: &Path,
    ) -> Result<(u64, String), SourceError> {
        let (pinned, entry) = self.accepted(occurrence)?;
        let target = resolved_destination(destination)
            .map_err(|error| destination_error(occurrence, "destination_unwritable", error))?;
        if target.starts_with(&self.root) {
            return Err(destination_error(
                occurrence,
                "destination_in_source_root",
                "extraction never writes under the source root",
            ));
        }
        #[cfg(windows)]
        let _parents = pin_windows_parents(&target, true)
            .map_err(|error| destination_error(occurrence, "destination_unwritable", error))?;
        let mut out = create_destination(&target).map_err(|error| {
            let reason = if error.kind() == io::ErrorKind::AlreadyExists {
                "destination_exists"
            } else {
                "destination_unwritable"
            };
            destination_error(occurrence, reason, error)
        })?;
        let mut digest = Sha256::new();
        let result = transfer(pinned, entry, |block| {
            out.write_all(block)?;
            digest.update(block);
            Ok(())
        })
        .and_then(|()| {
            out.flush()
                .map_err(|error| destination_error(occurrence, "destination_unwritable", error))
        });
        drop(out);
        if let Err(error) = result {
            let _removed = fs::remove_file(&target);
            return Err(error);
        }
        Ok((occurrence.size, hex::encode(digest.finalize())))
    }

    fn pinned(&self) -> Result<&[Pinned], SourceError> {
        self.pinned.as_deref().ok_or_else(|| {
            SourceError::new(
                INTERNAL,
                "snapshot_closed",
                "the source snapshot is closed",
                json!({}),
            )
        })
    }

    fn archive<'a>(&self, archive: &str, pinned: &'a [Pinned]) -> Result<&'a Pinned, SourceError> {
        pinned
            .iter()
            .find(|item| item.path == archive)
            .ok_or_else(|| {
                SourceError::new(
                    INVALID_REQUEST,
                    "unknown_archive",
                    format!(
                        "{archive:?} is not an archive of profile {}",
                        self.profile.profile_id()
                    ),
                    json!({"archive": archive}),
                )
            })
    }

    fn accepted(&self, occurrence: &Occurrence) -> Result<(&Pinned, &Accepted), SourceError> {
        let pinned = self.archive(&occurrence.archive, self.pinned()?)?;
        let entry = pinned
            .entries
            .get(&occurrence.member)
            .filter(|entry| &entry.occurrence == occurrence)
            .ok_or_else(|| {
                SourceError::new(
                    INTERNAL,
                    "unknown_occurrence",
                    format!(
                        "{} is not an occurrence of this snapshot",
                        occurrence.asset_id()
                    ),
                    json!({"asset_id": occurrence.asset_id()}),
                )
            })?;
        Ok((pinned, entry))
    }
}

pub fn open_snapshot(
    root: &Path,
    profile: SourceProfile,
    progress: Option<&mut Progress<'_>>,
) -> Result<SourceSnapshot, SourceError> {
    open_snapshot_cancellable(root, profile, progress, &CancelToken::default())
}

fn checkpoint(cancel: &dyn Cancellation) -> Result<(), SourceError> {
    if cancel.is_cancelled() {
        return Err(SourceError::new(7, "cancelled", "cancelled", json!({})));
    }
    Ok(())
}

pub fn open_snapshot_cancellable(
    root: &Path,
    profile: SourceProfile,
    mut progress: Option<&mut Progress<'_>>,
    cancel: &dyn Cancellation,
) -> Result<SourceSnapshot, SourceError> {
    for archive in profile.archives() {
        checkpoint(cancel)?;
        if !root.join(&archive.path).is_file() {
            return Err(missing(&archive.path));
        }
        check_path(root, &archive.path)?;
    }
    let resolved_root =
        fs::canonicalize(root).map_err(|error| archive_error("archive_unreadable", "", error))?;
    let mut pinned = Vec::with_capacity(profile.archives().len());
    for archive in profile.archives() {
        pinned.push(pin(
            &resolved_root,
            archive,
            profile.limits(),
            &mut progress,
            cancel,
        )?);
    }
    let mut ignored_archives = archive_paths(&resolved_root, false, cancel)?;
    ignored_archives.retain(|path| {
        !profile
            .archives()
            .iter()
            .any(|archive| archive.path == path.to_lowercase())
    });
    ignored_archives.sort_by_cached_key(|path| (path.to_lowercase(), path.clone()));
    let source_digest = compute_source_digest(
        profile.profile_id(),
        profile.profile_version(),
        profile.archives(),
    )
    .map_err(|error| SourceError::new(INTERNAL, "invalid_profile", error.to_string(), json!({})))?;
    let rows: Vec<_> = profile
        .archives()
        .iter()
        .zip(&pinned)
        .map(|(archive, item)| {
            json!({
                "path": archive.path,
                "size": archive.size,
                "sha256": archive.sha256,
                "member_count": item.entries.len(),
                "members_digest": item.members_digest,
            })
        })
        .collect();
    let record = json!({
        "schema": SNAPSHOT_SCHEMA,
        "profile_id": profile.profile_id(),
        "profile_version": profile.profile_version(),
        "archives": rows,
        "source_digest": source_digest,
    });
    Ok(SourceSnapshot {
        profile,
        record,
        source_digest,
        ignored_archives,
        root: resolved_root,
        pinned: Some(pinned),
    })
}

fn pin(
    root: &Path,
    archive: &ProfileArchive,
    limits: Limits,
    progress: &mut Option<&mut Progress<'_>>,
    cancel: &dyn Cancellation,
) -> Result<Pinned, SourceError> {
    checkpoint(cancel)?;
    let path = root.join(&archive.path);
    #[cfg(windows)]
    let parents = pin_windows_parents(&path, false).map_err(|error| {
        if error.kind() == io::ErrorKind::NotFound {
            missing(&archive.path)
        } else {
            let reason = if error.kind() == io::ErrorKind::InvalidInput {
                "archive_is_link"
            } else {
                "archive_unreadable"
            };
            archive_error(reason, &archive.path, error)
        }
    })?;
    let mut file = open_pinned(&path, &archive.path)?;
    check_path(root, &archive.path)?;
    let (size, sha256) = hash_file(&mut file, &archive.path, progress, cancel)?;
    if size != archive.size || sha256 != archive.sha256 {
        return Err(SourceError::new(
            INVALID_REQUEST,
            "unsupported_source",
            format!(
                "{} is not the profile archive: size {size} sha256 {sha256}, expected size {} sha256 {}",
                archive.path, archive.size, archive.sha256
            ),
            json!({
                "archive": archive.path, "actual_size": size, "actual_sha256": sha256,
                "expected_size": archive.size, "expected_sha256": archive.sha256
            }),
        ));
    }
    let mut file = BufReader::new(file);
    let directory = Directory::locate(&mut file)
        .map_err(|error| archive_error("archive_unreadable", &archive.path, error))?;
    let entries = inventory(&mut file, directory, &archive.path, limits, cancel)?;
    let mut digest = Sha256::new();
    let mut line = String::new();
    for accepted in entries.values() {
        checkpoint(cancel)?;
        let entry = &accepted.occurrence;
        line.clear();
        writeln!(
            line,
            "{}\t{}\t{:08x}",
            entry.member, entry.size, entry.crc32
        )
        .map_err(|error| {
            SourceError::new(INTERNAL, "inventory_format", error.to_string(), json!({}))
        })?;
        digest.update(line.as_bytes());
    }
    let members_digest = hex::encode(digest.finalize());
    Ok(Pinned {
        path: archive.path.clone(),
        file: Mutex::new(file),
        entries,
        members_digest,
        #[cfg(windows)]
        _parents: parents,
    })
}

fn inventory(
    file: &mut BufReader<File>,
    directory: Directory,
    archive: &str,
    limits: Limits,
    cancel: &dyn Cancellation,
) -> Result<BTreeMap<String, Accepted>, SourceError> {
    let unreadable = |error| archive_error("archive_unreadable", archive, error);
    let mut count = 0u64;
    let mut offsets = Vec::new();
    let mut rows = directory.rows(file).map_err(unreadable)?;
    while let Some(member) = rows.next().map_err(unreadable)? {
        checkpoint(cancel)?;
        if !member.is_dir() {
            count += 1;
        }
        offsets.push(member.offset);
    }
    if count > limits.max_members_per_archive {
        return Err(SourceError::new(
            INPUT,
            "too_many_members",
            format!(
                "{archive} has {count} members, the profile allows {}",
                limits.max_members_per_archive
            ),
            json!({"archive": archive, "member_count": count, "limit": limits.max_members_per_archive}),
        ));
    }
    let ends = directory.member_ends(&offsets);
    let mut entries = BTreeMap::<String, Accepted>::new();
    let (mut expanded, mut compressed) = (0u128, 0u128);
    let mut rows = directory.rows(file).map_err(unreadable)?;
    for next_offset in ends {
        checkpoint(cancel)?;
        let raw = rows.next().map_err(unreadable)?.ok_or_else(|| {
            archive_error(
                "archive_unreadable",
                archive,
                "archive directory changed after inventory",
            )
        })?;
        if raw.is_dir() {
            continue;
        }
        let name = normalized(&raw.original_name, Some(archive))?;
        if let Some(first) = entries.get(&name) {
            return Err(SourceError::new(
                INPUT,
                "duplicate_member",
                format!(
                    "{archive}: members {:?} and {:?} are both {name:?}",
                    first.raw.original_name, raw.original_name
                ),
                json!({"archive": archive, "member": name, "first": first.raw.original_name, "second": raw.original_name}),
            ));
        }
        validate_member(&raw, archive, limits)?;
        expanded += u128::from(raw.size);
        compressed += u128::from(raw.compressed_size);
        let occurrence = Occurrence {
            archive: archive.to_owned(),
            member: name.clone(),
            original_name: raw.original_name.clone(),
            size: raw.size,
            crc32: raw.crc32,
        };
        entries.insert(
            name,
            Accepted {
                occurrence,
                raw,
                next_offset,
            },
        );
    }
    if expanded > u128::from(limits.max_expanded_bytes_per_archive) {
        return Err(SourceError::new(
            INPUT,
            "archive_expands_too_large",
            format!(
                "{archive} expands to {expanded} bytes, the profile allows {}",
                limits.max_expanded_bytes_per_archive
            ),
            json!({"archive": archive, "expanded_bytes": expanded, "limit": limits.max_expanded_bytes_per_archive}),
        ));
    }
    if expanded > compressed.saturating_mul(u128::from(limits.max_compression_ratio)) {
        return Err(SourceError::new(
            INPUT,
            "compression_ratio_too_high",
            format!(
                "{archive} expands {expanded} bytes from {compressed} (limit {}:1 over the whole archive)",
                limits.max_compression_ratio
            ),
            json!({"archive": archive, "expanded_bytes": expanded, "compressed_bytes": compressed, "limit": limits.max_compression_ratio}),
        ));
    }
    Ok(entries)
}

fn validate_member(member: &Member, archive: &str, limits: Limits) -> Result<(), SourceError> {
    let name = &member.original_name;
    let common = |reason: &'static str, suffix: &str| {
        SourceError::new(
            INPUT,
            reason,
            format!("{archive}: member {name:?} is {suffix}"),
            json!({"archive": archive, "member": name}),
        )
    };
    if member.is_link() {
        return Err(common("member_is_link", "a symbolic link"));
    }
    if member.encrypted() {
        return Err(common("member_encrypted", "encrypted"));
    }
    if !matches!(member.method, 0 | 8) {
        return Err(SourceError::new(
            INPUT,
            "unsupported_compression",
            format!(
                "{archive}: member {name:?} uses compression method {}",
                member.method
            ),
            json!({"archive": archive, "member": name, "compress_type": member.method}),
        ));
    }
    if member.size > limits.max_member_bytes {
        return Err(SourceError::new(
            INPUT,
            "member_too_large",
            format!(
                "{archive}: member {name:?} is {} bytes, the profile allows {}",
                member.size, limits.max_member_bytes
            ),
            json!({"archive": archive, "member": name, "size": member.size, "limit": limits.max_member_bytes}),
        ));
    }
    Ok(())
}

fn transfer(
    pinned: &Pinned,
    entry: &Accepted,
    write: impl FnMut(&[u8]) -> io::Result<()>,
) -> Result<(), SourceError> {
    let occurrence = &entry.occurrence;
    let mut file = pinned
        .file
        .lock()
        .map_err(|error| corrupt(occurrence, error))?;
    archive::transfer(&mut *file, &entry.raw, entry.next_offset, write).map_err(|error| match error
    {
        TransferError::Archive(error) => corrupt(occurrence, error),
        TransferError::Sink(error) => {
            destination_error(occurrence, "destination_unwritable", error)
        }
    })
}

fn normalized(name: &str, archive: Option<&str>) -> Result<String, SourceError> {
    normalize_member_path(name).map_err(|error| {
        let mut details = json!({"member": name, "path_reason": error.reason});
        if let Some(archive) = archive {
            details["archive"] = json!(archive);
        }
        SourceError::new(
            INPUT,
            "member_path_rejected",
            format!("member {name:?} rejected ({})", error.reason),
            details,
        )
    })
}

fn corrupt(occurrence: &Occurrence, error: impl std::fmt::Display) -> SourceError {
    SourceError::new(
        INPUT,
        "member_corrupt",
        format!("{} is corrupt: {error}", occurrence.asset_id()),
        json!({
            "archive": occurrence.archive, "member": occurrence.member, "expected_size": occurrence.size,
            "expected_crc32": format!("{:08x}", occurrence.crc32),
        }),
    )
}

fn missing(archive: &str) -> SourceError {
    archive_error("archive_missing", archive, "missing from the source folder")
}

fn archive_error(reason: &'static str, archive: &str, why: impl std::fmt::Display) -> SourceError {
    SourceError::new(
        INPUT,
        reason,
        format!("{archive}: {why}"),
        json!({"archive": archive}),
    )
}

fn member_limit(occurrence: &Occurrence, limit: u64) -> SourceError {
    SourceError::new(
        INPUT,
        "member_too_large",
        format!(
            "{} is {} bytes, the caller allows {limit}",
            occurrence.asset_id(),
            occurrence.size
        ),
        json!({"archive": occurrence.archive, "member": occurrence.member, "size": occurrence.size, "limit": limit}),
    )
}

fn destination_error(
    occurrence: &Occurrence,
    reason: &'static str,
    error: impl std::fmt::Display,
) -> SourceError {
    SourceError::new(
        INTERNAL,
        reason,
        error.to_string(),
        json!({"asset_id": occurrence.asset_id()}),
    )
}

fn open_pinned(path: &Path, archive: &str) -> Result<File, SourceError> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options
            .share_mode(FILE_SHARE_READ)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    let file = options
        .open(path)
        .map_err(|error| match error.raw_os_error() {
            Some(32) if cfg!(windows) => SourceError::new(
                BUSY,
                "source_busy",
                format!("{archive} is open for writing by another process"),
                json!({"archive": archive, "winerror": 32}),
            ),
            Some(2 | 3) if cfg!(windows) => missing(archive),
            _ if error.kind() == io::ErrorKind::NotFound => missing(archive),
            _ => archive_error("archive_unreadable", archive, error),
        })?;
    #[cfg(windows)]
    if is_reparse(
        &file
            .metadata()
            .map_err(|error| archive_error("archive_unreadable", archive, error))?,
    ) {
        return Err(archive_error(
            "archive_is_link",
            archive,
            "archive is a reparse point",
        ));
    }
    Ok(file)
}

fn check_path(root: &Path, archive: &str) -> Result<(), SourceError> {
    let mut current = root.to_path_buf();
    for part in archive.split('/') {
        current.push(part);
        if is_link(&current) {
            return Err(archive_error(
                "archive_is_link",
                archive,
                "reached through a symbolic link or junction",
            ));
        }
    }
    Ok(())
}

fn is_link(path: &Path) -> bool {
    let Ok(metadata) = fs::symlink_metadata(path) else {
        return false;
    };
    if metadata.file_type().is_symlink() {
        return true;
    }
    #[cfg(windows)]
    {
        is_reparse(&metadata)
    }
    #[cfg(not(windows))]
    false
}

#[cfg(windows)]
fn is_reparse(metadata: &fs::Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;
    metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

#[cfg(windows)]
fn pin_windows_parents(path: &Path, create: bool) -> io::Result<Vec<File>> {
    use std::os::windows::fs::OpenOptionsExt;
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "path has no parent"))?;
    let ancestors: Vec<_> = parent
        .ancestors()
        .filter(|directory| directory.parent().is_some_and(Path::has_root))
        .collect();
    let mut pins = Vec::with_capacity(ancestors.len());
    let mut options = OpenOptions::new();
    options
        .read(true)
        .share_mode(FILE_SHARE_READ)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT);
    for directory in ancestors.into_iter().rev() {
        let file = match options.open(directory) {
            Err(error) if create && error.kind() == io::ErrorKind::NotFound => {
                match fs::create_dir(directory) {
                    Ok(()) => {}
                    Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                    Err(error) => return Err(error),
                }
                options.open(directory)?
            }
            result => result?,
        };
        let metadata = file.metadata()?;
        if is_reparse(&metadata) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "parent is a reparse point",
            ));
        }
        if !metadata.is_dir() {
            return Err(io::Error::new(
                io::ErrorKind::NotADirectory,
                "parent is not a directory",
            ));
        }
        pins.push(file);
    }
    Ok(pins)
}

fn hash_file(
    file: &mut File,
    archive: &str,
    progress: &mut Option<&mut Progress<'_>>,
    cancel: &dyn Cancellation,
) -> Result<(u64, String), SourceError> {
    let unreadable = |error| archive_error("archive_unreadable", archive, error);
    let mut hash = Sha256::new();
    let mut buffer = vec![0; CHUNK];
    let total = file.metadata().map_err(unreadable)?.len();
    let mut done = 0;
    if let Some(callback) = progress {
        callback(archive, 0, total);
    }
    loop {
        checkpoint(cancel)?;
        let count = archive::read_block(file, &mut buffer).map_err(unreadable)?;
        if count == 0 {
            break;
        }
        hash.update(&buffer[..count]);
        done += count as u64;
        if let Some(callback) = progress {
            callback(archive, done, total.max(done));
        }
    }
    Ok((done, hex::encode(hash.finalize())))
}

pub(super) fn archive_paths(
    root: &Path,
    regular_only: bool,
    cancel: &dyn Cancellation,
) -> Result<Vec<String>, SourceError> {
    let mut found = Vec::new();
    let mut pending = vec![root.to_path_buf()];
    while let Some(directory) = pending.pop() {
        checkpoint(cancel)?;
        let Ok(entries) = directory.read_dir() else {
            continue;
        };
        for entry in entries.flatten() {
            checkpoint(cancel)?;
            let path = entry.path();
            if path.is_dir() {
                if !is_link(&path) {
                    pending.push(path);
                }
                continue;
            }
            let name = entry.file_name();
            let pk3 = if regular_only {
                path.extension()
                    .is_some_and(|value| value.eq_ignore_ascii_case("pk3"))
                    && path.is_file()
            } else {
                name.to_string_lossy().to_lowercase().ends_with(".pk3")
            };
            if pk3 && let Ok(relative) = path.strip_prefix(root) {
                found.push(
                    relative
                        .components()
                        .map(|part| part.as_os_str().to_string_lossy())
                        .collect::<Vec<_>>()
                        .join("/"),
                );
            }
        }
    }
    Ok(found)
}

fn create_destination(target: &Path) -> io::Result<File> {
    #[cfg(not(windows))]
    if let Some(parent) = target.parent() {
        fs::create_dir_all(parent)?;
    }
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options
            .share_mode(0)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    options.open(target)
}

fn resolved_destination(path: &Path) -> io::Result<PathBuf> {
    let absolute = std::path::absolute(path)?;
    for ancestor in absolute.ancestors() {
        let mut existing = match fs::canonicalize(ancestor) {
            Ok(path) => path,
            Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
            Err(error) => return Err(error),
        };
        let suffix = absolute.strip_prefix(ancestor).map_err(io::Error::other)?;
        for component in suffix.components() {
            if component == Component::ParentDir {
                existing.pop();
            } else {
                existing.push(component);
            }
        }
        return Ok(existing);
    }
    Err(io::Error::new(
        io::ErrorKind::NotFound,
        "destination has no existing ancestor",
    ))
}
