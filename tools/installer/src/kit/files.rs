use std::collections::{BTreeSet, HashSet};
use std::fs::{self, File, Metadata};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::process::CancelToken;

use super::{Error, MANIFEST, checkpoint};

const CHECKED_TREES: [&str; 2] = ["app/", "runtime/"];
const CHUNK: usize = 64 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct FileEntry {
    pub path: String,
    pub size: u64,
    pub sha256: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Mismatch {
    pub path: String,
    pub expected_size: u64,
    pub actual_size: u64,
    pub expected_sha256: String,
    pub actual_sha256: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Verdict {
    pub mismatches: Vec<Mismatch>,
    pub missing: Vec<String>,
    pub extras: Vec<String>,
    pub digest: String,
}

impl Verdict {
    pub(super) fn refusal(&self, declared: &str) -> Option<Error> {
        let changes: Vec<_> = self
            .mismatches
            .iter()
            .map(|row| row.path.as_str())
            .collect();
        let extras: Vec<_> = self
            .extras
            .iter()
            .map(String::as_str)
            .filter(|path| {
                CHECKED_TREES.iter().any(|prefix| {
                    path.eq_ignore_ascii_case(prefix.trim_end_matches('/'))
                        || path.to_ascii_lowercase().starts_with(*prefix)
                })
            })
            .collect();
        let first = changes
            .first()
            .copied()
            .or_else(|| self.missing.first().map(String::as_str))
            .or_else(|| extras.first().copied());
        if let Some(path) = first {
            let what = if !changes.is_empty() {
                "differs from"
            } else if !self.missing.is_empty() {
                "is listed in but absent from"
            } else {
                "is not listed in"
            };
            return Some(Error::modified(
                format!("{path} {what} {MANIFEST}"),
                json!({
                    "path": path, "mismatches": changes, "missing": self.missing, "extras": extras,
                }),
            ));
        }
        if self.digest != declared {
            return Some(Error::modified(
                format!("the digest of the files differs from the one {MANIFEST} declares"),
                json!({
                    "path": MANIFEST, "mismatches": [MANIFEST], "missing": [], "extras": [],
                }),
            ));
        }
        None
    }
}

#[must_use]
pub fn package_digest(rows: &[FileEntry]) -> String {
    let mut ordered: Vec<_> = rows.iter().collect();
    ordered.sort_unstable_by(|left, right| left.path.cmp(&right.path));
    let mut hash = Sha256::new();
    for row in ordered {
        hash.update(row.path.as_bytes());
        hash.update(b"\t");
        hash.update(row.size.to_string().as_bytes());
        hash.update(b"\t");
        hash.update(row.sha256.as_bytes());
        hash.update(b"\n");
    }
    format!("sha256:{}", hex::encode(hash.finalize()))
}

pub(super) fn read_rows(document: &Value) -> Result<Vec<FileEntry>, Error> {
    let rows = document["files"]
        .as_array()
        .filter(|rows| !rows.is_empty())
        .ok_or_else(|| Error::manifest("files must be a non-empty array"))?;
    let mut seen = HashSet::new();
    rows.iter()
        .map(|value| {
            let row = file_entry(value)?;
            let lower = row.path.to_ascii_lowercase();
            if lower == MANIFEST
                || ["app/", "runtime/python/"]
                    .iter()
                    .any(|prefix| lower.starts_with(*prefix))
                || lower.split('/').any(|name| {
                    matches!(
                        name.rsplit_once('.'),
                        Some((_, "py" | "pyc" | "pyo" | "pyd"))
                    )
                })
                || !seen.insert(lower)
            {
                return Err(Error::manifest(format!(
                    "invalid or repeated native package path {}",
                    row.path
                )));
            }
            Ok(row)
        })
        .collect()
}

pub(super) fn file_entry(value: &Value) -> Result<FileEntry, Error> {
    let path = value["path"].as_str().filter(|path| valid_path(path));
    let size = value["size"].as_u64();
    let sha256 = value["sha256"].as_str().filter(|hash| is_sha(hash));
    if let (Some(path), Some(size), Some(sha256)) = (path, size, sha256) {
        return Ok(FileEntry {
            path: path.to_owned(),
            size,
            sha256: sha256.to_owned(),
        });
    }
    Err(Error::manifest(format!("invalid file row {value}")))
}

fn valid_path(path: &str) -> bool {
    path.split('/').all(|part| {
        !part.is_empty()
            && !part.ends_with(['.', ' '])
            && part.bytes().all(|byte| {
                (32..=126).contains(&byte)
                    && !matches!(byte, b'<' | b'>' | b':' | b'"' | b'\\' | b'|' | b'?' | b'*')
            })
            && !reserved_name(part)
    })
}

fn reserved_name(part: &str) -> bool {
    let stem = part
        .split('.')
        .next()
        .unwrap_or_default()
        .trim_end()
        .to_ascii_lowercase();
    matches!(
        stem.as_str(),
        "con" | "prn" | "aux" | "nul" | "conin$" | "conout$" | "clock$"
    ) || (stem.len() == 4
        && (stem.starts_with("com") || stem.starts_with("lpt"))
        && matches!(stem.as_bytes()[3], b'1'..=b'9'))
}

pub(super) fn is_sha(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}

pub(super) fn verify(
    root: &Path,
    rows: &[FileEntry],
    cancel: &CancelToken,
) -> Result<Verdict, Error> {
    let mut mismatches = Vec::new();
    let mut missing = Vec::new();
    let mut actual = Vec::with_capacity(rows.len());
    let mut buffer = vec![0u8; CHUNK];
    for expected in rows {
        checkpoint(cancel)?;
        let path = root.join(&expected.path);
        let input = match open(root, &expected.path) {
            Ok(file) => file,
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound
                        | io::ErrorKind::NotADirectory
                        | io::ErrorKind::IsADirectory
                ) =>
            {
                missing.push(expected.path.clone());
                continue;
            }
            Err(error) => return Err(Error::inspect(&path, &error)),
        };
        let (size, sha256) = hash(input, &path, &mut buffer, cancel)?;
        if size != expected.size || sha256 != expected.sha256 {
            mismatches.push(Mismatch {
                path: expected.path.clone(),
                expected_size: expected.size,
                actual_size: size,
                expected_sha256: expected.sha256.clone(),
                actual_sha256: sha256.clone(),
            });
        }
        actual.push(FileEntry {
            path: expected.path.clone(),
            size,
            sha256,
        });
    }
    let extras = find_extras(root, rows, cancel)?;
    Ok(Verdict {
        mismatches,
        missing,
        extras,
        digest: package_digest(&actual),
    })
}

fn hash(
    mut source: File,
    path: &Path,
    buffer: &mut [u8],
    cancel: &CancelToken,
) -> Result<(u64, String), Error> {
    let mut bytes = 0u64;
    let mut hash = Sha256::new();
    loop {
        checkpoint(cancel)?;
        let read = match source.read(buffer) {
            Ok(0) => break,
            Ok(read) => read,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(Error::inspect(path, &error)),
        };
        hash.update(&buffer[..read]);
        let count =
            u64::try_from(read).map_err(|error| Error::inspect(path, &io::Error::other(error)))?;
        bytes += count;
    }
    Ok((bytes, hex::encode(hash.finalize())))
}

pub(super) fn open(root: &Path, relative: &str) -> io::Result<File> {
    let mut path = root.to_path_buf();
    let base = fs::symlink_metadata(&path)?;
    if is_reparse(&base) || !base.is_dir() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "package root is not an ordinary directory",
        ));
    }
    for part in relative.split('/') {
        path.push(part);
        let metadata = fs::symlink_metadata(&path)?;
        if is_reparse(&metadata) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "package path is a reparse point",
            ));
        }
    }
    if !fs::symlink_metadata(&path)?.is_file() {
        return Err(io::Error::from(io::ErrorKind::IsADirectory));
    }
    #[cfg(windows)]
    {
        crate::process::winfs::open_deny_write(&path)
    }
    #[cfg(not(windows))]
    {
        File::open(path)
    }
}

fn find_extras(
    root: &Path,
    rows: &[FileEntry],
    cancel: &CancelToken,
) -> Result<Vec<String>, Error> {
    let listed: HashSet<_> = rows.iter().map(|row| row.path.as_str()).collect();
    let mut extras = BTreeSet::new();
    let mut pending = vec![(root.to_path_buf(), String::new())];
    while let Some((directory, prefix)) = pending.pop() {
        checkpoint(cancel)?;
        scan_directory(&directory, &prefix, &listed, &mut pending, &mut extras)?;
    }
    Ok(extras.into_iter().collect())
}

fn scan_directory(
    directory: &Path,
    prefix: &str,
    listed: &HashSet<&str>,
    pending: &mut Vec<(PathBuf, String)>,
    extras: &mut BTreeSet<String>,
) -> Result<(), Error> {
    for entry in fs::read_dir(directory).map_err(|error| Error::inspect(directory, &error))? {
        let entry = entry.map_err(|error| Error::inspect(directory, &error))?;
        let path = entry.path();
        let base = entry.file_name();
        let name = base.to_string_lossy();
        let relative = if prefix.is_empty() {
            name.into_owned()
        } else {
            format!("{prefix}/{name}")
        };
        let attributes =
            fs::symlink_metadata(&path).map_err(|error| Error::inspect(&path, &error))?;
        if attributes.is_dir() && !is_reparse(&attributes) {
            pending.push((path, relative));
        } else if relative != MANIFEST && !listed.contains(relative.as_str()) {
            extras.insert(relative);
        }
    }
    Ok(())
}

fn is_reparse(metadata: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        metadata.file_attributes() & 0x400 != 0
    }
    #[cfg(not(windows))]
    {
        metadata.file_type().is_symlink()
    }
}
