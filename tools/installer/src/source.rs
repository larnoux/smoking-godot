mod archive;
pub mod lanes;
mod paths;
mod profile;
mod snapshot;
pub mod worker;

use serde::Serialize;
use serde_json::Value;
use thiserror::Error;

pub use paths::{PathRejected, is_normalized_rel_path, normalize_member_path};
pub use profile::{Limits, ProfileArchive, SourceProfile, compute_source_digest, load_profile};
pub use snapshot::{
    Occurrence, Progress, Resolution, SourceSnapshot, open_snapshot, open_snapshot_cancellable,
};

const INVALID_REQUEST: u8 = 2;
const INPUT: u8 = 3;
const BUSY: u8 = 6;
const INTERNAL: u8 = 8;
const CHUNK: usize = 1 << 20;
const SNAPSHOT_SCHEMA: &str = "sg.content.source_snapshot/1";

#[derive(Debug, Error, Serialize)]
#[error("{message}")]
pub struct SourceError {
    pub exit_code: u8,
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

impl SourceError {
    fn new(
        exit_code: u8,
        reason: &'static str,
        message: impl Into<String>,
        details: Value,
    ) -> Self {
        Self {
            exit_code,
            reason,
            message: message.into(),
            details,
        }
    }
}
