use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::canonical;

use super::{INVALID_REQUEST, SNAPSHOT_SCHEMA, SourceError, is_normalized_rel_path};

const PROFILE_SCHEMA: &str = "sg.content.source_profile/1";
const MAX_INTEGER: u64 = (1 << 53) - 1;
const PROFILE_FIELDS: [&str; 10] = [
    "schema",
    "profile_id",
    "profile_version",
    "title",
    "archives",
    "precedence",
    "precedence_evidence",
    "limits",
    "loose_files",
    "unlisted_archives",
];
const ARCHIVE_FIELDS: [&str; 3] = ["path", "size", "sha256"];
const LIMIT_FIELDS: [&str; 4] = [
    "max_members_per_archive",
    "max_member_bytes",
    "max_expanded_bytes_per_archive",
    "max_compression_ratio",
];

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
pub struct ProfileArchive {
    pub path: String,
    pub size: u64,
    pub sha256: String,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
pub struct Limits {
    pub max_members_per_archive: u64,
    pub max_member_bytes: u64,
    pub max_expanded_bytes_per_archive: u64,
    pub max_compression_ratio: u64,
}

#[derive(Clone, Debug)]
pub struct SourceProfile {
    profile_id: String,
    profile_version: u64,
    title: String,
    archives: Vec<ProfileArchive>,
    limits: Limits,
    document: Value,
}

impl SourceProfile {
    pub fn from_value(document: &Value) -> Result<Self, SourceError> {
        let object = object(document, "")?;
        let schema = object
            .get("schema")
            .ok_or_else(|| invalid("missing_field", "/schema"))?;
        if string(schema, "/schema")? != PROFILE_SCHEMA {
            return Err(invalid("unsupported_schema", "/schema"));
        }
        validate_fields(object, &PROFILE_FIELDS, "")?;
        let profile_id = string(&document["profile_id"], "/profile_id")?;
        if !valid_id(profile_id) {
            return Err(invalid("pattern_mismatch", "/profile_id"));
        }
        let profile_version = number(&document["profile_version"], 1, "/profile_version")?;
        let title = string(&document["title"], "/title")?;
        let archives = read_archives(&document["archives"])?;
        exact_string(&document["precedence"], "first_listed_wins", "/precedence")?;
        string(&document["precedence_evidence"], "/precedence_evidence")?;
        let limits = read_limits(&document["limits"])?;
        exact_string(&document["loose_files"], "ignored", "/loose_files")?;
        exact_string(
            &document["unlisted_archives"],
            "ignored_and_reported",
            "/unlisted_archives",
        )?;
        canonical::canonical_bytes(document)
            .map_err(|error| invalid("not_canonical", &error.path))?;
        let mut seen = HashSet::new();
        for (index, archive) in archives.iter().enumerate() {
            if !seen.insert(&archive.path) {
                return Err(invalid("duplicate_entry", &format!("/archives/{index}")));
            }
        }
        Ok(Self {
            profile_id: profile_id.to_owned(),
            profile_version,
            title: title.to_owned(),
            archives,
            limits,
            document: document.clone(),
        })
    }

    #[must_use]
    pub fn profile_id(&self) -> &str {
        &self.profile_id
    }

    #[must_use]
    pub fn profile_version(&self) -> u64 {
        self.profile_version
    }

    #[must_use]
    pub fn title(&self) -> &str {
        &self.title
    }

    #[must_use]
    pub fn archives(&self) -> &[ProfileArchive] {
        &self.archives
    }

    #[must_use]
    pub fn limits(&self) -> Limits {
        self.limits
    }

    #[must_use]
    pub fn document(&self) -> &Value {
        &self.document
    }
}

pub fn load_profile(profile_id: &str) -> Result<SourceProfile, SourceError> {
    if profile_id != "sg11" {
        return Err(SourceError::new(
            INVALID_REQUEST,
            "unknown_profile",
            format!("no source profile named {profile_id:?}"),
            json!({"profile_id": profile_id}),
        ));
    }
    let document = serde_json::from_str(include_str!(
        "../../../content_importer/source_profiles/sg11.json"
    ))
    .map_err(|error| {
        SourceError::new(
            INVALID_REQUEST,
            "invalid_profile",
            format!("profile {profile_id} is not JSON: {error}"),
            json!({"profile_id": profile_id}),
        )
    })?;
    SourceProfile::from_value(&document)
}

pub fn compute_source_digest(
    profile_id: &str,
    profile_version: u64,
    archives: &[ProfileArchive],
) -> Result<String, canonical::CanonicalError> {
    canonical::digest(
        SNAPSHOT_SCHEMA,
        &json!({
            "profile_id": profile_id,
            "profile_version": profile_version,
            "archives": archives,
        }),
    )
}

fn read_archives(value: &Value) -> Result<Vec<ProfileArchive>, SourceError> {
    let rows = value
        .as_array()
        .ok_or_else(|| invalid("wrong_type", "/archives"))?;
    if rows.is_empty() {
        return Err(invalid("out_of_range", "/archives"));
    }
    rows.iter()
        .enumerate()
        .map(|(index, entry)| {
            let path = format!("/archives/{index}");
            validate_fields(object(entry, &path)?, &ARCHIVE_FIELDS, &path)?;
            let name = string(&entry["path"], &format!("{path}/path"))?;
            if !is_normalized_rel_path(name) {
                return Err(invalid("pattern_mismatch", &format!("{path}/path")));
            }
            let size = number(&entry["size"], 0, &format!("{path}/size"))?;
            let sha256 = string(&entry["sha256"], &format!("{path}/sha256"))?;
            if sha256.len() != 64
                || !sha256
                    .bytes()
                    .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
            {
                return Err(invalid("pattern_mismatch", &format!("{path}/sha256")));
            }
            Ok(ProfileArchive {
                path: name.to_owned(),
                size,
                sha256: sha256.to_owned(),
            })
        })
        .collect()
}

fn read_limits(value: &Value) -> Result<Limits, SourceError> {
    validate_fields(object(value, "/limits")?, &LIMIT_FIELDS, "/limits")?;
    let read = |field| number(&value[field], 1, &format!("/limits/{field}"));
    Ok(Limits {
        max_members_per_archive: read("max_members_per_archive")?,
        max_member_bytes: read("max_member_bytes")?,
        max_expanded_bytes_per_archive: read("max_expanded_bytes_per_archive")?,
        max_compression_ratio: read("max_compression_ratio")?,
    })
}

fn object<'a>(value: &'a Value, path: &str) -> Result<&'a Map<String, Value>, SourceError> {
    value.as_object().ok_or_else(|| invalid("wrong_type", path))
}

fn string<'a>(value: &'a Value, path: &str) -> Result<&'a str, SourceError> {
    value.as_str().ok_or_else(|| invalid("wrong_type", path))
}

fn exact_string(value: &Value, expected: &str, path: &str) -> Result<(), SourceError> {
    if string(value, path)? == expected {
        Ok(())
    } else {
        Err(invalid("out_of_range", path))
    }
}

fn number(value: &Value, minimum: u64, path: &str) -> Result<u64, SourceError> {
    let number = value
        .as_number()
        .filter(|number| !number.as_str().contains(['.', 'e', 'E']))
        .ok_or_else(|| invalid("wrong_type", path))?;
    number
        .as_u64()
        .filter(|value| (minimum..=MAX_INTEGER).contains(value))
        .ok_or_else(|| invalid("out_of_range", path))
}

fn validate_fields(
    object: &Map<String, Value>,
    fields: &[&str],
    path: &str,
) -> Result<(), SourceError> {
    if let Some(&missing) = fields.iter().find(|&&field| !object.contains_key(field)) {
        return Err(invalid("missing_field", &format!("{path}/{missing}")));
    }
    if let Some(unknown) = object
        .keys()
        .filter(|key| !fields.contains(&key.as_str()))
        .min()
    {
        let escaped = unknown.replace('~', "~0").replace('/', "~1");
        return Err(invalid("unknown_field", &format!("{path}/{escaped}")));
    }
    Ok(())
}

fn valid_id(id: &str) -> bool {
    let mut bytes = id.bytes();
    bytes.next().is_some_and(|byte| byte.is_ascii_lowercase())
        && bytes.all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}

fn invalid(reason: &str, path: &str) -> SourceError {
    SourceError::new(
        INVALID_REQUEST,
        "invalid_profile",
        format!("source profile rejected: {reason} at {path}"),
        json!({"record_reason": reason, "path": path}),
    )
}
