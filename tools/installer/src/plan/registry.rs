use std::collections::HashSet;

use serde_json::{Map, Value, json};

use crate::canonical;
use crate::map_build::module as maps;
use crate::members::{self, Module};
use crate::records::graph::{self, Graph, ModuleDescription, NodeSpec};
use crate::source::{SourceSnapshot, is_normalized_rel_path};

use super::identities::{KIT_MANIFEST, MODEL_RECIPE, PROGRAM};
use super::{Error, NativeInputs, checkpoint};

const PROFILE: &str = "sg11";
const COPY_MODULES: [Module; 3] = [Module::Audio, Module::Images, Module::ActorFacts];

pub(super) fn collect(source: &SourceSnapshot, native: &NativeInputs<'_>) -> Result<Graph, Error> {
    let profile = source.profile.profile_id();
    let archives: Vec<_> = source
        .profile
        .archives()
        .iter()
        .map(|archive| archive.path.as_str())
        .collect();
    let mut modules = Vec::new();
    for module in COPY_MODULES {
        checkpoint(native.cancel)?;
        let (description, nodes) = copied(module, profile, &archives)?;
        modules.push((description, nodes));
    }
    modules.push((models_description(), models_nodes(source)?));
    checkpoint(native.cancel)?;
    let map_node = maps::plan(source, native.maps, native.map_ids)
        .map_err(|error| Error::new(3, error.reason, error.message, error.details))?;
    modules.push((
        maps::description(vec![PROGRAM.into(), KIT_MANIFEST.into()]),
        map_node.into_iter().collect(),
    ));
    Ok(graph::build_graph(modules)?)
}

fn copied(
    module: Module,
    profile: &str,
    archives: &[&str],
) -> Result<(ModuleDescription, Vec<NodeSpec>), Error> {
    let original = module.describe();
    let description = ModuleDescription {
        module_id: original.module_id.into(),
        module_version: original.module_version.into(),
        output_schema: original.output_schema.into(),
        implementation_files: vec![PROGRAM.into()],
        recipe_ids: vec![module.recipe_id().into()],
        uses_godot_worker: false,
        depends_on: Vec::new(),
    };
    let spec = module
        .plan(profile, archives)
        .map_err(|error| member_error(&error))?;
    let nodes = spec
        .into_iter()
        .map(|node| NodeSpec {
            node_id: node.node_id.into(),
            depends_on: Vec::new(),
            capabilities: node.capabilities.iter().map(|cap| (*cap).into()).collect(),
            options: json!(node.options),
        })
        .collect();
    Ok((description, nodes))
}

fn member_error(error: &members::Error) -> Error {
    let details = match error {
        members::Error::RecipeInvalid { recipe, why } => {
            json!({"recipe": format!("{recipe}.json"), "why": why})
        }
        members::Error::ArchiveUnknown {
            module_id,
            recipe,
            archive,
        } => json!({"module_id": module_id, "recipe": recipe, "archive": archive}),
        _ => json!({}),
    };
    Error::new(
        error.exit_code(),
        error.reason(),
        error.to_string(),
        details,
    )
}

fn models_description() -> ModuleDescription {
    ModuleDescription {
        module_id: "models".into(),
        module_version: 1,
        output_schema: "sg.content.models/1".into(),
        implementation_files: vec![PROGRAM.into()],
        recipe_ids: vec!["model_catalogue".into()],
        uses_godot_worker: false,
        depends_on: Vec::new(),
    }
}

fn models_nodes(source: &SourceSnapshot) -> Result<Vec<NodeSpec>, Error> {
    if source.profile.profile_id() != PROFILE {
        return Ok(Vec::new());
    }
    validate_models_recipe()?;
    let mut options = Map::new();
    options.insert("profile_id".into(), json!(PROFILE));
    for (index, archive) in source.profile.archives().iter().enumerate() {
        options.insert(format!("archive_{index:03}"), json!(archive.path));
        options.insert(format!("archive_{index:03}_sha256"), json!(archive.sha256));
    }
    Ok(vec![NodeSpec {
        node_id: "catalogue".into(),
        options: Value::Object(options),
        depends_on: Vec::new(),
        capabilities: vec!["client".to_owned()],
    }])
}

fn invalid_recipe(why: &str) -> Error {
    Error::internal(
        "recipe_invalid",
        format!("recipe model_catalogue.json: {why}"),
        json!({"recipe": "model_catalogue.json", "why": why}),
    )
}

fn validate_models_recipe() -> Result<(), Error> {
    let recipe = canonical::parse_document(MODEL_RECIPE)
        .map_err(|error| invalid_recipe(&format!("unreadable: {error}")))?;
    let fields = ["schema", "module_id", "fps", "whole_payloads", "provenance"];
    if recipe.as_object().is_none_or(|value| {
        value.len() != fields.len() || fields.iter().any(|field| !value.contains_key(*field))
    }) {
        return Err(invalid_recipe(
            "expected an object with exactly schema, module_id, fps, whole_payloads and provenance",
        ));
    }
    if recipe["schema"] != "sg.content.recipe.model_catalogue/1" {
        return Err(invalid_recipe(
            "schema is not sg.content.recipe.model_catalogue/1",
        ));
    }
    if recipe["module_id"] != "models" {
        return Err(invalid_recipe("module_id is not models"));
    }
    if recipe["fps"].as_u64().is_none_or(|fps| fps == 0) {
        return Err(invalid_recipe("fps must be a positive integer"));
    }
    let mut seen = HashSet::new();
    if recipe["whole_payloads"].as_array().is_none_or(|items| {
        items.iter().any(|item| {
            item.as_str()
                .is_none_or(|path| !is_normalized_rel_path(path) || !seen.insert(path))
        })
    }) {
        return Err(invalid_recipe(
            "whole_payloads must be a list of distinct lowercase normalized source paths",
        ));
    }
    if recipe["provenance"]
        .as_str()
        .is_none_or(|value| value.trim().is_empty())
    {
        return Err(invalid_recipe(
            "provenance must say where the values come from",
        ));
    }
    Ok(())
}
