use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use serde_json::Value;

use crate::canonical;
use crate::store::{Error, MAX_RECORD_BYTES, Store};

use super::files::{self, Lease};
use super::plan::{
    Retention, hex, hex_suffix, mtime, name, run_id, text, unclassified, unit_node_digest, usable,
};
use super::{Class, Entry, Plan, Request, UNIT_FILE, poll};

const KEEP_REPORTS: usize = 20;

fn file(plan: &mut Plan, class: Class, name: String, path: PathBuf) {
    let size = files::bytes(&path);
    plan.push(class, Entry::new(name, path, size, None));
}

fn tree(plan: &mut Plan, class: Class, name: String, path: PathBuf) {
    let size = files::measure_tree(&path);
    plan.push(class, Entry::new(name, path, size, None));
}

fn is_file(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|info| files::real_file(&info))
}

fn is_directory(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|info| files::real_directory(&info))
}

fn temp_target(name: &str) -> Option<&str> {
    let (target, nonce) = name
        .strip_prefix('.')?
        .strip_suffix(".tmp")?
        .rsplit_once('.')?;
    hex(nonce, 16).then_some(target)
}

pub(super) fn temp_record(name: &str) -> bool {
    temp_target(name).is_some_and(|name| hex_suffix(name, ".json", 64).is_some())
}

fn temp_report(name: &str) -> bool {
    temp_target(name).is_some_and(report_name)
}

fn temp_root(name: &str) -> bool {
    matches!(temp_target(name), Some("active.json" | "previous.json"))
}

fn report_name(name: &str) -> bool {
    name.strip_suffix(".json").is_some_and(run_id)
}

fn temp_unit(name: &str) -> bool {
    name.strip_prefix(".tmp-")
        .and_then(|body| body.split_once('-'))
        .is_some_and(|(key, nonce)| hex(key, 64) && hex(nonce, 16))
}

pub(super) fn scan_objects(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
    named: Option<&BTreeSet<&str>>,
) -> Result<(), Error> {
    let directory = store.objects_dir();
    let Some(_directory) = usable(store, plan, "objects", &directory) else {
        return Ok(());
    };
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        let path = entry.path();
        let regular = is_file(&path);
        if name.strip_prefix(".tmp-").is_some_and(|name| hex(name, 16)) {
            if regular {
                file(plan, Class::Temporary, name, path);
            } else {
                unclassified(
                    plan,
                    Class::Temporary.name(),
                    &name,
                    "looks like a temporary object but is not a regular file",
                    "unclassified",
                );
            }
        } else if !regular || !hex(&name, 64) {
            unclassified(
                plan,
                Class::Objects.name(),
                &name,
                "not an object (<64 hex>, a regular file)",
                "unclassified",
            );
        } else if named.is_none_or(|named| named.contains(name.as_str())) {
            plan.kept_objects += 1;
        } else {
            file(plan, Class::Objects, name, path);
        }
    }
    Ok(())
}

pub(super) fn plan_staging(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
) -> Result<(), Error> {
    let directory = store.staging_dir();
    let Some(_directory) = usable(store, plan, "staging", &directory) else {
        return Ok(());
    };
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        if name == plan.run_id {
            continue;
        }
        let path = entry.path();
        if run_id(&name) && is_directory(&path) {
            tree(plan, Class::Staging, name, path);
        } else {
            unclassified(
                plan,
                "staging",
                &name,
                "not a run's staging directory (a run id, a real directory)",
                "unclassified",
            );
        }
    }
    Ok(())
}

pub(super) fn plan_temporary(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
) -> Result<(), Error> {
    let roots = [
        (
            store.root().to_owned(),
            temp_root as fn(&str) -> bool,
            "root",
        ),
        (store.artifacts_dir(), temp_record, "artifacts"),
        (store.reports_dir(), temp_report, "reports"),
    ];
    for (directory, pattern, class) in roots {
        let Some(_directory) = usable(store, plan, class, &directory) else {
            continue;
        };
        for entry in files::entries(&directory)? {
            poll(request.cancel)?;
            let name = name(&entry);
            if !pattern(&name) {
                continue;
            }
            let path = entry.path();
            if is_file(&path) {
                file(plan, Class::Temporary, name, path);
            } else {
                unclassified(
                    plan,
                    Class::Temporary.name(),
                    &name,
                    "looks like a temporary file but is not a regular file",
                    "unclassified",
                );
            }
        }
    }
    Ok(())
}

pub(super) fn plan_orphan_leases(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
    kept: &BTreeSet<String>,
) -> Result<(), Error> {
    let directory = store.leases_dir();
    let Some(_directory) = usable(store, plan, "leases", &directory) else {
        return Ok(());
    };
    let tied: BTreeSet<_> = plan
        .items(Class::Leases)
        .iter()
        .map(|entry| entry.name.clone())
        .collect();
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        let path = entry.path();
        let Some(id) = hex_suffix(&name, ".lock", 64).filter(|_| is_file(&path)) else {
            unclassified(
                plan,
                "leases",
                &name,
                "not a lease (<64 hex>.lock, a regular file)",
                "unclassified",
            );
            continue;
        };
        if tied.contains(&name) || kept.contains(id) || files::present(&store.generation_path(id)?)
        {
            continue;
        }
        match files::probe(&path) {
            Lease::Held => unclassified(
                plan,
                "leases",
                &name,
                "a lease with no generation, held by a process",
                "leased",
            ),
            Lease::Unprobeable => unclassified(
                plan,
                "leases",
                &name,
                "a lease with no generation that cannot be probed",
                "unclassified",
            ),
            Lease::Free(handle) => {
                drop(handle);
                file(plan, Class::Leases, name, path);
            }
            Lease::Absent => {}
        }
    }
    Ok(())
}

pub(super) fn plan_orphan_stamps(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
    keep: &Retention,
) -> Result<(), Error> {
    let directory = store.checked_dir();
    let Some(_directory) = usable(store, plan, "checked", &directory) else {
        return Ok(());
    };
    let tied: BTreeSet<_> = plan
        .items(Class::Stamps)
        .iter()
        .map(|entry| entry.name.clone())
        .collect();
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        let path = entry.path();
        let Some(id) = hex_suffix(&name, ".json", 16).filter(|_| is_file(&path)) else {
            continue;
        };
        if tied.contains(&name) || keep.present.contains(id) && !keep.removed.contains(id) {
            continue;
        }
        file(plan, Class::Stamps, name, path);
    }
    Ok(())
}

pub(super) fn plan_reports(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
) -> Result<(), Error> {
    let directory = store.reports_dir();
    let Some(_directory) = usable(store, plan, "reports", &directory) else {
        return Ok(());
    };
    let own = format!("{}.json", plan.run_id);
    let mut reports = Vec::new();
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        let path = entry.path();
        if report_name(&name) && is_file(&path) {
            reports.push((mtime(&path)?, name, path));
        } else if !temp_report(&name) {
            unclassified(
                plan,
                "reports",
                &name,
                "not a report (<run id>.json, a regular file)",
                "unclassified",
            );
        }
    }
    reports.sort_unstable_by(|left, right| (&right.0, &right.1).cmp(&(&left.0, &left.1)));
    let room = KEEP_REPORTS
        - usize::from(request.reserve_report)
        - usize::from(reports.iter().any(|(_, name, _)| *name == own));
    for (_, name, path) in reports
        .into_iter()
        .filter(|(_, name, _)| *name != own)
        .skip(room)
    {
        file(plan, Class::Reports, name, path);
    }
    Ok(())
}

type Unfinished = BTreeMap<String, Vec<(SystemTime, String, PathBuf)>>;

pub(super) fn plan_units(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
    records: &BTreeMap<String, Value>,
) -> Result<(), Error> {
    let cache = store.root().join("cache");
    let directory = cache.join("units");
    let Some(_cache) = usable(store, plan, "unit_cache", &cache) else {
        return Ok(());
    };
    let Some(_directory) = usable(store, plan, "unit_cache", &directory) else {
        return Ok(());
    };
    let mut published = BTreeSet::new();
    for record in records.values() {
        let digest = unit_node_digest(&record["options"])?;
        published.insert(node_key(
            text(&record["module_id"]),
            text(&record["node_id"]),
            &digest,
        ));
    }
    let mut unfinished = Unfinished::new();
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        let path = entry.path();
        if temp_unit(&name) && is_directory(&path) {
            tree(plan, Class::Units, name, path);
        } else if !hex(&name, 64) || !is_directory(&path) {
            unclassified(
                plan,
                "unit_cache",
                &name,
                "not a unit-cache entry (<64 hex>, a real directory)",
                "unclassified",
            );
        } else if let Some((node, time)) =
            unit_node(store, &path, &name).filter(|(node, _)| !published.contains(node))
        {
            unfinished.entry(node).or_default().push((time, name, path));
        } else {
            tree(plan, Class::Units, name, path);
        }
    }
    let newest = unfinished
        .values()
        .flatten()
        .map(|(time, _, _)| *time)
        .max();
    for entries in unfinished.into_values() {
        if entries.iter().any(|(time, _, _)| Some(*time) == newest) {
            continue;
        }
        for (_, name, path) in entries {
            tree(plan, Class::Units, name, path);
        }
    }
    Ok(())
}

fn node_key(module: &str, node: &str, options: &str) -> String {
    format!("{module}/{node}/{options}")
}

fn unit_node(store: &Store, directory: &Path, name: &str) -> Option<(String, SystemTime)> {
    let _directory = files::pin_to(store.root(), directory, false).ok()?;
    let path = directory.join(UNIT_FILE);
    let data = files::read(&path, MAX_RECORD_BYTES).ok()?;
    let record = canonical::parse_document(&data).ok()?;
    if record["key"] != name {
        return None;
    }
    let node = &record["node"];
    let key = node_key(
        node["module_id"].as_str()?,
        node["node_id"].as_str()?,
        node["options_sha256"].as_str()?,
    );
    Some((key, mtime(&path).ok()?))
}
