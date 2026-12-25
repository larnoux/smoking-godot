use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Display;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use thiserror::Error;

use crate::canonical::{self, CanonicalError};

use super::graph::ModuleDescription;
use super::{PackagingError, RecordError, pointer};

pub const CACHE_SCHEMA: u32 = 1;

#[derive(Debug, Error)]
pub enum Error {
    #[error(transparent)]
    Packaging(#[from] PackagingError),
    #[error(transparent)]
    Canonical(#[from] CanonicalError),
    #[error(transparent)]
    Record(#[from] RecordError),
}

#[derive(Clone, Copy)]
pub struct CodeInputs<'a> {
    pub source_semantics: &'a [&'a str],
    pub worker: &'a [&'a str],
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, PartialOrd, Ord, Serialize)]
pub struct Dependency {
    pub node: String,
    pub build_key: String,
}

#[derive(Clone, Copy)]
pub struct BuildInput<'a> {
    pub module_id: &'a str,
    pub module_digest: &'a str,
    pub output_schema: &'a str,
    pub recipe_digest: &'a str,
    pub node_id: &'a str,
    pub options: &'a Value,
    pub engine: &'a Value,
    pub source_digest: &'a str,
    pub dependencies: &'a [Dependency],
}

#[derive(Serialize)]
struct FileEntry<'a> {
    path: &'a str,
    size: u64,
    sha256: String,
}

pub fn module_digest<E: Display>(
    description: &ModuleDescription,
    inputs: CodeInputs<'_>,
    mut files: impl FnMut(&str) -> Result<(u64, String), E>,
) -> Result<String, Error> {
    let worker = if description.uses_godot_worker {
        inputs.worker
    } else {
        &[]
    };
    let paths = description
        .implementation_files
        .iter()
        .map(String::as_str)
        .chain(inputs.source_semantics.iter().copied())
        .chain(worker.iter().copied());
    let entries = file_entries(paths, &mut files, &description.module_id)?;
    Ok(canonical::digest(
        "sg.content.module/1",
        &json!({
            "module_id": description.module_id,
            "module_version": description.module_version,
            "files": entries,
        }),
    )?)
}

pub fn recipe_digest<E: Display>(
    recipe_ids: &[String],
    recipes: &BTreeMap<String, Vec<String>>,
    mut files: impl FnMut(&str) -> Result<(u64, String), E>,
) -> Result<String, Error> {
    let ordered: BTreeSet<_> = recipe_ids.iter().collect();
    let mut entries = Vec::with_capacity(ordered.len());
    for recipe_id in ordered {
        let paths = recipes.get(recipe_id).ok_or_else(|| {
            PackagingError::internal(
                "unknown_recipe",
                format!("recipe '{recipe_id}' is not in the recipe index"),
                json!({"recipe_id": recipe_id}),
            )
        })?;
        let paths = file_entries(
            paths.iter().map(String::as_str),
            &mut files,
            &format!("recipe {recipe_id}"),
        )?;
        entries.push(json!({"recipe_id": recipe_id, "files": paths}));
    }
    Ok(canonical::digest(
        "sg.content.recipe/1",
        &json!({"recipes": entries}),
    )?)
}

pub fn build_key(input: BuildInput<'_>) -> Result<String, Error> {
    let mut dependencies: Vec<_> = input.dependencies.iter().collect();
    dependencies.sort_unstable();
    Ok(canonical::digest(
        "sg.content.build_key/1",
        &json!({
            "cache_schema": CACHE_SCHEMA,
            "module_id": input.module_id,
            "module_digest": input.module_digest,
            "output_schema": input.output_schema,
            "recipe_digest": input.recipe_digest,
            "node_id": input.node_id,
            "options": input.options,
            "engine": input.engine,
            "source_digest": input.source_digest,
            "dependencies": dependencies,
        }),
    )?)
}

pub fn recompute_build_key(record: &Value) -> Result<String, Error> {
    let entries = required(record, "dependencies", "")?
        .as_array()
        .ok_or_else(|| RecordError::new("wrong_type", "/dependencies"))?;
    let dependencies = entries
        .iter()
        .enumerate()
        .map(|(index, entry)| {
            let path = pointer("/dependencies", index);
            Ok(Dependency {
                node: required_text(entry, "node", &path)?.to_owned(),
                build_key: required_text(entry, "build_key", &path)?.to_owned(),
            })
        })
        .collect::<Result<Vec<_>, RecordError>>()?;
    build_key(BuildInput {
        module_id: required_text(record, "module_id", "")?,
        module_digest: required_text(record, "module_digest", "")?,
        output_schema: required_text(record, "output_schema", "")?,
        recipe_digest: required_text(record, "recipe_digest", "")?,
        node_id: required_text(record, "node_id", "")?,
        options: required(record, "options", "")?,
        engine: required(record, "engine", "")?,
        source_digest: required_text(record, "source_digest", "")?,
        dependencies: &dependencies,
    })
}

fn file_entries<'a, E: Display>(
    paths: impl IntoIterator<Item = &'a str>,
    files: &mut impl FnMut(&str) -> Result<(u64, String), E>,
    owner: &str,
) -> Result<Vec<FileEntry<'a>>, PackagingError> {
    let paths: BTreeSet<_> = paths.into_iter().collect();
    paths
        .into_iter()
        .map(|path| {
            let (size, sha256) = files(path).map_err(|error| {
                PackagingError::internal(
                    "implementation_file_missing",
                    format!("{owner}: cannot resolve '{path}': {error}"),
                    json!({"owner": owner, "path": path}),
                )
            })?;
            Ok(FileEntry { path, size, sha256 })
        })
        .collect()
}

fn required<'a>(record: &'a Value, field: &str, path: &str) -> Result<&'a Value, RecordError> {
    let object = record
        .as_object()
        .ok_or_else(|| RecordError::new("wrong_type", path))?;
    object
        .get(field)
        .ok_or_else(|| RecordError::new("missing_field", &pointer(path, field)))
}

fn required_text<'a>(record: &'a Value, field: &str, path: &str) -> Result<&'a str, RecordError> {
    required(record, field, path)?
        .as_str()
        .ok_or_else(|| RecordError::new("wrong_type", &pointer(path, field)))
}
