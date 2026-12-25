use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::sync::{Mutex, MutexGuard};
use std::time::Instant;

use serde_json::{Value, json};

use crate::cli::Events;

use super::{
    Estimator, GraphModel, GraphOptions, Model, SequenceModel, SerialModel, State, StepOptions,
    UnitRow, positive, round, step_model,
};

#[derive(Clone, Debug, Default)]
pub enum Schedule {
    #[default]
    Serial,
    Steps(StepOptions),
    Graph(GraphOptions),
}

#[derive(Clone, Debug)]
pub struct NodeInput {
    pub module_id: String,
    pub node_id: String,
    pub weight: Option<f64>,
    pub units: Option<Vec<UnitRow>>,
    pub schedule: Schedule,
}

impl NodeInput {
    #[must_use]
    pub fn new(module_id: impl Into<String>, node_id: impl Into<String>) -> Self {
        Self {
            module_id: module_id.into(),
            node_id: node_id.into(),
            weight: None,
            units: None,
            schedule: Schedule::Serial,
        }
    }
}

#[derive(Clone, Debug)]
pub struct NodeUnits {
    pub reference: String,
    pub module_id: String,
    pub rows: Vec<UnitRow>,
    pub rename: BTreeMap<String, String>,
    pub own: bool,
    pub model: Model,
}

#[must_use]
pub fn node_weight(module_id: &str) -> f64 {
    round(
        positive(crate::map_input::units::unit_weight(module_id, None, None)),
        3,
    )
}

#[must_use]
pub fn plan_units(inputs: Vec<NodeInput>) -> Vec<NodeUnits> {
    let mut per_module = BTreeMap::new();
    for input in &inputs {
        *per_module.entry(input.module_id.clone()).or_insert(0usize) += 1;
    }
    let mut taken = BTreeSet::new();
    let mut output = Vec::with_capacity(inputs.len());
    for NodeInput {
        module_id,
        node_id,
        weight,
        units,
        schedule,
    } in inputs
    {
        let reference = format!("{module_id}/{node_id}");
        let own = units.is_some();
        let mut rename = BTreeMap::new();
        let rows = if let Some(units) = units {
            units
                .into_iter()
                .map(|mut row| {
                    let unique =
                        unique_id(&row.unit, &format!("{reference}:{}", row.unit), &mut taken);
                    rename.insert(std::mem::replace(&mut row.unit, unique.clone()), unique);
                    row.weight = round(positive(row.weight), 3);
                    row
                })
                .collect()
        } else {
            let fallback = format!("{module_id}:{node_id}");
            let preferred = if per_module[&module_id] == 1 {
                &module_id
            } else {
                &fallback
            };
            let id = unique_id(preferred, &fallback, &mut taken);
            vec![UnitRow {
                unit: id,
                kind: module_id.clone(),
                map: None,
                weight: weight.map_or_else(
                    || node_weight(&module_id),
                    |weight| round(positive(weight), 3),
                ),
            }]
        };
        let model = if own {
            execution_model(schedule, &rows, &rename)
        } else {
            serial(&rows)
        };
        output.push(NodeUnits {
            reference,
            module_id,
            rows,
            rename,
            own,
            model,
        });
    }
    output
}

fn unique_id(preferred: &str, fallback: &str, taken: &mut BTreeSet<String>) -> String {
    if taken.insert(preferred.into()) {
        return preferred.into();
    }
    if taken.insert(fallback.into()) {
        return fallback.into();
    }
    let mut suffix = 2;
    loop {
        let candidate = format!("{fallback}:{suffix}");
        if taken.insert(candidate.clone()) {
            return candidate;
        }
        suffix += 1;
    }
}

fn serial(rows: &[UnitRow]) -> Model {
    Model::Serial(SerialModel::new(
        rows.iter().map(|row| row.unit.clone()).collect(),
    ))
}

fn execution_model(
    schedule: Schedule,
    rows: &[UnitRow],
    rename: &BTreeMap<String, String>,
) -> Model {
    match schedule {
        Schedule::Serial => serial(rows),
        Schedule::Steps(options) => Model::Steps(step_model(rows, &options)),
        Schedule::Graph(mut options) => {
            options.dependencies = options
                .dependencies
                .iter()
                .filter_map(|(id, dependencies)| {
                    Some((
                        rename.get(id)?.clone(),
                        dependencies
                            .iter()
                            .filter_map(|dependency| rename.get(dependency).cloned())
                            .collect(),
                    ))
                })
                .collect();
            if let Some(priority) = &mut options.priority {
                *priority = priority
                    .iter()
                    .filter_map(|(id, &rank)| Some((rename.get(id)?.clone(), rank)))
                    .collect();
            }
            GraphModel::new(rows, &options).map_or_else(|_| serial(rows), Model::Graph)
        }
    }
}

struct StreamState {
    units_done: usize,
    weight_done: f64,
    estimator: Estimator,
    planned: bool,
}

pub struct UnitStream<'a> {
    events: Option<&'a dyn Events>,
    clock: Box<dyn Fn() -> f64 + Send + Sync + 'a>,
    nodes: Vec<NodeUnits>,
    by_node: BTreeMap<String, usize>,
    rows: BTreeMap<String, (usize, usize)>,
    weight_total: f64,
    state: Mutex<StreamState>,
}

impl<'a> UnitStream<'a> {
    #[must_use]
    pub fn new(events: Option<&'a dyn Events>, nodes: Vec<NodeUnits>) -> Self {
        let start = Instant::now();
        Self::with_clock(events, nodes, move || start.elapsed().as_secs_f64())
    }

    #[must_use]
    pub fn with_clock(
        events: Option<&'a dyn Events>,
        nodes: Vec<NodeUnits>,
        clock: impl Fn() -> f64 + Send + Sync + 'a,
    ) -> Self {
        let by_node = nodes
            .iter()
            .enumerate()
            .map(|(index, node)| (node.reference.clone(), index))
            .collect();
        let rows = nodes
            .iter()
            .enumerate()
            .flat_map(|(node, units)| {
                units
                    .rows
                    .iter()
                    .enumerate()
                    .map(move |(row, unit)| (unit.unit.clone(), (node, row)))
            })
            .collect();
        let all: Vec<_> = nodes
            .iter()
            .flat_map(|node| node.rows.iter().cloned())
            .collect();
        let weight_total = round(all.iter().map(|row| row.weight).sum(), 3);
        let model = Model::Sequence(SequenceModel::new(
            nodes.iter().map(|node| node.model.clone()).collect(),
        ));
        let estimator = Estimator::new(&all, model);
        let state = Mutex::new(StreamState {
            units_done: 0,
            weight_done: 0.0,
            estimator,
            planned: false,
        });
        Self {
            events,
            clock: Box::new(clock),
            nodes,
            by_node,
            rows,
            weight_total,
            state,
        }
    }

    fn lock(&self) -> io::Result<MutexGuard<'_, StreamState>> {
        self.state
            .lock()
            .map_err(|_| io::Error::other("unit event stream is poisoned"))
    }

    pub fn planned(&self) -> io::Result<()> {
        let mut state = self.lock()?;
        if !state.planned {
            let rows: Vec<_> = self.nodes.iter().flat_map(|node| &node.rows).collect();
            self.send(
                "units_planned",
                json!({"units": rows, "weight_total": self.weight_total}),
            )?;
            state.planned = true;
        }
        Ok(())
    }

    pub fn state(&self, unit: &str, next: State, seconds: Option<f64>) -> io::Result<()> {
        let Some(&(node, index)) = self.rows.get(unit) else {
            return Ok(());
        };
        let node = &self.nodes[node];
        let row = &node.rows[index];
        let mut running = self.lock()?;
        let previous = running.estimator.state(unit);
        if previous.is_some_and(State::is_final) || previous == Some(next) {
            return Ok(());
        }
        if matches!(next, State::Done | State::Reused) {
            running.units_done += 1;
            running.weight_done = round(running.weight_done + row.weight, 3);
        }
        let seconds = seconds
            .filter(|seconds| matches!(next, State::Done | State::Failed) && seconds.is_finite())
            .map(|seconds| round(seconds, 3));
        let eta = running
            .estimator
            .observe(unit, next, seconds, (self.clock)());
        let mut fields = json!({"unit": unit, "kind": row.kind, "map": row.map, "state": next,
            "units_done": running.units_done, "units_total": self.rows.len(), "weight_done": running.weight_done,
            "weight_total": self.weight_total, "eta_seconds": eta, "module_id": node.module_id, "node": node.reference});
        if let Some(seconds) = seconds {
            fields["seconds"] = json!(seconds);
        }
        self.send("unit", fields)
    }

    pub fn node_state(
        &self,
        reference: &str,
        state: State,
        seconds: Option<f64>,
    ) -> io::Result<()> {
        if let Some(&index) = self.by_node.get(reference) {
            for row in &self.nodes[index].rows {
                self.state(&row.unit, state, seconds)?;
            }
        }
        Ok(())
    }

    pub fn unfinished(&self, reference: &str) -> io::Result<Vec<String>> {
        let state = self.lock()?;
        Ok(self
            .by_node
            .get(reference)
            .into_iter()
            .flat_map(|&index| &self.nodes[index].rows)
            .filter(|row| {
                !state
                    .estimator
                    .state(&row.unit)
                    .is_some_and(State::is_final)
            })
            .map(|row| row.unit.clone())
            .collect())
    }

    pub fn node_event(&self, reference: &str, event: &Value) -> io::Result<()> {
        if event["phase"] != "unit" {
            return Ok(());
        }
        let Some(raw) = event["unit"].as_str() else {
            return Ok(());
        };
        let Some(state) = event["state"].as_str().and_then(State::from_name) else {
            return Ok(());
        };
        let Some(&node) = self.by_node.get(reference) else {
            return Ok(());
        };
        let id = self.nodes[node].rename.get(raw).map_or(raw, String::as_str);
        if self.rows.get(id).is_some_and(|&(owner, _)| owner == node) {
            self.state(id, state, event["seconds"].as_f64())?;
        }
        Ok(())
    }

    fn send(&self, phase: &str, fields: Value) -> io::Result<()> {
        self.events
            .map_or(Ok(()), |events| events.emit(phase, fields))
    }
}
