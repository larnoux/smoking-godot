use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{PackagingError, is_path_segment, schema};

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct ModuleDescription {
    pub module_id: String,
    pub module_version: u64,
    pub output_schema: String,
    pub implementation_files: Vec<String>,
    pub recipe_ids: Vec<String>,
    pub uses_godot_worker: bool,
    pub depends_on: Vec<String>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct NodeSpec {
    pub node_id: String,
    pub options: Value,
    pub depends_on: Vec<String>,
    pub capabilities: Vec<String>,
}

#[derive(Clone, Debug)]
pub struct Node {
    pub reference: String,
    pub module_id: String,
    pub spec: NodeSpec,
}

#[derive(Debug)]
pub struct Graph {
    pub descriptions: BTreeMap<String, ModuleDescription>,
    pub nodes: BTreeMap<String, Node>,
    pub order: Vec<String>,
}

impl Graph {
    pub fn closure<'a>(
        &'a self,
        roots: impl IntoIterator<Item = &'a str>,
    ) -> Result<BTreeSet<String>, PackagingError> {
        let mut pending: Vec<_> = roots.into_iter().collect();
        let mut seen = BTreeSet::new();
        while let Some(reference) = pending.pop() {
            if !seen.contains(reference) {
                let node = self.nodes.get(reference).ok_or_else(|| {
                    PackagingError::internal(
                        "unknown_dependency",
                        format!("node '{reference}' does not exist"),
                        json!({"node": reference}),
                    )
                })?;
                seen.insert(reference.to_owned());
                pending.extend(node.spec.depends_on.iter().map(String::as_str));
            }
        }
        Ok(seen)
    }
}

pub fn check_identifier(identifier: &str, module_id: &str) -> Result<(), PackagingError> {
    if schema::identifier(identifier) && is_path_segment(identifier) {
        return Ok(());
    }
    Err(PackagingError::internal(
        "invalid_identifier",
        format!(
            "module '{module_id}': {identifier:?} is not a valid identifier (one lower-case path segment of [a-z0-9_.-], not starting with . or - and not a device name)"
        ),
        json!({"module_id": module_id, "identifier": identifier}),
    ))
}

pub fn build_graph(
    entries: impl IntoIterator<Item = (ModuleDescription, Vec<NodeSpec>)>,
) -> Result<Graph, PackagingError> {
    let entries: Vec<_> = entries.into_iter().collect();
    for (description, specs) in &entries {
        check_identifier(&description.module_id, &description.module_id)?;
        for spec in specs {
            check_identifier(&spec.node_id, &description.module_id)?;
        }
    }
    let mut descriptions = BTreeMap::new();
    let mut nodes = BTreeMap::new();
    for (description, specs) in entries {
        let module_id = &description.module_id;
        if descriptions.contains_key(module_id) {
            return Err(PackagingError::internal(
                "duplicate_module",
                format!("module '{module_id}' is registered twice"),
                json!({"module_id": module_id}),
            ));
        }
        for spec in specs {
            let reference = format!("{module_id}/{}", spec.node_id);
            if nodes.contains_key(&reference) {
                return Err(PackagingError::internal(
                    "duplicate_node",
                    format!("node '{reference}' is declared twice"),
                    json!({"node": reference}),
                ));
            }
            nodes.insert(
                reference.clone(),
                Node {
                    reference,
                    module_id: module_id.clone(),
                    spec,
                },
            );
        }
        descriptions.insert(module_id.clone(), description);
    }
    check_dependencies(&descriptions, &nodes)?;
    let order = order(&nodes)?;
    Ok(Graph {
        descriptions,
        nodes,
        order,
    })
}

fn check_dependencies(
    descriptions: &BTreeMap<String, ModuleDescription>,
    nodes: &BTreeMap<String, Node>,
) -> Result<(), PackagingError> {
    for (module, description) in descriptions {
        for dependency in &description.depends_on {
            if !descriptions.contains_key(dependency) {
                return Err(PackagingError::internal(
                    "unknown_dependency",
                    format!(
                        "module '{module}' depends on module '{dependency}', which is not registered"
                    ),
                    json!({"module_id": module, "dependency": dependency}),
                ));
            }
        }
    }
    for (reference, node) in nodes {
        for dependency in &node.spec.depends_on {
            if !nodes.contains_key(dependency) {
                return Err(PackagingError::internal(
                    "unknown_dependency",
                    format!("node '{reference}' depends on '{dependency}', which does not exist"),
                    json!({"node": reference, "dependency": dependency}),
                ));
            }
        }
    }
    for (reference, node) in nodes {
        let module = &node.module_id;
        let declared = &descriptions[module].depends_on;
        for dependency in &node.spec.depends_on {
            let needed = &nodes[dependency].module_id;
            if needed != module && !declared.contains(needed) {
                return Err(PackagingError::internal(
                    "dependency_on_undeclared_module",
                    format!(
                        "node '{reference}' depends on '{dependency}' but module '{module}' does not list module '{needed}' in depends_on"
                    ),
                    json!({"node": reference, "dependency": dependency, "module_id": module, "dependency_module": needed}),
                ));
            }
        }
    }
    Ok(())
}

fn order(nodes: &BTreeMap<String, Node>) -> Result<Vec<String>, PackagingError> {
    let mut remaining = BTreeMap::new();
    let mut dependents = BTreeMap::<_, Vec<_>>::new();
    let mut ready = BTreeSet::new();
    for (reference, node) in nodes {
        let reference = reference.as_str();
        let dependencies: BTreeSet<_> = node.spec.depends_on.iter().map(String::as_str).collect();
        remaining.insert(reference, dependencies.len());
        if dependencies.is_empty() {
            ready.insert(reference);
        }
        for dependency in dependencies {
            dependents.entry(dependency).or_default().push(reference);
        }
    }
    let mut ordered = Vec::with_capacity(nodes.len());
    while let Some(reference) = ready.pop_first() {
        ordered.push(reference.to_owned());
        for &dependent in dependents.get(reference).into_iter().flatten() {
            if let Some(count) = remaining.get_mut(dependent) {
                *count -= 1;
                if *count == 0 {
                    ready.insert(dependent);
                }
            }
        }
    }
    if ordered.len() != nodes.len() {
        let stuck = remaining
            .into_iter()
            .filter_map(|(reference, count)| (count != 0).then_some(reference))
            .collect();
        return Err(cycle_error(nodes, &stuck));
    }
    Ok(ordered)
}

fn cycle_error<'a>(nodes: &'a BTreeMap<String, Node>, stuck: &BTreeSet<&'a str>) -> PackagingError {
    let mut path = Vec::new();
    let mut visited = BTreeMap::new();
    let mut next = stuck.first().copied();
    while let Some(reference) = next {
        if let Some(first) = visited.insert(reference, path.len()) {
            path.drain(..first);
            break;
        }
        path.push(reference);
        next = nodes[reference]
            .spec
            .depends_on
            .iter()
            .map(String::as_str)
            .filter(|dependency| stuck.contains(dependency))
            .min();
    }
    if let Some((start, _)) = path
        .iter()
        .enumerate()
        .min_by_key(|(_, reference)| *reference)
    {
        path.rotate_left(start);
    }
    let loop_path = path
        .iter()
        .copied()
        .chain(path.first().copied())
        .collect::<Vec<_>>()
        .join(" -> ");
    PackagingError::internal(
        "dependency_cycle",
        format!("dependency cycle: {loop_path}"),
        json!({"cycle": path}),
    )
}
