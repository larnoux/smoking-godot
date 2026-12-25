use crate::bsp::{
    Brushes, BspCollision, MASK_ALL, MASK_LIQUID, MASK_PLAYERSOLID, SURFACE_CLIP_EPSILON, Trace,
    Vec3,
};
use crate::navgraph::Graph;

use super::{
    BIDIRECTIONAL, Builder, CONFIRM_ABOVE, CONFIRM_BELOW, Cell, Cells, Column, Error, Grid,
    MAX_DROP, NEIGHBOURS, SAME_FLOOR_EPSILON, Span, UNITS_PER_METRE, WALK, WALK_OFF_LEDGE,
    Waypoint, append_link,
};

const FLUSH_NUDGES: [[f64; 2]; 4] = [[0.01, 0.0], [-0.01, 0.0], [0.0, 0.01], [0.0, -0.01]];

impl Builder<'_> {
    pub(super) fn scan_grid(&mut self, grid: Grid) -> Result<(Cells, Vec<Waypoint>), Error> {
        let mut cells = Cells::new();
        let mut waypoints = Vec::new();
        let [low, high] = grid.heights;
        for ix in 0..grid.columns {
            let x = grid.origin[0] + f64::from(ix) * self.step;
            for iy in 0..grid.rows {
                self.check.tick()?;
                let y = grid.origin[1] + f64::from(iy) * self.step;
                let xy = [x, y];
                let cell = (ix, iy);
                let brushes = self.area_brushes([xy], grid.heights);
                self.stats.columns_scanned += 1;
                let range_start = waypoints.len();
                for [_, top] in solid_spans(self.bsp, xy, &brushes, self.mins, self.maxs) {
                    self.check.tick()?;
                    if top < low - 64.0 || top > high + 64.0 {
                        continue;
                    }
                    self.stats.proposals += 1;
                    let Some(point) = self.confirm(cell, xy, top, &brushes, true) else {
                        continue;
                    };
                    if is_new_floor(&waypoints[range_start..], point) {
                        waypoints.push(point);
                    }
                }
                if waypoints.len() != range_start {
                    waypoints[range_start..].sort_by(|a, b| compare_height(a.z(), b.z()));
                    cells.insert(
                        cell,
                        Column {
                            brushes,
                            waypoints: range_start..waypoints.len(),
                        },
                    );
                }
            }
        }
        Ok((cells, waypoints))
    }

    pub(super) fn link_grid(
        &mut self,
        cells: &Cells,
        waypoints: &[Waypoint],
        graph: &mut Graph,
    ) -> Result<(), Error> {
        for (&(ix, iy), sources) in cells {
            self.check.tick()?;
            for (dx, dy) in NEIGHBOURS {
                let Some(targets) = cells.get(&(ix + dx, iy + dy)) else {
                    continue;
                };
                let mut brushes = sources.brushes.clone();
                brushes.extend_from_slice(&targets.brushes);
                brushes.sort_unstable();
                brushes.dedup();
                for source in sources.waypoints.clone() {
                    for target in targets.waypoints.clone() {
                        self.check.tick()?;
                        self.link_pair(
                            graph,
                            (source, waypoints[source]),
                            (target, waypoints[target]),
                            &brushes,
                        )?;
                    }
                }
            }
        }
        Ok(())
    }

    pub(super) fn area_brushes(
        &self,
        positions: impl IntoIterator<Item = [f64; 2]>,
        heights: Span,
    ) -> Vec<usize> {
        let mut low = [f64::INFINITY; 2];
        let mut high = [f64::NEG_INFINITY; 2];
        for position in positions {
            for axis in 0..2 {
                low[axis] = low[axis].min(position[axis]);
                high[axis] = high[axis].max(position[axis]);
            }
        }
        self.bsp.leaf_brushes_in_box(
            [
                low[0] + self.mins[0] - 1.0,
                low[1] + self.mins[1] - 1.0,
                heights[0] + self.mins[2] - 1.0,
            ],
            [
                high[0] + self.maxs[0] + 1.0,
                high[1] + self.maxs[1] + 1.0,
                heights[1] + self.maxs[2] + 1.0,
            ],
        )
    }

    pub(super) fn link_pair(
        &mut self,
        graph: &mut Graph,
        source: (usize, Waypoint),
        target: (usize, Waypoint),
        brushes: &[usize],
    ) -> Result<(), Error> {
        let forward = self.link(source.1, target.1, brushes);
        let backward = self.link(target.1, source.1, brushes);
        if let Some(forward) = forward {
            if Some(forward) == backward {
                return append_link(graph, source, target, forward | BIDIRECTIONAL, self.spacing);
            }
            append_link(graph, source, target, forward, self.spacing)?;
        }
        if let Some(backward) = backward {
            append_link(graph, target, source, backward, self.spacing)?;
        }
        Ok(())
    }

    pub(super) fn hull_trace(&self, start: Vec3, end: Vec3, brushes: Brushes<'_>) -> Trace<'_> {
        self.bsp
            .trace_box(start, end, self.mins, self.maxs, MASK_PLAYERSOLID, brushes)
    }

    pub(super) fn link_trace(&mut self, start: Vec3, end: Vec3, brushes: Brushes<'_>) -> Trace<'_> {
        self.stats.link_traces += 1;
        self.hull_trace(start, end, brushes)
    }

    pub(super) fn confirm(
        &mut self,
        cell: Cell,
        [x, y]: [f64; 2],
        proposed: f64,
        brushes: &[usize],
        allow_nudge: bool,
    ) -> Option<Waypoint> {
        let start = [x, y, proposed + CONFIRM_ABOVE];
        let end = [x, y, proposed - CONFIRM_BELOW];
        self.stats.floor_traces += 1;
        let trace = self.hull_trace(start, end, Brushes::Indices(brushes));
        if trace.start_solid && allow_nudge {
            self.stats.confirm_start_solid += 1;
            for [dx, dy] in FLUSH_NUDGES {
                if let Some(point) = self.confirm(cell, [x + dx, y + dy], proposed, brushes, false)
                {
                    self.stats.confirm_flush_recovered += 1;
                    return Some(point);
                }
            }
            return None;
        }
        if trace.start_solid || trace.fraction >= 1.0 {
            return None;
        }
        if trace.plane_normal?[2] < self.movement.max_walkable_normal_z {
            self.stats.rejected_slope += 1;
            return None;
        }
        let origin = trace.end;
        let contents = self.bsp.box_contents(
            origin,
            self.mins,
            self.maxs,
            MASK_ALL,
            Brushes::Indices(brushes),
        );
        if contents & MASK_LIQUID != 0 {
            self.stats.rejected_liquid += 1;
            return None;
        }
        if self.hazards.iter().any(|hazard| {
            self.bsp
                .box_touches_entity(hazard, origin, self.mins, self.maxs)
        }) {
            self.stats.rejected_hazard += 1;
            return None;
        }
        let cluster = self.bsp.point_cluster(origin);
        if cluster < 0 {
            self.stats.rejected_outside += 1;
            return None;
        }
        Some(Waypoint {
            origin,
            cell,
            cluster,
            lift: self.lift(origin, brushes),
        })
    }

    fn lift(&mut self, origin: Vec3, brushes: &[usize]) -> f64 {
        let step = self.movement.step_height;
        let above = [origin[0], origin[1], origin[2] + step];
        self.stats.floor_traces += 1;
        let trace = self.hull_trace(origin, above, Brushes::Indices(brushes));
        if trace.start_solid {
            0.0
        } else {
            step * trace.fraction.clamp(0.0, 1.0)
        }
    }

    pub(super) fn link(
        &mut self,
        source: Waypoint,
        target: Waypoint,
        brushes: &[usize],
    ) -> Option<i32> {
        let rise = target.z() - source.z();
        let step = self.movement.step_height;
        if rise > source.lift.min(step) {
            return None;
        }
        if rise < -step {
            return (-rise <= MAX_DROP * UNITS_PER_METRE && self.walk_off(source, target, brushes))
                .then_some(WALK_OFF_LEDGE);
        }
        self.walk(source, target, brushes).then_some(WALK)
    }

    fn walk(&mut self, source: Waypoint, target: Waypoint, brushes: &[usize]) -> bool {
        let source_z = source.z();
        let target_z = target.z();
        let height = (source_z + source.lift).min(target_z + target.lift);
        let highest = source_z.max(target_z);
        if height < highest {
            return false;
        }
        let [sx, sy] = source.xy();
        let [tx, ty] = target.xy();
        let sweep = self.link_trace(
            [sx, sy, height],
            [tx, ty, height],
            Brushes::Indices(brushes),
        );
        if sweep.start_solid || sweep.fraction < 1.0 {
            return false;
        }
        let middle = [sx.midpoint(tx), sy.midpoint(ty), height];
        let lowest = source_z.min(target_z) - self.movement.step_height;
        let walkable = self.movement.max_walkable_normal_z;
        let floor = self.link_trace(
            middle,
            [middle[0], middle[1], lowest - 4.0],
            Brushes::Indices(brushes),
        );
        !floor.start_solid
            && floor.fraction < 1.0
            && floor
                .plane_normal
                .is_some_and(|normal| normal[2] >= walkable)
            && (lowest..=highest + 1.0).contains(&floor.end[2])
    }

    fn walk_off(&mut self, source: Waypoint, target: Waypoint, brushes: &[usize]) -> bool {
        let height = source.z() + source.lift;
        let [sx, sy] = source.xy();
        let [tx, ty] = target.xy();
        let over = [tx, ty, height];
        let sweep = self.link_trace([sx, sy, height], over, Brushes::Indices(brushes));
        if sweep.start_solid || sweep.fraction < 1.0 {
            return false;
        }
        let landing = self.link_trace(over, [tx, ty, target.z() - 2.0], Brushes::Indices(brushes));
        !landing.start_solid && landing.fraction < 1.0 && (landing.end[2] - target.z()).abs() <= 2.0
    }
}

pub(super) fn compare_height(a: f64, b: f64) -> std::cmp::Ordering {
    a.partial_cmp(&b).unwrap_or(std::cmp::Ordering::Equal)
}

pub(super) fn is_new_floor(floors: &[Waypoint], point: Waypoint) -> bool {
    !floors
        .iter()
        .any(|other| (point.z() - other.z()).abs() < SAME_FLOOR_EPSILON)
}

pub(super) fn plane_offset(normal: Vec3, mins: Vec3, maxs: Vec3) -> f64 {
    let mut total = 0.0;
    for axis in 0..3 {
        total += -normal[axis]
            * if normal[axis] < 0.0 {
                maxs[axis]
            } else {
                mins[axis]
            };
    }
    total
}

pub(super) fn solid_spans(
    bsp: &BspCollision,
    [x, y]: [f64; 2],
    indices: &[usize],
    mins: Vec3,
    maxs: Vec3,
) -> Vec<Span> {
    let mut spans: Vec<_> = indices
        .iter()
        .filter_map(|&index| brush_span(bsp, index, x, y, mins, maxs))
        .collect();
    spans.sort_by(|a, b| compare_height(a[0], b[0]).then_with(|| compare_height(a[1], b[1])));
    let mut merged: Vec<Span> = Vec::new();
    for [low, high] in spans {
        if let Some(last) = merged.last_mut()
            && low <= last[1] + 1e-6
        {
            if high > last[1] {
                last[1] = high;
            }
        } else {
            merged.push([low, high]);
        }
    }
    merged
}

fn brush_span(
    bsp: &BspCollision,
    index: usize,
    x: f64,
    y: f64,
    mins: Vec3,
    maxs: Vec3,
) -> Option<Span> {
    let brush = bsp.brushes().get(index)?;
    if brush.contents & MASK_PLAYERSOLID == 0 {
        return None;
    }
    let mut low = f64::NEG_INFINITY;
    let mut high = f64::INFINITY;
    for side in &bsp.brush_sides()[brush.first_side..brush.first_side + brush.side_count] {
        let plane = bsp.planes()[side.plane];
        let normal = plane.normal;
        let distance = plane.dist + plane_offset(normal, mins, maxs) - SURFACE_CLIP_EPSILON;
        let remainder = distance - normal[0] * x - normal[1] * y;
        if normal[2].abs() < 1e-9 {
            if remainder < 0.0 {
                return None;
            }
            continue;
        }
        let crossing = remainder / normal[2];
        if normal[2] > 0.0 {
            if crossing < high {
                high = crossing;
            }
        } else if crossing > low {
            low = crossing;
        }
    }
    (low < high).then_some([low, high])
}
