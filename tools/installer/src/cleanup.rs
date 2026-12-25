mod classes;
mod files;
mod plan;
mod sweep;

use std::collections::BTreeSet;
use std::io;
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};

use crate::process::Cancellation;
use crate::store::{Error, LockedStore};

pub(crate) use files::measure_tree;
pub use files::remove_tree;
pub(crate) use plan::read_selection;
pub use plan::{plan_prune, unit_node_digest};
pub use sweep::execute_prune;

const CLASSES: [Class; 9] = [
    Class::Generations,
    Class::Records,
    Class::Objects,
    Class::Staging,
    Class::Temporary,
    Class::Leases,
    Class::Stamps,
    Class::Reports,
    Class::Units,
];
const LISTED_LIMIT: usize = 100;
const REGISTRATION: &str = "registration.json";
const UNIT_FILE: &str = "unit.json";
const TRASH: &str = "t";
const PRECONDITION: &str = "prune_precondition_failed";
const OUTSIDE: &str = "prune_path_outside_store";
const FAILED: &str = "prune_failed";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Class {
    Generations,
    Records,
    Objects,
    Staging,
    Temporary,
    Leases,
    Stamps,
    Reports,
    Units,
}

impl Class {
    fn name(self) -> &'static str {
        match self {
            Self::Generations => "generations",
            Self::Records => "artifact_records",
            Self::Objects => "objects",
            Self::Staging => "staging",
            Self::Temporary => "temporary_files",
            Self::Leases => "leases",
            Self::Stamps => "stamps",
            Self::Reports => "reports",
            Self::Units => "unit_cache",
        }
    }

    fn fault(self) -> &'static str {
        match self {
            Self::Generations => "prune_after_generation_delete",
            Self::Records => "prune_after_record",
            Self::Objects => "prune_after_object",
            Self::Staging => "prune_after_staging",
            Self::Temporary => "prune_after_temporary",
            Self::Leases => "prune_after_lease",
            Self::Stamps => "prune_after_stamp",
            Self::Reports => "prune_after_report",
            Self::Units => "prune_after_unit_cache",
        }
    }
}

pub struct Request<'a> {
    pub run_id: &'a str,
    pub dry_run: bool,
    pub keep_build_keys: &'a [String],
    pub reserve_report: bool,
    pub cancel: Option<&'a dyn Cancellation>,
    pub verified_active: Option<&'a str>,
}

impl<'a> Request<'a> {
    #[must_use]
    pub fn new(run_id: &'a str) -> Self {
        Self {
            run_id,
            dry_run: false,
            keep_build_keys: &[],
            reserve_report: false,
            cancel: None,
            verified_active: None,
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct Progress {
    pub reason: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub done: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub generation_id: Option<String>,
}

pub type FaultHook<'a> = dyn FnMut(&'static str, &Path) -> io::Result<()> + 'a;

#[derive(Default)]
pub struct Hooks<'a> {
    pub events: Option<&'a mut dyn FnMut(Progress)>,
    pub fault: Option<&'a mut FaultHook<'a>>,
}

#[derive(Debug)]
struct Entry {
    name: String,
    path: PathBuf,
    bytes: u64,
    generation_id: Option<String>,
}

impl Entry {
    fn new(name: String, path: PathBuf, bytes: u64, generation_id: Option<String>) -> Self {
        Self {
            name,
            path,
            bytes,
            generation_id,
        }
    }
}

#[derive(Debug)]
pub struct Plan {
    root: PathBuf,
    run_id: String,
    active: Option<crate::records::selection::Selection>,
    previous_selection: Option<crate::records::selection::Selection>,
    skipped: Option<Value>,
    previous: &'static str,
    removals: [Vec<Entry>; CLASSES.len()],
    kept_generations: Vec<Value>,
    kept_other: Vec<Value>,
    kept_records: usize,
    kept_objects: usize,
    notes: Vec<String>,
    refused_dirs: BTreeSet<&'static str>,
}

impl Plan {
    fn new(root: &Path, run_id: &str) -> Self {
        Self {
            root: root.to_owned(),
            run_id: run_id.to_owned(),
            active: None,
            previous_selection: None,
            skipped: None,
            previous: "absent",
            removals: Default::default(),
            kept_generations: Vec::new(),
            kept_other: Vec::new(),
            kept_records: 0,
            kept_objects: 0,
            notes: Vec::new(),
            refused_dirs: BTreeSet::new(),
        }
    }

    fn items(&self, class: Class) -> &[Entry] {
        &self.removals[class as usize]
    }

    fn push(&mut self, class: Class, entry: Entry) {
        self.removals[class as usize].push(entry);
    }

    #[must_use]
    pub fn total(&self) -> usize {
        CLASSES
            .into_iter()
            .map(|class| {
                self.items(class)
                    .iter()
                    .filter(|entry| !tied(class, entry))
                    .count()
            })
            .sum()
    }

    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.removals.iter().all(Vec::is_empty)
    }
}

#[derive(Clone, Copy, Debug, Default, Serialize)]
struct Count {
    count: usize,
    bytes: u64,
}

#[derive(Debug, Default)]
pub struct Outcome {
    removed: [Count; CLASSES.len()],
    generation_ids: Vec<String>,
    kept: Vec<Value>,
    kept_other: Vec<Value>,
    pub cancelled: bool,
}

impl Outcome {
    fn count(&mut self, class: Class, size: u64) {
        let row = &mut self.removed[class as usize];
        row.count += 1;
        row.bytes = row.bytes.saturating_add(size);
    }
}

#[derive(Debug)]
pub struct PruneResult {
    pub block: Value,
    pub error: Option<Error>,
    pub cancelled: bool,
}

fn tied(class: Class, entry: &Entry) -> bool {
    matches!(class, Class::Leases | Class::Stamps) && entry.generation_id.is_some()
}

fn cancelled() -> Error {
    Error::new(7, "cancelled", "the run was cancelled".into(), json!({}))
}

fn poll(cancel: Option<&dyn Cancellation>) -> Result<(), Error> {
    if cancel.is_some_and(Cancellation::is_cancelled) {
        Err(cancelled())
    } else {
        Ok(())
    }
}

fn io_failure(path: &Path, error: &io::Error) -> Error {
    Error::new(
        6,
        FAILED,
        format!("OSError: {error}"),
        json!({"path": path.to_string_lossy(), "errno": error.raw_os_error()}),
    )
}

fn error_block(error: &Error) -> Value {
    let mut block = json!({"reason": error.reason, "message": error.message});
    for key in ["path", "errno"] {
        if let Some(value) = error.details.get(key).filter(|value| !value.is_null()) {
            block[key] = value.clone();
        }
    }
    block
}

fn empty_counts() -> serde_json::Map<String, Value> {
    CLASSES
        .into_iter()
        .map(|class| (class.name().into(), json!({"count": 0, "bytes": 0})))
        .collect()
}

#[must_use]
pub fn not_run_block(reason: &str, message: &str) -> Value {
    json!({"dry_run": false, "removed": empty_counts(), "generation_ids_removed": [], "skipped": {"reason": reason, "message": message}})
}

#[must_use]
pub fn prune_block(
    plan: &Plan,
    outcome: Option<&Outcome>,
    dry_run: bool,
    error: Option<&Error>,
) -> Value {
    let removed: serde_json::Map<_, _> = CLASSES
        .into_iter()
        .map(|class| {
            let items = plan.items(class);
            let count = match outcome {
                Some(outcome) if !dry_run => outcome.removed[class as usize],
                _ => Count {
                    count: items.len(),
                    bytes: items
                        .iter()
                        .map(|item| item.bytes)
                        .fold(0, u64::saturating_add),
                },
            };
            (class.name().into(), json!(count))
        })
        .collect();
    let mut ids: Vec<_> = match outcome {
        Some(outcome) if !dry_run => outcome.generation_ids.iter().map(String::as_str).collect(),
        _ => plan
            .items(Class::Generations)
            .iter()
            .filter_map(|item| item.generation_id.as_deref())
            .collect(),
    };
    ids.sort_unstable();
    let mut generations: Vec<_> = plan.kept_generations.iter().collect();
    let mut other: Vec<_> = plan.kept_other.iter().collect();
    if let Some(outcome) = outcome {
        generations.extend(&outcome.kept);
        other.extend(&outcome.kept_other);
    }
    generations.sort_by_key(|&entry| entry["dir"].as_str());
    let other_count = other.len();
    generations.truncate(LISTED_LIMIT);
    other.truncate(LISTED_LIMIT);
    let mut report = json!({"dry_run": dry_run, "previous": plan.previous, "removed": removed, "generation_ids_removed": ids, "kept": {"generations": generations, "artifact_records": plan.kept_records, "objects": plan.kept_objects, "other": other, "other_count": other_count}});
    let mut notes = plan.notes.clone();
    if outcome.is_some_and(|outcome| !outcome.kept.is_empty()) {
        notes.push("a generation was retained during cleanup, so the cache was kept".into());
        report["kept"]["artifact_records"] =
            json!(plan.kept_records + plan.items(Class::Records).len());
        report["kept"]["objects"] = json!(plan.kept_objects + plan.items(Class::Objects).len());
    }
    if let Some(skipped) = &plan.skipped {
        report["skipped"] = skipped.clone();
    }
    if let Some(error) = error {
        report["error"] = error_block(error);
        if outcome.is_some() {
            notes.push("the prune stopped at the error; the next prune finishes the job".into());
        }
    }
    if outcome.is_some_and(|outcome| outcome.cancelled) {
        report["cancelled"] = true.into();
        notes.push("the prune was cancelled between two items; what was removed stays removed and the store is valid".into());
    }
    if !notes.is_empty() {
        report["notes"] = json!(notes);
    }
    report
}

pub fn prune_store(
    store: &LockedStore<'_>,
    request: &Request<'_>,
    hooks: &mut Hooks<'_>,
) -> PruneResult {
    let plan = match plan_prune(store, request) {
        Ok(plan) => plan,
        Err(error) => {
            let plan = Plan::new(store.store().root(), request.run_id);
            if error.reason == "cancelled" {
                let mut block = prune_block(&plan, None, request.dry_run, None);
                block["cancelled"] = true.into();
                block["notes"] = json!([
                    "the prune was cancelled while it was reading the store; nothing was removed"
                ]);
                return PruneResult {
                    block,
                    error: None,
                    cancelled: true,
                };
            }
            return PruneResult {
                block: prune_block(&plan, None, request.dry_run, Some(&error)),
                error: Some(error),
                cancelled: false,
            };
        }
    };
    if plan.skipped.is_some() {
        if let Some(emit) = hooks.events.as_deref_mut() {
            emit(Progress {
                reason: "skipped",
                done: None,
                total: None,
                generation_id: None,
            });
        }
        return PruneResult {
            block: prune_block(&plan, None, request.dry_run, None),
            error: None,
            cancelled: false,
        };
    }
    if request.dry_run {
        return PruneResult {
            block: prune_block(&plan, None, true, None),
            error: None,
            cancelled: false,
        };
    }
    let mut outcome = Outcome::default();
    let error = execute_prune(store, &plan, &mut outcome, request.cancel, hooks).err();
    PruneResult {
        block: prune_block(&plan, Some(&outcome), false, error.as_ref()),
        error,
        cancelled: outcome.cancelled,
    }
}
