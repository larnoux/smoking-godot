use std::cmp::{Ordering, Reverse};
use std::collections::{BTreeMap, BTreeSet, BinaryHeap};
use std::io;

use super::{GraphModel, UnitRow, positive};

#[derive(Clone, Debug)]
pub enum Model {
    Serial(SerialModel),
    Sequence(SequenceModel),
    Steps(StepModel),
    Graph(GraphModel),
}

impl Model {
    #[must_use]
    pub fn unit_ids(&self) -> Vec<&str> {
        match self {
            Self::Serial(model) => model.unit_ids(),
            Self::Sequence(model) => model.unit_ids(),
            Self::Steps(model) => model.unit_ids(),
            Self::Graph(model) => model.unit_ids(),
        }
    }

    #[must_use]
    pub fn finish(&self, remaining: &BTreeMap<String, f64>, running: &BTreeSet<String>) -> f64 {
        match self {
            Self::Serial(model) => model.finish(remaining),
            Self::Sequence(model) => model.finish(remaining, running),
            Self::Steps(model) => model.finish(remaining, running),
            Self::Graph(model) => model.finish(remaining, running),
        }
    }
}

#[derive(Clone, Debug)]
pub struct SerialModel {
    ids: Vec<String>,
}

impl SerialModel {
    #[must_use]
    pub fn new(ids: Vec<String>) -> Self {
        Self { ids }
    }

    #[must_use]
    pub fn unit_ids(&self) -> Vec<&str> {
        self.ids.iter().map(String::as_str).collect()
    }

    #[must_use]
    pub fn finish(&self, remaining: &BTreeMap<String, f64>) -> f64 {
        self.ids.iter().filter_map(|id| remaining.get(id)).sum()
    }
}

#[derive(Clone, Debug)]
pub struct SequenceModel {
    parts: Vec<Model>,
}

impl SequenceModel {
    #[must_use]
    pub fn new(parts: Vec<Model>) -> Self {
        Self { parts }
    }

    #[must_use]
    pub fn unit_ids(&self) -> Vec<&str> {
        self.parts.iter().flat_map(Model::unit_ids).collect()
    }

    #[must_use]
    pub fn finish(&self, remaining: &BTreeMap<String, f64>, running: &BTreeSet<String>) -> f64 {
        self.parts
            .iter()
            .map(|part| part.finish(remaining, running))
            .sum()
    }
}

#[derive(Clone, Debug)]
pub struct Step {
    pub jobs: Vec<Vec<String>>,
    pub width: usize,
}

#[derive(Clone, Debug)]
pub struct StepModel {
    steps: Vec<Step>,
}

#[derive(Clone, Debug, Default)]
pub struct StepOptions {
    pub widths: BTreeMap<String, usize>,
    pub chains: BTreeMap<String, String>,
}

impl StepModel {
    pub fn new(steps: Vec<Step>) -> io::Result<Self> {
        if steps.iter().any(|step| step.width == 0) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "a step's width must be at least one",
            ));
        }
        Ok(Self { steps })
    }

    #[must_use]
    pub fn unit_ids(&self) -> Vec<&str> {
        self.steps
            .iter()
            .flat_map(|step| step.jobs.iter().flatten())
            .map(String::as_str)
            .collect()
    }

    #[must_use]
    pub fn finish(&self, remaining: &BTreeMap<String, f64>, running: &BTreeSet<String>) -> f64 {
        self.steps
            .iter()
            .map(|step| step_finish(step, remaining, running))
            .sum()
    }
}

fn step_finish(step: &Step, remaining: &BTreeMap<String, f64>, running: &BTreeSet<String>) -> f64 {
    let mut started = Vec::new();
    let mut waiting = Vec::new();
    for job in &step.jobs {
        let mut cost = 0.0;
        let mut active = false;
        let mut exists = false;
        for id in job {
            if let Some(&left) = remaining.get(id) {
                exists = true;
                cost += positive(left);
                active |= running.contains(id);
            }
        }
        if active {
            started.push(Reverse(Time(cost)));
        } else if exists {
            waiting.push(cost);
        }
    }
    let free = step.width.saturating_sub(started.len()).min(waiting.len());
    started.resize(started.len() + free, Reverse(Time(0.0)));
    let mut slots = BinaryHeap::from(started);
    for cost in waiting {
        let slot = slots.pop().map_or(0.0, |Reverse(Time(seconds))| seconds);
        slots.push(Reverse(Time(slot + cost)));
    }
    slots
        .into_iter()
        .map(|Reverse(Time(seconds))| seconds)
        .fold(0.0, f64::max)
}

#[must_use]
pub fn step_model(units: &[UnitRow], options: &StepOptions) -> StepModel {
    let mut steps: Vec<Step> = Vec::new();
    let mut by_kind = BTreeMap::new();
    let mut by_map = BTreeMap::<(&str, Option<&str>), (usize, usize)>::new();
    for row in units {
        let map = row.map.as_deref();
        if let Some(&(step, job)) = options
            .chains
            .get(&row.kind)
            .and_then(|kind| by_map.get(&(kind.as_str(), map)))
        {
            steps[step].jobs[job].push(row.unit.clone());
            continue;
        }
        let step = *by_kind.entry(row.kind.as_str()).or_insert_with(|| {
            let step = steps.len();
            let width = options.widths.get(&row.kind).copied().unwrap_or(1).max(1);
            steps.push(Step {
                jobs: Vec::new(),
                width,
            });
            step
        });
        let jobs = &mut steps[step].jobs;
        by_map.insert((row.kind.as_str(), map), (step, jobs.len()));
        jobs.push(vec![row.unit.clone()]);
    }
    StepModel { steps }
}

#[derive(Clone, Copy, Debug)]
pub(super) struct Time(pub(super) f64);

impl Ord for Time {
    fn cmp(&self, other: &Self) -> Ordering {
        self.0.total_cmp(&other.0)
    }
}

impl PartialOrd for Time {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl PartialEq for Time {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other) == Ordering::Equal
    }
}

impl Eq for Time {}
