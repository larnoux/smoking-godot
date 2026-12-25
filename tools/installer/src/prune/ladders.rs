use serde_json::{Map, Value, json};

use crate::navgraph::LadderLink;

use super::topology::{Directed, largest_component};
use super::{Checkpoint, Edge, Error, SeatedLadder, Verdicts, Waypoints, asset_index, record_id};

const LADDER_NO_WAY_BACK: &str = "ladder_no_way_back";

pub(super) struct TrapCuts {
    pub(super) ladders: Vec<SeatedLadder>,
    pub(super) removed: Vec<bool>,
    into: usize,
    beside: usize,
    no_return_faces: Vec<i32>,
}

pub(super) fn renumber_ladders(
    ladders: Vec<LadderLink>,
    original: &[[f32; 3]],
    waypoints: &Waypoints,
    verdicts: &Verdicts,
    check: &Checkpoint<'_>,
) -> Result<Vec<SeatedLadder>, Error> {
    let mut kept = Vec::with_capacity(ladders.len());
    for record in ladders {
        check.tick()?;
        super::validate_ladder(&record)?;
        if verdicts.rejected(record.source) || verdicts.rejected(record.target) {
            continue;
        }
        let source = waypoints
            .id(record.source)
            .ok_or(Error::WaypointIndex(record.source))?;
        let target = waypoints
            .id(record.target)
            .ok_or(Error::WaypointIndex(record.target))?;
        let exit_y = f64::from(record.exit_y) + waypoints.height_change(record.target, original)?;
        let record = LadderLink {
            source: record_id(source)?,
            target: record_id(target)?,
            ..record
        };
        kept.push(SeatedLadder {
            source,
            target,
            record,
            exit_y,
        });
    }
    Ok(kept)
}

pub(super) fn returning(
    count: usize,
    edges: &[Edge],
    ladders: Vec<SeatedLadder>,
    check: &Checkpoint<'_>,
) -> Result<TrapCuts, Error> {
    let mut cuts = TrapCuts {
        ladders,
        removed: vec![false; edges.len()],
        into: 0,
        beside: 0,
        no_return_faces: Vec::new(),
    };
    filter_returns(count, edges, &mut cuts, check)?;
    Ok(cuts)
}

fn filter_returns(
    count: usize,
    edges: &[Edge],
    cuts: &mut TrapCuts,
    check: &Checkpoint<'_>,
) -> Result<(), Error> {
    if cuts.ladders.is_empty() {
        return Ok(());
    }
    let mut directed = Directed::from_edges(count, edges, &cuts.removed, check)?;
    add_ladders(&mut directed, &cuts.ladders, check)?;
    let labels = directed.strong_components(check)?;
    let mut ladders = Vec::with_capacity(cuts.ladders.len());
    for ladder in cuts.ladders.drain(..) {
        check.tick()?;
        if labels[ladder.source] == labels[ladder.target] {
            ladders.push(ladder);
        } else {
            cuts.no_return_faces.push(ladder.record.ladder);
        }
    }
    cuts.ladders = ladders;
    Ok(())
}

pub(super) fn cut_traps(
    count: usize,
    edges: &[Edge],
    ladders: Vec<SeatedLadder>,
    check: &Checkpoint<'_>,
) -> Result<TrapCuts, Error> {
    let mut cuts = returning(count, edges, ladders, check)?;
    while !cuts.ladders.is_empty() {
        check.poll()?;
        let entering = entering_traps(count, edges, &cuts, check)?;
        if entering.is_empty() {
            break;
        }
        cuts.into += entering.len();
        let mut sources = vec![false; count];
        for index in entering {
            check.tick()?;
            sources[edges[index].source] = true;
            cuts.removed[index] = true;
        }
        for (edge, removed) in edges.iter().zip(&mut cuts.removed) {
            check.tick()?;
            if !*removed && sources[edge.source] && !edge.bidirectional() {
                *removed = true;
                cuts.beside += 1;
            }
        }
        filter_returns(count, edges, &mut cuts, check)?;
    }
    Ok(cuts)
}

fn entering_traps(
    count: usize,
    edges: &[Edge],
    cuts: &TrapCuts,
    check: &Checkpoint<'_>,
) -> Result<Vec<usize>, Error> {
    let mut directed = Directed::from_edges(count, edges, &cuts.removed, check)?;
    let old_world = largest_component(&directed.strong_components(check)?, check)?;
    let reached_before = directed.forward_reach(&old_world, check)?;
    add_ladders(&mut directed, &cuts.ladders, check)?;
    let main = largest_component(&directed.strong_components(check)?, check)?;
    let reaches_main = directed.backward_reach(&main, check)?;
    let reached_from_main = directed.forward_reach(&main, check)?;
    let mut entering = Vec::new();
    for (index, (edge, removed)) in edges.iter().zip(&cuts.removed).enumerate() {
        check.tick()?;
        if !removed
            && reached_from_main[edge.source]
            && reaches_main[edge.source]
            && !reaches_main[edge.target]
            && !reached_before[edge.target]
        {
            entering.push(index);
        }
    }
    Ok(entering)
}

fn add_ladders(
    directed: &mut Directed,
    ladders: &[SeatedLadder],
    check: &Checkpoint<'_>,
) -> Result<(), Error> {
    for ladder in ladders {
        check.tick()?;
        directed.add(ladder.source, ladder.target);
    }
    Ok(())
}

pub(super) fn update_ladder_header(
    metadata: &mut Value,
    cuts: &TrapCuts,
    check: &Checkpoint<'_>,
) -> Result<(), Error> {
    let metadata = metadata
        .as_object_mut()
        .ok_or(Error::LadderMetadata("ladders"))?;
    update_rejection_counts(metadata, cuts)?;
    let faces = metadata
        .entry("faces")
        .or_insert_with(|| json!([]))
        .as_array_mut()
        .ok_or(Error::LadderMetadata("faces"))?;
    for id in &cuts.no_return_faces {
        check.tick()?;
        let Some(face) = asset_index(*id).and_then(|index| faces.get_mut(index)) else {
            continue;
        };
        let face = face.as_object_mut().ok_or(Error::LadderMetadata("face"))?;
        if let Some(links) = face.get_mut("links") {
            let remaining = links
                .as_i64()
                .and_then(|value| value.checked_sub(1))
                .ok_or(Error::LadderMetadata("face links"))?;
            *links = json!(remaining);
            if remaining <= 0 && face.get("reason").is_none_or(Value::is_null) {
                face.insert("reason".to_owned(), json!(LADDER_NO_WAY_BACK));
            }
        }
    }
    metadata.insert("link_count".to_owned(), json!(cuts.ladders.len()));
    Ok(())
}

fn update_rejection_counts(
    metadata: &mut Map<String, Value>,
    cuts: &TrapCuts,
) -> Result<(), Error> {
    let rejected = metadata
        .entry("rejected")
        .or_insert_with(|| json!({}))
        .as_object_mut()
        .ok_or(Error::LadderMetadata("rejected"))?;
    if !cuts.no_return_faces.is_empty() {
        let count = u64::try_from(cuts.no_return_faces.len()).map_err(|_| Error::IndexRange)?;
        let previous = rejected
            .entry(LADDER_NO_WAY_BACK)
            .or_insert_with(|| json!(0));
        let total = previous
            .as_u64()
            .and_then(|value| value.checked_add(count))
            .ok_or(Error::LadderMetadata(LADDER_NO_WAY_BACK))?;
        *previous = json!(total);
    }
    if cuts.into != 0 {
        rejected.insert("walkoff_into_trap".to_owned(), json!(cuts.into));
    }
    if cuts.beside != 0 {
        rejected.insert("walkoff_beside_trap".to_owned(), json!(cuts.beside));
    }
    Ok(())
}
