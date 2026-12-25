use std::cmp::{Ordering, Reverse};
use std::collections::{BTreeMap, BTreeSet, BinaryHeap};
use std::io;

use super::models::Time;
use super::{UnitRow, positive};

#[derive(Clone, Debug, Default)]
pub struct Reserve {
    pub kinds: BTreeSet<String>,
    pub slots: usize,
    pub memory: u64,
}

#[derive(Clone, Debug)]
pub struct GraphOptions {
    pub dependencies: BTreeMap<String, Vec<String>>,
    pub widths: BTreeMap<String, usize>,
    pub budget: usize,
    pub slots: BTreeMap<String, usize>,
    pub memory: Option<u64>,
    pub peaks: BTreeMap<String, u64>,
    pub default_width: usize,
    pub priority: Option<BTreeMap<String, f64>>,
    pub reserve: Option<Reserve>,
}

impl Default for GraphOptions {
    fn default() -> Self {
        Self {
            dependencies: BTreeMap::new(),
            widths: BTreeMap::new(),
            budget: 1,
            slots: BTreeMap::new(),
            memory: None,
            peaks: BTreeMap::new(),
            default_width: 1,
            priority: None,
            reserve: None,
        }
    }
}

#[derive(Clone, Copy, Debug, Default)]
struct Resources {
    slots: u128,
    memory: u128,
}

impl Resources {
    fn add(&mut self, other: Self) {
        self.slots += other.slots;
        self.memory += other.memory;
    }

    fn subtract(&mut self, other: Self) {
        self.slots -= other.slots;
        self.memory -= other.memory;
    }
}

#[derive(Clone, Copy, Debug)]
struct Kind {
    width: usize,
    cost: Resources,
    reserved: bool,
}

impl Kind {
    fn new(name: &str, options: &GraphOptions) -> Self {
        Self {
            width: options
                .widths
                .get(name)
                .copied()
                .unwrap_or(options.default_width)
                .max(1),
            cost: Resources {
                slots: options.slots.get(name).copied().unwrap_or(1) as u128,
                memory: u128::from(options.peaks.get(name).copied().unwrap_or_default()),
            },
            reserved: options
                .reserve
                .as_ref()
                .is_some_and(|reserve| reserve.kinds.contains(name)),
        }
    }
}

#[derive(Clone, Debug)]
struct Job {
    id: String,
    kind: usize,
    rank: usize,
}

#[derive(Clone, Debug)]
struct Edges {
    needs: Vec<Vec<usize>>,
    dependents: Vec<Vec<usize>>,
}

impl Edges {
    fn new(ids: &[&str], dependencies: &BTreeMap<String, Vec<String>>) -> Self {
        let positions: BTreeMap<_, _> = ids
            .iter()
            .copied()
            .enumerate()
            .map(|(index, id)| (id, index))
            .collect();
        let mut needs = vec![Vec::new(); ids.len()];
        let mut dependents = vec![Vec::new(); ids.len()];
        for (index, &id) in ids.iter().enumerate() {
            let mut added = BTreeSet::new();
            for need in dependencies.get(id).into_iter().flatten() {
                if let Some(&need) = positions.get(need.as_str())
                    && need != index
                    && added.insert(need)
                {
                    needs[index].push(need);
                    dependents[need].push(index);
                }
            }
        }
        Self { needs, dependents }
    }

    fn chains(&self, weights: &[f64]) -> Vec<f64> {
        let mut chains: Vec<_> = weights.iter().copied().map(positive).collect();
        let mut waiting: Vec<_> = self.dependents.iter().map(Vec::len).collect();
        let mut ready: Vec<_> = waiting
            .iter()
            .enumerate()
            .filter_map(|(index, &waiting)| (waiting == 0).then_some(index))
            .collect();
        while let Some(index) = ready.pop() {
            let tail = self.dependents[index]
                .iter()
                .map(|&dependent| chains[dependent])
                .fold(0.0, f64::max);
            chains[index] += tail;
            for &need in &self.needs[index] {
                waiting[need] -= 1;
                if waiting[need] == 0 {
                    ready.push(need);
                }
            }
        }
        chains
    }
}

#[must_use]
pub fn longest_chains(
    dependencies: &BTreeMap<String, Vec<String>>,
    weights: &BTreeMap<String, f64>,
) -> BTreeMap<String, f64> {
    let ids: Vec<_> = dependencies.keys().map(String::as_str).collect();
    let weights: Vec<_> = ids
        .iter()
        .map(|&id| weights.get(id).copied().unwrap_or_default())
        .collect();
    let chains = Edges::new(&ids, dependencies).chains(&weights);
    ids.into_iter().map(str::to_owned).zip(chains).collect()
}

#[derive(Clone, Debug)]
pub struct GraphModel {
    jobs: Vec<Job>,
    kinds: Vec<Kind>,
    edges: Edges,
    budget: u128,
    memory: Option<u128>,
    reservation: Option<Resources>,
    free_kinds: bool,
}

impl GraphModel {
    pub fn new(rows: &[UnitRow], options: &GraphOptions) -> io::Result<Self> {
        if options.budget == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "the graph budget must be at least one",
            ));
        }
        let mut seen = BTreeSet::new();
        let rows: Vec<_> = rows
            .iter()
            .filter(|row| seen.insert(row.unit.as_str()))
            .collect();
        let ids: Vec<_> = rows.iter().map(|row| row.unit.as_str()).collect();
        let edges = Edges::new(&ids, &options.dependencies);
        let priorities = options.priority.as_ref().map_or_else(
            || edges.chains(&rows.iter().map(|row| row.weight).collect::<Vec<_>>()),
            |priority| {
                ids.iter()
                    .map(|&id| {
                        priority
                            .get(id)
                            .copied()
                            .filter(|value| value.is_finite())
                            .unwrap_or_default()
                    })
                    .collect()
            },
        );
        let mut order: Vec<_> = (0..rows.len()).collect();
        order.sort_by(|&left, &right| {
            priorities[right]
                .partial_cmp(&priorities[left])
                .unwrap_or(Ordering::Equal)
        });
        let mut ranks = vec![0; rows.len()];
        for (rank, index) in order.into_iter().enumerate() {
            ranks[index] = rank;
        }
        let mut kinds = Vec::new();
        let mut positions = BTreeMap::new();
        let jobs = rows
            .into_iter()
            .enumerate()
            .map(|(index, row)| {
                let kind = *positions.entry(row.kind.as_str()).or_insert_with(|| {
                    let index = kinds.len();
                    kinds.push(Kind::new(&row.kind, options));
                    index
                });
                Job {
                    id: row.unit.clone(),
                    kind,
                    rank: ranks[index],
                }
            })
            .collect();
        let free_kinds = kinds.iter().any(|kind| kind.cost.slots == 0);
        let reservation = options.reserve.as_ref().map(|reserve| Resources {
            slots: reserve.slots as u128,
            memory: u128::from(reserve.memory),
        });
        Ok(Self {
            jobs,
            kinds,
            edges,
            budget: options.budget as u128,
            memory: options.memory.map(u128::from),
            reservation,
            free_kinds,
        })
    }

    #[must_use]
    pub fn unit_ids(&self) -> Vec<&str> {
        self.jobs.iter().map(|job| job.id.as_str()).collect()
    }

    #[must_use]
    pub fn finish(&self, remaining: &BTreeMap<String, f64>, running: &BTreeSet<String>) -> f64 {
        Simulation::new(self, remaining, running).finish()
    }
}

struct Simulation<'a> {
    model: &'a GraphModel,
    left: Vec<Option<f64>>,
    already_running: Vec<bool>,
    waiting: Vec<usize>,
    by_kind: Vec<usize>,
    reserved_left: usize,
    used: Resources,
    other: Resources,
    ready: Vec<usize>,
    completions: BinaryHeap<Reverse<(Time, usize, usize)>>,
    sequence: usize,
    now: f64,
}

impl<'a> Simulation<'a> {
    fn new(
        model: &'a GraphModel,
        remaining: &BTreeMap<String, f64>,
        running: &BTreeSet<String>,
    ) -> Self {
        let left: Vec<_> = model
            .jobs
            .iter()
            .map(|job| remaining.get(&job.id).copied().map(positive))
            .collect();
        let already_running: Vec<_> = model
            .jobs
            .iter()
            .map(|job| running.contains(&job.id))
            .collect();
        let waiting: Vec<_> = model
            .edges
            .needs
            .iter()
            .map(|needs| needs.iter().filter(|&&index| left[index].is_some()).count())
            .collect();
        let reserved_left = model
            .jobs
            .iter()
            .zip(&left)
            .filter(|(job, left)| left.is_some() && model.kinds[job.kind].reserved)
            .count();
        Self {
            model,
            left,
            already_running,
            waiting,
            by_kind: vec![0; model.kinds.len()],
            reserved_left,
            used: Resources::default(),
            other: Resources::default(),
            ready: Vec::new(),
            completions: BinaryHeap::new(),
            sequence: 0,
            now: 0.0,
        }
    }

    fn start(&mut self, index: usize) {
        let job = &self.model.jobs[index];
        let kind = self.model.kinds[job.kind];
        self.used.add(kind.cost);
        if !kind.reserved {
            self.other.add(kind.cost);
        }
        self.by_kind[job.kind] += 1;
        self.sequence += 1;
        let end = self.now + self.left[index].unwrap_or_default();
        self.completions
            .push(Reverse((Time(end), self.sequence, index)));
    }

    fn fit(&self, index: usize) -> bool {
        let job = &self.model.jobs[index];
        let kind = self.model.kinds[job.kind];
        if self.by_kind[job.kind] >= kind.width {
            return false;
        }
        if self.completions.is_empty() {
            return true;
        }
        if self.used.slots + kind.cost.slots > self.model.budget
            || self
                .model
                .memory
                .is_some_and(|limit| self.used.memory + kind.cost.memory > limit)
        {
            return false;
        }
        if let Some(reserve) = self
            .model
            .reservation
            .filter(|_| !kind.reserved && self.reserved_left > 0)
        {
            return self
                .model
                .budget
                .checked_sub(reserve.slots)
                .is_some_and(|limit| self.other.slots + kind.cost.slots <= limit)
                && self.model.memory.is_none_or(|limit| {
                    limit
                        .checked_sub(reserve.memory)
                        .is_some_and(|limit| self.other.memory + kind.cost.memory <= limit)
                });
        }
        true
    }

    fn fill(&mut self) {
        let mut next = 0;
        while next < self.ready.len()
            && (self.used.slots < self.model.budget || self.model.free_kinds)
        {
            let index = self.ready[next];
            if self.fit(index) {
                self.ready.remove(next);
                self.start(index);
            } else {
                next += 1;
            }
        }
    }

    fn complete(&mut self, index: usize) {
        let job = &self.model.jobs[index];
        let kind = self.model.kinds[job.kind];
        self.used.subtract(kind.cost);
        if kind.reserved {
            self.reserved_left -= 1;
        } else {
            self.other.subtract(kind.cost);
        }
        self.by_kind[job.kind] -= 1;
        let ranks = &self.model.jobs;
        for &later in &self.model.edges.dependents[index] {
            if self.left[later].is_none() {
                continue;
            }
            self.waiting[later] -= 1;
            if self.waiting[later] == 0 && !self.already_running[later] {
                let position = self
                    .ready
                    .partition_point(|&index| ranks[index].rank <= ranks[later].rank);
                self.ready.insert(position, later);
            }
        }
    }

    fn finish(mut self) -> f64 {
        for index in 0..self.left.len() {
            if self.left[index].is_some() {
                if self.already_running[index] {
                    self.start(index);
                } else if self.waiting[index] == 0 {
                    self.ready.push(index);
                }
            }
        }
        self.ready
            .sort_unstable_by_key(|&index| self.model.jobs[index].rank);
        self.fill();
        while let Some(Reverse((Time(time), _, index))) = self.completions.pop() {
            self.now = time;
            self.complete(index);
            if self
                .completions
                .peek()
                .is_none_or(|&Reverse((Time(next), _, _))| next > time)
            {
                self.fill();
            }
        }
        self.now
    }
}
