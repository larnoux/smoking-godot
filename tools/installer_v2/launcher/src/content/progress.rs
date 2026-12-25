//! Presentation model for the packaged importer's unit event stream.

use serde_json::Value;
use std::collections::HashMap;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Progress {
    pub percent: u8,
    pub activity: String,
    pub count: String,
    pub eta: Option<u32>,
    pub groups: Vec<(String, u32, u32)>,
    pub reused: u32,
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
enum State {
    #[default]
    Pending,
    Running,
    Done,
    Reused,
    Failed,
}

impl State {
    fn completed(self) -> bool {
        matches!(self, Self::Done | Self::Reused)
    }
}

struct Unit {
    kind: String,
    map: String,
    state: State,
}

impl Unit {
    fn new(row: &Value) -> Self {
        Self {
            kind: field(row, "kind").to_owned(),
            map: field(row, "map").to_owned(),
            state: State::Pending,
        }
    }

    fn activity(&self) -> String {
        let map = map_name(&self.map);
        if map.is_empty() {
            return task_label(&self.kind).to_owned();
        }
        match self.kind.as_str() {
            "stage" | "survey" => format!("Preparing {map}"),
            "collision" => format!("Building {map} geometry"),
            "play" => format!("Building {map} visuals"),
            "visibility" => format!("Checking {map} visibility"),
            "trace" => format!("Building {map} bot routes"),
            "check" | "prune" => format!("Checking {map} bot routes"),
            _ => format!("Preparing {map}"),
        }
    }
}

// Compact the original ten categories into six rows. Counts are work units;
// a set-wide unit such as lighting is counted once, even for a full map set.
const GROUPS: [&str; 6] = [
    "Game files",
    "Map preparation",
    "Map geometry & visuals",
    "Lighting & visibility",
    "Bot routes & checks",
    "Map packaging & checks",
];

fn group(kind: &str) -> usize {
    match kind {
        "stage" | "survey" => 1,
        "collision" | "play" => 2,
        "light_grid" | "visibility" => 3,
        "trace" | "check" | "prune" => 4,
        "pack" | "verify" | "spawn_survey" | "record" | "load" | "maps" => 5,
        _ => 0,
    }
}

fn task_label(kind: &str) -> &'static str {
    match kind {
        "stage" | "survey" | "maps" => "Preparing maps",
        "collision" => "Building map geometry",
        "play" => "Building map visuals",
        "light_grid" => "Preparing map lighting",
        "visibility" => "Checking map visibility",
        "trace" => "Building bot routes",
        "check" | "prune" => "Checking bot routes",
        "pack" => "Packing maps",
        "verify" => "Checking the map package",
        "spawn_survey" => "Checking player start positions",
        "record" => "Saving map results",
        "load" => "Checking installed maps",
        "images" => "Preparing images",
        "audio" => "Preparing sounds",
        "actor_facts" => "Preparing character data",
        "models" => "Preparing models",
        _ => "Preparing game files",
    }
}

fn map_name(id: &str) -> String {
    let name = id
        .strip_prefix("dm_")
        .or_else(|| id.strip_prefix("br_"))
        .or_else(|| id.strip_prefix("du_"))
        .unwrap_or(id);
    match name {
        "alamo_2" => "Alamo 2".into(),
        "comanchecanyon" => "Comanche Canyon".into(),
        "coyotebluff" => "Coyote Bluff".into(),
        "dawnfort" => "Dawn Fort".into(),
        "elpaso" => "El Paso".into(),
        "ghosttown" => "Ghost Town".into(),
        "hangemhigh" => "Hang 'Em High".into(),
        "highnoon" => "High Noon".into(),
        "newtown" => "New Town".into(),
        "nonamecity" => "No Name City".into(),
        "sancuchillo" => "San Cuchillo".into(),
        "santacruz" => "Santa Cruz".into(),
        "steamboat" => "Steamboat".into(),
        _ => name
            .split(['_', '-'])
            .filter(|word| !word.is_empty())
            .map(|word| {
                let mut chars = word.chars().filter(|c| c.is_ascii_alphanumeric());
                chars
                    .next()
                    .map(|first| {
                        first.to_ascii_uppercase().to_string() + &chars.take(31).collect::<String>()
                    })
                    .unwrap_or_default()
            })
            .collect::<Vec<_>>()
            .join(" ")
            .chars()
            .take(48)
            .collect(),
    }
}

fn field<'a>(event: &'a Value, key: &str) -> &'a str {
    event[key].as_str().unwrap_or("")
}

fn number(event: &Value, key: &str) -> Option<f64> {
    event[key].as_f64().filter(|n| n.is_finite() && *n >= 0.0)
}

fn count(event: &Value, key: &str) -> Option<u32> {
    event[key].as_u64().and_then(|n| u32::try_from(n).ok())
}

fn fraction(event: &Value, done: &str, total: &str) -> Option<f64> {
    let total = number(event, total)?;
    (total > 0.0).then(|| (number(event, done).unwrap_or(0.0) / total).clamp(0.0, 1.0))
}

fn count_line(done: u32, total: u32, noun: &str) -> String {
    if total == 0 {
        String::new()
    } else {
        format!("{} of {total} {noun}", done.min(total))
    }
}

#[derive(Default)]
pub(super) struct Tracker {
    progress: Progress,
    units: HashMap<String, Unit>,
    running: Vec<String>,
    planned: bool,
}

impl Tracker {
    fn set_activity(&mut self, percent: u8, activity: &str) {
        self.progress.percent = self.progress.percent.max(percent);
        self.progress.activity = activity.to_owned();
    }

    fn phase(&mut self, percent: u8, activity: &str) {
        self.set_activity(percent, activity);
        self.progress.count.clear();
        self.progress.eta = None;
    }

    fn summarize_units(&mut self, event: &Value) {
        let mut totals = [(0_u32, 0_u32); GROUPS.len()];
        let mut done = 0;
        let mut reused = 0;
        for unit in self.units.values() {
            let (finished, total) = &mut totals[group(&unit.kind)];
            *total += 1;
            if unit.state.completed() {
                *finished += 1;
                done += 1;
            }
            if unit.state == State::Reused {
                reused += 1;
            }
        }
        let total = count(event, "units_total").unwrap_or(self.units.len() as u32);
        let done = count(event, "units_done").unwrap_or(done);
        self.progress.count = count_line(done, total, "steps");
        self.progress.groups = GROUPS
            .iter()
            .zip(totals)
            .filter(|(_, (_, total))| *total > 0)
            .map(|(label, (done, total))| ((*label).to_owned(), done, total))
            .collect();
        self.progress.reused = reused;
    }

    pub(super) fn update(&mut self, event: &Value) -> Option<Progress> {
        let prior = self.progress.clone();
        match field(event, "phase") {
            "snapshot" => {
                let fraction = fraction(event, "done", "total").unwrap_or(0.0);
                self.phase(fraction as u8, "Checking original files");
                if field(event, "reason") == "pinned" {
                    self.progress.count = count_line(
                        count(event, "done").unwrap_or(0),
                        count(event, "total").unwrap_or(0),
                        "archives",
                    );
                } else if event["asset_id"].is_string() {
                    // Source hash progress is per archive and is a byte count.
                    self.progress.count =
                        format!("{}% of current archive", (100.0 * fraction) as u8);
                }
            }
            "plan" => {
                let fraction = fraction(event, "done", "total").unwrap_or(0.0);
                self.phase(1 + (2.0 * fraction) as u8, "Checking reusable assets");
                self.progress.count = count_line(
                    count(event, "done").unwrap_or(0),
                    count(event, "total").unwrap_or(0),
                    "asset groups",
                );
            }
            "units_planned" => {
                self.planned = true;
                self.units.clear();
                self.running.clear();
                if let Some(rows) = event["units"].as_array() {
                    for row in rows {
                        let id = field(row, "unit");
                        if !id.is_empty() {
                            self.units
                                .entry(id.to_owned())
                                .or_insert_with(|| Unit::new(row));
                        }
                    }
                }
                self.phase(3, "Preparing game content");
                self.summarize_units(event);
            }
            "unit" => self.unit(event)?,
            "build" => {
                // Build boundaries precede reuse events and may occur after
                // the final work unit while the importer validates its outputs.
                if self.running.is_empty() {
                    let module = field(event, "module_id");
                    let activity = match field(event, "reason") {
                        "reused" => "Reusing verified assets",
                        "built" => "Checking prepared assets",
                        _ => task_label(module),
                    };
                    self.set_activity(3, activity);
                }
                if !self.planned {
                    let fraction = fraction(event, "done", "total").unwrap_or(0.0);
                    self.progress.percent = self.progress.percent.max(3 + (92.0 * fraction) as u8);
                    self.progress.count = count_line(
                        count(event, "done").unwrap_or(0),
                        count(event, "total").unwrap_or(0),
                        "asset groups",
                    );
                }
            }
            "generation" => match field(event, "reason") {
                "staged" | "published" => self.phase(97, "Checking prepared content"),
                "reused" => self.phase(97, "Checking reusable content"),
                _ => self.phase(95, "Assembling prepared content"),
            },
            "activate" => self.phase(98, "Verifying and activating content"),
            "prune" => self.phase(99, "Finishing setup"),
            _ => return None,
        }
        (prior != self.progress).then(|| self.progress.clone())
    }

    fn unit(&mut self, event: &Value) -> Option<()> {
        let id = field(event, "unit");
        if id.is_empty() {
            return None;
        }
        let state = match field(event, "state") {
            "running" => State::Running,
            "done" => State::Done,
            "reused" => State::Reused,
            "failed" => State::Failed,
            _ => return None,
        };
        self.planned = true;
        let unit = self
            .units
            .entry(id.to_owned())
            .or_insert_with(|| Unit::new(event));
        if matches!(unit.state, State::Done | State::Reused | State::Failed) {
            return None;
        }
        unit.state = state;
        if state == State::Running {
            if !self.running.iter().any(|active| active == id) {
                self.running.push(id.to_owned());
            }
        } else {
            self.running.retain(|active| active != id);
        }
        let activity = if let Some(first) = self.running.first() {
            let activity = self.units[first].activity();
            if self.running.len() > 1 {
                format!("{activity} (+{} more)", self.running.len() - 1)
            } else {
                activity
            }
        } else {
            match state {
                State::Reused => "Reusing verified assets".to_owned(),
                State::Failed => "Checking import results".to_owned(),
                _ => "Checking prepared assets".to_owned(),
            }
        };
        let fraction = fraction(event, "weight_done", "weight_total")
            .or_else(|| fraction(event, "units_done", "units_total"))
            .unwrap_or(0.0);
        self.set_activity(3 + (92.0 * fraction) as u8, &activity);
        self.summarize_units(event);
        self.progress.eta = number(event, "eta_seconds")
            .filter(|seconds| *seconds <= f64::from(u32::MAX))
            .map(|seconds| seconds.round() as u32);
        Some(())
    }

    pub(super) fn ready(mut self) -> Progress {
        self.phase(100, "Game content ready");
        self.progress
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn planned(tracker: &mut Tracker) {
        tracker.update(&json!({
            "phase":"units_planned",
            "units":[
                {"unit":"survey:dm_canyon","kind":"survey","map":"dm_canyon","weight":1},
                {"unit":"trace:br_ghosttown","kind":"trace","map":"br_ghosttown","weight":1},
                {"unit":"audio","kind":"audio","map":null,"weight":1}
            ],
            "weight_total":3
        }));
    }

    #[test]
    fn flat_percentage_updates_activity_and_parallel_work() {
        let mut tracker = Tracker::default();
        planned(&mut tracker);
        let step = |unit: &str, state: &str, done: u32| {
            json!({
                "phase":"unit","unit":unit,"state":state,
                "weight_done":done,"weight_total":1000,
                "units_done":done,"units_total":3,"eta_seconds":42.6
            })
        };
        let first = tracker
            .update(&step("survey:dm_canyon", "running", 0))
            .unwrap();
        assert_eq!(first.percent, 3);
        assert_eq!(first.activity, "Preparing Canyon");
        assert_eq!(first.eta, Some(43));
        let parallel = tracker
            .update(&step("trace:br_ghosttown", "running", 0))
            .unwrap();
        assert_eq!(parallel.percent, first.percent);
        assert_eq!(parallel.activity, "Preparing Canyon (+1 more)");
        let next = tracker
            .update(&step("survey:dm_canyon", "done", 1))
            .unwrap();
        assert_eq!(next.percent, first.percent);
        assert_eq!(next.activity, "Building Ghost Town bot routes");
        assert_eq!(next.count, "1 of 3 steps");
    }

    #[test]
    fn cached_units_count_once_and_eta_clears_when_unknown() {
        let mut tracker = Tracker::default();
        planned(&mut tracker);
        let reused = json!({"phase":"unit","unit":"audio","state":"reused",
            "weight_done":1,"weight_total":3,"units_done":1,"units_total":3,
            "eta_seconds":128.0});
        let progress = tracker.update(&reused).unwrap();
        assert_eq!(progress.reused, 1);
        assert_eq!(progress.groups[0], ("Game files".into(), 1, 1));
        assert_eq!(progress.eta, Some(128));
        assert!(tracker.update(&reused).is_none());
        let next = tracker
            .update(&json!({"phase":"unit","unit":"survey:dm_canyon",
            "state":"running","weight_done":1,"weight_total":3,"units_done":1,
            "units_total":3,"eta_seconds":null}))
            .unwrap();
        assert_eq!(next.reused, 1);
        assert_eq!(next.eta, None);
        assert_eq!(next.percent, progress.percent);
        // Low-level build events cannot regress progress or overwrite an active map.
        assert!(
            tracker
                .update(&json!({"phase":"build","reason":"start","module_id":"maps"}))
                .is_none()
        );
        let finalizing = tracker
            .update(&json!({"phase":"generation","reason":"assemble"}))
            .unwrap();
        assert_eq!(finalizing.percent, 95);
        assert_eq!(finalizing.reused, 1);
        assert_eq!(tracker.ready().percent, 100);
    }

    #[test]
    fn preflight_lead_in_and_count_fallback() {
        let mut tracker = Tracker::default();
        assert_eq!(
            tracker
                .update(&json!({"phase":"snapshot","done":1,"total":1}))
                .unwrap()
                .percent,
            1
        );
        assert_eq!(
            tracker.update(&json!({"phase":"snapshot","done":0,"total":1})),
            None
        );
        assert_eq!(
            tracker
                .update(&json!({"phase":"plan","done":5,"total":5}))
                .unwrap()
                .percent,
            3
        );
        planned(&mut tracker);
        let progress = tracker
            .update(&json!({"phase":"unit","unit":"audio","state":"done",
            "weight_total":0,"units_done":3,"units_total":3}))
            .unwrap();
        assert_eq!(progress.percent, 95);
    }
}
