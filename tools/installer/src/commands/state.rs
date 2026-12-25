use std::fs;
use std::io;
use std::path::Path;

use serde_json::{Value, json};

use crate::canonical;
use crate::cleanup;
use crate::directories;
use crate::records::{self, selection};
use crate::store::{MAX_RECORD_BYTES, Store, fs_ops};

#[derive(Debug)]
pub struct ActiveState {
    pub state: &'static str,
    pub generation_id: Option<String>,
    pub registration_sha256: Option<String>,
    pub profile: Option<String>,
    pub capabilities: Vec<String>,
    pub message: Option<String>,
}

impl ActiveState {
    fn new(state: &'static str) -> Self {
        Self {
            state,
            generation_id: None,
            registration_sha256: None,
            profile: None,
            capabilities: Vec::new(),
            message: None,
        }
    }

    fn failure(state: &'static str, message: String) -> Self {
        Self {
            message: Some(message),
            ..Self::new(state)
        }
    }

    #[must_use]
    pub fn usable(&self) -> bool {
        self.state == "ok"
    }

    #[must_use]
    pub fn document(&self) -> Value {
        let mut document = json!({"state": self.state});
        for (name, value) in [
            ("generation_id", self.generation_id.as_deref()),
            ("registration_sha256", self.registration_sha256.as_deref()),
            ("profile", self.profile.as_deref()),
        ] {
            if let Some(value) = value {
                document[name] = json!(value);
            }
        }
        if self.usable() {
            document["capabilities"] = json!(self.capabilities);
        }
        if let Some(message) = &self.message {
            document["message"] = json!(message);
        }
        document
    }
}

#[must_use]
pub fn read_active(store: &Store) -> ActiveState {
    if !store.exists() {
        return ActiveState::new("no_store");
    }
    let _held = match directories::pin_absolute(store.root(), false) {
        Ok(held) => held,
        Err(error) => {
            return ActiveState::failure(
                "selection_busy",
                format!(
                    "{} cannot be opened: {error}",
                    store.selection_path(selection::Slot::Active).display()
                ),
            );
        }
    };
    let selected = match cleanup::read_selection(store, selection::Slot::Active) {
        Ok(Some(selection)) => selection,
        Ok(None) => return ActiveState::new("absent"),
        Err(error) => return ActiveState::failure(error.reason, error.message),
    };
    let mut found = match active_registration(store, &selected) {
        Ok(registration) => ActiveState {
            profile: registration["profile"].as_str().map(str::to_owned),
            capabilities: registration["capabilities"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|capability| capability.as_str().map(str::to_owned))
                .collect(),
            ..ActiveState::new("ok")
        },
        Err((state, message)) => ActiveState::failure(state, message),
    };
    found.generation_id = Some(selected.generation_id);
    found.registration_sha256 = Some(selected.registration_sha256);
    found
}

type Problem = (&'static str, String);

fn active_registration(store: &Store, selection: &selection::Selection) -> Result<Value, Problem> {
    let directory = store
        .generation_path(&selection.generation_id)
        .map_err(|error| ("registration_unreadable", error.message))?;
    let path = directory.join("registration.json");
    let _held = directories::pin_to(store.root(), &directory, false)
        .map_err(|error| registration_io(&path, &error))?;
    let data = fs_ops::read_retrying(&path, selection::Retry::default(), MAX_RECORD_BYTES)
        .map_err(|error| registration_io(&path, &error))?;
    if canonical::sha256_bytes(&data) != selection.registration_sha256 {
        return Err((
            "registration_hash_mismatch",
            format!(
                "{} is not the registration the selection recorded",
                path.display()
            ),
        ));
    }
    let record =
        canonical::parse_document(&data).map_err(|error| registration_invalid(&path, &error))?;
    records::validate("registration", &record)
        .map_err(|error| registration_invalid(&path, &error))?;
    if record["generation_id"] != selection.generation_id {
        let registered = record["generation_id"].as_str().unwrap_or_default();
        return Err((
            "generation_id_mismatch",
            format!("{} is the registration of {registered}", path.display()),
        ));
    }
    Ok(record)
}

fn registration_io(path: &Path, error: &io::Error) -> Problem {
    if error.kind() == io::ErrorKind::NotFound {
        return (
            "registration_missing",
            format!("{} does not exist", path.display()),
        );
    }
    (
        "registration_unreadable",
        format!("{} cannot be read: {error}", path.display()),
    )
}

fn registration_invalid(path: &Path, error: &impl std::fmt::Display) -> Problem {
    (
        "registration_invalid",
        format!("{} does not validate: {error}", path.display()),
    )
}

#[must_use]
pub fn previous_generation_id(store: &Store) -> Option<String> {
    let _held = directories::pin_absolute(store.root(), false).ok()?;
    cleanup::read_selection(store, selection::Slot::Previous)
        .ok()
        .flatten()
        .map(|selection| selection.generation_id)
}

#[must_use]
pub fn orphaned_staging(store: &Store, run_id: &str) -> Value {
    let staging = store.staging_dir();
    let Ok(_held) = directories::pin_absolute(&staging, false) else {
        return json!({"count": 0, "bytes": 0});
    };
    let Ok(entries) = fs::read_dir(&staging) else {
        return json!({"count": 0, "bytes": 0});
    };
    let mut count = 0usize;
    let mut bytes = 0u64;
    for entry in entries.flatten() {
        if entry.file_name() != run_id {
            let path = entry.path();
            if fs::symlink_metadata(&path)
                .is_ok_and(|metadata| directories::real_directory(&metadata))
            {
                count += 1;
                bytes = bytes.saturating_add(cleanup::measure_tree(&path));
            }
        }
    }
    json!({"count": count, "bytes": bytes})
}
