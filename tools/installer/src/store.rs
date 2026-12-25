mod artifacts;
pub(crate) mod fs_ops;
mod generation;
mod objects;
mod registration;
mod run;
mod verify;

use std::fs::{self, File};
use std::io;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

use serde::Serialize;
use serde_json::{Value, json};
use thiserror::Error;

use crate::records::{RecordError, selection};

pub use artifacts::{CachedArtifact, Lookup, PublishedArtifact};
pub use generation::StagedGeneration;
pub use objects::StoredObject;
pub use registration::{RegistrationInput, build_registration, installed_path, registration_bytes};
pub use run::RunDirectory;
pub use verify::{Finding, VerificationReport};

pub const MAX_RECORD_BYTES: u64 = 16 * 1024 * 1024;
pub const GENERATION_DIR_CHARS: usize = 16;
pub const STORE_ROOT_MAX_CHARS: usize = 96;
pub const DEFAULT_RUN_ID_CHARS: usize = 16;
const IMPORT_DEEPEST_PATH_CHARS: usize = 152;
const REGISTRATION: &str = "registration.json";
const README: &str = concat!(
    "This folder holds the game content of the Smokin' Guns Godot port.\n\n",
    "The content setup built it from your own copy of Smokin' Guns 1.1. The game reads it from here every time it starts.\n\n",
    "This folder can be deleted while the game is not running. You then have to set the content up again before the game can start.\n\n",
    "The files in here must not be edited, moved or added to. A changed file is refused when the game starts.\n",
);

#[derive(Debug, Error, Serialize)]
#[error("{message}")]
pub struct Error {
    pub exit_code: u8,
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fault {
    AfterLock,
    AfterObjectPublish,
    AfterArtifactPublish,
    BeforeGenerationPublish,
    AfterGenerationPublish,
    AfterPreviousWrite,
    AfterActiveWrite,
}

#[derive(Default)]
pub struct Hooks {
    pub checkpoint: Option<Arc<Checkpoint>>,
    pub fault: Option<Arc<FaultHook>>,
}

pub type Checkpoint = dyn Fn() -> Result<(), Error> + Send + Sync;
pub type FaultHook = dyn Fn(Fault) -> io::Result<()> + Send + Sync;

pub struct Store {
    root: PathBuf,
    active: PathBuf,
    previous: PathBuf,
    hooks: Hooks,
}

pub struct LockedStore<'a> {
    store: &'a Store,
    _lock: File,
    _root: Vec<crate::directories::Directory>,
}

impl Store {
    pub fn new(root: impl AsRef<Path>) -> Result<Self, Error> {
        let root = root.as_ref();
        let root = std::path::absolute(root)
            .map_err(|error| Error::io(8, "store_path_invalid", root, &error))?;
        Ok(Self {
            active: root.join("active.json"),
            previous: root.join("previous.json"),
            root,
            hooks: Hooks::default(),
        })
    }

    #[must_use]
    pub fn with_hooks(mut self, hooks: Hooks) -> Self {
        self.hooks = hooks;
        self
    }

    #[must_use]
    pub fn root(&self) -> &Path {
        &self.root
    }

    #[must_use]
    pub fn objects_dir(&self) -> PathBuf {
        self.root.join("objects").join("sha256")
    }

    #[must_use]
    pub fn artifacts_dir(&self) -> PathBuf {
        self.root.join("artifacts")
    }

    #[must_use]
    pub fn staging_dir(&self) -> PathBuf {
        self.root.join("staging")
    }

    #[must_use]
    pub fn generations_dir(&self) -> PathBuf {
        self.root.join("generations")
    }

    #[must_use]
    pub fn leases_dir(&self) -> PathBuf {
        self.root.join("leases")
    }

    #[must_use]
    pub fn quarantine_dir(&self) -> PathBuf {
        self.root.join("quarantine")
    }

    #[must_use]
    pub fn reports_dir(&self) -> PathBuf {
        self.root.join("reports")
    }

    #[must_use]
    pub fn checked_dir(&self) -> PathBuf {
        self.root.join("checked")
    }

    #[must_use]
    pub fn selection_path(&self, slot: selection::Slot) -> &Path {
        match slot {
            selection::Slot::Active => &self.active,
            selection::Slot::Previous => &self.previous,
        }
    }

    #[must_use]
    pub fn exists(&self) -> bool {
        self.root.is_dir()
    }

    pub fn require_exists(&self) -> Result<(), Error> {
        if !self.exists() {
            return Err(Error::at(
                3,
                "store_missing",
                &self.root,
                format!("no content store at {}", self.root.display()),
            ));
        }
        crate::directories::pin_absolute(&self.root, false)
            .map(|_| ())
            .map_err(|_| unsafe_path(&self.root))
    }

    pub fn require_import_path(&self, run_id: &str) -> Result<(), Error> {
        require_run_id(run_id)?;
        if cfg!(target_os = "linux") {
            return Ok(());
        }
        let root = self.root.to_string_lossy();
        let length = root.chars().count();
        let run_id_chars = run_id.len();
        let shrink = run_id_chars.saturating_sub(DEFAULT_RUN_ID_CHARS);
        let limit = STORE_ROOT_MAX_CHARS - shrink;
        if length <= limit {
            return Ok(());
        }
        let reason = if shrink == 0 {
            String::new()
        } else {
            format!(
                " (the limit is {STORE_ROOT_MAX_CHARS} for a run id of {DEFAULT_RUN_ID_CHARS} characters, and the run id {run_id:?} has {run_id_chars}: use a shorter --run-id or a shorter store path)"
            )
        };
        let deepest = IMPORT_DEEPEST_PATH_CHARS + shrink;
        Err(Error::new(
            3,
            "store_path_too_long",
            format!(
                "the store path {root} is {length} characters long, over the {limit} an import allows{reason} (the import writes paths up to {deepest} characters below the store root, and Windows refuses a path over 259); choose a shorter store path, for example one directly under your user folder"
            ),
            json!({"path": root, "length": length, "limit": limit, "run_id_chars": run_id_chars}),
        ))
    }

    pub fn lock(&self) -> Result<LockedStore<'_>, Error> {
        let root = crate::directories::pin_absolute(&self.root, true)
            .map_err(|error| Error::io(8, "store_lock_failed", &self.root, &error))?;
        let path = self.root.join("store.lock");
        self.guard(&path)?;
        let guard = fs_ops::open_lock(&path).map_err(|error| {
            if fs_ops::lock_conflict(&error) {
                Error::at(
                    6,
                    "store_busy",
                    &path,
                    format!("another process holds the store lock at {}", path.display()),
                )
            } else {
                Error::io(8, "store_lock_failed", &path, &error)
            }
        })?;
        self.fault(Fault::AfterLock, "store_io_failed", &path)?;
        Ok(LockedStore {
            store: self,
            _lock: guard,
            _root: root,
        })
    }

    pub fn generation_path(&self, generation_id: &str) -> Result<PathBuf, Error> {
        Ok(self
            .generations_dir()
            .join(generation_dir_name(generation_id)?))
    }

    pub fn lease_path(&self, generation_id: &str) -> Result<PathBuf, Error> {
        check_hex64(generation_id, "generation_id")?;
        Ok(self.leases_dir().join(format!("{generation_id}.lock")))
    }

    pub fn object_path(&self, digest: &str) -> Result<PathBuf, Error> {
        check_hex64(digest, "sha256")?;
        Ok(self.objects_dir().join(digest))
    }

    fn directory(&self, path: &Path) -> Result<Vec<crate::directories::Directory>, Error> {
        crate::directories::pin_to(&self.root, path, true)
            .map_err(|error| Error::io(6, "store_io_failed", path, &error))
    }

    fn guard(&self, path: &Path) -> Result<(), Error> {
        let relative = path
            .strip_prefix(&self.root)
            .map_err(|_| unsafe_path(path))?;
        let mut here = self.root.clone();
        for part in relative.components() {
            let Component::Normal(name) = part else {
                return Err(unsafe_path(path));
            };
            guard_name(&here)?;
            here.push(name);
        }
        guard_name(&here)
    }

    fn checkpoint(&self) -> Result<(), Error> {
        self.hooks
            .checkpoint
            .as_ref()
            .map_or(Ok(()), |check| check())
    }

    fn fault(&self, point: Fault, reason: &'static str, path: &Path) -> Result<(), Error> {
        self.hooks.fault.as_ref().map_or(Ok(()), |hook| {
            hook(point).map_err(|error| Error::io(6, reason, path, &error))
        })
    }
}

impl LockedStore<'_> {
    #[must_use]
    pub fn store(&self) -> &Store {
        self.store
    }

    pub fn ensure_layout(&self) -> Result<(), Error> {
        let store = self.store;
        for directory in [
            store.objects_dir(),
            store.artifacts_dir(),
            store.staging_dir(),
            store.quarantine_dir(),
            store.leases_dir(),
            store.generations_dir(),
            store.reports_dir(),
        ] {
            store.directory(&directory)?;
        }
        for (name, data) in [
            (".gdignore", b"".as_slice()),
            ("README.txt", README.as_bytes()),
        ] {
            let path = store.root.join(name);
            store.guard(&path)?;
            fs_ops::write_if_absent(&path, data)
                .map_err(|error| Error::io(6, "store_io_failed", &path, &error))?;
        }
        Ok(())
    }
}

pub fn check_hex64(value: &str, what: &str) -> Result<(), Error> {
    if value.len() != 64
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    {
        return Err(Error::new(
            8,
            "invalid_identifier",
            format!("{what} is not 64 lowercase hex digits: {value:?}"),
            json!({"what": what}),
        ));
    }
    Ok(())
}

pub fn generation_dir_name(generation_id: &str) -> Result<&str, Error> {
    check_hex64(generation_id, "generation_id")?;
    Ok(&generation_id[..GENERATION_DIR_CHARS])
}

fn require_run_id(run_id: &str) -> Result<(), Error> {
    let mut bytes = run_id.bytes();
    if run_id.len() > 64
        || !bytes
            .next()
            .is_some_and(|byte| byte.is_ascii_alphanumeric())
        || !bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
    {
        return Err(Error::new(
            2,
            "invalid_run_id",
            format!("run id {run_id:?} is not a short token of letters, digits, '_' and '-'"),
            json!({}),
        ));
    }
    Ok(())
}

fn guard_name(path: &Path) -> Result<(), Error> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if fs_ops::is_reparse(&metadata) => Err(unsafe_path(path)),
        Ok(_) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(Error::io(6, "store_io_failed", path, &error)),
    }
}

fn unsafe_path(path: &Path) -> Error {
    Error::at(
        5,
        "store_path_unsafe",
        path,
        format!("{} is not a regular name inside the store", path.display()),
    )
}

impl Error {
    #[must_use]
    pub fn new(exit_code: u8, reason: &'static str, message: String, details: Value) -> Self {
        Self {
            exit_code,
            reason,
            message,
            details,
        }
    }

    fn at(exit_code: u8, reason: &'static str, path: &Path, message: String) -> Self {
        Self::new(
            exit_code,
            reason,
            message,
            json!({"path": path.to_string_lossy()}),
        )
    }

    fn io(exit_code: u8, reason: &'static str, path: &Path, error: &io::Error) -> Self {
        Self::new(
            exit_code,
            reason,
            format!("{}: {error}", path.display()),
            json!({"path": path.to_string_lossy(), "winerror": error.raw_os_error()}),
        )
    }

    fn invalid(exit_code: u8, reason: &'static str, what: &str, error: &RecordError) -> Self {
        Self::new(
            exit_code,
            reason,
            format!("{what}: {error}"),
            json!({"record_reason": error.reason, "record_path": error.path}),
        )
    }
}
