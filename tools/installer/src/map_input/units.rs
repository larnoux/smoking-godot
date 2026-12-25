use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use std::sync::{Mutex, OnceLock, PoisonError};

use serde::Serialize;
use serde_json::{Value, json};

use super::staging::sorted_json_digest;

pub const SURVEY_UNION: &str = "survey_union";
pub const SET_WIDE_TAIL: [&str; 5] = ["pack", "verify", "spawn_survey", "record", "load"];
const RAW_COSTS: &str = include_str!("../../../content_importer/modules/maps/costs.json");
const UNIT_KEY_SCHEMA: &str = "sg.maps.unit_key/1";
const TOOL_VERSION: &str = "1";

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Unit {
    pub unit_id: String,
    pub kind: &'static str,
    pub map_id: Option<String>,
    pub deps: Vec<String>,
}

#[must_use]
pub fn plan_units<S: AsRef<str>>(map_ids: &[S]) -> Vec<Unit> {
    let mut seen = HashSet::new();
    let ids: Vec<_> = map_ids
        .iter()
        .map(AsRef::as_ref)
        .filter(|&id| seen.insert(id))
        .collect();
    let mut units = vec![set_wide("stage", "stage", Vec::new())];
    add_maps(&mut units, "survey", &ids, |_| "stage".to_owned());
    units.push(set_wide(
        SURVEY_UNION,
        "survey",
        ids.iter().map(|id| format!("survey:{id}")).collect(),
    ));
    for kind in ["collision", "play"] {
        add_maps(&mut units, kind, &ids, |_| SURVEY_UNION.to_owned());
    }
    units.push(set_wide(
        "light_grid",
        "light_grid",
        vec!["stage".to_owned()],
    ));
    for kind in ["visibility", "trace"] {
        add_maps(&mut units, kind, &ids, |_| "stage".to_owned());
    }
    add_maps(&mut units, "check", &ids, |id| format!("trace:{id}"));
    add_maps(&mut units, "prune", &ids, |id| format!("check:{id}"));
    let mut deps = units.iter().map(|unit| unit.unit_id.clone()).collect();
    for kind in SET_WIDE_TAIL {
        units.push(set_wide(kind, kind, deps));
        deps = vec![kind.to_owned()];
    }
    units
}

fn set_wide(id: &str, kind: &'static str, deps: Vec<String>) -> Unit {
    Unit {
        unit_id: id.to_owned(),
        kind,
        map_id: None,
        deps,
    }
}

fn add_maps(
    units: &mut Vec<Unit>,
    kind: &'static str,
    maps: &[&str],
    dependency: impl Fn(&str) -> String,
) {
    units.extend(maps.iter().map(|&map| Unit {
        unit_id: format!("{kind}:{map}"),
        kind,
        map_id: Some(map.to_owned()),
        deps: vec![dependency(map)],
    }));
}

#[must_use]
pub fn load_costs(path: Option<&Path>) -> Value {
    path.map_or_else(
        || bundled_costs().clone(),
        |path| {
            std::fs::read(path)
                .ok()
                .and_then(|bytes| serde_json::from_slice(&bytes).ok())
                .map_or_else(|| json!({}), costs_document)
        },
    )
}

fn bundled_costs() -> &'static Value {
    static COSTS: OnceLock<Value> = OnceLock::new();
    COSTS.get_or_init(|| serde_json::from_str(RAW_COSTS).map_or_else(|_| json!({}), costs_document))
}

fn costs_document(mut document: Value) -> Value {
    match document.get_mut("units") {
        Some(units) if units.is_object() => units.take(),
        _ => json!({}),
    }
}

#[must_use]
pub fn unit_weight(kind: &str, map_id: Option<&str>, costs: Option<&Value>) -> f64 {
    let table = match costs {
        Some(costs) => costs,
        None => bundled_costs(),
    };
    let Some(rows) = table[kind].as_object() else {
        return 0.0;
    };
    if let Some(row) = map_id
        .and_then(|map| rows.get(map))
        .or_else(|| rows.get("*"))
    {
        return seconds(row).unwrap_or(0.0);
    }
    let values = rows.values().map(seconds).collect::<Option<Vec<_>>>();
    let Some(values) = values.filter(|values| !values.is_empty()) else {
        return 0.0;
    };
    let Ok(count) = u32::try_from(values.len()) else {
        return 0.0;
    };
    python_sum(values) / f64::from(count)
}

fn seconds(row: &Value) -> Option<f64> {
    match row.get("seconds")? {
        Value::String(text) => text.trim().parse().ok(),
        Value::Bool(value) => Some(f64::from(u8::from(*value))),
        value => value.as_f64(),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum UnitState {
    Running,
    Done,
    Reused,
    Failed,
}

impl UnitState {
    fn name(self) -> &'static str {
        match self {
            Self::Running => "running",
            Self::Done => "done",
            Self::Reused => "reused",
            Self::Failed => "failed",
        }
    }

    fn is_final(self) -> bool {
        self != Self::Running
    }
}

#[derive(Default)]
struct Progress {
    states: HashMap<String, UnitState>,
    units_done: usize,
    weight_done: f64,
}

pub struct UnitEvents<'a> {
    pub units: Vec<Unit>,
    pub weights: BTreeMap<String, f64>,
    pub weight_total: f64,
    progress: Mutex<Progress>,
    sink: Option<&'a (dyn Fn(Value) + Sync)>,
}

impl<'a> UnitEvents<'a> {
    #[must_use]
    pub fn new(
        units: &[Unit],
        costs: Option<&Value>,
        sink: Option<&'a (dyn Fn(Value) + Sync)>,
    ) -> Self {
        let costs = match costs {
            Some(costs) => costs,
            None => bundled_costs(),
        };
        let mut positions = HashMap::new();
        let mut ordered: Vec<Unit> = Vec::new();
        for unit in units {
            if let Some(&index) = positions.get(&unit.unit_id) {
                ordered[index] = unit.clone();
            } else {
                positions.insert(unit.unit_id.clone(), ordered.len());
                ordered.push(unit.clone());
            }
        }
        let weights: BTreeMap<_, _> = ordered
            .iter()
            .map(|unit| {
                let kind = if unit.map_id.is_none() && costs.get(&unit.unit_id).is_some() {
                    unit.unit_id.as_str()
                } else {
                    unit.kind
                };
                (
                    unit.unit_id.clone(),
                    round_seconds(unit_weight(kind, unit.map_id.as_deref(), Some(costs))),
                )
            })
            .collect();
        let weight_total = round_seconds(python_sum(
            ordered.iter().map(|unit| weights[&unit.unit_id]),
        ));
        Self {
            units: ordered,
            weights,
            weight_total,
            progress: Mutex::default(),
            sink,
        }
    }

    pub fn planned(&self) {
        let _progress = self.progress.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(sink) = self.sink {
            let units: Vec<_> = self.units.iter().map(|unit| json!({
                "unit": unit.unit_id, "kind": unit.kind, "map": unit.map_id, "weight": self.weights[&unit.unit_id],
            })).collect();
            sink(
                json!({"phase": "units_planned", "units": units, "weight_total": self.weight_total}),
            );
        }
    }

    pub fn running(&self, id: &str) {
        self.update(id, UnitState::Running, None);
    }

    pub fn done(&self, id: &str, seconds: Option<f64>) {
        self.update(id, UnitState::Done, seconds);
    }

    pub fn failed(&self, id: &str, seconds: Option<f64>) {
        self.update(id, UnitState::Failed, seconds);
    }

    pub fn reused(&self, id: &str) {
        self.update(id, UnitState::Reused, None);
    }

    fn update(&self, id: &str, state: UnitState, seconds: Option<f64>) {
        let Some(unit) = self.units.iter().find(|unit| unit.unit_id == id) else {
            return;
        };
        let mut progress = self.progress.lock().unwrap_or_else(PoisonError::into_inner);
        if progress
            .states
            .get(id)
            .is_some_and(|&previous| previous.is_final() || previous == state)
        {
            return;
        }
        progress.states.insert(id.to_owned(), state);
        if matches!(state, UnitState::Done | UnitState::Reused) {
            progress.units_done += 1;
            progress.weight_done = round_seconds(progress.weight_done + self.weights[id]);
        }
        if let Some(sink) = self.sink {
            let mut event = json!({"phase": "unit", "unit": id, "kind": unit.kind, "map": unit.map_id, "state": state.name()});
            if matches!(state, UnitState::Done | UnitState::Failed) {
                event["seconds"] = json!(round_seconds(seconds.unwrap_or(0.0)));
            }
            event["units_done"] = json!(progress.units_done);
            event["units_total"] = json!(self.units.len());
            event["weight_done"] = json!(progress.weight_done);
            event["weight_total"] = json!(self.weight_total);
            event["eta_seconds"] = Value::Null;
            sink(event);
        }
    }
}

pub fn default_unit_node<S: AsRef<str>>(
    map_ids: &[S],
    kit_identity: &str,
    template_sha256: &str,
) -> Result<Value, serde_json::Error> {
    let mut ids: Vec<_> = map_ids.iter().map(AsRef::as_ref).collect();
    ids.sort_unstable();
    let options_sha256 = sorted_json_digest(json!({
        "maps": ids, "kit_identity": kit_identity, "template_sha256": template_sha256,
    }))?;
    Ok(json!({"module_id": "maps", "node_id": "set", "options_sha256": options_sha256}))
}

pub fn unit_key(
    identity: &Value,
    unit: &str,
    step: &str,
    profile: &str,
    inputs: &Value,
    deps: &BTreeMap<String, String>,
) -> Result<String, serde_json::Error> {
    sorted_json_digest(json!({
        "schema": UNIT_KEY_SCHEMA, "tool": TOOL_VERSION, "identity": identity, "unit": unit, "step": step,
        "profile": profile, "inputs": inputs, "deps": deps,
    }))
}

fn round_seconds(value: f64) -> f64 {
    format!("{value:.3}").parse().unwrap_or(value)
}

fn python_sum(values: impl IntoIterator<Item = f64>) -> f64 {
    let (mut total, mut residual) = (0.0f64, 0.0);
    for value in values {
        let next = total + value;
        residual += if total.abs() >= value.abs() {
            (total - next) + value
        } else {
            (value - next) + total
        };
        total = next;
    }
    if residual != 0.0 && residual.is_finite() {
        total + residual
    } else {
        total
    }
}
