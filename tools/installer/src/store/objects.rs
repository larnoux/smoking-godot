use std::io;
use std::path::Path;
use std::time::Duration;

use serde::Serialize;

use crate::records::selection::Retry;

use super::{Error, Fault, LockedStore, Store, fs_ops};

const OBJECT_RETRY: Retry = Retry {
    retries: 100,
    delay: Duration::from_millis(10),
};
const REOPEN_OBJECT: Retry = Retry {
    retries: 500,
    delay: Duration::from_millis(10),
};

#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct StoredObject {
    pub size: u64,
    pub sha256: String,
    pub published: bool,
    pub replaced: bool,
}

impl Store {
    pub fn has_object(&self, digest: &str) -> Result<bool, Error> {
        self.require_exists()?;
        let path = self.object_path(digest)?;
        self.guard(&path)?;
        Ok(path.is_file())
    }

    pub fn verify_object(&self, digest: &str) -> Result<bool, Error> {
        self.require_exists()?;
        let path = self.object_path(digest)?;
        self.guard(&path)?;
        match fs_ops::hash_file(&path) {
            Ok((_, found)) => Ok(found == digest),
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound
                        | io::ErrorKind::NotADirectory
                        | io::ErrorKind::IsADirectory
                        | io::ErrorKind::PermissionDenied
                ) =>
            {
                Ok(false)
            }
            Err(error) => Err(Error::io(5, "cache_object_corrupt", &path, &error)),
        }
    }
}

impl LockedStore<'_> {
    pub fn put_file(&self, source: &Path) -> Result<StoredObject, Error> {
        let object = self.store_file(source, None)?;
        if object.published {
            let path = self.store.object_path(&object.sha256)?;
            self.store
                .fault(Fault::AfterObjectPublish, "artifact_publish_failed", &path)?;
        }
        Ok(object)
    }

    pub(super) fn store_file(
        &self,
        source: &Path,
        expected: Option<super::artifacts::FileRecord<'_>>,
    ) -> Result<StoredObject, Error> {
        self.store.checkpoint()?;
        let directory = self.store.objects_dir();
        let _objects = self.store.directory(&directory)?;
        let (mut temporary, output) = fs_ops::Temporary::create(&directory, ".tmp-", "")
            .map_err(|error| Error::io(6, "artifact_publish_failed", &directory, &error))?;
        let (size, digest) = match fs_ops::copy_hashed(source, output) {
            Ok(identity) => identity,
            Err(error) if error.kind() == io::ErrorKind::NotFound && !source.exists() => {
                return Err(Error::at(
                    3,
                    "object_source_missing",
                    source,
                    format!("cannot read {} to store it", source.display()),
                ));
            }
            Err(error) => return Err(Error::io(6, "artifact_publish_failed", source, &error)),
        };
        if let Some(output) = expected {
            super::artifacts::check_staged_bytes(output, size, &digest)?;
        }
        let target = self.store.object_path(&digest)?;
        self.store.guard(&target)?;
        fs_ops::seal(&temporary.path)
            .map_err(|error| Error::io(6, "artifact_publish_failed", &temporary.path, &error))?;
        let replaced = match fs_ops::rename_noreplace(&temporary.path, &target, OBJECT_RETRY) {
            Ok(()) => false,
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                self.store.guard(&target)?;
                let (actual_size, actual_digest) =
                    fs_ops::retry_io(REOPEN_OBJECT, || fs_ops::hash_file(&target))
                        .map_err(|error| Error::io(5, "cache_object_corrupt", &target, &error))?;
                if actual_size == size && actual_digest == digest {
                    return Ok(StoredObject {
                        size,
                        sha256: digest,
                        published: false,
                        replaced: false,
                    });
                }
                fs_ops::replace_object(&temporary.path, &target)
                    .map_err(|error| Error::io(6, "artifact_publish_failed", &target, &error))?;
                true
            }
            Err(error) => return Err(Error::io(6, "artifact_publish_failed", &target, &error)),
        };
        temporary.transferred();
        Ok(StoredObject {
            size,
            sha256: digest,
            published: true,
            replaced,
        })
    }
}
