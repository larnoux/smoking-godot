use std::fs::File;
use std::io::{BufReader, Write};
use std::path::Path;

use serde::Serialize;
use serde_json::json;
use sha2::{Digest, Sha256};

use super::archive::{self, Directory, TransferError};
use super::snapshot::archive_paths;
use super::{INPUT, INTERNAL, SourceError};

const MAX_COMPRESSED_PROOF_BYTES: u64 = 128 * 1024 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Member {
    pub archive: String,
    pub name: String,
    pub size: u64,
}

impl Member {
    #[must_use]
    pub fn asset_id(&self) -> String {
        format!("pkg:{}::{}", self.archive, self.name.to_lowercase())
    }
}

fn archives(source: &Path) -> Result<Vec<String>, SourceError> {
    let mut paths = archive_paths(source, true, &crate::process::CancelToken::default())?;
    paths.sort_by_cached_key(|path| path.to_lowercase());
    if paths.is_empty() {
        return Err(SourceError::new(
            INPUT,
            "no_archive",
            format!("no .pk3 archive under {}", source.display()),
            json!({}),
        ));
    }
    Ok(paths)
}

fn members_in(source: &Path, path: &str, mut visit: impl FnMut(Member)) -> Result<(), SourceError> {
    let mut file = open(source, path)?;
    let directory = Directory::locate(&mut file).map_err(|error| unreadable(path, error))?;
    let mut rows = directory
        .rows(&mut file)
        .map_err(|error| unreadable(path, error))?;
    while let Some(entry) = rows.next().map_err(|error| unreadable(path, error))? {
        if !entry.is_dir() {
            visit(Member {
                archive: path.to_owned(),
                name: public_name(entry.filename()),
                size: entry.size,
            });
        }
    }
    Ok(())
}

pub fn list_members(source: &Path) -> Result<Vec<Member>, SourceError> {
    let mut members = Vec::new();
    for path in archives(source)? {
        members_in(source, &path, |row| members.push(row))?;
    }
    Ok(members)
}

pub fn find_member(source: &Path, spec: Option<&str>, suffix: &str) -> Result<Member, SourceError> {
    let paths = archives(source)?;
    let (wanted_archive, wanted_name) = requested(spec);
    let mut best = None;
    for path in paths {
        if wanted_archive
            .as_ref()
            .is_some_and(|name| path.to_lowercase() != *name)
        {
            continue;
        }
        let mut first = None;
        members_in(source, &path, |candidate| {
            let folded = candidate.name.to_lowercase();
            if let Some(wanted) = &wanted_name {
                if &folded == wanted && first.is_none() {
                    first = Some(candidate);
                }
            } else if candidate.size > 0
                && folded.ends_with(suffix)
                && best
                    .as_ref()
                    .is_none_or(|previous| member_key(&candidate) < member_key(previous))
            {
                best = Some(candidate);
            }
        })?;
        if let Some(first) = first {
            return Ok(first);
        }
    }
    best.ok_or_else(|| {
        let wanted = spec
            .filter(|text| !text.is_empty())
            .map_or_else(|| format!("no {suffix} member"), str::to_owned);
        SourceError::new(
            INPUT,
            "member_not_found",
            format!("{wanted} is not in any archive under {}", source.display()),
            json!({}),
        )
    })
}

pub fn read_member(source: &Path, member: &Member, limit: u64) -> Result<Vec<u8>, SourceError> {
    let mut data = Vec::new();
    copy_member(source, member, limit, &mut data)?;
    Ok(data)
}

pub fn copy_member(
    source: &Path,
    member: &Member,
    limit: u64,
    output: &mut impl Write,
) -> Result<(u64, String), SourceError> {
    let mut file = open(source, &member.archive)?;
    let directory =
        Directory::locate(&mut file).map_err(|error| unreadable(&member.archive, error))?;
    let (raw, end) = lookup(&mut file, directory, member)?;
    if raw.size > limit {
        return Err(SourceError::new(
            INPUT,
            "member_too_large",
            format!(
                "{} is {} bytes, the caller allows {limit}",
                member.asset_id(),
                raw.size
            ),
            json!({"archive": member.archive, "member": member.name, "size": raw.size, "limit": limit}),
        ));
    }
    if raw.compressed_size > MAX_COMPRESSED_PROOF_BYTES {
        return Err(unreadable(
            &member.archive,
            "compressed member exceeds the proof read budget",
        ));
    }
    if raw.size != member.size {
        return Err(unreadable(
            &member.archive,
            "member size differs from the selected proof input",
        ));
    }
    let mut digest = Sha256::new();
    archive::transfer(&mut file, &raw, end, |block| {
        output.write_all(block)?;
        digest.update(block);
        Ok(())
    })
    .map_err(|error| match error {
        TransferError::Archive(error) => SourceError::new(
            INPUT,
            "member_corrupt",
            format!("{} is corrupt: {error}", member.asset_id()),
            json!({"archive": member.archive, "member": member.name}),
        ),
        TransferError::Sink(error) => SourceError::new(
            INTERNAL,
            "destination_unwritable",
            error.to_string(),
            json!({"asset_id": member.asset_id()}),
        ),
    })?;
    Ok((raw.size, hex::encode(digest.finalize())))
}

fn lookup(
    file: &mut BufReader<File>,
    directory: Directory,
    member: &Member,
) -> Result<(archive::Member, u64), SourceError> {
    let mut found = None;
    let error = |error| unreadable(&member.archive, error);
    let mut rows = directory.rows(file).map_err(error)?;
    let mut index = 0;
    while let Some(row) = rows.next().map_err(error)? {
        if public_name(row.filename()) == member.name {
            found = Some((index, row));
        }
        index += 1;
    }
    let (chosen_index, chosen) = found.ok_or_else(|| {
        SourceError::new(
            INPUT,
            "member_not_found",
            format!("{} vanished from {}", member.name, member.archive),
            json!({"archive": member.archive, "member": member.name}),
        )
    })?;
    let mut end = directory.start;
    let mut rows = directory.rows(file).map_err(error)?;
    let mut index = 0;
    while let Some(row) = rows.next().map_err(error)? {
        if (row.offset, index) > (chosen.offset, chosen_index) {
            end = end.min(row.offset);
        }
        index += 1;
    }
    Ok((chosen, end))
}

#[must_use]
pub fn model_slug(name: &str) -> String {
    let mut slug = String::new();
    let mut replacing = false;
    for character in name.chars() {
        if character.is_ascii_alphanumeric() || matches!(character, '_' | '-') {
            slug.push(character);
            replacing = false;
        } else if !replacing {
            slug.push('_');
            replacing = true;
        }
        if slug.len() == 48 {
            break;
        }
    }
    if slug.is_empty() {
        "model".to_owned()
    } else {
        slug
    }
}

fn requested(spec: Option<&str>) -> (Option<String>, Option<String>) {
    let Some(spec) = spec.filter(|text| !text.is_empty()) else {
        return (None, None);
    };
    let (archive, name) = spec
        .split_once("::")
        .map_or((None, spec), |(archive, member)| {
            (Some(public_name(archive).to_lowercase()), member)
        });
    (
        archive,
        Some(public_name(name).trim_start_matches('/').to_lowercase()),
    )
}

fn public_name(name: &str) -> String {
    name.replace('\\', "/")
}

fn member_key(member: &Member) -> (u64, &str, &str) {
    (member.size, &member.archive, &member.name)
}

fn open(source: &Path, archive: &str) -> Result<BufReader<File>, SourceError> {
    if archive.contains(['\\', ':'])
        || archive
            .split('/')
            .any(|part| matches!(part, "" | "." | ".."))
    {
        return Err(unreadable(archive, "invalid relative archive path"));
    }
    File::open(source.join(archive))
        .map(BufReader::new)
        .map_err(|error| unreadable(archive, error))
}

fn unreadable(archive: &str, error: impl std::fmt::Display) -> SourceError {
    SourceError::new(
        INPUT,
        "archive_unreadable",
        format!("cannot read archive {archive}: {error}"),
        json!({"archive": archive}),
    )
}
