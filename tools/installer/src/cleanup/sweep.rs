use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use serde_json::json;

use crate::process::Cancellation;
use crate::records::selection;
use crate::store::{Error, LockedStore, Store};

use super::files::{self, Directory, Lease};
use super::plan::read_selection;
use super::{
    CLASSES, Class, Entry, Hooks, Outcome, PRECONDITION, Plan, Progress, TRASH, UNIT_FILE,
    io_failure, poll, tied,
};

const PROGRESS_EVERY: usize = 25;

pub fn execute_prune(
    locked: &LockedStore<'_>,
    plan: &Plan,
    outcome: &mut Outcome,
    cancel: Option<&dyn Cancellation>,
    hooks: &mut Hooks<'_>,
) -> Result<(), Error> {
    let store = locked.store();
    if store.root() != plan.root {
        return Err(files::outside(&plan.root));
    }
    if plan.skipped.is_some() {
        return Ok(());
    }
    let mut sweep = Sweep {
        store,
        outcome,
        hooks,
        cancel,
        total: plan.total(),
        done: 0,
        since: 0,
    };
    if sweep.stop_if_cancelled() {
        sweep.emit("start", None);
        sweep.emit("cancelled", None);
        return Ok(());
    }
    for (slot, expected) in [
        (selection::Slot::Active, &plan.active),
        (selection::Slot::Previous, &plan.previous_selection),
    ] {
        let current = read_selection(store, slot);
        if matches!(current,Err(ref error) if error.reason == "selection_corrupt" && slot == selection::Slot::Previous && plan.previous == "corrupt")
        {
            continue;
        }
        if &current? != expected {
            return Err(Error::new(
                5,
                PRECONDITION,
                "selection changed after planning; nothing was removed".into(),
                json!({"path": store.selection_path(slot).to_string_lossy()}),
            ));
        }
    }
    sweep.emit("start", None);
    let run_dir = store.staging_dir().join(&plan.run_id);
    let run_dir_existed = files::present(&run_dir);
    let trash = run_dir.join(TRASH);
    if files::present(&trash) {
        return Err(Error::new(
            5,
            PRECONDITION,
            "prune destination already exists".into(),
            json!({"path":trash}),
        ));
    }
    let result = sweep.perform(plan, &trash);
    cleanup_trash(store, &run_dir, &trash, run_dir_existed);
    match result {
        Err(error) if error.reason == "cancelled" => sweep.outcome.cancelled = true,
        Err(error) => return Err(error),
        Ok(()) => {}
    }
    sweep.emit(
        if sweep.outcome.cancelled {
            "cancelled"
        } else {
            "done"
        },
        None,
    );
    Ok(())
}

struct Sweep<'a, 'hooks> {
    store: &'a Store,
    outcome: &'a mut Outcome,
    hooks: &'a mut Hooks<'hooks>,
    cancel: Option<&'a dyn Cancellation>,
    total: usize,
    done: usize,
    since: usize,
}

impl Sweep<'_, '_> {
    fn perform(&mut self, plan: &Plan, trash: &Path) -> Result<(), Error> {
        for class in CLASSES {
            for (number, item) in plan.items(class).iter().enumerate() {
                poll(self.cancel)?;
                if !self.outcome.kept.is_empty()
                    && matches!(class, Class::Records | Class::Objects | Class::Units)
                {
                    self.item(class, None);
                    continue;
                }
                if tied(class, item) {
                    continue;
                }
                match class {
                    Class::Generations => self.generation(item, &trash.join(number.to_string()))?,
                    Class::Staging | Class::Units => self.tree(class, item)?,
                    Class::Leases => self.orphan_lease(item)?,
                    _ => self.file(class, item)?,
                }
            }
            self.since = 0;
            self.emit(class.name(), None);
        }
        Ok(())
    }

    fn stop_if_cancelled(&mut self) -> bool {
        self.outcome.cancelled = self.cancel.is_some_and(Cancellation::is_cancelled);
        self.outcome.cancelled
    }

    fn emit(&mut self, reason: &'static str, generation_id: Option<&str>) {
        if self.total != 0
            && let Some(emit) = self.hooks.events.as_deref_mut()
        {
            emit(Progress {
                reason,
                done: Some(self.done),
                total: Some(self.total),
                generation_id: generation_id.map(str::to_owned),
            });
        }
    }

    fn item(&mut self, class: Class, generation_id: Option<&str>) {
        self.done += 1;
        self.since += 1;
        if generation_id.is_some() || self.since >= PROGRESS_EVERY {
            self.since = 0;
            self.emit(class.name(), generation_id);
        }
    }

    fn fault(&mut self, reason: &'static str, path: &Path) -> Result<(), Error> {
        self.hooks.fault.as_deref_mut().map_or(Ok(()), |fault| {
            fault(reason, path).map_err(|error| io_failure(path, &error))
        })
    }

    fn root_for(&self, class: Class, path: &Path) -> Result<PathBuf, Error> {
        let store = self.store;
        let root = match class {
            Class::Generations => store.generations_dir(),
            Class::Records => store.artifacts_dir(),
            Class::Objects => store.objects_dir(),
            Class::Staging => store.staging_dir(),
            Class::Leases => store.leases_dir(),
            Class::Stamps => store.checked_dir(),
            Class::Reports => store.reports_dir(),
            Class::Units => store.root().join("cache").join("units"),
            Class::Temporary => {
                let parent = path.parent().ok_or_else(|| files::outside(path))?;
                if [
                    store.root().to_owned(),
                    store.artifacts_dir(),
                    store.reports_dir(),
                    store.objects_dir(),
                ]
                .iter()
                .all(|root| parent != root)
                {
                    return Err(files::outside(path));
                }
                parent.to_owned()
            }
        };
        Ok(root)
    }

    fn guard(&self, class: Class, path: &Path) -> Result<Option<Vec<Directory>>, Error> {
        files::guard(self.store.root(), &self.root_for(class, path)?, path)
    }

    fn file(&mut self, class: Class, entry: &Entry) -> Result<(), Error> {
        if let Some(_pin) = self.guard(class, &entry.path)? {
            let size = files::bytes(&entry.path);
            files::unlink(&entry.path).map_err(|error| io_failure(&entry.path, &error))?;
            self.outcome.count(class, size);
            self.item(class, None);
            return self.fault(class.fault(), &entry.path);
        }
        self.item(class, None);
        Ok(())
    }

    fn tree(&mut self, class: Class, entry: &Entry) -> Result<(), Error> {
        if let Some(_pin) = self.guard(class, &entry.path)? {
            if class == Class::Units {
                let _unit = files::pin_to(self.store.root(), &entry.path, false)
                    .map_err(|_| files::outside(&entry.path))?;
                let marker = entry.path.join(UNIT_FILE);
                if fs::symlink_metadata(&marker).is_ok_and(|info| files::real_file(&info)) {
                    files::unlink(&marker).map_err(|error| io_failure(&marker, &error))?;
                }
            }
            let bytes = files::remove_bytes(&entry.path)
                .map_err(|error| io_failure(&entry.path, &error))?;
            let bytes = if class == Class::Units && entry.bytes > 0 {
                entry.bytes
            } else {
                bytes
            };
            self.outcome.count(class, bytes);
            self.item(class, None);
            if class == Class::Staging {
                self.fault(class.fault(), &entry.path)?;
            }
            return Ok(());
        }
        self.item(class, None);
        Ok(())
    }

    fn generation(&mut self, entry: &Entry, destination: &Path) -> Result<(), Error> {
        let class = Class::Generations;
        let Some(_source) = self.guard(class, &entry.path)? else {
            self.item(class, None);
            return Ok(());
        };
        let Some(id) = entry.generation_id.as_deref() else {
            return Err(files::outside(&entry.path));
        };
        let lease = self.store.lease_path(id)?;
        let lease_parent = self.store.leases_dir();
        let lease_guard = files::pin_to(self.store.root(), &lease_parent, false);
        let state = match &lease_guard {
            Ok(_) => files::probe(&lease),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Lease::Absent,
            Err(_) => Lease::Unprobeable,
        };
        let lease_handle = match state {
            Lease::Free(handle) => Some(handle),
            Lease::Absent => None,
            Lease::Held => {
                self.keep_generation(entry, "leased", None);
                return Ok(());
            }
            Lease::Unprobeable => {
                self.keep_generation(entry, "unclassified", Some("its lease cannot be probed"));
                return Ok(());
            }
        };
        let parent = destination
            .parent()
            .ok_or_else(|| files::outside(destination))?;
        let _trash = match files::pin_to(self.store.root(), parent, true) {
            Ok(pin) => pin,
            Err(error) if error.kind() == io::ErrorKind::InvalidData => {
                return Err(files::outside(destination));
            }
            Err(error) => {
                self.keep_generation(entry, "in_use", Some(&error.to_string()));
                return Ok(());
            }
        };
        if let Err(error) = files::rename(&entry.path, destination) {
            self.keep_generation(entry, "in_use", Some(&error.to_string()));
            return Ok(());
        }
        drop(lease_handle);
        self.fault("prune_after_generation_rename", destination)?;
        let bytes =
            files::remove_bytes(destination).map_err(|error| io_failure(destination, &error))?;
        self.outcome.count(class, bytes);
        self.outcome.generation_ids.push(id.to_owned());
        self.fault(class.fault(), &entry.path)?;
        self.associated_file(Class::Leases, &lease)?;
        let stamp = self
            .store
            .checked_dir()
            .join(format!("{}.json", entry.name));
        self.associated_file(Class::Stamps, &stamp)?;
        self.item(class, Some(id));
        Ok(())
    }

    fn keep_generation(&mut self, entry: &Entry, why: &str, detail: Option<&str>) {
        let mut row = json!({"dir": entry.name, "generation_id": entry.generation_id, "why": why});
        if let Some(detail) = detail {
            row["detail"] = detail.into();
        }
        self.outcome.kept.push(row);
        self.item(Class::Generations, None);
    }

    fn associated_file(&mut self, class: Class, path: &Path) -> Result<(), Error> {
        if let Some(_pin) = self.guard(class, path)? {
            let size = files::bytes(path);
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            if self.delete_lease_or_stamp(class, path, &name, size)? {
                self.fault(class.fault(), path)?;
            }
        }
        Ok(())
    }

    fn orphan_lease(&mut self, entry: &Entry) -> Result<(), Error> {
        let class = Class::Leases;
        if let Some(_pin) = self.guard(class, &entry.path)? {
            match files::probe(&entry.path) {
                Lease::Free(handle) => {
                    drop(handle);
                    let removed =
                        self.delete_lease_or_stamp(class, &entry.path, &entry.name, entry.bytes)?;
                    self.item(class, None);
                    if removed {
                        self.fault(class.fault(), &entry.path)?;
                    }
                    return Ok(());
                }
                Lease::Absent => {}
                Lease::Held => self
                    .outcome
                    .kept_other
                    .push(json!({"class": class.name(), "name": entry.name, "why": "leased"})),
                Lease::Unprobeable => self.outcome.kept_other.push(
                    json!({"class": class.name(), "name": entry.name, "why": "unclassified"}),
                ),
            }
        }
        self.item(class, None);
        Ok(())
    }

    fn delete_lease_or_stamp(
        &mut self,
        class: Class,
        path: &Path,
        name: &str,
        bytes: u64,
    ) -> Result<bool, Error> {
        match files::unlink(path) {
            Ok(()) => {
                self.outcome.count(class, bytes);
                Ok(true)
            }
            Err(error) if files::busy(&error) => {
                self.outcome.kept_other.push(json!({"class": class.name(), "name": name, "why": "in_use", "detail": error.to_string()}));
                Ok(false)
            }
            Err(error) => Err(io_failure(path, &error)),
        }
    }
}

fn cleanup_trash(store: &Store, run_dir: &Path, trash: &Path, run_dir_existed: bool) {
    if let Ok(Some(_run)) = files::guard(store.root(), run_dir, trash) {
        let _ = files::remove_bytes(trash);
    }
    if !run_dir_existed
        && let Ok(Some(_staging)) = files::guard(store.root(), &store.staging_dir(), run_dir)
    {
        let _ = fs::remove_dir(run_dir);
    }
}
