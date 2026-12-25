use std::f64::consts::SQRT_2;

use crate::bsp::{Brush, Brushes, BspCollision, MASK_PLAYERSOLID, Plane, Vec3};

use super::math::{distance, norm, sum_products};
use super::walking::{plane_offset, solid_spans};
use super::{Builder, Checkpoint, Error, Span, Waypoint};

const LADDER_SHADERS: [&str; 2] = [
    "textures/common/ladder",
    "textures/joekari_q3map/auto_ladder",
];
const COLUMN_GAP: f64 = 1.0;
const CONTACT_REACH: f64 = 2.0;
const AIR_REACH: f64 = 20.0;
const FOOT_BELOW: f64 = 64.0;
const EXIT_LIFT_MOST: f64 = 15.0;
const LEAVE_SPEED: f64 = 160.0 / SQRT_2;
const AIR_ACCELERATE: f64 = 200.0;
const GAP_STEP: f64 = 2.0;
const MAX_GAP_SAMPLES: u32 = 65_536;
const BACK_MOST: f64 = 20.0;

pub(super) const EXIT_LIFT: f64 = 4.0;

pub(super) struct Face {
    pub(super) first_side: usize,
    pub(super) brushes: Vec<usize>,
    pub(super) plane: Plane,
    pub(super) length: f64,
    pub(super) flat: [f64; 2],
    pub(super) tangent: Vec3,
    pub(super) along: Span,
    pub(super) z: Span,
}

impl Face {
    pub(super) fn width(&self) -> f64 {
        self.along[1] - self.along[0]
    }

    pub(super) fn midpoint(&self) -> f64 {
        self.along[0].midpoint(self.along[1])
    }

    fn touches(&self, other: &Self) -> bool {
        if (self.plane.dist - other.plane.dist).abs() > 0.01
            || self
                .plane
                .normal
                .into_iter()
                .zip(other.plane.normal)
                .any(|(a, b)| (a - b).abs() > 0.001)
        {
            return false;
        }
        spans_touch(self.along, other.along) && spans_touch(self.z, other.z)
    }
}

pub(super) struct ClimbColumn {
    pub(super) foot: Waypoint,
    reach: f64,
    lean: [f64; 2],
    flat: [f64; 2],
}

pub(super) enum Exit {
    Blocked,
    TooFar,
    Clear(f64),
}

pub(super) fn faces(
    bsp: &BspCollision,
    walkable: f64,
    check: &Checkpoint<'_>,
) -> Result<Vec<Face>, Error> {
    let mut shaders = Vec::with_capacity(bsp.shaders().len());
    for shader in bsp.shaders() {
        check.tick()?;
        shaders.push(is_ladder(&shader.name));
    }
    if !shaders.contains(&true) {
        return Ok(Vec::new());
    }
    let mut faces = Vec::new();
    for index in bsp.model_brushes(0).ok_or(Error::Range)? {
        check.tick()?;
        let brush = &bsp.brushes()[index];
        if brush.contents & MASK_PLAYERSOLID == 0 {
            continue;
        }
        for side in brush.first_side..brush.first_side + brush.side_count {
            check.tick()?;
            let side_data = bsp.brush_sides()[side];
            if !shaders[side_data.shader] {
                continue;
            }
            let plane = bsp.planes()[side_data.plane];
            if plane.normal[2].abs() >= walkable {
                continue;
            }
            let length = norm([plane.normal[0], plane.normal[1]]);
            if length == 0.0 {
                return Err(Error::Range);
            }
            let flat = [plane.normal[0] / length, plane.normal[1] / length];
            let tangent = [-flat[1], flat[0], 0.0];
            let Some((along, z)) = side_bounds(bsp, brush, side, plane, tangent, check)? else {
                continue;
            };
            faces.push(Face {
                first_side: side,
                brushes: vec![index],
                plane,
                length,
                flat,
                tangent,
                along,
                z,
            });
        }
    }
    merge_faces(&mut faces, check)?;
    Ok(faces)
}

fn merge_faces(faces: &mut Vec<Face>, check: &Checkpoint<'_>) -> Result<(), Error> {
    'merge: loop {
        for first in 0..faces.len() {
            for second in first + 1..faces.len() {
                check.tick()?;
                if !faces[first].touches(&faces[second]) {
                    continue;
                }
                let other = faces.remove(second);
                let face = &mut faces[first];
                include_span(&mut face.along, other.along);
                include_span(&mut face.z, other.z);
                face.brushes.extend(other.brushes);
                face.brushes.sort_unstable();
                face.brushes.dedup();
                continue 'merge;
            }
        }
        break;
    }
    Ok(())
}

fn spans_touch(a: Span, b: Span) -> bool {
    a[0] <= b[1] + 0.5 && b[0] <= a[1] + 0.5
}

fn include_span(target: &mut Span, value: Span) {
    if value[0] < target[0] {
        target[0] = value[0];
    }
    if value[1] > target[1] {
        target[1] = value[1];
    }
}

fn is_ladder(shader: &str) -> bool {
    LADDER_SHADERS
        .iter()
        .any(|name| shader.eq_ignore_ascii_case(name))
}

fn side_bounds(
    bsp: &BspCollision,
    brush: &Brush,
    side: usize,
    plane: Plane,
    tangent: Vec3,
    check: &Checkpoint<'_>,
) -> Result<Option<(Span, Span)>, Error> {
    let normal = plane.normal;
    let up = [
        normal[1] * tangent[2] - normal[2] * tangent[1],
        normal[2] * tangent[0] - normal[0] * tangent[2],
        normal[0] * tangent[1] - normal[1] * tangent[0],
    ];
    let extent = 131_072.0;
    let centre = normal.map(|coordinate| coordinate * plane.dist);
    let mut points: Vec<_> = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)]
        .into_iter()
        .map(|(a, b)| {
            std::array::from_fn(|axis| {
                centre[axis] + a * extent * tangent[axis] + b * extent * up[axis]
            })
        })
        .collect();
    for offset in brush.first_side..brush.first_side + brush.side_count {
        check.tick()?;
        if points.len() < 3 {
            return Ok(None);
        }
        if offset != side {
            let cutter = bsp.planes()[bsp.brush_sides()[offset].plane];
            points = clip_polygon(&points, cutter, check)?;
        }
    }
    if points.len() < 3 {
        return Ok(None);
    }
    let first = points[0];
    let mut along = [sum_products(first, tangent); 2];
    let mut heights = [first[2]; 2];
    for &point in &points[1..] {
        check.tick()?;
        include_span(&mut along, [sum_products(point, tangent); 2]);
        include_span(&mut heights, [point[2]; 2]);
    }
    Ok(
        (along[1] - along[0] >= 0.01 && heights[1] - heights[0] >= 0.01)
            .then_some((along, heights)),
    )
}

fn clip_polygon(points: &[Vec3], plane: Plane, check: &Checkpoint<'_>) -> Result<Vec<Vec3>, Error> {
    let mut clipped = Vec::with_capacity(points.len() + 1);
    for (&point, &following) in points.iter().zip(points.iter().cycle().skip(1)) {
        check.tick()?;
        let here = sum_products(point, plane.normal) - plane.dist;
        let there = sum_products(following, plane.normal) - plane.dist;
        if here <= 0.0 {
            clipped.push(point);
        }
        if (here < 0.0 && there > 0.0) || (there < 0.0 && here > 0.0) {
            let part = here / (here - there);
            clipped.push(std::array::from_fn(|axis| {
                point[axis] + part * (following[axis] - point[axis])
            }));
        }
    }
    Ok(clipped)
}

impl Builder<'_> {
    pub(super) fn ladder_column(
        &mut self,
        face: &Face,
        along: f64,
    ) -> Result<ClimbColumn, &'static str> {
        let [bottom, top] = face.z;
        let normal = face.plane.normal;
        let middle = face.midpoint() + along;
        let offset = plane_offset(normal, self.mins, self.maxs);
        let lean = face.flat.map(|value| -value * normal[2] / face.length);
        let line = |height| {
            let out = (face.plane.dist + offset + COLUMN_GAP - normal[2] * height) / face.length;
            std::array::from_fn(|axis| face.tangent[axis] * middle + face.flat[axis] * out)
        };
        let low = bottom - FOOT_BELOW - self.mins[2];
        let top_origin = top - self.mins[2];
        let high = top_origin + AIR_REACH;
        let fixed = [line(high), line(low)];
        let (first, _) = self.ladder_foot(line(bottom - self.mins[2]), fixed, [low, top_origin])?;
        let (foot, brushes) = self.ladder_foot(line(first.z()), fixed, [low, top_origin])?;
        if foot.feet() >= top || foot.z() + self.maxs[2] <= bottom {
            return Err("foot_out_of_reach");
        }
        if !self.ladder_contact(foot, lean, face.flat, &brushes) {
            return Err("no_contact");
        }
        let climb = high - foot.z();
        let end = [
            foot.origin[0] + lean[0] * climb,
            foot.origin[1] + lean[1] * climb,
            high,
        ];
        let rise = self.hull_trace(foot.origin, end, Brushes::Indices(&brushes));
        if rise.start_solid || rise.end[2] <= foot.z() + self.movement.step_height {
            return Err("column_blocked");
        }
        Ok(ClimbColumn {
            foot,
            reach: rise.end[2],
            lean,
            flat: face.flat,
        })
    }

    fn ladder_foot(
        &mut self,
        xy: [f64; 2],
        [far, near]: [[f64; 2]; 2],
        [low, high]: Span,
    ) -> Result<(Waypoint, Vec<usize>), &'static str> {
        let brushes = self.area_brushes([xy, far, near], [low, high + AIR_REACH]);
        let spans = solid_spans(self.bsp, xy, &brushes, self.mins, self.maxs);
        let mut has_top = false;
        for &[_, top] in &spans {
            if !(low - 1.0..=high).contains(&top) {
                continue;
            }
            has_top = true;
            if let Some(foot) = self.confirm((-1, -1), xy, top, &brushes, true) {
                return Ok((foot, brushes));
            }
        }
        let buried = !has_top
            && spans
                .iter()
                .any(|&[bottom, top]| bottom <= high && top >= low);
        Err(if buried { "column_blocked" } else { "no_foot" })
    }

    fn ladder_contact(
        &self,
        foot: Waypoint,
        lean: [f64; 2],
        flat: [f64; 2],
        brushes: &[usize],
    ) -> bool {
        let step = self.movement.step_height;
        for lift in [0.0, 1.0, step * 0.5, step] {
            let start = [
                foot.origin[0] + lean[0] * lift,
                foot.origin[1] + lean[1] * lift,
                foot.z() + lift,
            ];
            let ahead = [
                start[0] - flat[0] * CONTACT_REACH,
                start[1] - flat[1] * CONTACT_REACH,
                start[2],
            ];
            let contact = self.hull_trace(start, ahead, Brushes::Indices(brushes));
            if !contact.start_solid && contact.fraction < 1.0 && is_ladder(contact.shader) {
                return true;
            }
        }
        false
    }

    fn ladder_gap(&mut self, column: &ClimbColumn, point: Waypoint) -> Result<f64, Error> {
        let climbed = point.z() - column.foot.z();
        let x = column.foot.origin[0] + column.lean[0] * climbed;
        let y = column.foot.origin[1] + column.lean[1] * climbed;
        let [px, py] = point.xy();
        let length = distance([px, py], [x, y]);
        for distance in gap_samples(length)? {
            self.check.tick()?;
            let at = [
                x + (px - x) * distance / length,
                y + (py - y) * distance / length,
            ];
            let low = point.z() - self.movement.step_height;
            let under = self.link_trace(
                [at[0], at[1], point.z() + 1.0],
                [at[0], at[1], low],
                Brushes::World,
            );
            if !under.start_solid && under.fraction < 1.0 {
                return Ok(distance);
            }
        }
        Ok(length)
    }

    pub(super) fn ladder_exit(
        &mut self,
        column: &ClimbColumn,
        point: Waypoint,
        up: bool,
    ) -> Result<Exit, Error> {
        let foot = column.foot;
        let gap = self.ladder_gap(column, point)?;
        let lift = if up {
            let highest = column.reach - point.z();
            if highest < EXIT_LIFT {
                return Ok(Exit::Blocked);
            }
            let [px, py] = point.xy();
            let [fx, fy] = foot.xy();
            let length = norm([px - fx, py - fy]).max(1.0);
            let ahead = -((px - fx) * column.flat[0] + (py - fy) * column.flat[1]) / length;
            if ahead > 0.0 {
                let lift = EXIT_LIFT_MOST.min(highest);
                if self.ladder_carry(lift) < gap {
                    return Ok(Exit::TooFar);
                }
                lift
            } else {
                if gap * -ahead > BACK_MOST {
                    return Ok(Exit::TooFar);
                }
                EXIT_LIFT
            }
        } else {
            if self.ladder_carry(EXIT_LIFT) < gap {
                return Ok(Exit::TooFar);
            }
            EXIT_LIFT
        };
        let height = point.z() + lift;
        let [px, py] = point.xy();
        let over = [px, py, height];
        let climbed = height - foot.z();
        let start = [
            foot.origin[0] + column.lean[0] * climbed,
            foot.origin[1] + column.lean[1] * climbed,
            height,
        ];
        let sweep = self.link_trace(start, over, Brushes::World);
        if sweep.start_solid || sweep.fraction < 1.0 {
            return Ok(Exit::Blocked);
        }
        let landing = self.link_trace(over, [px, py, point.z() - 2.0], Brushes::World);
        if landing.start_solid
            || landing.fraction >= 1.0
            || (landing.end[2] - point.z()).abs() > 2.0
        {
            return Ok(Exit::Blocked);
        }
        Ok(Exit::Clear(lift))
    }

    fn ladder_carry(&self, lift: f64) -> f64 {
        let air = (2.0 * lift / self.movement.gravity).sqrt();
        LEAVE_SPEED * air + 0.5 * AIR_ACCELERATE * air * air
    }
}

fn gap_samples(length: f64) -> Result<impl Iterator<Item = f64>, Error> {
    if !length.is_finite() || length > GAP_STEP * f64::from(MAX_GAP_SAMPLES) {
        return Err(Error::Range);
    }
    Ok((0..MAX_GAP_SAMPLES)
        .map(|sample| f64::from(sample) * GAP_STEP)
        .take_while(move |&distance| distance < length))
}

#[cfg(test)]
mod tests {
    use super::gap_samples;

    #[test]
    fn gap_probes_refuse_nonadvancing_ranges() -> Result<(), super::Error> {
        assert!(gap_samples(2_f64.powi(55)).is_err());
        assert!(gap_samples(f64::INFINITY).is_err());
        assert!(gap_samples(f64::NAN).is_err());
        assert_eq!(gap_samples(4.0)?.collect::<Vec<_>>(), [0.0, 2.0]);
        assert_eq!(gap_samples(4.125)?.collect::<Vec<_>>(), [0.0, 2.0, 4.0]);
        Ok(())
    }
}
