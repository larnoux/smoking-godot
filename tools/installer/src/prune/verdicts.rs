use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use serde::Deserialize;
use serde_json::{Map, Value};

use crate::navgraph::{Conditional, ConditionalLink, DoorSwings};

use super::{BIDIRECTIONAL, Checkpoint, Edge, Error, Waypoints, asset_index, record_id};

#[derive(Deserialize)]
struct Report {
    #[serde(default)]
    rejected_waypoints: HashSet<i32>,
    #[serde(default)]
    rejected_links: HashSet<[i32; 2]>,
    reseated_waypoints: Option<Vec<(i32, [f64; 3])>>,
    #[serde(default)]
    door_swing_entities: Vec<String>,
    #[serde(default)]
    door_swing_links: Vec<[i32; 4]>,
}

#[derive(Deserialize)]
struct ConditionalReport {
    #[serde(rename = "conditional_entities")]
    entities: Vec<Map<String, Value>>,
    #[serde(default, rename = "conditional_waypoints")]
    waypoints: Vec<(i32, Vec<i32>)>,
    #[serde(default, rename = "conditional_links")]
    links: Vec<(i32, i32, Vec<i32>)>,
}

pub(super) struct Verdicts {
    report: Report,
    entities: Option<Vec<Map<String, Value>>>,
    conditional_waypoints: BTreeMap<i32, Vec<i32>>,
    conditional_links: HashMap<[i32; 2], Vec<i32>>,
}

#[derive(PartialEq, Eq)]
enum Verdict {
    Dropped,
    Permanent,
    Conditional(Vec<i32>),
}

pub(super) struct Classified {
    pub(super) permanent: Vec<Edge>,
    pub(super) conditional: Vec<ConditionalEdge>,
    pub(super) surviving: usize,
}

pub(super) struct ConditionalEdge {
    edge: Edge,
    entities: Vec<i32>,
}

impl Verdicts {
    pub(super) fn read(
        rejects: &Value,
        count: usize,
        header: &Map<String, Value>,
        check: &Checkpoint<'_>,
    ) -> Result<Self, Error> {
        let reported_count = rejects
            .get("waypoint_count")
            .and_then(Value::as_u64)
            .and_then(|count| usize::try_from(count).ok());
        if reported_count != Some(count) {
            return Err(Error::GraphIdentity);
        }
        let reported_bsp = rejects
            .get("bsp_sha256")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let graph_bsp = header
            .get("bsp_sha256")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if reported_bsp != graph_bsp {
            return Err(Error::BspIdentity);
        }
        let report = Report::deserialize(rejects)?;
        let mut entities = None;
        let mut conditional_waypoints = BTreeMap::new();
        let mut conditional_links = HashMap::new();
        if rejects.get("conditional_entities").is_some() {
            let conditional = ConditionalReport::deserialize(rejects)?;
            entities = Some(conditional.entities);
            for (waypoint, mut indices) in conditional.waypoints {
                check.tick()?;
                if report.rejected_waypoints.contains(&waypoint) {
                    indices.sort_unstable();
                    conditional_waypoints.insert(waypoint, indices);
                }
            }
            for (source, target, mut indices) in conditional.links {
                check.tick()?;
                indices.sort_unstable();
                conditional_links.insert([source, target], indices);
            }
        }
        Ok(Self {
            report,
            entities,
            conditional_waypoints,
            conditional_links,
        })
    }

    pub(super) fn reseats(
        &self,
        count: usize,
        check: &Checkpoint<'_>,
    ) -> Result<HashMap<i32, [f64; 3]>, Error> {
        let mut positions = HashMap::new();
        for &(id, position) in self
            .report
            .reseated_waypoints
            .as_deref()
            .unwrap_or_default()
        {
            check.tick()?;
            if asset_index(id).is_none_or(|index| index >= count) {
                return Err(Error::WaypointIndex(id));
            }
            if self.rejected(id) {
                return Err(Error::RejectedReseat(id));
            }
            positions.insert(id, position);
        }
        Ok(positions)
    }

    pub(super) fn rejected(&self, id: i32) -> bool {
        self.report.rejected_waypoints.contains(&id)
    }

    pub(super) fn dropped(&self, id: i32) -> bool {
        self.rejected(id) && !self.conditional_waypoints.contains_key(&id)
    }

    pub(super) fn edges(
        &self,
        edges: Vec<[i32; 3]>,
        costs: Vec<f32>,
        waypoints: &Waypoints,
        check: &Checkpoint<'_>,
    ) -> Result<Classified, Error> {
        let mut classified = Classified {
            permanent: Vec::with_capacity(edges.len()),
            conditional: Vec::new(),
            surviving: 0,
        };
        for ([source, target, travel], cost) in edges.into_iter().zip(costs) {
            check.tick()?;
            let forward = self.classify(source, target);
            let reverse = if travel & BIDIRECTIONAL == 0 {
                Verdict::Dropped
            } else {
                self.classify(target, source)
            };
            if forward == Verdict::Dropped && reverse == Verdict::Dropped {
                continue;
            }
            classified.surviving += 1;
            let source = waypoint_id(waypoints, source)?;
            let target = waypoint_id(waypoints, target)?;
            if forward == reverse {
                classified.push(
                    Edge {
                        source,
                        target,
                        travel,
                        cost,
                    },
                    forward,
                );
            } else {
                let travel = travel & !BIDIRECTIONAL;
                classified.push(
                    Edge {
                        source,
                        target,
                        travel,
                        cost,
                    },
                    forward,
                );
                classified.push(
                    Edge {
                        source: target,
                        target: source,
                        travel,
                        cost,
                    },
                    reverse,
                );
            }
        }
        classified.remove_conditional_overlaps(check)?;
        Ok(classified)
    }

    fn classify(&self, source: i32, target: i32) -> Verdict {
        if self.dropped(source) || self.dropped(target) {
            return Verdict::Dropped;
        }
        let pair = [source, target];
        if let Some(indices) = self.conditional_links.get(&pair) {
            let mut indices = indices.clone();
            for end in pair {
                if let Some(condition) = self.conditional_waypoints.get(&end) {
                    indices.extend_from_slice(condition);
                }
            }
            indices.sort_unstable();
            indices.dedup();
            if indices.is_empty() {
                return Verdict::Permanent;
            }
            return Verdict::Conditional(indices);
        }
        if self.report.rejected_links.contains(&pair)
            || pair
                .iter()
                .any(|end| self.conditional_waypoints.contains_key(end))
        {
            return Verdict::Dropped;
        }
        Verdict::Permanent
    }

    pub(super) fn door_swings(
        &self,
        waypoints: &Waypoints,
        cut_pairs: &HashSet<(usize, usize)>,
        check: &Checkpoint<'_>,
    ) -> Result<Option<DoorSwings>, Error> {
        let mut used = BTreeSet::new();
        let mut links = Vec::new();
        for &record in &self.report.door_swing_links {
            check.tick()?;
            let [source, target, door, swing] = record;
            let door = asset_index(door)
                .filter(|&index| index < self.report.door_swing_entities.len())
                .ok_or(Error::DoorSwing(record))?;
            if !(-1..=1).contains(&swing) {
                return Err(Error::DoorSwing(record));
            }
            let Some((new_source, new_target)) = waypoints.id(source).zip(waypoints.id(target))
            else {
                continue;
            };
            if cut_pairs.contains(&(new_source, new_target))
                || self.classify(source, target) != Verdict::Permanent
            {
                continue;
            }
            links.push((new_source, new_target, door, swing));
            used.insert(door);
        }
        if links.is_empty() {
            return Ok(None);
        }
        let mut new_ids = HashMap::with_capacity(used.len());
        let mut doors = Vec::with_capacity(used.len());
        for id in used {
            check.tick()?;
            new_ids.insert(id, record_id(doors.len())?);
            doors.push(self.report.door_swing_entities[id].clone());
        }
        links.sort_unstable_by_key(|&(source, target, door, swing)| (door, swing, source, target));
        let links = links
            .into_iter()
            .map(|(source, target, door, swing)| {
                check.tick()?;
                Ok([
                    record_id(source)?,
                    record_id(target)?,
                    new_ids[&door],
                    swing,
                ])
            })
            .collect::<Result<_, Error>>()?;
        Ok(Some(DoorSwings { doors, links }))
    }

    pub(super) fn conditional(
        self,
        waypoints: &Waypoints,
        parts: Vec<ConditionalEdge>,
        check: &Checkpoint<'_>,
    ) -> Result<Option<Conditional>, Error> {
        let Some(source_entities) = self.entities else {
            return Ok(None);
        };
        let mut used = BTreeSet::new();
        for &index in self
            .conditional_waypoints
            .values()
            .chain(parts.iter().map(|link| &link.entities))
            .flatten()
        {
            check.tick()?;
            used.insert(index);
        }
        let mut entities = Vec::with_capacity(used.len());
        let mut new_ids = HashMap::with_capacity(used.len());
        for old in used {
            check.tick()?;
            let metadata = asset_index(old)
                .and_then(|index| source_entities.get(index))
                .ok_or(Error::EntityIndex(old))?;
            new_ids.insert(old, record_id(entities.len())?);
            entities.push(metadata.clone());
        }
        let mut table = ConditionTable {
            new_ids,
            conditions: Vec::new(),
            table_ids: HashMap::new(),
        };
        let points = self
            .conditional_waypoints
            .into_iter()
            .map(|(waypoint, indices)| {
                check.tick()?;
                Ok([
                    record_id(waypoint_id(waypoints, waypoint)?)?,
                    table.add(indices, check)?,
                ])
            })
            .collect::<Result<_, Error>>()?;
        let links = parts
            .into_iter()
            .map(|part| {
                check.tick()?;
                let Edge {
                    source,
                    target,
                    travel,
                    cost,
                } = part.edge;
                Ok(ConditionalLink {
                    source: record_id(source)?,
                    target: record_id(target)?,
                    travel,
                    condition: table.add(part.entities, check)?,
                    cost,
                })
            })
            .collect::<Result<_, Error>>()?;
        Ok(Some(Conditional {
            entities,
            conditions: table.conditions,
            waypoints: points,
            links,
        }))
    }
}

impl Classified {
    fn push(&mut self, edge: Edge, verdict: Verdict) {
        match verdict {
            Verdict::Dropped => (),
            Verdict::Permanent => self.permanent.push(edge),
            Verdict::Conditional(entities) => {
                self.conditional.push(ConditionalEdge { edge, entities });
            }
        }
    }

    fn remove_conditional_overlaps(&mut self, check: &Checkpoint<'_>) -> Result<(), Error> {
        if self.conditional.is_empty() {
            return Ok(());
        }
        let mut permanent_pairs = HashSet::with_capacity(self.permanent.len());
        for edge in &self.permanent {
            check.tick()?;
            permanent_pairs.insert(edge.indices());
            if edge.bidirectional() {
                permanent_pairs.insert((edge.target, edge.source));
            }
        }
        let mut kept = Vec::with_capacity(self.conditional.len());
        for part in self.conditional.drain(..) {
            check.tick()?;
            let edge = part.edge;
            if !(permanent_pairs.contains(&edge.indices())
                || (edge.bidirectional() && permanent_pairs.contains(&(edge.target, edge.source))))
            {
                kept.push(part);
            }
        }
        self.conditional = kept;
        Ok(())
    }
}

struct ConditionTable {
    new_ids: HashMap<i32, i32>,
    conditions: Vec<Vec<i32>>,
    table_ids: HashMap<Vec<i32>, i32>,
}

impl ConditionTable {
    fn add(&mut self, indices: Vec<i32>, check: &Checkpoint<'_>) -> Result<i32, Error> {
        let mut condition = Vec::with_capacity(indices.len());
        for index in indices {
            check.tick()?;
            condition.push(self.new_ids[&index]);
        }
        if let Some(&id) = self.table_ids.get(&condition) {
            return Ok(id);
        }
        let id = record_id(self.conditions.len())?;
        self.table_ids.insert(condition.clone(), id);
        self.conditions.push(condition);
        Ok(id)
    }
}

fn waypoint_id(waypoints: &Waypoints, waypoint: i32) -> Result<usize, Error> {
    waypoints.id(waypoint).ok_or(Error::WaypointIndex(waypoint))
}
