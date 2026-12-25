mod files;
mod toolchain;

use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};

use crate::{canonical, process::CancelToken};

pub use files::{FileEntry, Mismatch, Verdict, package_digest};
pub use toolchain::{
    ENGINE_LINE, ENGINE_SHA256, ENGINE_SIZE, KIT_BYTES, KIT_FILE_COUNT, KIT_IDENTITY,
    KIT_MANIFEST_SHA, KIT_MANIFEST_SIZE, PACK_SHA256, PACK_SIZE, Toolchain, WORKER_EXE,
    WORKER_PACK,
};

#[cfg(not(target_os = "linux"))]
pub const PROGRAM_NAME: &str = "SmokinGunsContent.exe";
#[cfg(target_os = "linux")]
pub const PROGRAM_NAME: &str = "SmokinGunsContent";

pub const MANIFEST: &str = "manifest.json";
pub const MANIFEST_SCHEMA: &str = "sg.content.package_manifest/1";
const NATIVE_LAUNCHER: &str = "rust-native";
const MAX_MANIFEST: u64 = 16 * 1024 * 1024;

#[derive(Debug, thiserror::Error, Serialize)]
#[error("{message}")]
pub struct Error {
    pub exit_code: u8,
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

#[derive(Debug)]
pub struct Package {
    root: PathBuf,
    document: Value,
    rows: Vec<FileEntry>,
}

impl Package {
    pub fn discover(executable: &Path) -> Result<Option<Self>, Error> {
        let path =
            std::path::absolute(executable).map_err(|error| Error::manifest(error.to_string()))?;
        let root = path
            .parent()
            .ok_or_else(|| Error::manifest("the executable has no package parent"))?;
        let manifest = root.join(MANIFEST);
        match fs::symlink_metadata(&manifest) {
            Ok(_) => Self::load(root).map(Some),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(Error::manifest(error.to_string())),
        }
    }

    pub fn load(root: &Path) -> Result<Self, Error> {
        let root = std::path::absolute(root).map_err(|error| Error::manifest(error.to_string()))?;
        let document = read_manifest(&root)?;
        if document["schema"] != MANIFEST_SCHEMA
            || document["package"] != "SmokinGunsContent"
            || document["launcher"]["kind"] != NATIVE_LAUNCHER
            || document["fixture_modules"] != false
        {
            return Err(Error::manifest(
                "the manifest must describe a native SmokinGunsContent runtime",
            ));
        }
        let rows = files::read_rows(&document)?;
        let count =
            u64::try_from(rows.len()).map_err(|error| Error::manifest(error.to_string()))?;
        let Some(bytes) = rows
            .iter()
            .try_fold(0u64, |sum, row| sum.checked_add(row.size))
        else {
            return Err(Error::manifest(
                "the total of file sizes exceeds the supported range",
            ));
        };
        if document["file_count"] != count || document["total_bytes"] != bytes {
            return Err(Error::manifest(
                "the file count or byte total disagrees with the file list",
            ));
        }
        if document["digest"].as_str() != Some(package_digest(&rows).as_str()) {
            return Err(Error::manifest(
                "the digest of the file list differs from the header",
            ));
        }
        toolchain::check_claims(&document, &rows)?;
        Ok(Self {
            root,
            document,
            rows,
        })
    }

    #[must_use]
    pub fn root(&self) -> &Path {
        &self.root
    }

    #[must_use]
    pub fn manifest(&self) -> &Value {
        &self.document
    }

    #[must_use]
    pub fn digest(&self) -> &str {
        self.document["digest"].as_str().unwrap_or_default()
    }

    #[must_use]
    pub fn launcher(&self) -> &'static str {
        NATIVE_LAUNCHER
    }

    #[must_use]
    pub fn program_sha256(&self) -> &str {
        self.rows
            .iter()
            .find(|row| row.path == PROGRAM_NAME)
            .map_or("", |row| row.sha256.as_str())
    }

    pub fn verify(&self, cancel: &CancelToken) -> Result<Verdict, Error> {
        checkpoint(cancel)?;
        let verdict = files::verify(&self.root, &self.rows, cancel)?;
        if verdict.refusal(self.digest()).is_none() {
            checkpoint(cancel)?;
            toolchain::verified(&self.root, &self.document, &self.rows)?;
        }
        Ok(verdict)
    }

    pub fn require_intact(&self, cancel: &CancelToken) -> Result<Toolchain, Error> {
        checkpoint(cancel)?;
        let verdict = files::verify(&self.root, &self.rows, cancel)?;
        if let Some(problem) = verdict.refusal(self.digest()) {
            return Err(problem);
        }
        checkpoint(cancel)?;
        toolchain::verified(&self.root, &self.document, &self.rows)
    }
}

fn read_manifest(root: &Path) -> Result<Value, Error> {
    let input = files::open(root, MANIFEST).map_err(|error| Error::manifest(error.to_string()))?;
    let mut data = Vec::new();
    input
        .take(MAX_MANIFEST + 1)
        .read_to_end(&mut data)
        .map_err(|error| Error::manifest(error.to_string()))?;
    if u64::try_from(data.len()).map_or(true, |length| length > MAX_MANIFEST) {
        return Err(Error::manifest(
            "the package manifest exceeds the record size limit",
        ));
    }
    canonical::parse_document(&data).map_err(|error| Error::manifest(error.to_string()))
}

fn checkpoint(cancel: &CancelToken) -> Result<(), Error> {
    if cancel.is_cancelled() {
        return Err(Error {
            exit_code: 7,
            reason: "cancelled",
            message: "the operation was cancelled".to_owned(),
            details: json!({}),
        });
    }
    Ok(())
}

impl Error {
    fn manifest(message: impl Into<String>) -> Self {
        Self::modified(
            format!("{MANIFEST} cannot be read: {}", message.into()),
            json!({
                "path": MANIFEST, "mismatches": [], "missing": [MANIFEST], "extras": [],
            }),
        )
    }

    fn modified(message: String, details: Value) -> Self {
        Self {
            exit_code: 5,
            reason: "package_modified",
            message,
            details,
        }
    }

    fn inspect(path: &Path, error: &io::Error) -> Self {
        Self::modified(
            format!("{} cannot be inspected: {error}", path.display()),
            json!({"path": path.to_string_lossy()}),
        )
    }
}
