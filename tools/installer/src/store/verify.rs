use std::collections::{HashMap, HashSet};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};

use crate::canonical;
use crate::records::selection::{ActivationPoint, Backend, Retry, Slot, Verification};
use crate::records::{self, selection};

use super::artifacts::{FileRecord, file_rows, text};
use super::{
    Error, Fault, LockedStore, MAX_RECORD_BYTES, REGISTRATION, Store, fs_ops, registration_bytes,
};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Finding {
    pub code: &'static str,
    pub path: String,
    pub message: String,
}

#[derive(Debug, Serialize)]
pub struct VerificationReport {
    pub generation_id: Option<String>,
    pub ok: bool,
    pub findings: Vec<Finding>,
    pub files_checked: usize,
    pub bytes_checked: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub registration_sha256: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub which: Option<&'static str>,
}

impl VerificationReport {
    fn new(id: Option<&str>) -> Self {
        Self {
            generation_id: id.map(str::to_owned),
            ok: true,
            findings: Vec::new(),
            files_checked: 0,
            bytes_checked: 0,
            registration_sha256: None,
            which: None,
        }
    }

    fn finding(&mut self, code: &'static str, path: &Path, message: String) {
        self.ok = false;
        self.findings.push(Finding {
            code,
            path: path.to_string_lossy().into_owned(),
            message,
        });
    }
}

#[derive(Default)]
struct Scan {
    present: Vec<(String, PathBuf)>,
    links: HashSet<String>,
    unlistable: HashSet<String>,
}

impl Store {
    pub fn verify_generation(
        &self,
        id: &str,
        expected_registration_sha256: Option<&str>,
    ) -> Result<VerificationReport, Error> {
        self.require_exists()?;
        self.checkpoint()?;
        let mut report = VerificationReport::new(Some(id));
        let Ok(directory) = self.generation_path(id) else {
            report.finding(
                "generation_missing",
                &self.generations_dir(),
                format!("{id:?} is not a generation id"),
            );
            return Ok(report);
        };
        self.guard(&self.generations_dir())?;
        let metadata = fs::symlink_metadata(&directory).ok();
        let link = metadata.as_ref().is_some_and(fs_ops::is_reparse);
        if !link && !metadata.is_some_and(|metadata| metadata.is_dir()) {
            report.finding(
                "generation_missing",
                &directory,
                format!("generation {id} is not in the store"),
            );
            return Ok(report);
        }
        let lease = self.lease_path(id)?;
        if self.guard(&lease).is_err() || !lease.is_file() {
            report.finding(
                "lease_missing",
                &lease,
                format!("generation {id} has no lease file"),
            );
        }
        if link {
            report.finding(
                "link_in_generation",
                &directory,
                format!("the generation directory {id} is a link (reparse point)"),
            );
            return Ok(report);
        }
        let scan = self.scan_generation(&directory, &mut report)?;
        let present: HashMap<&str, &Path> = scan
            .present
            .iter()
            .map(|(name, path)| (name.as_str(), path.as_path()))
            .collect();
        let path = directory.join(REGISTRATION);
        if !present.contains_key(REGISTRATION) {
            if !scan.links.contains(REGISTRATION) {
                missing_registration(&mut report, &path);
            }
            return Ok(report);
        }
        let Some(document) =
            self.read_registration(&mut report, &path, expected_registration_sha256)?
        else {
            return Ok(report);
        };
        let declared = text(&document["generation_id"]);
        if declared != id {
            report.finding("generation_id_mismatch", &path, format!("the registration is for generation {declared}, but it sits in {}, the directory of generation {id}", directory.display()));
        }
        self.inspect_listing(&mut report, &directory, &document, &scan, &present)?;
        self.checkpoint()?;
        Ok(report)
    }

    fn inspect_listing(
        &self,
        report: &mut VerificationReport,
        directory: &Path,
        document: &Value,
        scan: &Scan,
        present: &HashMap<&str, &Path>,
    ) -> Result<(), Error> {
        let mut listed = HashSet::new();
        for entry in file_rows(&document["files"]) {
            self.checkpoint()?;
            listed.insert(entry.path);
            if let Some(path) = present.get(entry.path) {
                self.inspect_file(report, entry, path);
            } else if !under(entry.path, &scan.links) {
                let path = directory.join(entry.path);
                if under(entry.path, &scan.unlistable) {
                    self.inspect_file(report, entry, &path);
                } else {
                    missing_file(report, &path, entry.path);
                }
            }
        }
        for (relative, path) in &scan.present {
            if relative != REGISTRATION && !listed.contains(relative.as_str()) {
                report.finding(
                    "unlisted_file",
                    path,
                    format!("{relative} is in the generation but not in its registration"),
                );
            }
        }
        Ok(())
    }

    fn scan_generation(
        &self,
        directory: &Path,
        report: &mut VerificationReport,
    ) -> Result<Scan, Error> {
        let mut scan = Scan::default();
        let mut pending = vec![(String::new(), directory.to_owned())];
        while let Some((prefix, current)) = pending.pop() {
            self.checkpoint()?;
            let entries =
                match fs::read_dir(&current).and_then(Iterator::collect::<Result<Vec<_>, _>>) {
                    Ok(entries) => entries,
                    Err(error) => {
                        scan.unlistable.insert(prefix);
                        report.finding(
                        "unlisted_file",
                        &current,
                        format!(
                            "the directory cannot be listed, so what it holds is unknown: {error}"
                        ),
                    );
                        continue;
                    }
                };
            for entry in entries {
                self.checkpoint()?;
                let path = entry.path();
                let file_name = entry.file_name();
                let name = file_name.to_string_lossy();
                let relative = if prefix.is_empty() {
                    name.into_owned()
                } else {
                    format!("{prefix}/{name}")
                };
                match fs::symlink_metadata(&path) {
                    Ok(metadata) if fs_ops::is_reparse(&metadata) => {
                        link_finding(report, &path, &relative);
                        scan.links.insert(relative);
                    }
                    Ok(metadata) if metadata.is_dir() => pending.push((relative, path)),
                    Ok(_) => scan.present.push((relative, path)),
                    Err(error) => report.finding(
                        "unlisted_file",
                        &path,
                        format!("{relative} cannot be inspected: {error}"),
                    ),
                }
            }
        }
        Ok(scan)
    }

    fn read_registration(
        &self,
        report: &mut VerificationReport,
        path: &Path,
        expected_hash: Option<&str>,
    ) -> Result<Option<Value>, Error> {
        self.checkpoint()?;
        let size = match self.guard(path).and_then(|()| {
            fs::symlink_metadata(path)
                .map_err(|error| Error::io(6, "registration_unreadable", path, &error))
        }) {
            Ok(metadata) => metadata.len(),
            Err(error) => {
                report.finding(
                    "registration_unreadable",
                    path,
                    format!("registration.json cannot be inspected: {error}"),
                );
                return Ok(None);
            }
        };
        if size > MAX_RECORD_BYTES {
            report.finding("registration_invalid", path, format!("registration.json has {size} bytes, over the {MAX_RECORD_BYTES} limit; it was not read"));
            return Ok(None);
        }
        let data = match fs_ops::read_retrying(path, Retry::default(), MAX_RECORD_BYTES) {
            Ok(data) => data,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                missing_registration(report, path);
                return Ok(None);
            }
            Err(error) => {
                report.finding(
                    "registration_unreadable",
                    path,
                    format!("registration.json cannot be read: {error}"),
                );
                return Ok(None);
            }
        };
        self.checkpoint()?;
        let actual = canonical::sha256_bytes(&data);
        if let Some(expected) = expected_hash.filter(|expected| *expected != actual) {
            report.finding(
                "registration_hash_mismatch",
                path,
                format!("registration.json hashes to {actual}, the selection recorded {expected}"),
            );
        }
        report.registration_sha256 = Some(actual);
        let document = match canonical::parse_document(&data) {
            Ok(document) => document,
            Err(error) => {
                report.finding(
                    "registration_invalid",
                    path,
                    format!("registration.json is not valid JSON: {error}"),
                );
                return Ok(None);
            }
        };
        check_registration(report, path, &data, document)
    }

    fn inspect_file(&self, report: &mut VerificationReport, entry: FileRecord<'_>, path: &Path) {
        if let Err(error) = path.parent().map_or(Ok(()), |parent| self.guard(parent)) {
            report.finding(
                "file_missing",
                path,
                format!("{} cannot be inspected: {error}", entry.path),
            );
            return;
        }
        let metadata = match fs::symlink_metadata(path) {
            Ok(metadata) => metadata,
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
                ) =>
            {
                missing_file(report, path, entry.path);
                return;
            }
            Err(error) => {
                report.finding(
                    "file_missing",
                    path,
                    format!("{} cannot be inspected: {error}", entry.path),
                );
                return;
            }
        };
        if fs_ops::is_reparse(&metadata) {
            link_finding(report, path, entry.path);
            return;
        }
        let size = metadata.len();
        report.files_checked += 1;
        report.bytes_checked += size;
        if size != entry.size {
            report.finding(
                "file_size_mismatch",
                path,
                format!(
                    "{} has {size} bytes, the registration says {}",
                    entry.path, entry.size
                ),
            );
            return;
        }
        match fs_ops::hash_file(path) {
            Ok((_, found)) if found != entry.sha256 => report.finding(
                "file_hash_mismatch",
                path,
                format!(
                    "{} hashes to {found}, the registration says {}",
                    entry.path, entry.sha256
                ),
            ),
            Ok(_) => {}
            Err(error) => report.finding(
                "file_missing",
                path,
                format!("{} cannot be read: {error}", entry.path),
            ),
        }
    }

    pub fn verify_selection(&self, slot: Slot, retry: Retry) -> Result<VerificationReport, Error> {
        self.require_exists()?;
        self.checkpoint()?;
        let path = self.selection_path(slot);
        self.guard(path)?;
        let which = match slot {
            Slot::Active => "active",
            Slot::Previous => "previous",
        };
        let mut report = match fs_ops::read_retrying(path, retry, MAX_RECORD_BYTES) {
            Ok(bytes) => match selection::parse_selection(&bytes, path) {
                Ok(selection) => self.verify_generation(
                    &selection.generation_id,
                    Some(&selection.registration_sha256),
                )?,
                Err(error) => selection_finding("selection_corrupt", path, error.message),
            },
            Err(error) if error.kind() == io::ErrorKind::NotFound => selection_finding(
                "selection_missing",
                path,
                format!("there is no {which}.json"),
            ),
            Err(error) if error.kind() == io::ErrorKind::InvalidData => selection_finding(
                "selection_corrupt",
                path,
                format!("{} is not a valid selection: {error}", path.display()),
            ),
            Err(error) => return Err(Error::io(6, "selection_busy", path, &error)),
        };
        report.which = Some(which);
        Ok(report)
    }
}

fn check_registration(
    report: &mut VerificationReport,
    path: &Path,
    data: &[u8],
    document: Value,
) -> Result<Option<Value>, Error> {
    match records::validate("registration", &document) {
        Err(error) if error.reason == "generation_id_mismatch" => {
            let id = records::compute_generation_id(&document).map_err(|error| {
                Error::invalid(
                    8,
                    "registration_invalid",
                    "cannot recompute generation id",
                    &error,
                )
            })?;
            report.finding(
                "generation_id_mismatch",
                path,
                format!("the registration's generation_id does not recompute (it is {id})"),
            );
        }
        Err(error) => {
            let location = if error.path.is_empty() {
                "(root)"
            } else {
                &error.path
            };
            report.finding(
                "registration_invalid",
                path,
                format!(
                    "registration.json fails validation: {} at {location}",
                    error.reason
                ),
            );
            return Ok(None);
        }
        Ok(()) => {
            if data != registration_bytes(&document)? {
                report.finding(
                    "registration_invalid",
                    path,
                    "registration.json is not in canonical form (canonical bytes and one newline)"
                        .to_owned(),
                );
            }
        }
    }
    Ok(Some(document))
}

fn under(relative: &str, group: &HashSet<String>) -> bool {
    group.contains("")
        || group.contains(relative)
        || relative
            .match_indices('/')
            .any(|(index, _)| group.contains(&relative[..index]))
}

fn missing_registration(report: &mut VerificationReport, path: &Path) {
    report.finding(
        "registration_missing",
        path,
        "the generation has no registration.json".to_owned(),
    );
}

fn missing_file(report: &mut VerificationReport, path: &Path, relative: &str) {
    report.finding(
        "file_missing",
        path,
        format!("{relative} is listed but absent"),
    );
}

fn link_finding(report: &mut VerificationReport, path: &Path, relative: &str) {
    report.finding(
        "link_in_generation",
        path,
        format!("{relative} is a link (reparse point); a generation holds no links"),
    );
}

fn selection_finding(code: &'static str, path: &Path, message: String) -> VerificationReport {
    let mut report = VerificationReport::new(None);
    report.finding(code, path, message);
    report
}

struct Activation<'store> {
    store: &'store Store,
    interrupted: Option<Error>,
}

impl LockedStore<'_> {
    pub fn activate(&self, generation_id: &str, retry: Retry) -> Result<(), Error> {
        let mut backend = Activation {
            store: self.store,
            interrupted: None,
        };
        let activation = selection::activate(&mut backend, generation_id, retry);
        if let Some(error) = backend.interrupted {
            return Err(error);
        }
        activation.map_err(store_error)
    }
}

impl Backend for Activation<'_> {
    fn require_lock(&self) -> Result<(), selection::Error> {
        self.store.checkpoint().map_err(selection_error)
    }

    fn verify(
        &mut self,
        generation_id: &str,
        expected_registration_sha256: Option<&str>,
    ) -> Result<Verification, selection::Error> {
        let report = self
            .store
            .verify_generation(generation_id, expected_registration_sha256)
            .map_err(selection_error)?;
        if report.ok {
            let registration_sha256 = report.registration_sha256.ok_or_else(|| {
                selection_error(Error::new(
                    8,
                    "activation_selection_invalid",
                    format!("verified generation {generation_id} has no registration digest"),
                    json!({}),
                ))
            })?;
            return Ok(Verification::Verified {
                registration_sha256,
            });
        }
        Ok(Verification::Failed {
            findings: report.findings.iter().map(finding_value).collect(),
        })
    }

    fn selection_path(&self, slot: Slot) -> &Path {
        self.store.selection_path(slot)
    }

    fn read_retrying(&mut self, slot: Slot, retry: Retry) -> io::Result<Vec<u8>> {
        let path = self.selection_path(slot);
        self.store.guard(path).map_err(io::Error::other)?;
        fs_ops::read_retrying(path, retry, MAX_RECORD_BYTES)
    }

    fn replace_atomic(&mut self, slot: Slot, data: &[u8], retry: Retry) -> io::Result<()> {
        if let Err(error) = self.store.checkpoint() {
            self.interrupted = Some(error);
            return Err(io::Error::from(io::ErrorKind::Interrupted));
        }
        let path = self.selection_path(slot);
        self.store.guard(path).map_err(io::Error::other)?;
        fs_ops::write_replacing(path, data, retry)
    }

    fn fault(&mut self, point: ActivationPoint) -> io::Result<()> {
        let point = match point {
            ActivationPoint::AfterPreviousWrite => Fault::AfterPreviousWrite,
            ActivationPoint::AfterActiveWrite => Fault::AfterActiveWrite,
        };
        self.store
            .hooks
            .fault
            .as_ref()
            .map_or(Ok(()), |hook| hook(point))
    }
}

fn finding_value(finding: &Finding) -> Value {
    json!({"code": finding.code, "path": finding.path, "message": finding.message})
}

fn store_error(error: selection::Error) -> Error {
    Error::new(error.exit_code, error.reason, error.message, error.details)
}

fn selection_error(error: Error) -> selection::Error {
    selection::Error {
        exit_code: error.exit_code,
        reason: error.reason,
        message: error.message,
        details: error.details,
    }
}
