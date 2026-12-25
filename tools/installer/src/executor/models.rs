use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::Write;
use std::path::PathBuf;

use serde_json::{Value, json};

use crate::cli::Error;
use crate::members::{AssetEntry, OutputFile};
use crate::models::{self, Catalogue};
use crate::source::lanes;

use super::modules::{Build, Built};
use super::output;

const MANIFEST: &str = "asset_catalogue/manifest.json";
const INDEX: &str = "asset_catalogue/glb/glb-index.json";
const CLIENT: &[&str] = &["client"];
const RECIPE: &[u8] = include_bytes!("../../../content_importer/recipes/model_catalogue.json");

pub(super) fn build(context: &Build<'_, '_>) -> Result<Built, Error> {
    check_archive_options(context)?;
    let converted = models::from_snapshot(
        context.source,
        || context.options.cancelled(),
        |done, total, phase| context.events.progress(done, total, phase),
    )
    .map_err(model_error)?;
    context.options.checkpoint()?;
    let mut built = Built {
        metrics: metrics(&converted.catalogue)?,
        reads: converted.reads,
        ..Built::default()
    };
    let mut groups = BTreeMap::<u8, Vec<(&str, &[u8], &'static str)>>::new();
    for (path, data) in &converted.catalogue.files {
        let kind = models::kind(path).map_err(model_error)?;
        let group = match kind {
            "image" => 0,
            "model_payload" => 1,
            "model_glb" => 2,
            _ => 3,
        };
        groups.entry(group).or_default().push((path, data, kind));
    }
    for (group, items) in groups {
        let phase = ["textures", "payloads", "glb", ""][usize::from(group)];
        let total = items.len();
        for (index, (path, data, kind)) in items.into_iter().enumerate() {
            context.options.checkpoint()?;
            install(context, &mut built, path, data, kind)?;
            let done = index + 1;
            if !phase.is_empty() && (done.is_multiple_of(25) || done == total) {
                context.events.progress(done, total, phase);
            }
        }
    }
    context.options.checkpoint()?;
    Ok(built)
}

fn check_archive_options(context: &Build<'_, '_>) -> Result<(), Error> {
    let archives = context.source.profile.archives();
    for (index, archive) in archives.iter().enumerate() {
        let key = format!("archive_{index:03}");
        if context.node.spec.options[&key] != archive.path
            || context.node.spec.options[format!("{key}_sha256")] != archive.sha256
        {
            return Err(Error::new(
                4,
                "options_invalid",
                format!(
                    "the model node does not carry the pinned archive {}",
                    archive.path
                ),
            )
            .with_details(json!({"node": context.node.node_id, "archive": archive.path})));
        }
    }
    if archives.is_empty() {
        return Err(
            Error::new(4, "options_invalid", "the node carries no archive hashes")
                .with_details(json!({"node": context.node.node_id})),
        );
    }
    Ok(())
}

fn install(
    context: &Build<'_, '_>,
    built: &mut Built,
    path: &str,
    data: &[u8],
    kind: &'static str,
) -> Result<(), Error> {
    let asset_id = lanes::derived_asset_id(path)
        .map_err(|error| Error::new(4, error.reason, error.to_string()))?;
    let target = context.directories.staging.join(path);
    let parent = target
        .parent()
        .ok_or_else(|| Error::new(4, "output_path_rejected", "model output has no parent"))?;
    let _parent = crate::directories::pin_to(&context.directories.staging, parent, true)
        .map_err(|error| output::stage_io(context.node, parent, &error))?;
    File::create_new(&target)
        .and_then(|mut file| file.write_all(data))
        .map_err(|error| output::stage_io(context.node, &target, &error))?;
    built.outputs.push(OutputFile {
        path: path.into(),
        kind,
    });
    built.assets.push(AssetEntry {
        asset_id,
        kind,
        capabilities: CLIENT,
        outputs: [path.into()],
        depends_on: [],
    });
    Ok(())
}

fn metrics(catalogue: &Catalogue) -> Result<BTreeMap<String, u64>, Error> {
    let manifest = document(catalogue, MANIFEST)?;
    let index = document(catalogue, INDEX)?;
    let recipe: Value = serde_json::from_slice(RECIPE)
        .map_err(|error| Error::new(8, "recipe_invalid", error.to_string()))?;
    let entries = rows(&manifest["entries"]);
    let installed = installed_totals(catalogue)?;
    let (whole, absent) = whole_payloads(entries, rows(&recipe["whole_payloads"]), catalogue);
    let mut metrics = BTreeMap::from([
        ("textures".into(), installed.textures),
        ("texture_bytes".into(), installed.texture_bytes),
        ("payloads".into(), installed.payloads),
        ("payloads_whole".into(), whole as u64),
        (
            "payloads_cut".into(),
            installed.payloads.saturating_sub(whole as u64),
        ),
        ("payloads_uncut".into(), 0),
        ("payload_bytes_out".into(), installed.payload_bytes),
        ("whole_sources_missing".into(), absent as u64),
        ("glbs".into(), installed.glbs),
        ("glb_bytes".into(), installed.glb_bytes),
        ("models_offered".into(), entries.len() as u64),
        (
            "models_md3".into(),
            entries
                .iter()
                .filter(|entry| entry["format"] == "md3")
                .count() as u64,
        ),
        (
            "glb_failed".into(),
            rows(&index["entries"])
                .iter()
                .filter(|entry| entry["status"] == "failed")
                .count() as u64,
        ),
    ]);
    for status in ["imported", "partial", "failed", "unsupported"] {
        metrics.insert(
            format!("models_{status}"),
            entries
                .iter()
                .filter(|entry| entry["status"] == status)
                .count() as u64,
        );
    }
    Ok(metrics)
}

#[derive(Default)]
struct Totals {
    textures: u64,
    texture_bytes: u64,
    payloads: u64,
    payload_bytes: u64,
    glbs: u64,
    glb_bytes: u64,
}

fn installed_totals(catalogue: &Catalogue) -> Result<Totals, Error> {
    let mut installed = Totals::default();
    for (path, data) in &catalogue.files {
        match models::kind(path).map_err(model_error)? {
            "image" => {
                installed.textures += 1;
                installed.texture_bytes += data.len() as u64;
            }
            "model_payload" => {
                installed.payloads += 1;
                installed.payload_bytes += data.len() as u64;
            }
            "model_glb" => {
                installed.glbs += 1;
                installed.glb_bytes += data.len() as u64;
            }
            _ => {}
        }
    }
    Ok(installed)
}

fn whole_payloads(entries: &[Value], requested: &[Value], catalogue: &Catalogue) -> (usize, usize) {
    let requested: BTreeSet<_> = requested.iter().filter_map(Value::as_str).collect();
    let mut found = BTreeSet::new();
    let mut whole = BTreeSet::new();
    for entry in entries {
        let Some(source) = entry["source_path"].as_str() else {
            continue;
        };
        let source = source.to_lowercase();
        if !requested.contains(source.as_str()) {
            continue;
        }
        let Some(alias) = entry["runtime"]["path"].as_str() else {
            continue;
        };
        let Ok(asset) = lanes::asset_id_for_legacy_path(alias) else {
            continue;
        };
        let Ok(path) = lanes::output_path(&asset) else {
            continue;
        };
        found.insert(source);
        if catalogue.files.contains_key(&path) {
            whole.insert(path);
        }
    }
    (whole.len(), requested.len() - found.len())
}

fn rows(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}

fn document(catalogue: &Catalogue, path: &str) -> Result<Value, Error> {
    let bytes = catalogue.files.get(path).ok_or_else(|| {
        Error::new(
            4,
            "catalogue_failed",
            format!("model build did not write {path}"),
        )
    })?;
    serde_json::from_slice(bytes)
        .map_err(|error| Error::new(4, "catalogue_failed", format!("{path}: {error}")))
}

pub(super) fn validate(
    context: &Build<'_, '_>,
    outputs: &BTreeMap<String, PathBuf>,
) -> Result<Value, Error> {
    let mut catalogue = Catalogue {
        files: BTreeMap::new(),
    };
    for (name, path) in outputs {
        context.options.checkpoint()?;
        match output::read(&context.directories.staging, path) {
            Ok(bytes) => {
                catalogue.files.insert(name.clone(), bytes);
            }
            Err(error) => {
                return Ok(
                    json!([{"code": unreadable(name), "message": format!("{name}: {error}")}]),
                );
            }
        }
    }
    match models::validate(&catalogue, &context.source.profile) {
        Ok(()) => Ok(json!([])),
        Err(error) => {
            let message = error.to_string();
            let first = message.split_ascii_whitespace().next().unwrap_or_default();
            let code = if first.contains('_')
                && first
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte == b'_')
            {
                first
            } else {
                "model_output_invalid"
            };
            Ok(json!([{"code": code, "message": message}]))
        }
    }
}

fn unreadable(path: &str) -> &'static str {
    match path {
        MANIFEST => "manifest_unreadable",
        INDEX => "index_unreadable",
        _ => "output_unreadable",
    }
}

fn model_error(error: models::Error) -> Error {
    match error {
        models::Error::Cancelled => Error::cancelled(),
        models::Error::Source(error) => error.into(),
        error => Error::new(4, "catalogue_failed", error.to_string()),
    }
}
