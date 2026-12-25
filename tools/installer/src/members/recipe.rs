use std::collections::{BTreeMap, HashSet};

use serde::{Deserialize, Deserializer, Serialize};

use crate::source::{Occurrence, is_normalized_rel_path, lanes};

use super::{
    AssetEntry, CopyPlan, Error, Module, NodeOptions, NodeSpec, OutputFile, PROFILE, PlannedMember,
    extension, filename,
};

const SCHEMA: &str = "sg.content.recipe.members/1";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Document {
    schema: String,
    module_id: String,
    provenance: String,
    selections: Vec<Selection>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Selection {
    pub archive: String,
    pub root: String,
    pub extensions: Vec<String>,
    #[serde(
        default,
        deserialize_with = "nonempty_names",
        skip_serializing_if = "Vec::is_empty"
    )]
    pub names: Vec<String>,
    pub required: bool,
}

#[derive(Debug, Serialize)]
pub struct Recipe {
    pub recipe_id: &'static str,
    pub module_id: &'static str,
    pub provenance: String,
    pub selections: Vec<Selection>,
    #[serde(skip)]
    module: Module,
}

impl Selection {
    #[must_use]
    pub fn selects(&self, member: &str) -> bool {
        if !self.root.is_empty()
            && !member
                .strip_prefix(&self.root)
                .is_some_and(|tail| tail.starts_with('/'))
        {
            return false;
        }
        let name = filename(member);
        extension(name).is_some_and(|ext| self.extensions.iter().any(|wanted| wanted == ext))
            && (self.names.is_empty() || self.names.iter().any(|wanted| wanted == name))
    }

    #[must_use]
    pub fn describe(&self) -> String {
        let folder = if self.root.is_empty() {
            String::new()
        } else {
            format!("{}/", self.root)
        };
        let patterns = self
            .extensions
            .iter()
            .map(|ext| format!("*.{ext}"))
            .collect::<Vec<_>>()
            .join(",");
        let names = if self.names.is_empty() {
            String::new()
        } else {
            format!(" named {}", self.names.join(","))
        };
        format!("{}::{folder}{patterns}{names}", self.archive)
    }
}

impl Recipe {
    pub fn plan(&self, profile_id: &str, archives: &[&str]) -> Result<Option<NodeSpec>, Error> {
        if profile_id != PROFILE {
            return Ok(None);
        }
        self.check_archives(archives)?;
        Ok(Some(NodeSpec {
            node_id: if self.module == Module::Audio {
                "wav"
            } else {
                "members"
            },
            options: NodeOptions {
                profile_id: PROFILE,
                recipe_id: self.recipe_id,
            },
            depends_on: [],
            capabilities: self.module.capabilities(),
        }))
    }

    pub fn select<'a>(
        &self,
        archives: &[&str],
        occurrences: impl IntoIterator<Item = &'a Occurrence>,
    ) -> Result<CopyPlan<'a>, Error> {
        self.check_archives(archives)?;
        let mut listings = BTreeMap::<&str, Vec<_>>::new();
        for occurrence in occurrences {
            listings
                .entry(&occurrence.archive)
                .or_default()
                .push(occurrence);
        }
        let mut seen = HashSet::new();
        let mut selected = Vec::new();
        let mut missing = Vec::new();
        for selection in &self.selections {
            let mut found = false;
            for &occurrence in listings
                .get(selection.archive.as_str())
                .into_iter()
                .flatten()
            {
                if selection.selects(&occurrence.member) {
                    found = true;
                    let asset_id = occurrence.asset_id();
                    if seen.insert(asset_id.clone()) {
                        selected.push(make_entry(self.module, occurrence, asset_id)?);
                    }
                }
            }
            if !found && selection.required {
                missing.push(selection.describe());
            }
        }
        if !missing.is_empty() {
            return Err(Error::RequiredMembersMissing {
                module_id: self.module_id,
                selections: missing,
            });
        }
        Ok(CopyPlan {
            module: self.module,
            members: selected,
        })
    }

    fn check_archives(&self, archives: &[&str]) -> Result<(), Error> {
        for selection in &self.selections {
            if !archives.contains(&selection.archive.as_str()) {
                return Err(Error::ArchiveUnknown {
                    module_id: self.module_id,
                    recipe: self.recipe_id,
                    archive: selection.archive.clone(),
                });
            }
        }
        Ok(())
    }
}

fn make_entry(
    module: Module,
    occurrence: &Occurrence,
    asset_id: String,
) -> Result<PlannedMember<'_>, Error> {
    let path = lanes::output_path(&asset_id)?;
    let kind = module.kind(&occurrence.member)?;
    Ok(PlannedMember {
        occurrence,
        output: OutputFile {
            path: path.clone(),
            kind,
        },
        asset: AssetEntry {
            asset_id,
            kind,
            capabilities: module.capabilities(),
            outputs: [path],
            depends_on: [],
        },
    })
}

pub(super) fn parse(module: Module, bytes: &[u8]) -> Result<Recipe, Error> {
    let invalid = |why| Error::RecipeInvalid {
        recipe: module.recipe_id(),
        why,
    };
    let shape: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|error| invalid(format!("unreadable: {error}")))?;
    if !shape.is_object()
        || !shape
            .get("selections")
            .and_then(serde_json::Value::as_array)
            .is_some_and(|rows| rows.iter().all(serde_json::Value::is_object))
    {
        return Err(invalid(
            "expected an object with a list of selection objects".into(),
        ));
    }
    let raw: Document =
        serde_json::from_slice(bytes).map_err(|error| invalid(format!("unreadable: {error}")))?;
    if raw.schema != SCHEMA {
        return Err(invalid(format!(
            "schema is {:?}, not '{SCHEMA}'",
            raw.schema
        )));
    }
    if raw.module_id != module.id() {
        return Err(invalid(format!(
            "module_id is {:?}, the module is '{}'",
            raw.module_id,
            module.id()
        )));
    }
    if raw
        .provenance
        .chars()
        .all(|c| c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c))
    {
        return Err(invalid(
            "provenance must say where the list comes from".to_owned(),
        ));
    }
    if raw.selections.is_empty() {
        return Err(invalid("selections must be a non-empty array".to_owned()));
    }
    for (index, selection) in raw.selections.iter().enumerate() {
        check_selection(module, selection)
            .map_err(|why| invalid(format!("selection {index}: {why}")))?;
        if raw.selections[..index].contains(selection) {
            return Err(invalid(format!(
                "selection {index}: the same selection is listed twice"
            )));
        }
    }
    Ok(Recipe {
        recipe_id: module.recipe_id(),
        module_id: module.id(),
        provenance: raw.provenance,
        selections: raw.selections,
        module,
    })
}

fn check_selection(module: Module, selection: &Selection) -> Result<(), String> {
    if lanes::archive_lane(&selection.archive).is_none() {
        let names = lanes::ARCHIVE_LANES
            .iter()
            .map(|(name, _)| *name)
            .collect::<Vec<_>>()
            .join(", ");
        return Err(format!(
            "archive {:?} has no lane ({names})",
            selection.archive
        ));
    }
    if !selection.root.is_empty() && !is_normalized_rel_path(&selection.root) {
        return Err(format!(
            "root {:?} is neither empty nor a normalized relative path",
            selection.root
        ));
    }
    if selection.extensions.is_empty()
        || !valid_names(&selection.extensions)
        || selection.extensions.iter().any(|value| value.contains('.'))
    {
        return Err(
            "extensions must be a non-empty list of distinct lowercase extensions without the dot"
                .to_owned(),
        );
    }
    if !valid_names(&selection.names) {
        return Err("names must be a non-empty list of distinct lowercase file names".to_owned());
    }
    let named = !selection.names.is_empty()
        && selection
            .names
            .iter()
            .all(|name| module.by_name(name).is_some());
    for ext in &selection.extensions {
        if !named && module.by_extension(ext).is_none() {
            return Err(format!(
                "module {} has no kind for extension {ext:?}",
                module.id()
            ));
        }
    }
    Ok(())
}

fn valid_names(names: &[String]) -> bool {
    let mut unique = HashSet::new();
    names.iter().all(|name| {
        !name.is_empty()
            && !name.contains('/')
            && *name == name.to_lowercase()
            && unique.insert(name)
    })
}

fn nonempty_names<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<String>, D::Error> {
    let names = Vec::deserialize(deserializer)?;
    if names.is_empty() {
        return Err(serde::de::Error::custom(
            "names must be a non-empty list of distinct lowercase file names",
        ));
    }
    Ok(names)
}
