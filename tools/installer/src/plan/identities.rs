use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use crate::canonical;
use crate::records::graph::ModuleDescription;
use crate::records::keys::{self, CodeInputs};

use super::{Error, NativeInputs};

pub(super) const PROGRAM: &str = crate::kit::PROGRAM_NAME;
pub(super) const KIT_MANIFEST: &str = "runtime/maps/kit/sg_map_worker/kit.json";
pub(super) const MODEL_RECIPE: &[u8] =
    include_bytes!("../../../content_importer/recipes/model_catalogue.json");
const ENGINE_KEYS: [&str; 5] = ["version", "hash", "physics", "platform", "arch"];
const RECIPE_FILES: [(&str, &str, &[u8]); 5] = [
    (
        "actor_fact_members",
        "content_importer/recipes/actor_fact_members.json",
        include_bytes!("../../../content_importer/recipes/actor_fact_members.json"),
    ),
    (
        "audio_members",
        "content_importer/recipes/audio_members.json",
        include_bytes!("../../../content_importer/recipes/audio_members.json"),
    ),
    (
        "image_members",
        "content_importer/recipes/image_members.json",
        include_bytes!("../../../content_importer/recipes/image_members.json"),
    ),
    (
        "model_catalogue",
        "content_importer/recipes/model_catalogue.json",
        MODEL_RECIPE,
    ),
    (
        "navgraph_spacing",
        "content_importer/recipes/navgraph_spacing.json",
        include_bytes!("../../../content_importer/recipes/navgraph_spacing.json"),
    ),
];

pub(super) struct Digests {
    pub(super) module: String,
    pub(super) recipe: String,
}

pub(super) fn module(
    description: &ModuleDescription,
    native: &NativeInputs<'_>,
) -> Result<Digests, Error> {
    let module = keys::module_digest(
        description,
        CodeInputs {
            source_semantics: &[],
            worker: &[],
        },
        |name| implementation(name, native),
    )
    .map_err(key_error)?;
    let index: BTreeMap<_, _> = RECIPE_FILES
        .iter()
        .map(|(id, name, _)| ((*id).to_owned(), vec![(*name).to_owned()]))
        .collect();
    let recipe =
        keys::recipe_digest(&description.recipe_ids, &index, recipe_file).map_err(key_error)?;
    Ok(Digests { module, recipe })
}

fn implementation(name: &str, native: &NativeInputs<'_>) -> Result<(u64, String), String> {
    match name {
        PROGRAM if native.program_size > 0 && lower_hex64(native.program_sha256) => {
            Ok((native.program_size, native.program_sha256.to_owned()))
        }
        PROGRAM => Err("the native installer requires a verified size and SHA-256".to_owned()),
        KIT_MANIFEST => {
            let Some(tool) = native.maps else {
                return Err("the native map kit is unavailable".to_owned());
            };
            let path = tool.kit_dir.join("sg_map_worker/kit.json");
            canonical::sha256_file(&path).map_err(|error| format!("{}: {error}", path.display()))
        }
        _ => Err(format!("unknown native implementation file {name:?}")),
    }
}

fn recipe_file(path: &str) -> Result<(u64, String), String> {
    let Some((_, _, bytes)) = RECIPE_FILES.iter().find(|(_, name, _)| *name == path) else {
        return Err(format!("unknown embedded recipe file {path:?}"));
    };
    let size = u64::try_from(bytes.len()).map_err(|error| error.to_string())?;
    Ok((size, canonical::sha256_bytes(bytes)))
}

fn key_error(error: keys::Error) -> Error {
    match error {
        keys::Error::Packaging(error) => error.into(),
        error => Error::internal(
            "invalid_implementation_digest",
            error.to_string(),
            json!({}),
        ),
    }
}

pub(super) fn engine(identity: Option<&Value>, module: &str) -> Result<Value, Error> {
    let Some(identity) = identity else {
        return Err(Error::internal(
            "engine_identity_missing",
            format!(
                "module {module:?} runs the Godot worker and cannot be keyed without an engine identity"
            ),
            json!({"module_id": module}),
        ));
    };
    let missing: Vec<_> = ENGINE_KEYS
        .iter()
        .copied()
        .filter(|key| identity[*key].as_str().is_none_or(str::is_empty))
        .collect();
    if !missing.is_empty() {
        return Err(Error::internal(
            "engine_identity_missing",
            format!("the Godot worker's identity lacks {}", missing.join(", ")),
            json!({"module_id": module, "missing": missing}),
        ));
    }
    Ok(Value::Object(
        ENGINE_KEYS
            .iter()
            .map(|key| ((*key).to_owned(), identity[*key].clone()))
            .collect::<Map<_, _>>(),
    ))
}

fn lower_hex64(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}
