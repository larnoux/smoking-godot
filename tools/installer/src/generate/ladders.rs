use std::collections::{BTreeMap, HashMap};

use num_traits::ToPrimitive;
use serde_json::{Value, json};

use crate::navgraph::{Graph, LadderLink};

use super::ladder_geometry::{ClimbColumn, EXIT_LIFT, Exit, Face, faces};
use super::math::{distance, round4};
use super::walking::compare_height;
use super::{
    Builder, CONFIRM_ABOVE, Cell, Error, UNITS_PER_METRE, Waypoint, nearby_cells, point_id, to_f32,
    to_godot,
};

const COLUMN_STEP: f64 = 8.0;
const FOOT_RADIUS: f64 = 1.5 * UNITS_PER_METRE;
const EXIT_RADIUS: f64 = 2.5 * UNITS_PER_METRE;
const LEVEL_BAND: f64 = 16.0;
const KEEP: usize = 2;
const MAX_OFFSET_STEPS: i32 = 32_768;

type LadderCellMap = BTreeMap<Cell, Vec<usize>>;

#[derive(Clone, Copy)]
struct Opening {
    flat: f64,
    waypoint: usize,
    lift: f64,
}

#[derive(Clone, Copy)]
struct Candidate {
    source: usize,
    target: usize,
    lift: f64,
}

#[derive(Default)]
struct ColumnRecords {
    entries: Vec<Candidate>,
    reason: &'static str,
    too_far: usize,
}

struct FaceRecords {
    entries: Vec<LadderLink>,
    reason: &'static str,
    too_far: usize,
}

impl Builder<'_> {
    pub(super) fn make_ladders(
        &mut self,
        waypoints: &[Waypoint],
        graph: &mut Graph,
    ) -> Result<(), Error> {
        let faces = faces(self.bsp, self.movement.max_walkable_normal_z, self.check)?;
        if faces.is_empty() {
            return Ok(());
        }
        let mut cells = LadderCellMap::new();
        for (index, waypoint) in waypoints.iter().enumerate() {
            self.check.tick()?;
            cells
                .entry(ladder_cell(waypoint.xy())?)
                .or_default()
                .push(index);
        }
        let found = faces
            .iter()
            .enumerate()
            .map(|(number, face)| self.find_ladder(face, number, waypoints, &cells))
            .collect::<Result<Vec<_>, _>>()?;
        let mut widest = HashMap::new();
        for (number, found) in found.iter().enumerate() {
            self.check.tick()?;
            for record in &found.entries {
                self.check.tick()?;
                let holder = widest
                    .entry((record.source, record.target))
                    .or_insert(number);
                if faces[number].width() > faces[*holder].width() {
                    *holder = number;
                }
            }
        }
        let too_far = found.iter().map(|records| records.too_far).sum::<usize>();
        let mut rejected = BTreeMap::new();
        let mut rows = Vec::new();
        for (number, found) in found.into_iter().enumerate() {
            self.check.tick()?;
            let duplicate = !found.entries.is_empty();
            let first = graph.ladders.len();
            for entry in found.entries {
                self.check.tick()?;
                if widest.get(&(entry.source, entry.target)) == Some(&number) {
                    graph.ladders.push(entry);
                }
            }
            let added = graph.ladders.len() - first;
            let reason = if added == 0 {
                let reason = if duplicate { "duplicate" } else { found.reason };
                *rejected.entry(reason).or_insert(0) += 1;
                Some(reason)
            } else {
                None
            };
            rows.push(face_report(&faces[number], added, reason));
        }
        if too_far != 0 {
            rejected.insert("exit_too_far", too_far);
        }
        graph.header.insert(
            "ladders".into(),
            json!({
                "faces": rows,
                "link_count": graph.ladders.len(),
                "rejected": rejected,
            }),
        );
        Ok(())
    }

    fn find_ladder(
        &mut self,
        face: &Face,
        number: usize,
        waypoints: &[Waypoint],
        cells: &LadderCellMap,
    ) -> Result<FaceRecords, Error> {
        let count = (face.width() * 0.5 / COLUMN_STEP)
            .floor()
            .to_i32()
            .filter(|&count| count <= MAX_OFFSET_STEPS)
            .ok_or(Error::Range)?;
        let offsets = std::iter::once(0.0).chain((1..=count).flat_map(|step| {
            let offset = f64::from(step) * COLUMN_STEP;
            [offset, -offset]
        }));
        let mut found = FaceRecords {
            entries: Vec::new(),
            reason: "",
            too_far: 0,
        };
        for offset in offsets {
            self.check.tick()?;
            found.too_far = 0;
            let column = match self.ladder_column(face, offset) {
                Ok(column) => column,
                Err(reason) => {
                    if found.reason.is_empty() {
                        found.reason = reason;
                    }
                    continue;
                }
            };
            let candidates = self.column_records(&column, waypoints, cells)?;
            found.too_far = candidates.too_far;
            if !candidates.entries.is_empty() {
                let plateau = to_godot([column.foot.origin[0], column.foot.origin[1], 0.0]);
                for candidate in candidates.entries {
                    self.check.tick()?;
                    found.entries.push(LadderLink {
                        source: point_id(candidate.source)?,
                        target: point_id(candidate.target)?,
                        ladder: point_id(number)?,
                        column_x: to_f32(plateau[0])?,
                        column_z: to_f32(plateau[2])?,
                        into_x: to_f32(face.flat[0])?,
                        into_z: to_f32(-face.flat[1])?,
                        exit_y: to_f32(
                            (waypoints[candidate.target].feet() + candidate.lift) / UNITS_PER_METRE,
                        )?,
                    });
                }
                break;
            }
            if found.reason.is_empty() {
                found.reason = candidates.reason;
            }
        }
        Ok(found)
    }

    fn column_records(
        &mut self,
        column: &ClimbColumn,
        waypoints: &[Waypoint],
        cells: &LadderCellMap,
    ) -> Result<ColumnRecords, Error> {
        let foot = column.foot;
        let step = self.movement.step_height;
        let cell = ladder_cell(foot.xy())?;
        let mut near = Vec::new();
        for index in nearby_cells(cell, 1)
            .filter_map(|cell| cells.get(&cell))
            .flatten()
            .copied()
        {
            self.check.tick()?;
            let flat = distance(foot.xy(), waypoints[index].xy());
            if flat <= EXIT_RADIUS {
                near.push((flat, index));
            }
        }
        near.sort_by(|a, b| compare_height(a.0, b.0).then(a.1.cmp(&b.1)));
        let Some(lower) = self.foot_waypoint(foot, &near, waypoints)? else {
            return Ok(ColumnRecords {
                reason: "no_foot_waypoint",
                ..ColumnRecords::default()
            });
        };
        let mut entries = ColumnRecords::default();
        let mut exits = Vec::new();
        for (flat, waypoint) in near {
            self.check.tick()?;
            let point = waypoints[waypoint];
            if point.feet() <= foot.feet() + step {
                continue;
            }
            match self.ladder_exit(column, point, true)? {
                Exit::TooFar => entries.too_far += 1,
                Exit::Clear(lift) => exits.push(Opening {
                    flat,
                    waypoint,
                    lift,
                }),
                Exit::Blocked => {}
            }
        }
        entries.entries =
            self.ladder_pairs(column, waypoints, lower, exits, &mut entries.too_far)?;
        if entries.entries.is_empty() {
            entries.reason = "no_exit";
        }
        Ok(entries)
    }

    fn foot_waypoint(
        &mut self,
        foot: Waypoint,
        near: &[(f64, usize)],
        waypoints: &[Waypoint],
    ) -> Result<Option<usize>, Error> {
        let step = self.movement.step_height;
        for &(flat, index) in near {
            self.check.tick()?;
            let point = waypoints[index];
            if flat > FOOT_RADIUS || (point.z() - foot.z()).abs() > step {
                continue;
            }
            let low = foot.z().min(point.z()) - step - CONFIRM_ABOVE;
            let high = foot.z().max(point.z()) + step;
            let brushes = self.area_brushes([foot.xy(), point.xy()], [low, high]);
            if self.link(foot, point, &brushes).is_some()
                && self.link(point, foot, &brushes).is_some()
            {
                return Ok(Some(index));
            }
        }
        Ok(None)
    }

    fn ladder_pairs(
        &mut self,
        column: &ClimbColumn,
        waypoints: &[Waypoint],
        first: usize,
        mut exits: Vec<Opening>,
        too_far: &mut usize,
    ) -> Result<Vec<Candidate>, Error> {
        exits.sort_by(|a, b| {
            compare_height(waypoints[a.waypoint].z(), waypoints[b.waypoint].z())
                .then(a.waypoint.cmp(&b.waypoint))
        });
        let step = self.movement.step_height;
        let mut start = 0;
        let mut source = first;
        let mut pairs = Vec::new();
        while start < exits.len() {
            self.check.tick()?;
            let level_z = waypoints[exits[start].waypoint].z();
            let span = 1 + exits[start + 1..]
                .partition_point(|entry| waypoints[entry.waypoint].z() - level_z <= LEVEL_BAND);
            let level = &mut exits[start..start + span];
            level.sort_by(|a, b| compare_height(a.flat, b.flat).then(a.waypoint.cmp(&b.waypoint)));
            for &target in level.iter().take(KEEP) {
                if (waypoints[target.waypoint].feet() - waypoints[source].feet()).abs() <= step {
                    continue;
                }
                pairs.push(Candidate {
                    source,
                    target: target.waypoint,
                    lift: target.lift,
                });
                let descent = if source == first {
                    Exit::Clear(EXIT_LIFT)
                } else {
                    self.ladder_exit(column, waypoints[source], false)?
                };
                match descent {
                    Exit::Clear(lift) => pairs.push(Candidate {
                        source: target.waypoint,
                        target: source,
                        lift,
                    }),
                    Exit::TooFar => *too_far += 1,
                    Exit::Blocked => {}
                }
            }
            source = level[0].waypoint;
            start += span;
        }
        Ok(pairs)
    }
}

fn ladder_cell([x, y]: [f64; 2]) -> Result<Cell, Error> {
    let axis = |value: f64| (value / EXIT_RADIUS).floor().to_i32().ok_or(Error::Range);
    Ok((axis(x)?, axis(y)?))
}

fn face_report(face: &Face, links: usize, reason: Option<&str>) -> Value {
    let middle = face.midpoint();
    let out = (face.plane.dist - face.plane.normal[2] * face.z[0]) / face.length;
    let centre = to_godot([
        face.tangent[0] * middle + face.flat[0] * out,
        face.tangent[1] * middle + face.flat[1] * out,
        face.z[0],
    ]);
    json!({
        "brushes": face.brushes,
        "first_side": face.first_side,
        "bottom_godot": centre.map(round4),
        "top_y": round4(face.z[1] / UNITS_PER_METRE),
        "normal_godot": ([-face.flat[0], face.flat[1]].map(round4)),
        "width": round4(face.width() / UNITS_PER_METRE),
        "links": links,
        "reason": reason,
    })
}
