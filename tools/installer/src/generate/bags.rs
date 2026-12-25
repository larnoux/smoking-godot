use std::f64::consts::SQRT_2;

use num_traits::ToPrimitive;
use serde_json::{Value, json};

use crate::bsp::{BrushModelEntity, Brushes, BspCollision, CONTENTS_SOLID, Entity, Vec3};
use crate::navgraph::Graph;

use super::math::{distance, round4};
use super::walking::{compare_height, is_new_floor, solid_spans};
use super::{
    Builder, CONFIRM_ABOVE, CONFIRM_BELOW, Cell, Cells, Error, Grid, SAME_FLOOR_EPSILON, Span,
    Waypoint, nearby_cells, to_godot,
};

const TOUCH_MIN_X: f64 = -50.0;
const TOUCH_MAX_X: f64 = 44.0;
const TOUCH_HALF_Y: f64 = 36.0;
const TOUCH_HALF_Z: f64 = 36.0;
const BAG_DROP_DISTANCE: f64 = 4096.0;
const BAG_DROP_BOX: [Vec3; 2] = [[-20.0, -20.0, -4.0], [20.0, 20.0, 21.63]];
const BAG_RETRY_BOX: [Vec3; 2] = [[-8.0, -8.0, -4.0], [8.0, 8.0, 21.63]];
const BAG_DROP_SOLID_CLASSES: [&str; 3] = ["func_static", "func_door", "func_door_rotating"];
const BAG_SIGHT_SLACK: f64 = 0.01;
const SEAT_INSET: f64 = 0.5;
const SEAT_DEPTH_STEP: f64 = 0.5;
const SEAT_CLEARANCE: f64 = 1.0;
const MAX_SEAT_LINES: usize = 1024;

#[derive(Clone, Copy)]
struct Bag {
    entity_index: usize,
    origin: Vec3,
}

#[derive(Clone, Copy)]
struct Seat {
    point: Waypoint,
    face: &'static str,
}

#[derive(Default)]
struct Seats {
    placed: Vec<Seat>,
    redundant: usize,
    world_hidden: usize,
}

struct SeatContext<'grid> {
    grid: Grid,
    cells: &'grid Cells,
    waypoints: &'grid [Waypoint],
    prior: &'grid [Seat],
}

#[derive(Clone, Copy)]
struct Face {
    name: &'static str,
    edge: f64,
    inward: f64,
    axis: usize,
}

#[derive(Clone, Copy)]
struct SeatLine {
    face: Face,
    along: f64,
    bag: Vec3,
}

impl Builder<'_> {
    pub(super) fn seat_bags(
        &mut self,
        grid: Grid,
        cells: &Cells,
        waypoints: &mut Vec<Waypoint>,
        graph: &mut Graph,
    ) -> Result<Option<Value>, Error> {
        let bags = bag_origins(self.bsp)?;
        if bags.is_empty() {
            return Ok(None);
        }
        let mut seats = Vec::new();
        let mut rows = Vec::new();
        for bag in bags {
            self.check.tick()?;
            let context = SeatContext {
                grid,
                cells,
                waypoints,
                prior: &seats,
            };
            let found = self.find_seats(bag.origin, &context)?;
            let report: Vec<_> = found.placed.iter().map(|seat| {
                json!({ "face": seat.face, "feet_godot": seat.point.godot().map(round4) })
            }).collect();
            seats.extend(found.placed);
            rows.push(json!({
                "entity_index": bag.entity_index,
                "bag_godot": to_godot(bag.origin).map(round4),
                "seats": report,
                "skipped_served": found.redundant,
                "skipped_world_hidden": found.world_hidden,
            }));
        }
        let grid_count = waypoints.len();
        let first_link = graph.edges.len();
        waypoints.extend(seats.iter().map(|seat| seat.point));
        let reach = self.step * SQRT_2 + 1e-6;
        for source in grid_count..waypoints.len() {
            self.check.tick()?;
            let seat = waypoints[source];
            for target in nearby_points(cells, seat.cell, 2).chain(source + 1..waypoints.len()) {
                self.check.tick()?;
                let other = waypoints[target];
                if distance(seat.xy(), other.xy()) > reach {
                    continue;
                }
                let brushes = self.area_brushes([seat.xy(), other.xy()], grid.heights);
                self.link_pair(graph, (source, seat), (target, other), &brushes)?;
            }
        }
        Ok(Some(json!({
            "bags": rows,
            "seat_count": seats.len(),
            "seat_link_count": graph.edges.len() - first_link,
        })))
    }

    fn find_seats(&mut self, bag: Vec3, context: &SeatContext<'_>) -> Result<Seats, Error> {
        let [bx, by, _] = bag;
        let along_x = lattice(
            context.grid.origin[0],
            bx + TOUCH_MIN_X + SEAT_INSET,
            bx + TOUCH_MAX_X - SEAT_INSET,
            self.step,
        )?;
        let along_y = lattice(
            context.grid.origin[1],
            by - TOUCH_HALF_Y + SEAT_INSET,
            by + TOUCH_HALF_Y - SEAT_INSET,
            self.step,
        )?;
        let faces = [
            Face {
                name: "+x",
                edge: bx + TOUCH_MIN_X + SEAT_INSET,
                inward: 1.0,
                axis: 0,
            },
            Face {
                name: "-x",
                edge: bx + TOUCH_MAX_X - SEAT_INSET,
                inward: -1.0,
                axis: 0,
            },
            Face {
                name: "-z",
                edge: by - TOUCH_HALF_Y + SEAT_INSET,
                inward: 1.0,
                axis: 1,
            },
            Face {
                name: "+z",
                edge: by + TOUCH_HALF_Y - SEAT_INSET,
                inward: -1.0,
                axis: 1,
            },
        ];
        let mut found = Seats::default();
        for face in faces {
            let lines = if face.axis == 0 { &along_y } else { &along_x };
            for &along in lines {
                self.check.tick()?;
                self.seat_line(SeatLine { face, along, bag }, context, &mut found)?;
            }
        }
        Ok(found)
    }

    fn seat_line(
        &mut self,
        line: SeatLine,
        context: &SeatContext<'_>,
        found: &mut Seats,
    ) -> Result<(), Error> {
        let mut depth = 0.0;
        let reach = (line.bag[line.face.axis] - line.face.edge).abs() + 1e-9;
        while depth <= reach {
            self.check.tick()?;
            let (mut cell, mut floors, hidden) = self.floors_at(line, depth, context.grid)?;
            found.world_hidden += hidden;
            if !floors.is_empty() && depth > 0.0 {
                for extra in [SEAT_CLEARANCE, SEAT_CLEARANCE * 0.5] {
                    if depth + extra > reach {
                        continue;
                    }
                    let (clear_cell, clear, _) =
                        self.floors_at(line, depth + extra, context.grid)?;
                    if clear.len() == floors.len()
                        && clear
                            .iter()
                            .zip(&floors)
                            .all(|(a, b)| (a.z() - b.z()).abs() < SAME_FLOOR_EPSILON)
                    {
                        cell = clear_cell;
                        floors = clear;
                        break;
                    }
                }
            }
            if !floors.is_empty() {
                for point in floors {
                    self.check.tick()?;
                    let grid_points =
                        nearby_points(context.cells, cell, 1).map(|index| context.waypoints[index]);
                    let other_seats = context
                        .prior
                        .iter()
                        .chain(&found.placed)
                        .map(|seat| seat.point);
                    if self.has_nearby_seat(point, grid_points.chain(other_seats))? {
                        continue;
                    }
                    if self.served(point, line.bag, cell, context)? {
                        found.redundant += 1;
                    } else {
                        found.placed.push(Seat {
                            point,
                            face: line.face.name,
                        });
                    }
                }
                break;
            }
            depth += SEAT_DEPTH_STEP;
        }
        Ok(())
    }

    fn floors_at(
        &mut self,
        line: SeatLine,
        depth: f64,
        grid: Grid,
    ) -> Result<(Cell, Vec<Waypoint>, usize), Error> {
        let normal = line.face.edge + line.face.inward * depth;
        let xy = if line.face.axis == 0 {
            [normal, line.along]
        } else {
            [line.along, normal]
        };
        let axis_cell = |axis: usize| {
            ((xy[axis] - grid.origin[axis]) / self.step)
                .round_ties_even()
                .to_i32()
                .ok_or(Error::Range)
        };
        let cell = (axis_cell(0)?, axis_cell(1)?);
        let window = [line.bag[2] - TOUCH_HALF_Z, line.bag[2] + TOUCH_HALF_Z];
        let mut floors = Vec::new();
        let mut hidden = 0;
        for waypoint in self.seat_floors(cell, xy, grid.heights, window)? {
            self.check.tick()?;
            if touches_bag(waypoint.origin, line.bag) {
                if bag_in_world_sight(self.bsp, waypoint.origin, line.bag) {
                    floors.push(waypoint);
                } else {
                    hidden += 1;
                }
            }
        }
        Ok((cell, floors, hidden))
    }

    fn seat_floors(
        &mut self,
        cell: Cell,
        xy: [f64; 2],
        heights: Span,
        window: Span,
    ) -> Result<Vec<Waypoint>, Error> {
        let brushes = self.area_brushes([xy], heights);
        let mut floors = Vec::new();
        for [_, top] in solid_spans(self.bsp, xy, &brushes, self.mins, self.maxs) {
            self.check.tick()?;
            if top < window[0] - CONFIRM_BELOW || top > window[1] + CONFIRM_ABOVE {
                continue;
            }
            let Some(waypoint) = self.confirm(cell, xy, top, &brushes, true) else {
                continue;
            };
            if (window[0]..=window[1]).contains(&waypoint.z()) && is_new_floor(&floors, waypoint) {
                floors.push(waypoint);
            }
        }
        floors.sort_by(|a, b| compare_height(a.z(), b.z()));
        Ok(floors)
    }

    fn has_nearby_seat(
        &self,
        point: Waypoint,
        others: impl Iterator<Item = Waypoint>,
    ) -> Result<bool, Error> {
        for other in others {
            self.check.tick()?;
            if distance(other.xy(), point.xy()) <= 1.0
                && (other.z() - point.z()).abs() < SAME_FLOOR_EPSILON
            {
                return Ok(true);
            }
        }
        Ok(false)
    }

    fn served(
        &mut self,
        seat: Waypoint,
        bag: Vec3,
        cell: Cell,
        context: &SeatContext<'_>,
    ) -> Result<bool, Error> {
        for index in nearby_points(context.cells, cell, 1) {
            self.check.tick()?;
            let other = context.waypoints[index];
            if distance(other.xy(), seat.xy()) > self.step + 1e-6
                || (other.z() - seat.z()).abs() > self.movement.step_height
                || !touches_bag(other.origin, bag)
                || !bag_in_world_sight(self.bsp, other.origin, bag)
            {
                continue;
            }
            let brushes = self.area_brushes([seat.xy(), other.xy()], context.grid.heights);
            if self.link(seat, other, &brushes).is_some()
                && self.link(other, seat, &brushes).is_some()
            {
                return Ok(true);
            }
        }
        Ok(false)
    }
}

fn nearby_points(cells: &Cells, cell: Cell, radius: i32) -> impl Iterator<Item = usize> + '_ {
    nearby_cells(cell, radius)
        .filter_map(|cell| cells.get(&cell))
        .flat_map(|column| column.waypoints.clone())
}

fn lattice(origin: f64, first: f64, last: f64, step: f64) -> Result<Vec<f64>, Error> {
    let mut index = ((first - origin) / step)
        .ceil()
        .to_i32()
        .ok_or(Error::Range)?;
    let mut lines = Vec::new();
    loop {
        let coordinate = origin + f64::from(index) * step;
        if !coordinate.is_finite() || lines.last().is_some_and(|&previous| coordinate <= previous) {
            return Err(Error::Range);
        }
        if coordinate > last {
            return Ok(lines);
        }
        if lines.len() == MAX_SEAT_LINES {
            return Err(Error::Range);
        }
        lines.push(coordinate);
        index = index.checked_add(1).ok_or(Error::Range)?;
    }
}

fn bag_origins(bsp: &BspCollision) -> Result<Vec<Bag>, Error> {
    let mut solids = None;
    let mut bags = Vec::new();
    for entity in bsp.entities() {
        if !entity
            .classname
            .trim_matches(python_whitespace)
            .eq_ignore_ascii_case("item_money")
            || !bag_spawns(entity)?
        {
            continue;
        }
        if solids.is_none() {
            solids = Some(drop_solids(bsp)?);
        }
        let solids = solids.as_deref().unwrap_or_default();
        let position = entity_position(entity);
        let (mut fraction, mut start_solid) = drop_trace(bsp, solids, position, BAG_DROP_BOX)?;
        if start_solid {
            (fraction, start_solid) = drop_trace(bsp, solids, position, BAG_RETRY_BOX)?;
        }
        if !start_solid {
            bags.push(Bag {
                entity_index: entity.index,
                origin: [
                    position[0],
                    position[1],
                    position[2] - BAG_DROP_DISTANCE * fraction,
                ],
            });
        }
    }
    Ok(bags)
}

fn entity_position(entity: &Entity) -> Vec3 {
    let Some(origin) = entity.fields.get("origin") else {
        return [0.0; 3];
    };
    let mut words = words(origin);
    let mut position = [0.0; 3];
    for coordinate in &mut position {
        let Some(number) = words.next().and_then(python_float) else {
            return [0.0; 3];
        };
        *coordinate = number;
    }
    position
}

fn bag_spawns(entity: &Entity) -> Result<bool, Error> {
    let notteam = entity
        .fields
        .get("notteam")
        .and_then(|value| python_float(value.trim_matches(python_whitespace)))
        .unwrap_or(0.0);
    if notteam.is_infinite() {
        return Err(Error::Entity(entity.index));
    }
    Ok((notteam.is_nan() || notteam.trunc() == 0.0)
        && entity
            .fields
            .get("gametype")
            .is_none_or(|value| value.contains("br"))
        && entity.fields.get("targetname").is_none_or(String::is_empty))
}

fn drop_solids(bsp: &BspCollision) -> Result<Vec<BrushModelEntity<'_>>, Error> {
    let mut solids = Vec::new();
    for entity in bsp.brush_model_entities(&BAG_DROP_SOLID_CLASSES)? {
        if entity.classname != "func_static" {
            let flags = entity
                .fields
                .get("spawnflags")
                .and_then(|value| python_float(value.trim_matches(python_whitespace)))
                .unwrap_or(0.0);
            if flags.is_infinite() {
                return Err(Error::Entity(entity.entity_index));
            }
            if !flags.is_nan() && flags.trunc() % 2.0 != 0.0 {
                continue;
            }
            if entity.classname == "func_door_rotating" && rotates(&entity)? {
                continue;
            }
        }
        solids.push(entity);
    }
    Ok(solids)
}

fn rotates(entity: &BrushModelEntity<'_>) -> Result<bool, Error> {
    for key in ["angle", "angles"] {
        for angle in words(entity.fields.get(key).map_or("0", String::as_str)) {
            let angle = python_float(angle).ok_or(Error::Entity(entity.entity_index))?;
            if angle.abs() > 1e-9 {
                return Ok(true);
            }
        }
    }
    Ok(false)
}

fn drop_trace(
    bsp: &BspCollision,
    solids: &[BrushModelEntity<'_>],
    start: Vec3,
    [mins, maxs]: [Vec3; 2],
) -> Result<(f64, bool), Error> {
    let end = [start[0], start[1], start[2] - BAG_DROP_DISTANCE];
    let trace = bsp.trace_box(start, end, mins, maxs, CONTENTS_SOLID, Brushes::World);
    let mut fraction = trace.fraction;
    let mut start_solid = trace.start_solid;
    for entity in solids {
        let brushes = bsp
            .model_brushes(entity.model)
            .ok_or(Error::Entity(entity.entity_index))?;
        let local_start = std::array::from_fn(|axis| start[axis] - entity.origin[axis]);
        let local_end = std::array::from_fn(|axis| end[axis] - entity.origin[axis]);
        let hit = bsp.trace_box(
            local_start,
            local_end,
            mins,
            maxs,
            CONTENTS_SOLID,
            Brushes::Range(brushes),
        );
        start_solid |= hit.start_solid;
        fraction = fraction.min(hit.fraction);
    }
    Ok((if start_solid { 0.0 } else { fraction }, start_solid))
}

fn touches_bag(origin: Vec3, bag: Vec3) -> bool {
    (TOUCH_MIN_X..=TOUCH_MAX_X).contains(&(origin[0] - bag[0]))
        && (-TOUCH_HALF_Y..=TOUCH_HALF_Y).contains(&(origin[1] - bag[1]))
        && (-TOUCH_HALF_Z..=TOUCH_HALF_Z).contains(&(origin[2] - bag[2]))
}

fn bag_in_world_sight(bsp: &BspCollision, origin: Vec3, bag: Vec3) -> bool {
    let muzzle = [origin[0], origin[1], bag[2]];
    let length = distance(muzzle, bag);
    if length <= BAG_SIGHT_SLACK {
        return true;
    }
    let trace = bsp.trace_box(
        muzzle,
        bag,
        [0.0; 3],
        [0.0; 3],
        CONTENTS_SOLID,
        Brushes::World,
    );
    !trace.start_solid && length * (1.0 - trace.fraction) <= BAG_SIGHT_SLACK
}

fn python_whitespace(character: char) -> bool {
    character.is_whitespace() || matches!(character, '\u{1c}'..='\u{1f}')
}

fn words(value: &str) -> impl Iterator<Item = &str> {
    value
        .split(python_whitespace)
        .filter(|word| !word.is_empty())
}

fn python_float(value: &str) -> Option<f64> {
    if !value.contains('_') {
        return value.parse().ok();
    }
    let bytes = value.as_bytes();
    for (index, &byte) in bytes.iter().enumerate() {
        if byte == b'_'
            && (index == 0
                || !bytes[index - 1].is_ascii_digit()
                || !bytes.get(index + 1).is_some_and(u8::is_ascii_digit))
        {
            return None;
        }
    }
    value.replace('_', "").parse().ok()
}
