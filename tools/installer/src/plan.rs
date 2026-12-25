mod identities;
mod registry;

use std::collections::{BTreeMap, BTreeSet};

use serde::Serialize;
use serde_json::{Value, json};

use crate::process::CancelToken;
use crate::records::graph::{Graph, Node, NodeSpec};
use crate::records::keys::{self, BuildInput, Dependency};
use crate::source::SourceSnapshot;
use crate::stage::MapsToolchain;
use crate::store::{CachedArtifact, Lookup, Store};

#[derive(Clone, Copy)]
pub struct NativeInputs<'a> {
    pub program_sha256: &'a str,
    pub program_size: u64,
    pub maps: Option<&'a MapsToolchain>,
    pub map_ids: Option<&'a [String]>,
    pub engine: Option<&'a Value>,
    pub cancel: Option<&'a CancelToken>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Action {
    Build,
    Reuse,
}

impl Action {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Build => "build",
            Self::Reuse => "reuse",
        }
    }
}

#[derive(Clone, Debug)]
pub struct PlanNode {
    pub reference: String,
    pub module_id: String,
    pub node_id: String,
    pub spec: NodeSpec,
    pub build_key: String,
    pub module_digest: String,
    pub output_schema: String,
    pub recipe_digest: String,
    pub engine: Option<Value>,
    pub dependencies: Vec<Dependency>,
    pub action: Action,
    pub reason: &'static str,
    pub artifact: Option<CachedArtifact>,
}

#[derive(Debug)]
pub struct Plan {
    pub profile: String,
    pub source: Value,
    pub requested_capabilities: Vec<String>,
    pub removed_capabilities: Vec<String>,
    pub nodes: Vec<PlanNode>,
}

impl Plan {
    #[must_use]
    pub fn report(&self) -> Value {
        let build_count = self
            .nodes
            .iter()
            .filter(|node| node.action == Action::Build)
            .count();
        json!({
            "profile": self.profile, "requested_capabilities": self.requested_capabilities,
            "removed_capabilities": self.removed_capabilities, "nodes": report_nodes(&self.nodes, "node"),
            "build_count": build_count, "reuse_count": self.nodes.len() - build_count,
        })
    }

    #[must_use]
    pub fn command_report(&self) -> Value {
        json!({
            "nodes": report_nodes(&self.nodes, "ref"),
            "capabilities_requested": self.requested_capabilities,
            "capabilities_removed": self.removed_capabilities,
        })
    }
}

fn report_nodes(nodes: &[PlanNode], reference_key: &str) -> Vec<Value> {
    nodes.iter().map(|node| json!({
        (reference_key): node.reference, "build_key": node.build_key, "action": node.action, "reason": node.reason,
    })).collect()
}

#[derive(Debug, Serialize, thiserror::Error)]
#[error("{message}")]
pub struct Error {
    pub exit_code: u8,
    pub reason: &'static str,
    pub message: String,
    pub details: Value,
}

impl Error {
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

    fn internal(reason: &'static str, message: impl Into<String>, details: Value) -> Self {
        Self::new(8, reason, message, details)
    }
}

impl From<crate::records::PackagingError> for Error {
    fn from(error: crate::records::PackagingError) -> Self {
        Self::new(error.exit_code, error.reason, error.message, error.details)
    }
}

impl From<crate::store::Error> for Error {
    fn from(error: crate::store::Error) -> Self {
        Self::new(error.exit_code, error.reason, error.message, error.details)
    }
}

pub fn requested_capabilities(
    profile: &str,
    replace: bool,
    active: &[String],
) -> Result<(Vec<String>, Vec<String>), Error> {
    let wanted: BTreeSet<_> = match profile {
        "client" => ["client", "server"].into_iter().collect(),
        "server" => std::iter::once("server").collect(),
        _ => {
            return Err(Error::new(
                2,
                "unknown_profile",
                format!("unknown profile {profile:?}"),
                json!({"profile": profile}),
            ));
        }
    };
    let active: BTreeSet<_> = active.iter().map(String::as_str).collect();
    if replace {
        return Ok((
            wanted.iter().map(|value| (*value).to_owned()).collect(),
            active
                .difference(&wanted)
                .map(|value| (*value).to_owned())
                .collect(),
        ));
    }
    Ok((
        wanted
            .union(&active)
            .map(|value| (*value).to_owned())
            .collect(),
        Vec::new(),
    ))
}

pub fn make_plan(
    store: &Store,
    source: &SourceSnapshot,
    profile: &str,
    replace: bool,
    active_capabilities: &[String],
    native: &NativeInputs<'_>,
) -> Result<Plan, Error> {
    let (requested_capabilities, removed_capabilities) =
        requested_capabilities(profile, replace, active_capabilities)?;
    checkpoint(native.cancel)?;
    let graph = registry::collect(source, native)?;
    let selected = graph.closure(graph.order.iter().filter_map(|reference| {
        graph.nodes[reference]
            .spec
            .capabilities
            .iter()
            .any(|cap| requested_capabilities.contains(cap))
            .then_some(reference.as_str())
    }))?;
    let nodes = Planner {
        store,
        source_digest: &source.source_digest,
        native,
    }
    .resolve(&graph, &selected)?;
    Ok(Plan {
        profile: profile.to_owned(),
        source: source.record.clone(),
        requested_capabilities,
        removed_capabilities,
        nodes,
    })
}

struct Planner<'a> {
    store: &'a Store,
    source_digest: &'a str,
    native: &'a NativeInputs<'a>,
}

impl Planner<'_> {
    fn resolve(&self, graph: &Graph, selected: &BTreeSet<String>) -> Result<Vec<PlanNode>, Error> {
        let mut module_keys = BTreeMap::new();
        let mut node_keys = BTreeMap::new();
        let mut outputs = Vec::with_capacity(selected.len());
        for reference in &graph.order {
            if !selected.contains(reference) {
                continue;
            }
            checkpoint(self.native.cancel)?;
            let node = &graph.nodes[reference];
            let description = &graph.descriptions[&node.module_id];
            let engine = if description.uses_godot_worker {
                Some(identities::engine(
                    self.native.engine,
                    &description.module_id,
                )?)
            } else {
                None
            };
            let digests = match module_keys.entry(description.module_id.as_str()) {
                std::collections::btree_map::Entry::Occupied(entry) => entry.into_mut(),
                std::collections::btree_map::Entry::Vacant(entry) => {
                    entry.insert(identities::module(description, self.native)?)
                }
            };
            let dependencies = dependencies(node, &node_keys)?;
            let build_key = self.key(node, description, digests, engine.as_ref(), &dependencies)?;
            let (action, reason, artifact) = match self.store.lookup_artifact(&build_key)? {
                Lookup::Hit(artifact) => (Action::Reuse, "cache_hit", Some(artifact)),
                Lookup::Miss(reason) => (Action::Build, reason, None),
            };
            node_keys.insert(reference.as_str(), build_key.clone());
            outputs.push(PlanNode {
                reference: reference.clone(),
                module_id: node.module_id.clone(),
                node_id: node.spec.node_id.clone(),
                spec: node.spec.clone(),
                build_key,
                module_digest: digests.module.clone(),
                output_schema: description.output_schema.clone(),
                recipe_digest: digests.recipe.clone(),
                engine,
                dependencies,
                action,
                reason,
                artifact,
            });
        }
        checkpoint(self.native.cancel)?;
        Ok(outputs)
    }

    fn key(
        &self,
        node: &Node,
        description: &crate::records::graph::ModuleDescription,
        digests: &identities::Digests,
        engine: Option<&Value>,
        dependencies: &[Dependency],
    ) -> Result<String, Error> {
        keys::build_key(BuildInput {
            module_id: &node.module_id,
            module_digest: &digests.module,
            output_schema: &description.output_schema,
            recipe_digest: &digests.recipe,
            node_id: &node.spec.node_id,
            options: &node.spec.options,
            engine: engine.unwrap_or(&Value::Null),
            source_digest: self.source_digest,
            dependencies,
        })
        .map_err(|error| {
            Error::internal(
                "invalid_node_options",
                format!(
                    "node {:?}: its options or engine have no canonical form: {error}",
                    node.reference
                ),
                json!({"node": node.reference}),
            )
        })
    }
}

fn dependencies(node: &Node, keys: &BTreeMap<&str, String>) -> Result<Vec<Dependency>, Error> {
    let references: BTreeSet<_> = node.spec.depends_on.iter().collect();
    references
        .into_iter()
        .map(|reference| {
            let build_key = keys.get(reference.as_str()).ok_or_else(|| {
                Error::internal(
                    "unknown_dependency",
                    format!(
                        "node {:?} has no planned key for {reference:?}",
                        node.reference
                    ),
                    json!({"node": node.reference, "dependency": reference}),
                )
            })?;
            Ok(Dependency {
                node: reference.clone(),
                build_key: build_key.clone(),
            })
        })
        .collect()
}

fn checkpoint(cancel: Option<&CancelToken>) -> Result<(), Error> {
    if cancel.is_some_and(CancelToken::is_cancelled) {
        return Err(Error::new(
            7,
            "cancelled",
            "the run was cancelled",
            json!({}),
        ));
    }
    Ok(())
}
