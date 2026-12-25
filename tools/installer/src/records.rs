pub mod graph;
pub mod keys;
mod schema;
pub mod selection;
mod semantics;

use std::fmt;

use serde::Serialize;
use serde_json::Value;

use crate::canonical::{self, CanonicalError};
use crate::source::is_normalized_rel_path;

pub use crate::source::compute_source_digest;

pub const SCHEMA_NAMES: [&str; 5] = [
    "source_profile",
    "source_snapshot",
    "artifact",
    "registration",
    "selection",
];
const GENERATION_DOMAIN: &str = "sg.content.generation/1";

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct RecordError {
    pub reason: &'static str,
    pub path: String,
}

impl RecordError {
    fn new(reason: &'static str, path: &str) -> Self {
        Self {
            reason,
            path: path.to_owned(),
        }
    }
}

impl fmt::Display for RecordError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let location = if self.path.is_empty() {
            "(root)"
        } else {
            &self.path
        };
        write!(formatter, "{} at {location}", self.reason)
    }
}

impl std::error::Error for RecordError {}

#[derive(Debug, Serialize, thiserror::Error)]
#[error("{message}")]
pub struct PackagingError {
    pub reason: &'static str,
    pub exit_code: u8,
    pub message: String,
    pub details: Value,
}

impl PackagingError {
    fn internal(reason: &'static str, message: String, details: Value) -> Self {
        Self {
            reason,
            exit_code: 8,
            message,
            details,
        }
    }
}

pub fn schema_id(name: &str) -> Result<String, RecordError> {
    schema_index(name)?;
    Ok(format!("sg.content.{name}/1"))
}

pub fn validate(name: &str, document: &Value) -> Result<(), RecordError> {
    let index = schema_index(name)?;
    let root = document
        .as_object()
        .ok_or_else(|| RecordError::new("wrong_type", ""))?;
    let tag = root
        .get("schema")
        .ok_or_else(|| RecordError::new("missing_field", "/schema"))?;
    let tag = tag
        .as_str()
        .ok_or_else(|| RecordError::new("wrong_type", "/schema"))?;
    if tag != format!("sg.content.{name}/1") {
        return Err(RecordError::new("unsupported_schema", "/schema"));
    }
    schema::walk(index, document)?;
    canonical::canonical_bytes(document).map_err(noncanonical)?;
    semantics::validate(name, document)
}

pub fn registration_body(document: &Value) -> Result<Value, RecordError> {
    let mut body = document
        .as_object()
        .ok_or_else(|| RecordError::new("wrong_type", ""))?
        .clone();
    body.shift_remove("generation_id");
    Ok(Value::Object(body))
}

pub fn compute_generation_id(document: &Value) -> Result<String, RecordError> {
    canonical::digest(GENERATION_DOMAIN, &registration_body(document)?).map_err(noncanonical)
}

#[must_use]
pub fn is_asset_id(text: &str) -> bool {
    !text.is_empty() && !text.bytes().any(|byte| byte.is_ascii_control())
}

#[must_use]
pub fn is_rel_path(text: &str) -> bool {
    is_normalized_rel_path(text)
}

#[must_use]
pub fn is_path_segment(text: &str) -> bool {
    !text.contains('/') && is_rel_path(text)
}

#[must_use]
pub fn is_node_ref(text: &str) -> bool {
    text.split_once('/')
        .is_some_and(|(module, node)| is_path_segment(module) && is_path_segment(node))
}

fn schema_index(name: &str) -> Result<usize, RecordError> {
    SCHEMA_NAMES
        .iter()
        .position(|schema| name == *schema)
        .ok_or_else(|| RecordError::new("unsupported_schema", ""))
}

fn pointer(parent: &str, key: impl fmt::Display) -> String {
    format!(
        "{parent}/{}",
        key.to_string().replace('~', "~0").replace('/', "~1")
    )
}

fn noncanonical(error: CanonicalError) -> RecordError {
    RecordError {
        reason: "not_canonical",
        path: error.path,
    }
}
