use super::brush_order::PythonBrushOrder;
use super::{Brush, Brushes, BspCollision, SURFACE_CLIP_EPSILON, Trace, TreeChild, Vec3, dot};

struct Sweep {
    start: Vec3,
    end: Vec3,
    mins: Vec3,
    maxs: Vec3,
    broad_mins: Vec3,
    broad_maxs: Vec3,
    mask: i32,
}

impl BspCollision {
    #[must_use]
    pub fn leaf_brushes_in_box(&self, mins: Vec3, maxs: Vec3) -> Vec<usize> {
        let mut brushes: Vec<_> = self.world_brushes(mins, maxs).iter().collect();
        brushes.sort_unstable();
        brushes
    }

    #[must_use]
    pub fn trace_box(
        &self,
        start: Vec3,
        end: Vec3,
        mins: Vec3,
        maxs: Vec3,
        mask: i32,
        brushes: Brushes<'_>,
    ) -> Trace<'_> {
        let sweep = Sweep {
            start,
            end,
            mins,
            maxs,
            broad_mins: std::array::from_fn(|axis| start[axis].min(end[axis]) + mins[axis] - 1.0),
            broad_maxs: std::array::from_fn(|axis| start[axis].max(end[axis]) + maxs[axis] + 1.0),
            mask,
        };
        match brushes {
            Brushes::World => {
                let candidates = self.world_brushes(sweep.broad_mins, sweep.broad_maxs);
                self.trace_candidates(&sweep, candidates.iter())
            }
            Brushes::Indices(indices) => self.trace_candidates(&sweep, indices.iter().copied()),
            Brushes::Range(range) => {
                let upper = range.end.min(self.brushes.len());
                self.trace_candidates(&sweep, range.start..upper)
            }
        }
    }

    #[must_use]
    pub fn box_contents(
        &self,
        point: Vec3,
        mins: Vec3,
        maxs: Vec3,
        mask: i32,
        brushes: Brushes<'_>,
    ) -> i32 {
        self.trace_box(point, point, mins, maxs, mask, brushes)
            .contents
    }

    #[must_use]
    pub fn point_contents(&self, point: Vec3, mask: i32) -> i32 {
        self.box_contents(point, [0.0; 3], [0.0; 3], mask, Brushes::World)
    }

    fn world_brushes(&self, mins: Vec3, maxs: Vec3) -> PythonBrushOrder {
        let mut found = PythonBrushOrder::new();
        if self.nodes.is_empty() {
            for &brush in &self.leaf_brushes {
                found.add(brush);
            }
            return found;
        }
        let mut visited = self
            .shared_nodes
            .then(|| vec![false; self.nodes.len() + self.leaves.len()]);
        let mut pending = vec![TreeChild::Node(0)];
        while let Some(child) = pending.pop() {
            match child {
                TreeChild::Leaf(index) => {
                    if let Some(visited) = &mut visited
                        && std::mem::replace(&mut visited[self.nodes.len() + index], true)
                    {
                        continue;
                    }
                    let span = self.leaves[index].brush_span.clone();
                    for &brush in &self.leaf_brushes[span] {
                        found.add(brush);
                    }
                }
                TreeChild::Node(index) => {
                    if let Some(visited) = &mut visited {
                        if visited[index] {
                            continue;
                        }
                        visited[index] = true;
                    }
                    let node = self.nodes[index];
                    let plane = self.planes[node.plane];
                    let near = std::array::from_fn(|axis| {
                        if plane.normal[axis] > 0.0 {
                            maxs[axis]
                        } else {
                            mins[axis]
                        }
                    });
                    let far = std::array::from_fn(|axis| {
                        if plane.normal[axis] > 0.0 {
                            mins[axis]
                        } else {
                            maxs[axis]
                        }
                    });
                    if dot(plane.normal, near) > plane.dist {
                        pending.push(node.front);
                    }
                    if dot(plane.normal, far) <= plane.dist {
                        pending.push(node.back);
                    }
                }
            }
        }
        found
    }

    fn trace_candidates(
        &self,
        sweep: &Sweep,
        candidates: impl Iterator<Item = usize>,
    ) -> Trace<'_> {
        let mut trace = Trace::default();
        for index in candidates {
            let Some(brush) = self.brushes.get(index) else {
                continue;
            };
            if brush.contents & sweep.mask == 0
                || (0..3).any(|axis| {
                    brush.mins[axis] > sweep.broad_maxs[axis]
                        || brush.maxs[axis] < sweep.broad_mins[axis]
                })
            {
                continue;
            }
            self.trace_brush(brush, sweep, &mut trace);
            if trace.all_solid {
                break;
            }
        }
        trace.fraction = if trace.fraction <= 0.0 {
            0.0
        } else {
            1.0_f64.min(trace.fraction)
        };
        trace.end = std::array::from_fn(|axis| {
            sweep.start[axis] + trace.fraction * (sweep.end[axis] - sweep.start[axis])
        });
        trace
    }

    fn trace_brush<'bsp>(&'bsp self, brush: &Brush, sweep: &Sweep, trace: &mut Trace<'bsp>) {
        if brush.side_count == 0 {
            return;
        }
        let mut enter_fraction = -1.0;
        let mut leave_fraction = 1.0;
        let mut lead_side = None;
        let mut end_out = false;
        let mut start_out = false;
        for side in &self.brush_sides[brush.first_side..brush.first_side + brush.side_count] {
            let plane = self.planes[side.plane];
            let offset = std::array::from_fn(|axis| {
                if plane.normal[axis] < 0.0 {
                    sweep.maxs[axis]
                } else {
                    sweep.mins[axis]
                }
            });
            let dist = plane.dist - dot(offset, plane.normal);
            let start_dist = dot(sweep.start, plane.normal) - dist;
            let end_dist = dot(sweep.end, plane.normal) - dist;
            end_out |= end_dist > 0.0;
            start_out |= start_dist > 0.0;
            if start_dist > 0.0 && (end_dist >= SURFACE_CLIP_EPSILON || end_dist >= start_dist) {
                return;
            }
            if start_dist <= 0.0 && end_dist <= 0.0 {
                continue;
            }
            if start_dist > end_dist {
                let fraction = (start_dist - SURFACE_CLIP_EPSILON) / (start_dist - end_dist);
                let fraction = if fraction < 0.0 { 0.0 } else { fraction };
                if fraction > enter_fraction {
                    enter_fraction = fraction;
                    lead_side = Some(side);
                }
            } else {
                let fraction = (start_dist + SURFACE_CLIP_EPSILON) / (start_dist - end_dist);
                if fraction < leave_fraction {
                    leave_fraction = fraction;
                }
            }
        }
        if !start_out {
            trace.start_solid = true;
            trace.contents |= brush.contents;
            if !end_out {
                trace.all_solid = true;
                trace.fraction = 0.0;
            }
            return;
        }
        if let Some(side) = lead_side
            && enter_fraction < leave_fraction
            && enter_fraction < trace.fraction
        {
            let plane = self.planes[side.plane];
            trace.fraction = enter_fraction;
            trace.plane_normal = Some(plane.normal);
            trace.plane_dist = plane.dist;
            trace.brush = brush.index;
            trace.shader = &self.shaders[side.shader].name;
        }
    }
}
