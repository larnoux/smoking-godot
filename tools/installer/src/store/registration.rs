use std::collections::{BTreeMap, BTreeSet};

use serde_json::{Map, Value, json};

use crate::canonical;
use crate::records;

use super::{
    CachedArtifact, Error,
    artifacts::{file_rows, text},
};

const REGISTRATION_SCHEMA: &str = "sg.content.registration/1";
const GENERATION_DOMAIN: &str = "sg.content.generation/1";

#[derive(Clone, Copy)]
pub struct RegistrationInput<'a> {
    pub source: &'a Value,
    pub profile: &'a str,
    pub capabilities: &'a [String],
    pub content_abi: u64,
    pub unavailable: &'a [Value],
}

#[must_use]
pub fn installed_path(module: &str, node: &str, output: &str) -> String {
    format!("files/{module}/{node}/{output}")
}

pub fn build_registration(
    artifacts: &[CachedArtifact],
    input: RegistrationInput<'_>,
) -> Result<Value, Error> {
    let mut parts = Parts::default();
    for artifact in artifacts {
        parts.add(artifact.record(), input.source)?;
    }
    let native_format = native_format(&parts.engines)?;
    let source: Map<_, _> = ["profile_id", "profile_version", "source_digest"]
        .into_iter()
        .filter_map(|key| {
            input
                .source
                .get(key)
                .map(|value| (key.to_owned(), value.clone()))
        })
        .collect();
    let capabilities: BTreeSet<_> = input.capabilities.iter().collect();
    let mut unavailable: Vec<_> = input
        .unavailable
        .iter()
        .map(|entry| {
            (
                text(&entry["id"]),
                json!({"id": entry["id"], "reason": entry["reason"]}),
            )
        })
        .collect();
    unavailable.sort_by_key(|(id, _)| *id);
    let mut record = json!({
        "schema": REGISTRATION_SCHEMA, "content_abi": input.content_abi, "native_format": native_format,
        "source": source, "profile": input.profile, "capabilities": capabilities,
        "builds": parts.builds.into_values().collect::<Vec<_>>(),
        "files": parts.files.into_values().collect::<Vec<_>>(),
        "assets": parts.assets.into_values().collect::<Vec<_>>(),
        "unavailable": unavailable.into_iter().map(|(_, entry)| entry).collect::<Vec<_>>(),
    });
    let generation = canonical::digest(GENERATION_DOMAIN, &record).map_err(|error| {
        Error::new(
            8,
            "registration_invalid",
            format!("the registration cannot be formed: {error}"),
            json!({"record_reason": error.reason, "record_path": error.path}),
        )
    })?;
    record["generation_id"] = json!(generation);
    validate_registration(&record)?;
    Ok(record)
}

#[derive(Default)]
struct Parts<'a> {
    builds: BTreeMap<(&'a str, &'a str), Value>,
    files: BTreeMap<String, Value>,
    assets: BTreeMap<&'a str, Value>,
    engines: Vec<&'a Value>,
}

impl<'a> Parts<'a> {
    fn add(&mut self, record: &'a Value, source: &Value) -> Result<(), Error> {
        let module = text(&record["module_id"]);
        let node = text(&record["node_id"]);
        let reference = format!("{module}/{node}");
        if !source["source_digest"].is_null() && record["source_digest"] != source["source_digest"]
        {
            return Err(Error::new(
                8,
                "artifact_source_mismatch",
                format!(
                    "artifact {reference} was built from source {}, not {}",
                    text(&record["source_digest"]),
                    text(&source["source_digest"])
                ),
                json!({"node": reference}),
            ));
        }
        for output in file_rows(&record["outputs"]) {
            let path = installed_path(module, node, output.path);
            if self.files.contains_key(&path) {
                return Err(Error::new(
                    8,
                    "duplicate_output_path",
                    format!("two artifacts install the file {path}"),
                    json!({"path": path}),
                ));
            }
            let file = json!({"path": path, "kind": output.kind, "size": output.size, "sha256": output.sha256});
            self.files.insert(path, file);
        }
        if self.builds.contains_key(&(module, node)) {
            return Err(Error::new(
                8,
                "duplicate_build",
                format!("node {reference} is selected twice"),
                json!({"node": reference}),
            ));
        }
        self.builds.insert(
            (module, node),
            json!({"module_id": module, "node_id": node, "build_key": record["build_key"]}),
        );
        for asset in record["assets"].as_array().into_iter().flatten() {
            let id = text(&asset["id"]);
            if self.assets.contains_key(id) {
                return Err(Error::new(
                    8,
                    "duplicate_asset_id",
                    format!("asset {id} is provided twice"),
                    json!({"asset": id}),
                ));
            }
            let mut outputs: Vec<_> = asset["outputs"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|output| installed_path(module, node, text(output)))
                .collect();
            outputs.sort_unstable();
            self.assets.insert(id, json!({
                "id": id, "kind": asset["kind"], "capabilities": sorted_strings(&asset["capabilities"]),
                "outputs": outputs, "depends_on": sorted_strings(&asset["depends_on"]),
            }));
        }
        if !record["engine"].is_null() && file_rows(&record["outputs"]).next().is_some() {
            self.engines.push(&record["engine"]);
        }
        Ok(())
    }
}

fn native_format<'a>(engines: &[&'a Value]) -> Result<Option<&'a Value>, Error> {
    let Some((&first, others)) = engines.split_first() else {
        return Ok(None);
    };
    for &other in others {
        if other != first {
            return Err(Error::new(
                8,
                "native_format_conflict",
                "the selected builds were made by different engines".to_owned(),
                json!({"first": first, "other": other}),
            ));
        }
    }
    Ok(Some(first))
}

fn sorted_strings(values: &Value) -> Vec<&str> {
    let mut items: Vec<_> = values.as_array().into_iter().flatten().map(text).collect();
    items.sort_unstable();
    items
}

pub fn registration_bytes(record: &Value) -> Result<Vec<u8>, Error> {
    let mut data = canonical::canonical_bytes(record).map_err(|error| {
        Error::new(
            8,
            "registration_invalid",
            format!("the registration cannot be formed: {error}"),
            json!({"record_reason": error.reason, "record_path": error.path}),
        )
    })?;
    data.push(b'\n');
    Ok(data)
}

pub(super) fn validate_registration(record: &Value) -> Result<(), Error> {
    records::validate("registration", record).map_err(|error| {
        Error::invalid(
            8,
            "registration_invalid",
            "the registration cannot be formed",
            &error,
        )
    })
}
