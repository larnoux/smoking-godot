use std::collections::BTreeMap;

use serde::Serialize;

use super::Error;

pub(super) const ORIGIN_BELOW: f64 = 24.0;
const CONFIG: &str = include_str!("../../../../config/movement.cfg");

#[derive(Clone, Copy, Serialize)]
pub(super) struct Movement {
    pub(super) step_height: f64,
    pub(super) max_walkable_normal_z: f64,
    standing_height: f64,
    crouching_height: f64,
    body_width: f64,
    jump_speed: f64,
    pub(super) gravity: f64,
}

impl Movement {
    pub(super) fn load() -> Result<Self, Error> {
        let settings = parse(CONFIG)?;
        let number = |section, key| {
            let value = settings
                .get(&(section, key))
                .ok_or_else(|| Error::Movement(format!("[{section}] {key} is missing")))?;
            value
                .parse::<f64>()
                .ok()
                .filter(|value| value.is_finite())
                .ok_or_else(|| Error::Movement(format!("[{section}] {key} is not a finite number")))
        };
        Ok(Self {
            step_height: number("body", "step_height")?,
            max_walkable_normal_z: number("body", "min_walk_normal")?,
            standing_height: number("body", "standing_height")?,
            crouching_height: number("body", "crouching_height")?,
            body_width: number("body", "width")?,
            jump_speed: number("air", "jump_velocity")?,
            gravity: number("air", "gravity")?,
        })
    }

    pub(super) fn mins(self) -> [f64; 3] {
        let half = self.body_width / 2.0;
        [-half, -half, -ORIGIN_BELOW]
    }

    pub(super) fn maxs(self) -> [f64; 3] {
        let half = self.body_width / 2.0;
        [half, half, self.standing_height - ORIGIN_BELOW]
    }
}

fn parse(text: &str) -> Result<BTreeMap<(&str, &str), &str>, Error> {
    let mut settings = BTreeMap::new();
    let mut section = None;
    for (line, raw) in text.lines().enumerate() {
        let text = raw.trim().trim_start_matches('\u{feff}');
        if text.is_empty() || text.starts_with(';') {
            continue;
        }
        let error = || Error::Movement(format!("line {} is malformed", line + 1));
        if let Some(header) = text.strip_prefix('[') {
            let (name, tail) = header.split_once(']').ok_or_else(error)?;
            if name.is_empty() || (!tail.trim().is_empty() && !tail.trim().starts_with(';')) {
                return Err(error());
            }
            section = Some(name);
            continue;
        }
        let (key, value) = text.split_once('=').ok_or_else(error)?;
        let key = key.trim();
        if key.is_empty() {
            return Err(error());
        }
        let section = section.ok_or_else(error)?;
        let value = value
            .split_once(';')
            .map_or(value, |(value, _)| value)
            .trim();
        settings.insert((section, key), value);
    }
    Ok(settings)
}
