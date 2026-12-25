use std::collections::HashMap;

use super::{Checkpoint, Error, Verdicts, asset_index, float32, record_id};

pub(super) struct Waypoints {
    pub(super) positions: Vec<[f32; 3]>,
    pub(super) attributes: Vec<[i32; 4]>,
    pub(super) bounds: [[f64; 3]; 2],
    ids: Vec<Option<usize>>,
    reseats: HashMap<i32, [f64; 3]>,
}

impl Waypoints {
    pub(super) fn read(
        original: &[[f32; 3]],
        attributes: Vec<[i32; 4]>,
        verdicts: &Verdicts,
        check: &Checkpoint<'_>,
    ) -> Result<Self, Error> {
        let reseats = verdicts.reseats(original.len(), check)?;
        let mut ids = vec![None; original.len()];
        let mut kept_positions = Vec::with_capacity(original.len());
        let mut kept_attributes = Vec::with_capacity(original.len());
        let mut bounds = None;
        for (index, (&position, attributes)) in original.iter().zip(attributes).enumerate() {
            check.tick()?;
            let id = record_id(index)?;
            if verdicts.dropped(id) {
                continue;
            }
            ids[index] = Some(kept_positions.len());
            let (packed, precise) = if let Some(&precise) = reseats.get(&id) {
                let [x, y, z] = precise;
                ([float32(x)?, float32(y)?, float32(z)?], precise)
            } else {
                (position, position.map(f64::from))
            };
            extend_bounds(bounds.get_or_insert([precise; 2]), precise)?;
            kept_positions.push(packed);
            kept_attributes.push(attributes);
        }
        Ok(Self {
            positions: kept_positions,
            attributes: kept_attributes,
            bounds: bounds.unwrap_or_default(),
            ids,
            reseats,
        })
    }

    pub(super) fn id(&self, old: i32) -> Option<usize> {
        self.ids.get(asset_index(old)?).copied().flatten()
    }

    pub(super) fn height_change(&self, target: i32, original: &[[f32; 3]]) -> Result<f64, Error> {
        let unseated = asset_index(target)
            .and_then(|index| original.get(index))
            .ok_or(Error::WaypointIndex(target))?;
        let old_height = f64::from(unseated[1]);
        let new_height = self
            .reseats
            .get(&target)
            .map_or(old_height, |position| position[1]);
        Ok(new_height - old_height)
    }
}

fn extend_bounds([min, max]: &mut [[f64; 3]; 2], point: [f64; 3]) -> Result<(), Error> {
    for (axis, value) in point.into_iter().enumerate() {
        if !value.is_finite() {
            return Err(Error::CoordinateRange);
        }
        if value < min[axis] {
            min[axis] = value;
        }
        if value > max[axis] {
            max[axis] = value;
        }
    }
    Ok(())
}
