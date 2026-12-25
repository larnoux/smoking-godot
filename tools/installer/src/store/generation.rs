use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Value, json};

use crate::canonical;
use crate::records::{self, selection::Retry};

use super::artifacts::{FileRecord, file_rows, text};
use super::registration::{
    RegistrationInput, build_registration, installed_path, registration_bytes,
    validate_registration,
};
use super::{
    CachedArtifact, Error, Fault, LockedStore, MAX_RECORD_BYTES, REGISTRATION, fs_ops,
    require_run_id,
};

const GENERATION_RETRY: Retry = Retry {
    retries: 600,
    delay: Duration::from_millis(50),
};
const MAX_PATH_CHARS: usize = 259;

#[derive(Debug)]
pub struct StagedGeneration {
    path: PathBuf,
    run_id: String,
    record: Value,
    generation_id: String,
    registration_sha256: String,
    pub files_linked: usize,
    pub files_copied: usize,
}

impl StagedGeneration {
    #[must_use]
    pub fn record(&self) -> &Value {
        &self.record
    }
    #[must_use]
    pub fn generation_id(&self) -> &str {
        &self.generation_id
    }
    #[must_use]
    pub fn registration_sha256(&self) -> &str {
        &self.registration_sha256
    }
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    #[must_use]
    pub fn run_id(&self) -> &str {
        &self.run_id
    }
}

impl LockedStore<'_> {
    pub fn assemble_generation(
        &self,
        run_id: &str,
        artifacts: &[CachedArtifact],
        input: RegistrationInput<'_>,
    ) -> Result<StagedGeneration, Error> {
        require_run_id(run_id)?;
        self.assemble_registered(run_id, artifacts, build_registration(artifacts, input)?)
    }

    pub fn assemble_registered(
        &self,
        run_id: &str,
        artifacts: &[CachedArtifact],
        record: Value,
    ) -> Result<StagedGeneration, Error> {
        require_run_id(run_id)?;
        validate_registration(&record)?;
        self.store.checkpoint()?;
        let generation_id = text(&record["generation_id"]).to_owned();
        let run = self.store.staging_dir().join(run_id);
        let staging = run.join("g");
        let published = self.store.generation_path(&generation_id)?;
        self.store.guard(&staging)?;
        check_path_lengths(&record, &staging, &published)?;
        let sources = self.generation_sources(artifacts)?;
        let _run = self.store.directory(&run)?;
        match fs::create_dir(&staging) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                return Err(Error::at(
                    8,
                    "staging_exists",
                    &staging,
                    format!(
                        "{} already exists; a run id is used once",
                        staging.display()
                    ),
                ));
            }
            Err(error) => return Err(stage_error(&staging, &error)),
        }
        let materialized = self.materialize(&run, &staging, &record, &sources);
        let (files_linked, files_copied, registration_sha256) = match materialized {
            Ok(counts) => counts,
            Err(error) => {
                let _cleanup = fs_ops::remove_owned_dir(&run, &staging);
                return Err(error);
            }
        };
        Ok(StagedGeneration {
            path: staging,
            run_id: run_id.to_owned(),
            record,
            generation_id,
            registration_sha256,
            files_linked,
            files_copied,
        })
    }

    fn generation_sources(
        &self,
        artifacts: &[CachedArtifact],
    ) -> Result<BTreeMap<String, PathBuf>, Error> {
        let mut sources = BTreeMap::new();
        for artifact in artifacts {
            let record = artifact.record();
            let module = text(&record["module_id"]);
            let node = text(&record["node_id"]);
            for (output, source) in self.store.open_outputs(artifact)? {
                sources.insert(installed_path(module, node, &output), source);
            }
        }
        Ok(sources)
    }

    fn materialize(
        &self,
        run: &Path,
        staging: &Path,
        record: &Value,
        sources: &BTreeMap<String, PathBuf>,
    ) -> Result<(usize, usize, String), Error> {
        let _objects = self.store.directory(&self.store.objects_dir())?;
        let _staging = self.store.directory(staging)?;
        let linking = fs_ops::can_safe_link(run);
        let mut linked = 0;
        let mut copied = 0;
        for entry in file_rows(&record["files"]) {
            self.store.checkpoint()?;
            let source = sources.get(entry.path).ok_or_else(|| {
                Error::new(
                    8,
                    "staged_output_missing",
                    format!("{} has no object from the selected artifacts", entry.path),
                    json!({"path": entry.path}),
                )
            })?;
            let destination = staging.join(entry.path);
            self.store.guard(&destination)?;
            let _parents = self.store.directory(destination.parent().ok_or_else(|| {
                Error::at(
                    8,
                    "generation_stage_failed",
                    &destination,
                    "installed output has no parent".to_owned(),
                )
            })?)?;
            self.store.guard(source)?;
            fs_ops::seal(source).map_err(|error| stage_error(source, &error))?;
            if stage_file(entry, source, &destination, linking)? {
                linked += 1;
            } else {
                copied += 1;
            }
        }
        self.store.checkpoint()?;
        let data = registration_bytes(record)?;
        let path = staging.join(REGISTRATION);
        fs_ops::write_new(&path, &data).map_err(|error| stage_error(&path, &error))?;
        Ok((linked, copied, canonical::sha256_bytes(&data)))
    }

    pub fn publish_generation(&self, staged: &StagedGeneration) -> Result<String, Error> {
        self.publish_generation_retry(staged, GENERATION_RETRY)
    }

    pub fn publish_generation_retry(
        &self,
        staged: &StagedGeneration,
        retry: Retry,
    ) -> Result<String, Error> {
        let id = &staged.generation_id;
        let target = self.store.generation_path(id)?;
        let parent = self.store.staging_dir().join(&staged.run_id);
        if staged.path != parent.join("g") {
            return Err(Error::at(
                8,
                "staged_generation_missing",
                &staged.path,
                "the stage belongs to a different store".to_owned(),
            ));
        }
        self.store.checkpoint()?;
        self.store.guard(&staged.path.join(REGISTRATION))?;
        let _parent = crate::directories::pin_to(self.store.root(), &parent, false)
            .map_err(|error| publish_error(&parent, &error))?;
        let registration = staged.path.join(REGISTRATION);
        let bytes = match fs_ops::read_retrying(&registration, Retry::default(), MAX_RECORD_BYTES) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Err(Error::at(
                    8,
                    "staged_generation_missing",
                    &staged.path,
                    format!("{} has no registration.json", staged.path.display()),
                ));
            }
            Err(error) => return Err(publish_error(&registration, &error)),
        };
        if canonical::sha256_bytes(&bytes) != staged.registration_sha256 {
            return Err(Error::at(
                8,
                "staged_generation_corrupt",
                &staged.path,
                format!("{} changed since it was staged", registration.display()),
            ));
        }
        let _generations = self.store.directory(&self.store.generations_dir())?;
        self.ensure_lease(id)?;
        self.store.fault(
            Fault::BeforeGenerationPublish,
            "generation_publish_failed",
            &target,
        )?;
        match fs_ops::rename_noreplace(&staged.path, &target, retry) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                self.adopt_existing(id, &target, &bytes)?;
                fs_ops::remove_owned_dir(&parent, &staged.path)
                    .map_err(|error| publish_error(&staged.path, &error))?;
            }
            Err(error) => return Err(publish_error(&target, &error)),
        }
        self.store.fault(
            Fault::AfterGenerationPublish,
            "generation_publish_failed",
            &target,
        )?;
        Ok(id.clone())
    }

    pub fn reuse_published(&self, record: &Value) -> Result<Option<String>, Error> {
        validate_registration(record)?;
        self.store.checkpoint()?;
        let generation_id = text(&record["generation_id"]);
        let directory = self.store.generations_dir();
        self.store.guard(&directory)?;
        let target = self.store.generation_path(generation_id)?;
        match fs::symlink_metadata(&target) {
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(publish_error(&target, &error)),
        }
        let bytes = registration_bytes(record)?;
        self.adopt_existing(generation_id, &target, &bytes)?;
        Ok(Some(canonical::sha256_bytes(&bytes)))
    }

    pub fn ensure_lease(&self, id: &str) -> Result<PathBuf, Error> {
        let path = self.store.lease_path(id)?;
        self.store.guard(&path)?;
        let _leases = self.store.directory(&self.store.leases_dir())?;
        fs_ops::write_if_absent(&path, &[]).map_err(|error| publish_error(&path, &error))?;
        if !path.is_file() {
            return Err(Error::at(
                6,
                "generation_publish_failed",
                &path,
                format!("{} is not a lease file", path.display()),
            ));
        }
        Ok(path)
    }

    fn adopt_existing(&self, id: &str, target: &Path, expected: &[u8]) -> Result<(), Error> {
        let path = target.join(REGISTRATION);
        let damaged = || {
            Error::new(
                5,
                "generation_corrupt_repair_unavailable",
                format!(
                    "generation {id} already exists and is damaged; V1 does not repair a published generation (path {})",
                    target.display()
                ),
                json!({"path": target.to_string_lossy(), "generation_id": id}),
            )
        };
        self.store.guard(&path).map_err(|_| damaged())?;
        let existing = fs_ops::read_retrying(&path, Retry::default(), MAX_RECORD_BYTES)
            .map_err(|_| damaged())?;
        if existing == expected {
            self.ensure_lease(id)?;
            let verification = self.store.verify_generation(id, None)?;
            if !verification.ok {
                let mut error = damaged();
                error.details["findings"] = json!(verification.findings);
                return Err(error);
            }
            return Ok(());
        }
        let document = canonical::parse_document(&existing).map_err(|_| damaged())?;
        records::validate("registration", &document).map_err(|_| damaged())?;
        Err(Error::new(
            5,
            "generation_identity_conflict",
            format!(
                "generation {id} already exists with a different registration (path {}); nothing was overwritten",
                target.display()
            ),
            json!({"path": target.to_string_lossy(), "generation_id": id}),
        ))
    }
}

fn stage_file(
    entry: FileRecord<'_>,
    source: &Path,
    destination: &Path,
    linking: bool,
) -> Result<bool, Error> {
    if linking {
        match fs::hard_link(source, destination) {
            Ok(()) => {
                check_staged_file(
                    entry,
                    fs_ops::hash_file(destination)
                        .map_err(|error| stage_error(destination, &error))?,
                )?;
                return Ok(true);
            }
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                return Err(stage_error(destination, &error));
            }
            Err(_) => {}
        }
    }
    let writer = File::create_new(destination).map_err(|error| stage_error(destination, &error))?;
    let copied =
        fs_ops::copy_hashed(source, writer).map_err(|error| stage_error(destination, &error))?;
    check_staged_file(entry, copied)?;
    check_staged_file(
        entry,
        fs_ops::hash_file(destination).map_err(|error| stage_error(destination, &error))?,
    )?;
    Ok(false)
}

fn check_staged_file(entry: FileRecord<'_>, (size, digest): (u64, String)) -> Result<(), Error> {
    if (size, digest.as_str()) != (entry.size, entry.sha256) {
        return Err(Error::new(
            5,
            "staged_generation_corrupt",
            format!(
                "{} reads as {size} bytes, sha256 {digest}; the record says {} bytes, {}",
                entry.path, entry.size, entry.sha256
            ),
            json!({"path": entry.path}),
        ));
    }
    Ok(())
}

fn check_path_lengths(record: &Value, staging: &Path, published: &Path) -> Result<(), Error> {
    for entry in file_rows(&record["files"]) {
        for base in [staging, published] {
            let path = base.join(entry.path);
            let length = path.to_string_lossy().encode_utf16().count();
            if length > MAX_PATH_CHARS {
                return Err(Error::new(
                    3,
                    "path_too_long",
                    format!(
                        "{} would be {length} characters long at {}, over the {MAX_PATH_CHARS} limit; use a shorter store path",
                        entry.path,
                        path.display()
                    ),
                    json!({"path": path.to_string_lossy(), "file": entry.path, "length": length}),
                ));
            }
        }
    }
    Ok(())
}

fn stage_error(path: &Path, error: &io::Error) -> Error {
    Error::io(6, "generation_stage_failed", path, error)
}

fn publish_error(path: &Path, error: &io::Error) -> Error {
    Error::io(6, "generation_publish_failed", path, error)
}
