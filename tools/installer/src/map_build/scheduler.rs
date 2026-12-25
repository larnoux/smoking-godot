use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::panic::{AssertUnwindSafe, catch_unwind, resume_unwind};
use std::sync::mpsc;
use std::thread;

use serde_json::Value;

use crate::map_input::units::{UnitEvents, plan_units};

use super::Failure;

pub(super) const STEPS: [&str; 6] = [
    "survey",
    "collision",
    "play",
    "light_grid",
    "visibility",
    "navigation",
];
const BAKE_PEAK: u64 = 1024 * 1024 * 1024;
const TRACE_PEAK: u64 = 160 * 1024 * 1024;
const CHECK_PEAK: u64 = 512 * 1024 * 1024;
const BAKE_KINDS: [&str; 5] = ["survey", "collision", "play", "light_grid", "visibility"];

pub(super) struct Job<'a> {
    pub id: String,
    pub kind: &'static str,
    pub map: Option<&'a str>,
    pub deps: Vec<String>,
}

impl Job<'_> {
    pub(super) fn step(&self) -> &'static str {
        match self.kind {
            "trace" | "check" | "prune" => "navigation",
            "survey_union" => "survey",
            "collision_end" => "collision",
            "play_end" => "play",
            kind => kind,
        }
    }

    fn rank(&self) -> usize {
        STEPS
            .iter()
            .position(|&step| step == self.step())
            .unwrap_or(STEPS.len())
    }

    fn memory(&self) -> u64 {
        match self.kind {
            "trace" | "prune" => TRACE_PEAK,
            "check" => CHECK_PEAK,
            "survey" | "collision" | "play" | "light_grid" => BAKE_PEAK,
            _ => 0,
        }
    }
}

pub(super) fn jobs(ids: &[String]) -> Vec<Job<'_>> {
    fn push<'a>(
        jobs: &mut Vec<Job<'a>>,
        kind: &'static str,
        map: Option<&'a str>,
        deps: Vec<String>,
    ) {
        jobs.push(Job {
            id: map.map_or_else(|| kind.to_owned(), |id| format!("{kind}:{id}")),
            kind,
            map,
            deps,
        });
    }
    let all = |kind: &str| {
        ids.iter()
            .map(|id| format!("{kind}:{id}"))
            .collect::<Vec<_>>()
    };
    let mut jobs = Vec::new();
    for id in ids {
        push(&mut jobs, "survey", Some(id), Vec::new());
    }
    push(&mut jobs, "survey_union", None, all("survey"));
    for id in ids {
        push(
            &mut jobs,
            "collision",
            Some(id),
            vec!["survey_union".into()],
        );
    }
    push(&mut jobs, "collision_end", None, all("collision"));
    for id in ids {
        push(&mut jobs, "play", Some(id), vec!["collision_end".into()]);
    }
    push(&mut jobs, "play_end", None, all("play"));
    push(&mut jobs, "light_grid", None, vec!["play_end".into()]);
    for id in ids {
        push(&mut jobs, "visibility", Some(id), vec!["light_grid".into()]);
    }
    for id in ids {
        push(&mut jobs, "trace", Some(id), Vec::new());
        push(&mut jobs, "check", Some(id), vec![format!("trace:{id}")]);
        push(&mut jobs, "prune", Some(id), vec![format!("check:{id}")]);
    }
    jobs
}

#[derive(Clone, Copy, Debug)]
pub struct Widths {
    pub slots: usize,
    pub bake: usize,
    pub trace: usize,
    pub check: usize,
    pub memory: Option<u64>,
}

impl Default for Widths {
    fn default() -> Self {
        #[cfg(windows)]
        let available = sg_windows_names::available_memory();
        #[cfg(target_os = "linux")]
        let available = linux_available_memory();
        #[cfg(not(any(windows, target_os = "linux")))]
        let available = None;
        Self::from_limits(
            thread::available_parallelism().map_or(1, usize::from),
            available,
        )
    }
}

#[cfg(target_os = "linux")]
fn linux_available_memory() -> Option<u64> {
    let meminfo = std::fs::read_to_string("/proc/meminfo").ok()?;
    let available = meminfo
        .lines()
        .find_map(|line| line.strip_prefix("MemAvailable:"))?;
    let mut fields = available.split_whitespace();
    let amount = fields.next()?.parse::<u64>().ok()?;
    if fields.next()? != "kB" {
        return None;
    }
    amount.checked_mul(1024)
}

impl Widths {
    fn from_limits(cores: usize, available: Option<u64>) -> Self {
        let slots = cores.max(1);
        let memory = available.map(|free| free.saturating_sub(2 * 1024 * 1024 * 1024));
        let workers = |peak: u64| {
            memory
                .and_then(|n| usize::try_from(n / peak).ok())
                .unwrap_or(slots)
                .clamp(1, slots)
        };
        Self {
            slots,
            bake: workers(BAKE_PEAK),
            check: workers(CHECK_PEAK),
            trace: workers(TRACE_PEAK),
            memory,
        }
    }

    pub(super) fn valid(self) -> bool {
        [self.slots, self.bake, self.trace, self.check]
            .into_iter()
            .all(|width| width > 0)
    }

    fn get(self, kind: &str) -> usize {
        match kind {
            "survey" | "collision" | "play" => self.bake,
            "trace" => self.trace,
            "check" | "prune" => self.check,
            _ => 1,
        }
    }

    fn reserve_memory(self) -> u64 {
        self.memory.map_or(0, |memory| {
            memory.min((self.bake as u64).saturating_mul(BAKE_PEAK))
        })
    }
}

#[derive(Clone, Debug)]
pub struct ScheduleModel {
    pub dependencies: BTreeMap<String, Vec<String>>,
    pub widths: BTreeMap<String, usize>,
    pub budget: usize,
    pub slots: BTreeMap<String, usize>,
    pub memory: Option<u64>,
    pub peaks: BTreeMap<String, u64>,
    pub default_width: usize,
    pub priority: BTreeMap<String, f64>,
    pub reserve_kinds: BTreeSet<String>,
    pub reserve_slots: usize,
    pub reserve_memory: u64,
}

#[must_use]
pub fn execution_model(ids: &[String], widths: Widths) -> ScheduleModel {
    let units = plan_units(ids);
    let events = UnitEvents::new(&units, None, None);
    let jobs = jobs(ids);
    let by_id: BTreeMap<_, _> = jobs.iter().map(|job| (job.id.as_str(), job)).collect();
    let mut dependencies = BTreeMap::new();
    let mut priority = BTreeMap::new();
    for unit in units {
        let deps = by_id.get(unit.unit_id.as_str()).map_or_else(
            || unit.deps.clone(),
            |job| {
                job.deps
                    .iter()
                    .flat_map(|id| {
                        if matches!(id.as_str(), "collision_end" | "play_end") {
                            by_id[id.as_str()].deps.clone()
                        } else {
                            vec![id.clone()]
                        }
                    })
                    .collect()
            },
        );
        let deps = if deps.is_empty() && unit.kind != "stage" {
            vec!["stage".into()]
        } else {
            deps
        };
        if let Some(job) = by_id.get(unit.unit_id.as_str()) {
            let remaining =
                u32::try_from(STEPS.len().saturating_sub(job.rank())).unwrap_or_default();
            let weight = events.weights[&unit.unit_id];
            priority.insert(
                unit.unit_id.clone(),
                100_000.0 * f64::from(remaining) + weight,
            );
        }
        dependencies.insert(unit.unit_id, deps);
    }
    let kinds = [
        "survey",
        "collision",
        "play",
        "light_grid",
        "visibility",
        "trace",
        "check",
        "prune",
    ];
    let peaks = jobs
        .iter()
        .filter(|job| kinds.contains(&job.kind))
        .map(|job| (job.kind.to_owned(), job.memory()))
        .collect();
    ScheduleModel {
        dependencies,
        widths: kinds
            .into_iter()
            .map(|kind| (kind.into(), widths.get(kind)))
            .collect(),
        budget: widths.slots,
        slots: BTreeMap::new(),
        memory: widths.memory,
        peaks,
        default_width: 1,
        priority,
        reserve_kinds: BAKE_KINDS.into_iter().map(str::to_owned).collect(),
        reserve_slots: widths.bake.min(widths.slots),
        reserve_memory: widths.reserve_memory(),
    }
}

#[derive(Debug)]
pub(super) struct Outcome {
    pub facts: Value,
    pub reused: bool,
    pub runs: usize,
    pub seconds: f64,
}

pub(super) type ResultRow = Option<Result<Outcome, Failure>>;

struct Pool<'a> {
    jobs: &'a [Job<'a>],
    widths: Widths,
    positions: HashMap<&'a str, usize>,
    priority: Vec<(usize, f64)>,
    active: Vec<bool>,
    rows: Vec<ResultRow>,
    first_failure: usize,
}

impl<'a> Pool<'a> {
    fn new(jobs: &'a [Job<'a>], widths: Widths, weights: &BTreeMap<String, f64>) -> Self {
        let mut priority: Vec<_> = jobs
            .iter()
            .enumerate()
            .map(|(index, job)| (index, weights.get(&job.id).copied().unwrap_or_default()))
            .collect();
        priority.sort_by(|&(a, wa), &(b, wb)| {
            jobs[a]
                .rank()
                .cmp(&jobs[b].rank())
                .then_with(|| wb.total_cmp(&wa))
                .then(a.cmp(&b))
        });
        Self {
            jobs,
            widths,
            priority,
            positions: jobs
                .iter()
                .enumerate()
                .map(|(index, job)| (job.id.as_str(), index))
                .collect(),
            active: vec![false; jobs.len()],
            rows: (0..jobs.len()).map(|_| None).collect(),
            first_failure: STEPS.len(),
        }
    }

    fn next(&self, running: usize) -> Option<usize> {
        if running >= self.widths.slots {
            return None;
        }
        let mut by_kind = HashMap::new();
        let mut memory = 0_u64;
        let mut nav_running = 0_usize;
        let mut nav_memory = 0_u64;
        for (job, active) in self.jobs.iter().zip(&self.active) {
            if *active {
                *by_kind.entry(job.kind).or_insert(0) += 1;
                memory = memory.saturating_add(job.memory());
                if job.step() == "navigation" {
                    nav_running += 1;
                    nav_memory = nav_memory.saturating_add(job.memory());
                }
            }
        }
        let bake_pending = self
            .jobs
            .iter()
            .zip(&self.rows)
            .any(|(job, result)| job.step() != "navigation" && result.is_none());
        self.priority
            .iter()
            .map(|&(index, _)| index)
            .find(|&index| {
                let job = &self.jobs[index];
                let reserved = bake_pending && job.step() == "navigation";
                let fits_reserve = nav_running < self.widths.slots.saturating_sub(self.widths.bake)
                    && self.widths.memory.is_none_or(|limit| {
                        nav_memory.saturating_add(job.memory())
                            <= limit.saturating_sub(self.widths.reserve_memory())
                    });
                !self.active[index]
                    && self.rows[index].is_none()
                    && job.rank() <= self.first_failure
                    && by_kind.get(job.kind).copied().unwrap_or(0) < self.widths.get(job.kind)
                    && (!reserved || fits_reserve)
                    && (running == 0
                        || self
                            .widths
                            .memory
                            .is_none_or(|limit| memory.saturating_add(job.memory()) <= limit))
                    && job
                        .deps
                        .iter()
                        .all(|id| matches!(self.rows[self.positions[id.as_str()]], Some(Ok(_))))
            })
    }
}

pub(super) fn run(
    jobs: &[Job<'_>],
    widths: Widths,
    weights: &BTreeMap<String, f64>,
    stopped: impl Fn() -> bool,
    work: impl Fn(&Job<'_>) -> Result<Outcome, Failure> + Sync,
    mut event: impl FnMut(&Job<'_>, Option<&Result<Outcome, Failure>>),
) -> Vec<ResultRow> {
    let mut pool = Pool::new(jobs, widths, weights);
    thread::scope(|scope| {
        let (send, receive) = mpsc::channel();
        let mut running = 0;
        loop {
            while !stopped() {
                let Some(index) = pool.next(running) else {
                    break;
                };
                let sender = send.clone();
                let job = &jobs[index];
                let work = &work;
                pool.active[index] = true;
                running += 1;
                event(job, None);
                scope.spawn(move || {
                    let result = catch_unwind(AssertUnwindSafe(|| work(job)));
                    let _ = sender.send((index, result));
                });
            }
            if running == 0 {
                break;
            }
            if let Ok((index, result)) = receive.recv() {
                let result = result.unwrap_or_else(|panic| resume_unwind(panic));
                running -= 1;
                pool.active[index] = false;
                if result.is_err() {
                    pool.first_failure = pool.first_failure.min(jobs[index].rank());
                }
                event(&jobs[index], Some(&result));
                pool.rows[index] = Some(result);
            }
        }
    });
    pool.rows
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    #[test]
    fn widths_leave_the_desktop_reserve_and_never_starve() {
        let low = Widths::from_limits(16, Some(BAKE_PEAK));
        assert_eq!(
            (low.bake, low.check, low.trace, low.memory),
            (1, 1, 1, Some(0))
        );
        let limited = Widths::from_limits(8, Some(4 * BAKE_PEAK));
        assert_eq!(
            (
                limited.bake,
                limited.check,
                limited.trace,
                limited.get("prune")
            ),
            (2, 4, 8, 4)
        );
        assert_eq!(Widths::from_limits(3, None).check, 3);
        let model = execution_model(&["arena_end".into()], limited);
        assert_eq!(model.dependencies["check:arena_end"], ["trace:arena_end"]);
    }

    #[test]
    fn failed_pass_blocks_later_passes_and_collects_peer_failures()
    -> Result<(), Box<dyn std::error::Error>> {
        let ids = ["one".into(), "two".into()];
        let jobs = jobs(&ids);
        let calls = Mutex::new(Vec::new());
        let widths = Widths {
            slots: 2,
            bake: 2,
            trace: 1,
            check: 1,
            memory: None,
        };
        let rows = run(
            &jobs,
            widths,
            &BTreeMap::new(),
            || false,
            |job| {
                if let Ok(mut calls) = calls.lock() {
                    calls.push(job.kind);
                }
                if job.kind == "collision" {
                    return Err(Failure::one("forced"));
                }
                Ok(Outcome {
                    facts: Value::Null,
                    reused: false,
                    runs: 1,
                    seconds: 0.0,
                })
            },
            |_, _| {},
        );
        let calls = calls.into_inner()?;
        assert_eq!(calls.iter().filter(|&&kind| kind == "collision").count(), 2);
        assert!(!calls.contains(&"play"));
        assert!(!calls.contains(&"light_grid"));
        assert_eq!(
            rows.iter()
                .filter(|result| matches!(result, Some(Err(_))))
                .count(),
            2
        );
        Ok(())
    }
}
