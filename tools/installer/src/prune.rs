mod ladders;
mod topology;
mod verdicts;
mod waypoints;

use std::cell::Cell;
use std::collections::HashSet;

use num_traits::ToPrimitive;
use serde_json::{Map, Value, json};
use thiserror::Error;

use crate::navgraph::{Conditional, Graph, LadderLink};

use self::ladders::{cut_traps, renumber_ladders, update_ladder_header};
use self::topology::components;
use self::verdicts::{Classified, Verdicts};
use self::waypoints::Waypoints;

const BIDIRECTIONAL: i32 = 0x100;

#[derive(Debug, Error)]
pub enum Error {
    #[error("navigation pruning was cancelled")]
    Cancelled,
    #[error("the reject list was produced against a different graph")]
    GraphIdentity,
    #[error("the reject list was produced against a different bsp")]
    BspIdentity,
    #[error("invalid engine navigation report: {0}")]
    Report(#[from] serde_json::Error),
    #[error("graph position/attribute or edge/cost counts differ")]
    BlockCounts,
    #[error("waypoint index {0} is not in the graph")]
    WaypointIndex(i32),
    #[error("reseated waypoint {0} is also listed in rejected_waypoints")]
    RejectedReseat(i32),
    #[error("door swing record {0:?} is not valid")]
    DoorSwing([i32; 4]),
    #[error("conditional entity index {0} is outside conditional_entities")]
    EntityIndex(i32),
    #[error("navigation graph index exceeds binary record range")]
    IndexRange,
    #[error("invalid ladders metadata field {0}")]
    LadderMetadata(&'static str),
    #[error("navgraph_ladder_invalid")]
    InvalidLadder,
    #[error("navigation coordinate is outside the finite float32 range")]
    CoordinateRange,
}

impl Error {
    #[must_use]
    pub const fn reason(&self) -> &'static str {
        match self {
            Self::Cancelled => "cancelled",
            Self::GraphIdentity => "rejects_for_another_graph",
            Self::BspIdentity => "rejects_for_another_bsp",
            _ => "prune_refused",
        }
    }
}

pub(crate) struct Checkpoint<'a> {
    cancel: &'a dyn Fn() -> bool,
    ticks: Cell<u8>,
}

impl<'a> Checkpoint<'a> {
    pub(crate) fn new(cancel: &'a dyn Fn() -> bool) -> Self {
        Self {
            cancel,
            ticks: Cell::new(0),
        }
    }

    pub(crate) fn poll(&self) -> Result<(), Error> {
        if (self.cancel)() {
            Err(Error::Cancelled)
        } else {
            Ok(())
        }
    }

    pub(crate) fn tick(&self) -> Result<(), Error> {
        let ticks = self.ticks.get().wrapping_add(1);
        self.ticks.set(ticks);
        if ticks == 0 {
            self.poll()?;
        }
        Ok(())
    }
}

#[derive(Clone, Copy)]
struct Edge {
    source: usize,
    target: usize,
    travel: i32,
    cost: f32,
}

impl Edge {
    fn bidirectional(self) -> bool {
        self.travel & BIDIRECTIONAL != 0
    }

    fn indices(self) -> (usize, usize) {
        (self.source, self.target)
    }
}

fn vertex(id: i32, count: usize) -> Result<usize, Error> {
    asset_index(id)
        .filter(|index| *index < count)
        .ok_or(Error::WaypointIndex(id))
}

fn graph_edges(graph: &Graph, check: &Checkpoint<'_>) -> Result<Vec<Edge>, Error> {
    let count = graph.positions.len();
    if graph.attributes.len() != count || graph.edges.len() != graph.costs.len() {
        return Err(Error::BlockCounts);
    }
    graph
        .edges
        .iter()
        .zip(&graph.costs)
        .map(|(&[source, target, travel], &cost)| {
            check.tick()?;
            Ok(Edge {
                source: vertex(source, count)?,
                target: vertex(target, count)?,
                travel,
                cost,
            })
        })
        .collect()
}

pub fn label_components(graph: &mut Graph) -> Result<(usize, usize), Error> {
    label_components_with(graph, &Checkpoint::new(&|| false))
}

pub(crate) fn label_components_with(
    graph: &mut Graph,
    check: &Checkpoint<'_>,
) -> Result<(usize, usize), Error> {
    check.poll()?;
    let edges = graph_edges(graph, check)?;
    components(&mut graph.attributes, &edges, check)
}

pub fn keep_ladder_returns(graph: &mut Graph) -> Result<(), Error> {
    keep_ladder_returns_with(graph, &Checkpoint::new(&|| false))
}

pub(crate) fn keep_ladder_returns_with(
    graph: &mut Graph,
    check: &Checkpoint<'_>,
) -> Result<(), Error> {
    check.poll()?;
    let edges = graph_edges(graph, check)?;
    let count = graph.positions.len();
    let ladders = graph
        .ladders
        .iter()
        .map(|&record| {
            check.tick()?;
            validate_ladder(&record)?;
            Ok(SeatedLadder {
                source: vertex(record.source, count)?,
                target: vertex(record.target, count)?,
                exit_y: f64::from(record.exit_y),
                record,
            })
        })
        .collect::<Result<Vec<_>, Error>>()?;
    let cuts = ladders::returning(count, &edges, ladders, check)?;
    let metadata = graph
        .header
        .get_mut("ladders")
        .ok_or(Error::LadderMetadata("ladders"))?;
    update_ladder_header(metadata, &cuts, check)?;
    graph.ladders = cuts
        .ladders
        .into_iter()
        .map(|ladder| {
            check.tick()?;
            Ok(ladder.record)
        })
        .collect::<Result<_, Error>>()?;
    Ok(())
}

fn validate_ladder(record: &LadderLink) -> Result<(), Error> {
    let direction = (record.into_x * record.into_x + record.into_z * record.into_z).sqrt();
    if record.source == record.target
        || record.ladder < 0
        || ![record.column_x, record.column_z, record.exit_y, direction]
            .into_iter()
            .all(f32::is_finite)
        || (direction - 1.0).abs() > 0.01
    {
        return Err(Error::InvalidLadder);
    }
    Ok(())
}

struct SeatedLadder {
    source: usize,
    target: usize,
    record: LadderLink,
    exit_y: f64,
}

pub fn prune(graph: Graph, rejects: &Value) -> Result<Graph, Error> {
    prune_cancellable(graph, rejects, &|| false)
}

pub fn prune_cancellable(
    graph: Graph,
    rejects: &Value,
    cancel: &dyn Fn() -> bool,
) -> Result<Graph, Error> {
    let check = Checkpoint::new(cancel);
    check.poll()?;
    if graph.positions.len() != graph.attributes.len() || graph.edges.len() != graph.costs.len() {
        return Err(Error::BlockCounts);
    }
    let source_waypoints = graph.positions.len();
    let source_links = graph.edges.len();
    let verdicts = Verdicts::read(rejects, source_waypoints, &graph.header, &check)?;
    check.poll()?;
    let mut waypoints = Waypoints::read(&graph.positions, graph.attributes, &verdicts, &check)?;
    let count = waypoints.positions.len();
    let Classified {
        permanent,
        conditional,
        surviving,
    } = verdicts.edges(graph.edges, graph.costs, &waypoints, &check)?;

    let prior_ladders = graph.ladders.len();
    let ladders = renumber_ladders(
        graph.ladders,
        &graph.positions,
        &waypoints,
        &verdicts,
        &check,
    )?;
    let ladders_removed = prior_ladders - ladders.len();
    let cut = cut_traps(count, &permanent, ladders, &check)?;
    let (kept_edges, cut_pairs) = partition_edges(permanent, &cut.removed, &check)?;

    let door_swings = verdicts.door_swings(&waypoints, &cut_pairs, &check)?;
    let conditional = verdicts.conditional(&waypoints, conditional, &check)?;
    let (component_count, largest_component) =
        components(&mut waypoints.attributes, &kept_edges, &check)?;
    let mut directed_link_count = 0usize;
    let mut edges = Vec::with_capacity(kept_edges.len());
    let mut costs = Vec::with_capacity(kept_edges.len());
    for edge in kept_edges {
        check.tick()?;
        directed_link_count += if edge.bidirectional() { 2 } else { 1 };
        edges.push([
            record_id(edge.source)?,
            record_id(edge.target)?,
            edge.travel,
        ]);
        costs.push(edge.cost);
    }

    let mut header = graph.header;
    header.insert("waypoint_count".to_owned(), json!(count));
    header.insert("link_count".to_owned(), json!(edges.len()));
    header.insert("directed_link_count".to_owned(), json!(directed_link_count));
    header.insert("component_count".to_owned(), json!(component_count));
    header.insert("largest_component".to_owned(), json!(largest_component));
    header.insert("bounds_godot".to_owned(), json!(waypoints.bounds));
    let mut pruned = Map::from_iter([
        (
            "waypoints_removed".to_owned(),
            json!(source_waypoints - count),
        ),
        ("links_removed".to_owned(), json!(source_links - surviving)),
        ("source_waypoints".to_owned(), json!(source_waypoints)),
        ("source_links".to_owned(), json!(source_links)),
    ]);
    if let Some(metadata) = header.get_mut("ladders") {
        update_ladder_header(metadata, &cut, &check)?;
        pruned.insert("ladder_links_removed".to_owned(), json!(ladders_removed));
    }
    if let Some(section) = &conditional {
        record_conditional_counts(&mut header, &mut pruned, section);
    }
    header.insert("engine_pruned".to_owned(), Value::Object(pruned));
    let ladders = cut
        .ladders
        .into_iter()
        .map(|ladder| {
            check.tick()?;
            Ok(LadderLink {
                exit_y: float32(ladder.exit_y)?,
                ..ladder.record
            })
        })
        .collect::<Result<_, Error>>()?;
    check.poll()?;
    Ok(Graph {
        header,
        positions: waypoints.positions,
        attributes: waypoints.attributes,
        edges,
        costs,
        conditional,
        door_swings,
        ladders,
    })
}

type CutPairs = HashSet<(usize, usize)>;

fn partition_edges(
    permanent: Vec<Edge>,
    removed: &[bool],
    check: &Checkpoint<'_>,
) -> Result<(Vec<Edge>, CutPairs), Error> {
    let mut cut_pairs = HashSet::new();
    let mut kept_edges = Vec::with_capacity(permanent.len());
    for (edge, gone) in permanent.into_iter().zip(removed) {
        check.tick()?;
        if *gone {
            cut_pairs.insert(edge.indices());
        } else {
            kept_edges.push(edge);
        }
    }
    Ok((kept_edges, cut_pairs))
}

fn record_conditional_counts(
    header: &mut Map<String, Value>,
    pruned: &mut Map<String, Value>,
    section: &Conditional,
) {
    let waypoints = section.waypoints.len();
    let links = section.links.len();
    pruned.insert("conditional_waypoints_kept".to_owned(), json!(waypoints));
    pruned.insert("conditional_links_kept".to_owned(), json!(links));
    header.insert(
        "conditional".to_owned(),
        json!({
            "entities": section.entities.len(),
            "conditions": section.conditions.len(),
            "waypoints": waypoints,
            "links": links,
        }),
    );
}

fn record_id(index: usize) -> Result<i32, Error> {
    i32::try_from(index).map_err(|_| Error::IndexRange)
}

fn asset_index(id: i32) -> Option<usize> {
    usize::try_from(id).ok()
}

fn float32(value: f64) -> Result<f32, Error> {
    if !value.is_finite() {
        return Err(Error::CoordinateRange);
    }
    value
        .to_f32()
        .filter(|narrowed| narrowed.is_finite())
        .ok_or(Error::CoordinateRange)
}
