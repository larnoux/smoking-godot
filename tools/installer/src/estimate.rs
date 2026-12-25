mod graph;
mod models;
mod stream;

use std::collections::{BTreeMap, BTreeSet};

use serde::Serialize;

pub use graph::{GraphModel, GraphOptions, Reserve, longest_chains};
pub use models::{Model, SequenceModel, SerialModel, Step, StepModel, StepOptions, step_model};
pub use stream::{NodeInput, NodeUnits, Schedule, UnitStream, node_weight, plan_units};

const ALPHA: f64 = 0.3;
const WARMUP_SECONDS: f64 = 60.0;
const MIN_FINISHED: usize = 3;

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct UnitRow {
    pub unit: String,
    pub kind: String,
    pub map: Option<String>,
    pub weight: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Running,
    Done,
    Reused,
    Failed,
}

impl State {
    #[must_use]
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "running" => Some(Self::Running),
            "done" => Some(Self::Done),
            "reused" => Some(Self::Reused),
            "failed" => Some(Self::Failed),
            _ => None,
        }
    }

    #[must_use]
    pub fn is_final(self) -> bool {
        self != Self::Running
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Parameters {
    pub alpha: f64,
    pub warmup_seconds: f64,
    pub min_finished: usize,
}

impl Default for Parameters {
    fn default() -> Self {
        Self {
            alpha: ALPHA,
            warmup_seconds: WARMUP_SECONDS,
            min_finished: MIN_FINISHED,
        }
    }
}

#[derive(Debug)]
struct Unit {
    kind: String,
    expected: f64,
    started: Option<f64>,
    state: Option<State>,
}

#[derive(Debug)]
pub struct Estimator {
    model: Model,
    parameters: Parameters,
    units: BTreeMap<String, Unit>,
    expected_total: f64,
    ratios: BTreeMap<String, f64>,
    done_by_kind: BTreeMap<String, usize>,
    done_total: usize,
    first_seen: Option<f64>,
    open: bool,
}

impl Estimator {
    #[must_use]
    pub fn new(rows: &[UnitRow], model: Model) -> Self {
        Self::with_parameters(rows, model, Parameters::default())
    }

    #[must_use]
    pub fn with_parameters(rows: &[UnitRow], model: Model, parameters: Parameters) -> Self {
        let units: BTreeMap<_, _> = rows
            .iter()
            .map(|row| {
                (
                    row.unit.clone(),
                    Unit {
                        kind: row.kind.clone(),
                        expected: positive(row.weight),
                        started: None,
                        state: None,
                    },
                )
            })
            .collect();
        let expected_total = units.values().map(|unit| unit.expected).sum();
        Self {
            model,
            parameters,
            units,
            expected_total,
            ratios: BTreeMap::new(),
            done_by_kind: BTreeMap::new(),
            done_total: 0,
            first_seen: None,
            open: false,
        }
    }

    #[must_use]
    pub fn ratio(&self, kind: &str) -> f64 {
        self.ratios.get(kind).copied().unwrap_or(1.0)
    }

    #[must_use]
    pub fn state(&self, unit: &str) -> Option<State> {
        self.units.get(unit).and_then(|unit| unit.state)
    }

    pub fn observe(
        &mut self,
        unit_id: &str,
        state: State,
        seconds: Option<f64>,
        now: f64,
    ) -> Option<f64> {
        self.first_seen.get_or_insert(now);
        if let Some(unit) = self.units.get_mut(unit_id)
            && !unit.state.is_some_and(State::is_final)
        {
            unit.state = Some(state);
            if state == State::Running {
                unit.started.get_or_insert(now);
            } else {
                unit.started = None;
                if state == State::Done {
                    self.done_total += 1;
                    *self.done_by_kind.entry(unit.kind.clone()).or_default() += 1;
                    if let Some(seconds) = seconds.filter(|seconds| {
                        seconds.is_finite() && *seconds >= 0.0 && unit.expected > 0.0
                    }) {
                        let measured = seconds / unit.expected;
                        let alpha = self.parameters.alpha;
                        self.ratios
                            .entry(unit.kind.clone())
                            .and_modify(|previous| {
                                *previous = alpha * measured + (1.0 - alpha) * *previous;
                            })
                            .or_insert(measured);
                    }
                }
            }
        }
        self.eta(now)
    }

    #[must_use]
    pub fn remaining(&self, now: f64) -> BTreeMap<String, f64> {
        self.units
            .iter()
            .filter(|(_, unit)| !unit.state.is_some_and(State::is_final))
            .map(|(id, unit)| {
                let elapsed = unit.started.map_or(0.0, |started| now - started);
                let cost = positive(unit.expected * self.ratio(&unit.kind) - elapsed);
                (id.clone(), cost)
            })
            .collect()
    }

    pub fn eta(&mut self, now: f64) -> Option<f64> {
        if !self.gate(now) || self.expected_total <= 0.0 {
            return None;
        }
        let running = self
            .units
            .iter()
            .filter(|(_, unit)| unit.started.is_some())
            .map(|(id, _)| id.clone())
            .collect();
        Some(round(self.model.finish(&self.remaining(now), &running), 1))
    }

    fn gate(&mut self, now: f64) -> bool {
        if self.open {
            return true;
        }
        if self
            .first_seen
            .is_none_or(|first| now - first < self.parameters.warmup_seconds)
        {
            return false;
        }
        let kinds: BTreeSet<_> = self
            .units
            .values()
            .filter(|unit| unit.started.is_some())
            .map(|unit| unit.kind.as_str())
            .collect();
        let finished = if kinds.len() == 1 {
            kinds
                .first()
                .and_then(|kind| self.done_by_kind.get(*kind))
                .copied()
                .unwrap_or_default()
        } else {
            self.done_total
        };
        self.open = finished >= self.parameters.min_finished;
        self.open
    }
}

fn positive(value: f64) -> f64 {
    if value.is_finite() && value > 0.0 {
        value
    } else {
        0.0
    }
}

pub(super) fn round(value: f64, digits: usize) -> f64 {
    format!("{value:.digits$}").parse().unwrap_or(value)
}
