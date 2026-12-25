use std::io;
use std::path::Path;
use std::time::Duration;

use serde::Serialize;
use serde_json::{Value, json};
use thiserror::Error;

use crate::canonical;

use super::{schema, validate};

pub const SELECTION_SCHEMA: &str = "sg.content.selection/1";

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Selection {
    pub schema: &'static str,
    pub generation_id: String,
    pub registration_sha256: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Slot {
    Active,
    Previous,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ActivationPoint {
    AfterPreviousWrite,
    AfterActiveWrite,
}

#[derive(Clone, Copy, Debug)]
pub struct Retry {
    pub retries: usize,
    pub delay: Duration,
}

impl Default for Retry {
    fn default() -> Self {
        Self {
            retries: 400,
            delay: Duration::from_millis(5),
        }
    }
}

#[derive(Debug, Error, Serialize)]
#[error("{message}")]
pub struct Error {
    pub exit_code: u8,
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

#[derive(Debug)]
pub enum Verification {
    Verified { registration_sha256: String },
    Failed { findings: Vec<Value> },
}

pub trait Backend {
    fn require_lock(&self) -> Result<(), Error>;
    fn verify(
        &mut self,
        generation_id: &str,
        expected_registration_sha256: Option<&str>,
    ) -> Result<Verification, Error>;
    fn selection_path(&self, slot: Slot) -> &Path;
    fn read_retrying(&mut self, slot: Slot, retry: Retry) -> io::Result<Vec<u8>>;
    fn replace_atomic(&mut self, slot: Slot, data: &[u8], retry: Retry) -> io::Result<()>;

    fn fault(&mut self, _point: ActivationPoint) -> io::Result<()> {
        Ok(())
    }
}

#[must_use]
pub fn selection_record(generation_id: &str, registration_sha256: &str) -> Selection {
    Selection {
        schema: SELECTION_SCHEMA,
        generation_id: generation_id.to_owned(),
        registration_sha256: registration_sha256.to_owned(),
    }
}

pub fn selection_bytes(record: &Selection) -> Result<Vec<u8>, canonical::CanonicalError> {
    let mut bytes = canonical::canonical_bytes(&value(record))?;
    bytes.push(b'\n');
    Ok(bytes)
}

pub fn read_selection(
    backend: &mut impl Backend,
    slot: Slot,
    retry: Retry,
) -> Result<Option<Selection>, Error> {
    match backend.read_retrying(slot, retry) {
        Ok(data) => parse_selection(&data, backend.selection_path(slot)).map(Some),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => {
            let path = backend.selection_path(slot);
            Err(Error::new(
                6,
                "selection_busy",
                format!("{} cannot be opened: {error}", path.display()),
                io_details(path, &error),
            ))
        }
    }
}

pub fn parse_selection(bytes: &[u8], path: &Path) -> Result<Selection, Error> {
    let displayed = path.display();
    let document = canonical::parse_document(bytes).map_err(|error| {
        Error::new(
            5,
            "selection_corrupt",
            format!("{displayed} is not valid JSON: {error}"),
            json!({"path": path.to_string_lossy()}),
        )
    })?;
    validate("selection", &document).map_err(|error| {
        Error::new(
            5,
            "selection_corrupt",
            format!("{displayed} fails validation: {error}"),
            json!({"path": path.to_string_lossy(), "record_reason": error.reason}),
        )
    })?;
    Ok(selection_record(
        document["generation_id"].as_str().unwrap_or_default(),
        document["registration_sha256"].as_str().unwrap_or_default(),
    ))
}

pub fn activate(
    backend: &mut impl Backend,
    generation_id: &str,
    retry: Retry,
) -> Result<(), Error> {
    backend.require_lock()?;
    if !schema::hex64(generation_id) {
        return Err(Error::new(
            8,
            "invalid_identifier",
            format!("generation_id is not 64 lowercase hex digits: {generation_id:?}"),
            json!({"what": "generation_id"}),
        ));
    }
    let candidate = match backend.verify(generation_id, None)? {
        Verification::Verified {
            registration_sha256,
        } => selection_record(generation_id, &registration_sha256),
        Verification::Failed { findings } => {
            return Err(verification_error(generation_id, &findings));
        }
    };
    validate("selection", &value(&candidate)).map_err(|error| {
        Error::new(
            8,
            "activation_selection_invalid",
            format!("cannot form the selection for {generation_id}: {error}"),
            json!({}),
        )
    })?;
    let current = match read_selection(backend, Slot::Active, retry) {
        Ok(current) => current,
        Err(error) if error.reason == "selection_corrupt" => None,
        Err(error) if error.reason == "selection_busy" => {
            let path = backend.selection_path(Slot::Active);
            return Err(Error::new(
                6,
                "activation_io_failed",
                format!(
                    "{} stays unreadable while another process holds it; the selection was not changed",
                    path.display()
                ),
                json!({"path": path.to_string_lossy()}),
            ));
        }
        Err(error) => return Err(error),
    };
    if let Some(current) = current {
        if current == candidate {
            return Ok(());
        }
        if matches!(
            backend.verify(&current.generation_id, Some(&current.registration_sha256))?,
            Verification::Verified { registration_sha256 } if registration_sha256 == current.registration_sha256
        ) {
            write(
                backend,
                Slot::Previous,
                &current,
                retry,
                ActivationPoint::AfterPreviousWrite,
            )?;
        }
    }
    write(
        backend,
        Slot::Active,
        &candidate,
        retry,
        ActivationPoint::AfterActiveWrite,
    )
}

fn write(
    backend: &mut impl Backend,
    slot: Slot,
    record: &Selection,
    retry: Retry,
    point: ActivationPoint,
) -> Result<(), Error> {
    let data = selection_bytes(record).map_err(|error| {
        Error::new(
            8,
            "activation_selection_invalid",
            format!(
                "cannot form the selection for {}: {error}",
                record.generation_id
            ),
            json!({}),
        )
    })?;
    backend
        .replace_atomic(slot, &data, retry)
        .and_then(|()| backend.fault(point))
        .map_err(|error| {
            let path = backend.selection_path(slot);
            let action = if slot == Slot::Previous {
                "write"
            } else {
                "replace"
            };
            Error::new(
                6,
                "activation_io_failed",
                format!("cannot {action} {}: {error}", path.display()),
                io_details(path, &error),
            )
        })
}

fn verification_error(generation_id: &str, findings: &[Value]) -> Error {
    if let [finding] = findings {
        return match finding["code"].as_str() {
            Some("generation_missing") => Error::new(
                3,
                "generation_missing",
                format!("generation {generation_id} is not in the store"),
                json!({"findings": findings}),
            ),
            Some("lease_missing") => Error::new(
                5,
                "lease_missing",
                format!(
                    "generation {generation_id} has no lease file; the selection was not changed"
                ),
                json!({"path": finding["path"], "findings": findings}),
            ),
            _ => invalid_generation(generation_id, findings),
        };
    }
    invalid_generation(generation_id, findings)
}

fn invalid_generation(generation_id: &str, findings: &[Value]) -> Error {
    Error::new(
        5,
        "generation_verification_failed",
        format!("generation {generation_id} does not verify; the selection was not changed"),
        json!({"findings": findings}),
    )
}

fn value(selection: &Selection) -> Value {
    json!({
        "schema": selection.schema,
        "generation_id": selection.generation_id,
        "registration_sha256": selection.registration_sha256,
    })
}

fn io_details(path: &Path, error: &io::Error) -> Value {
    json!({"path": path.to_string_lossy(), "winerror": error.raw_os_error()})
}

impl Error {
    fn new(exit_code: u8, reason: &'static str, message: String, details: Value) -> Self {
        Self {
            exit_code,
            reason,
            message,
            details,
        }
    }
}
