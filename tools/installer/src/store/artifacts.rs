use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::canonical;
use crate::records::{self, selection::Retry};

use super::{Error, Fault, LockedStore, MAX_RECORD_BYTES, Store, check_hex64, fs_ops};

#[derive(Clone, Debug)]
pub struct CachedArtifact {
    record: Value,
}

#[derive(Debug)]
pub enum Lookup {
    Hit(CachedArtifact),
    Miss(&'static str),
}

#[derive(Debug)]
pub struct PublishedArtifact {
    pub artifact: CachedArtifact,
    pub objects_replaced: usize,
}

#[derive(Clone, Copy)]
pub(super) struct FileRecord<'a> {
    pub(super) path: &'a str,
    pub(super) kind: &'a str,
    pub(super) size: u64,
    pub(super) sha256: &'a str,
}

impl CachedArtifact {
    pub fn from_record(record: Value) -> Result<Self, Error> {
        records::validate("artifact", &record).map_err(|error| {
            Error::invalid(
                8,
                "artifact_record_invalid",
                "artifact record refused",
                &error,
            )
        })?;
        check_build_key(&record, 8, "artifact_record_invalid", None)?;
        Ok(Self { record })
    }

    #[must_use]
    pub fn record(&self) -> &Value {
        &self.record
    }

    fn build_key(&self) -> &str {
        text(&self.record["build_key"])
    }
}

impl Store {
    pub fn artifact_path(&self, build_key: &str) -> Result<PathBuf, Error> {
        check_hex64(build_key, "build_key")?;
        Ok(self.artifacts_dir().join(format!("{build_key}.json")))
    }

    pub fn lookup_artifact(&self, build_key: &str) -> Result<Lookup, Error> {
        if !self.exists() {
            return Ok(Lookup::Miss("no_artifact"));
        }
        let Some(artifact) = self.read_artifact(build_key)? else {
            return Ok(Lookup::Miss("no_artifact"));
        };
        if self.outputs_missing(&artifact)? {
            return Ok(Lookup::Miss("cache_output_missing"));
        }
        Ok(Lookup::Hit(artifact))
    }

    pub fn open_outputs(
        &self,
        artifact: &CachedArtifact,
    ) -> Result<BTreeMap<String, PathBuf>, Error> {
        self.require_exists()?;
        let mut found = BTreeMap::new();
        for output in file_rows(&artifact.record["outputs"]) {
            let path = self.object_path(output.sha256)?;
            self.guard(&path)?;
            let info = fs::metadata(&path)
                .map_err(|error| Error::io(5, "cache_output_missing", &path, &error))?;
            if info.len() != output.size {
                return Err(Error::new(
                    5,
                    "cache_object_corrupt",
                    format!(
                        "object {} has {} bytes, the record says {}",
                        path.display(),
                        info.len(),
                        output.size
                    ),
                    json!({"path": path.to_string_lossy(), "output": output.path}),
                ));
            }
            found.insert(output.path.to_owned(), path);
        }
        Ok(found)
    }

    pub(crate) fn read_artifact(&self, build_key: &str) -> Result<Option<CachedArtifact>, Error> {
        let path = self.artifact_path(build_key)?;
        self.guard(&path)?;
        let data = match fs_ops::read_retrying(&path, Retry::default(), MAX_RECORD_BYTES) {
            Ok(data) => data,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(Error::io(5, "cache_record_corrupt", &path, &error)),
        };
        let document = canonical::parse_document(&data).map_err(|error| {
            Error::at(
                5,
                "cache_record_corrupt",
                &path,
                format!(
                    "artifact record {} is not valid JSON: {error}",
                    path.display()
                ),
            )
        })?;
        records::validate("artifact", &document).map_err(|error| Error::new(
            5, "cache_record_corrupt", format!("artifact record {} fails validation: {error}", path.display()),
            json!({"path": path.to_string_lossy(), "record_reason": error.reason, "record_path": error.path}),
        ))?;
        let artifact = CachedArtifact { record: document };
        if artifact.build_key() != build_key {
            return Err(Error::new(
                5,
                "cache_record_corrupt",
                format!(
                    "artifact record {} declares build key {}, not {build_key}",
                    path.display(),
                    artifact.build_key()
                ),
                json!({"path": path.to_string_lossy(), "declared": artifact.build_key()}),
            ));
        }
        check_build_key(&artifact.record, 5, "cache_record_corrupt", Some(&path))?;
        Ok(Some(artifact))
    }

    fn outputs_missing(&self, artifact: &CachedArtifact) -> Result<bool, Error> {
        let mut checked = HashMap::new();
        let mut missing = false;
        for output in file_rows(&artifact.record["outputs"]) {
            self.checkpoint()?;
            let intact = match checked.entry((output.sha256, output.size)) {
                std::collections::hash_map::Entry::Occupied(entry) => *entry.get(),
                std::collections::hash_map::Entry::Vacant(entry) => {
                    *entry.insert(self.object_intact(output)?)
                }
            };
            missing |= !intact;
        }
        Ok(missing)
    }

    fn object_intact(&self, output: FileRecord<'_>) -> Result<bool, Error> {
        let path = self.object_path(output.sha256)?;
        self.guard(&path)?;
        let metadata = match fs::metadata(&path) {
            Ok(metadata) => metadata,
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
                ) =>
            {
                return Ok(false);
            }
            Err(error) => return Err(Error::io(5, "cache_object_corrupt", &path, &error)),
        };
        if metadata.len() != output.size {
            return Ok(false);
        }
        match fs_ops::hash_file(&path) {
            Ok((_, sha256)) => Ok(sha256 == output.sha256),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
            Err(error) => Err(Error::io(5, "cache_object_corrupt", &path, &error)),
        }
    }
}

fn check_build_key(
    record: &Value,
    code: u8,
    reason: &'static str,
    path: Option<&Path>,
) -> Result<(), Error> {
    let expected = records::keys::recompute_build_key(record).map_err(|error| {
        Error::new(
            code,
            reason,
            format!("could not recompute artifact build key: {error}"),
            json!({"path": path.map(Path::to_string_lossy)}),
        )
    })?;
    let declared = text(&record["build_key"]);
    if declared != expected {
        return Err(Error::new(
            code,
            reason,
            format!("artifact build key is {declared}, but it recomputes to {expected}"),
            json!({"path": path.map(Path::to_string_lossy), "declared": declared, "expected": expected}),
        ));
    }
    Ok(())
}

impl LockedStore<'_> {
    pub fn publish_artifact(
        &self,
        record: Value,
        staged: &BTreeMap<String, PathBuf>,
    ) -> Result<PublishedArtifact, Error> {
        let artifact = CachedArtifact::from_record(record)?;
        let store = self.store;
        let key = artifact.build_key();
        let path = store.artifact_path(key)?;
        let _artifacts = store.directory(&store.artifacts_dir())?;
        store.guard(&path)?;
        check_staged_set(&artifact, staged)?;
        if let Some(existing) = store.read_artifact(key)?
            && !store.outputs_missing(&existing)?
        {
            if !same_artifact(&existing.record, &artifact.record) {
                return Err(Error::new(
                    5,
                    "nondeterminism_conflict",
                    format!(
                        "build key {key} already has an intact artifact with a different record; the record was not changed"
                    ),
                    json!({"build_key": key, "path": path.to_string_lossy()}),
                ));
            }
            for output in file_rows(&artifact.record["outputs"]) {
                store.checkpoint()?;
                let (size, digest) = fs_ops::hash_file(&staged[output.path]).map_err(|error| {
                    Error::io(6, "artifact_publish_failed", &staged[output.path], &error)
                })?;
                check_staged_bytes(output, size, &digest)?;
            }
            return Ok(PublishedArtifact {
                artifact: existing,
                objects_replaced: 0,
            });
        }
        let mut replaced = 0;
        for output in file_rows(&artifact.record["outputs"]) {
            let stored = self.store_file(&staged[output.path], Some(output))?;
            if stored.published {
                let target = store.object_path(&stored.sha256)?;
                store.fault(
                    Fault::AfterObjectPublish,
                    "artifact_publish_failed",
                    &target,
                )?;
            }
            replaced += usize::from(stored.replaced);
        }
        store.checkpoint()?;
        let mut data = canonical::canonical_bytes(&artifact.record).map_err(|error| {
            Error::new(
                8,
                "artifact_record_invalid",
                format!("artifact record refused: {error}"),
                json!({"record_reason": error.reason, "record_path": error.path}),
            )
        })?;
        data.push(b'\n');
        fs_ops::write_replacing(&path, &data, Retry::default())
            .map_err(|error| Error::io(6, "artifact_publish_failed", &path, &error))?;
        store.fault(
            Fault::AfterArtifactPublish,
            "artifact_publish_failed",
            &path,
        )?;
        Ok(PublishedArtifact {
            artifact,
            objects_replaced: replaced,
        })
    }
}

fn check_staged_set(
    artifact: &CachedArtifact,
    staged: &BTreeMap<String, PathBuf>,
) -> Result<(), Error> {
    let declared: BTreeSet<_> = file_rows(&artifact.record["outputs"])
        .map(|output| output.path)
        .collect();
    let supplied: BTreeSet<_> = staged.keys().map(String::as_str).collect();
    if supplied != declared {
        return Err(Error::new(
            8,
            "staged_outputs_mismatch",
            "the staged files are not the record's outputs".to_owned(),
            json!({"unlisted": supplied.difference(&declared).collect::<Vec<_>>(), "absent": declared.difference(&supplied).collect::<Vec<_>>()}),
        ));
    }
    Ok(())
}

fn same_artifact(old: &Value, new: &Value) -> bool {
    old.as_object()
        .zip(new.as_object())
        .is_some_and(|(old, new)| {
            old.len() == new.len()
                && old
                    .iter()
                    .all(|(key, value)| key == "metrics" || new.get(key) == Some(value))
        })
}

pub(super) fn check_staged_bytes(
    output: FileRecord<'_>,
    size: u64,
    sha256: &str,
) -> Result<(), Error> {
    if (size, sha256) != (output.size, output.sha256) {
        return Err(Error::new(
            8,
            "staged_output_mismatch",
            format!(
                "staged output {} has {size} bytes and sha256 {sha256}, the record says {} and {}",
                output.path, output.size, output.sha256
            ),
            json!({"output": output.path}),
        ));
    }
    Ok(())
}

pub(super) fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

pub(super) fn file_rows(value: &Value) -> impl Iterator<Item = FileRecord<'_>> {
    value
        .as_array()
        .into_iter()
        .flatten()
        .map(|entry| FileRecord {
            path: text(&entry["path"]),
            kind: text(&entry["kind"]),
            size: entry["size"].as_u64().unwrap_or_default(),
            sha256: text(&entry["sha256"]),
        })
}
