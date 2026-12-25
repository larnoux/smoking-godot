use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io;
use std::path::Path;

use serde_json::{Value, json};

use crate::canonical;
use crate::records::{self, selection};
use crate::store::{Error, LockedStore, MAX_RECORD_BYTES, Store};

use super::files::{self, Directory, Lease};
use super::{Class, Entry, FAILED, Plan, REGISTRATION, Request, classes, io_failure, poll};

pub(super) struct Retention {
    keys: BTreeSet<String>,
    unknown: bool,
    leases: BTreeSet<String>,
    pub(super) present: BTreeSet<String>,
    pub(super) removed: BTreeSet<String>,
}

impl Retention {
    fn new(request: &Request<'_>, active: &str, previous: Option<&str>) -> Self {
        let mut leases = BTreeSet::from([active.to_owned()]);
        leases.extend(previous.map(str::to_owned));
        Self {
            keys: request.keep_build_keys.iter().cloned().collect(),
            unknown: false,
            leases,
            present: BTreeSet::new(),
            removed: BTreeSet::new(),
        }
    }

    fn keep_registration(&mut self, registration: &Value) {
        self.keys.extend(
            array(&registration["builds"])
                .iter()
                .map(|row| text(&row["build_key"]).to_owned()),
        );
        self.leases
            .insert(text(&registration["generation_id"]).to_owned());
    }
}

pub fn plan_prune(locked: &LockedStore<'_>, request: &Request<'_>) -> Result<Plan, Error> {
    let store = locked.store();
    store.require_exists()?;
    if !run_id(request.run_id) {
        return Err(Error::new(
            2,
            "invalid_run_id",
            format!(
                "run id {:?} is not a short token of letters, digits, '_' and '-'",
                request.run_id
            ),
            json!({}),
        ));
    }
    let mut plan = Plan::new(store.root(), request.run_id);
    poll(request.cancel)?;
    let active = match active_id(store, request.verified_active)? {
        Ok(active) => active,
        Err(skipped) => {
            plan.skipped = Some(skipped);
            return Ok(plan);
        }
    };
    plan.active = Some(active.clone());
    let active = active.generation_id;
    let previous = previous_id(store, &mut plan);
    let mut keep = Retention::new(request, &active, previous.as_deref());
    let listed = plan_generations(
        store,
        request,
        &mut plan,
        &mut keep,
        &active,
        previous.as_deref(),
    )?;
    let records = scan_records(store, request, &mut plan, &keep)?;
    classes::plan_units(store, request, &mut plan, &records)?;
    classes::plan_staging(store, request, &mut plan)?;
    classes::plan_temporary(store, request, &mut plan)?;
    if listed {
        classes::plan_orphan_leases(store, request, &mut plan, &keep.leases)?;
        classes::plan_orphan_stamps(store, request, &mut plan, &keep)?;
    }
    classes::plan_reports(store, request, &mut plan)?;
    poll(request.cancel)?;
    Ok(plan)
}

fn active_id(
    store: &Store,
    verified: Option<&str>,
) -> Result<Result<selection::Selection, Value>, Error> {
    if let Some(expected) = verified {
        return Ok(match read_selection(store, selection::Slot::Active) {
            Ok(Some(active)) if active.generation_id == expected => Ok(active),
            Ok(Some(active)) => Err(skip(
                "active_changed",
                &format!(
                    "active.json names {}, not the verified {expected}",
                    active.generation_id
                ),
                ["active_changed"],
            )),
            Ok(None) => Err(skip(
                "selection_missing",
                "there is no active.json",
                ["selection_missing"],
            )),
            Err(error) => Err(skip(error.reason, &error.message, [error.reason])),
        });
    }
    let verdict = store.verify_selection(selection::Slot::Active, selection::Retry::default())?;
    if let (Some(id), Some(hash)) = (&verdict.generation_id, &verdict.registration_sha256)
        && verdict.ok
    {
        return Ok(Ok(selection::selection_record(id, hash)));
    }
    let (finding, message) = verdict.findings.first().map_or(
        ("selection_missing", "there is no active.json"),
        |finding| (finding.code, finding.message.as_str()),
    );
    let findings: Vec<_> = verdict
        .findings
        .iter()
        .take(20)
        .map(|finding| finding.code)
        .collect();
    Ok(Err(skip(finding, message, findings)))
}

fn skip<'a>(finding: &str, message: &str, findings: impl IntoIterator<Item = &'a str>) -> Value {
    let codes: Vec<_> = findings.into_iter().collect();
    json!({"reason": "active_not_verified", "message": format!("the active generation does not verify, so nothing was removed: {message}"), "finding": finding, "findings": codes})
}

pub(crate) fn read_selection(
    store: &Store,
    slot: selection::Slot,
) -> Result<Option<selection::Selection>, Error> {
    let path = store.selection_path(slot);
    let data = match files::read(path, MAX_RECORD_BYTES) {
        Ok(data) => data,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => {
            return Err(Error::new(
                6,
                "selection_busy",
                format!("{} cannot be opened: {error}", path.display()),
                json!({"path": path.to_string_lossy(), "winerror": error.raw_os_error()}),
            ));
        }
    };
    selection::parse_selection(&data, path)
        .map(Some)
        .map_err(|error| Error::new(error.exit_code, error.reason, error.message, error.details))
}

fn previous_id(store: &Store, plan: &mut Plan) -> Option<String> {
    match read_selection(store, selection::Slot::Previous) {
        Ok(Some(previous)) => {
            plan.previous = "valid";
            plan.previous_selection = Some(previous.clone());
            Some(previous.generation_id)
        }
        Ok(None) => None,
        Err(error) => {
            plan.previous = if error.reason == "selection_corrupt" {
                "corrupt"
            } else {
                "unreadable"
            };
            plan.notes.push(format!(
                "previous.json cannot be used ({}); there is no previous generation to keep",
                error.reason
            ));
            None
        }
    }
}

struct GenerationScan<'a> {
    active: &'a str,
    previous: Option<&'a str>,
    no_trash: bool,
    leases_unsafe: bool,
    checked: bool,
}

fn plan_generations(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
    keep: &mut Retention,
    active: &str,
    previous: Option<&str>,
) -> Result<bool, Error> {
    let directory = store.generations_dir();
    let generations = usable(store, plan, "generations", &directory);
    let _staging = usable(store, plan, "staging", &store.staging_dir());
    let _leases = usable(store, plan, "leases", &store.leases_dir());
    let stamps = usable(store, plan, "checked", &store.checked_dir());
    let scan = GenerationScan {
        active: crate::store::generation_dir_name(active)?,
        previous: previous
            .map(crate::store::generation_dir_name)
            .transpose()?,
        no_trash: plan.refused_dirs.contains("staging"),
        leases_unsafe: plan.refused_dirs.contains("leases"),
        checked: stamps.is_some(),
    };
    let Some(_generations) = generations else {
        return Ok(false);
    };
    for entry in files::entries(&directory)? {
        poll(request.cancel)?;
        let name = name(&entry);
        keep.present.insert(name.clone());
        let path = entry.path();
        if !hex(&name, 16)
            || !fs::symlink_metadata(&path).is_ok_and(|info| files::real_directory(&info))
        {
            unclassified(
                plan,
                "generations",
                &name,
                "not a generation directory (16 lowercase hex digits, a real directory)",
                "unclassified",
            );
            continue;
        }
        generation(store, plan, keep, &scan, &name, &path)?;
    }
    if let Some(previous) = scan
        .previous
        .filter(|previous| !keep.present.contains(*previous))
    {
        plan.previous = "missing_generation";
        plan.notes.push(format!(
            "previous.json names the generation {previous}, which is not in the store"
        ));
    }
    Ok(true)
}

fn generation(
    store: &Store,
    plan: &mut Plan,
    keep: &mut Retention,
    scan: &GenerationScan<'_>,
    name: &str,
    path: &Path,
) -> Result<(), Error> {
    let selected = if name == scan.active {
        Some("active")
    } else if scan.previous == Some(name) {
        Some("previous")
    } else {
        None
    };
    let registration = match read_registration(store, path, name) {
        Ok(registration) => registration,
        Err(problem) => {
            keep_generation(
                plan,
                name,
                None,
                selected.unwrap_or("unclassified"),
                Some(&problem),
            );
            keep.unknown = true;
            plan.notes.push(format!("the registration of the kept generation {name} cannot be read ({problem}): no artifact record or object is removed"));
            return Ok(());
        }
    };
    let id = text(&registration["generation_id"]);
    let lease_path = store.lease_path(id)?;
    let state = if selected.is_none() && !scan.leases_unsafe {
        files::probe(&lease_path)
    } else {
        Lease::Unprobeable
    };
    let retained = selected.map(|why| (why, None)).or(match &state {
        Lease::Held => Some(("leased", None)),
        Lease::Unprobeable => Some(("unclassified", Some("its lease cannot be probed"))),
        Lease::Absent | Lease::Free(_) if scan.no_trash => {
            Some(("unclassified", Some("staging cannot be used for the trash")))
        }
        _ => None,
    });
    drop(state);
    if let Some((why, detail)) = retained {
        keep.keep_registration(&registration);
        keep_generation(plan, name, Some(id), why, detail);
        return Ok(());
    }
    keep.removed.insert(name.to_owned());
    let id = Some(id.to_owned());
    plan.push(
        Class::Generations,
        Entry::new(
            name.to_owned(),
            path.to_owned(),
            files::measure_tree(path),
            id.clone(),
        ),
    );
    let stamp = store.checked_dir().join(format!("{name}.json"));
    for (class, path) in [(Class::Leases, lease_path), (Class::Stamps, stamp)] {
        if (class != Class::Stamps || scan.checked) && files::present(&path) {
            let size = files::bytes(&path);
            let leaf = path
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            plan.push(class, Entry::new(leaf, path, size, id.clone()));
        }
    }
    Ok(())
}

fn read_registration(store: &Store, directory: &Path, name: &str) -> Result<Value, String> {
    let _directory = files::pin_to(store.root(), directory, false)
        .map_err(|error| format!("registration.json cannot be used: {error}"))?;
    let path = directory.join(REGISTRATION);
    let metadata = fs::symlink_metadata(&path).map_err(|error| {
        if error.kind() == io::ErrorKind::NotFound {
            "there is no registration.json".into()
        } else {
            format!("registration.json cannot be used: {error}")
        }
    })?;
    if files::reparse(&metadata) {
        return Err("registration.json is a link".into());
    }
    if metadata.len() > MAX_RECORD_BYTES {
        return Err("registration.json is over the size limit".into());
    }
    let data = files::read(&path, MAX_RECORD_BYTES)
        .map_err(|error| format!("registration.json cannot be used: {error}"))?;
    let record = canonical::parse_document(&data)
        .map_err(|error| format!("registration.json cannot be used: {error}"))?;
    records::validate("registration", &record)
        .map_err(|error| format!("registration.json cannot be used: {error}"))?;
    if !text(&record["generation_id"]).starts_with(name) {
        return Err("registration.json names another generation".into());
    }
    Ok(record)
}

fn keep_generation(plan: &mut Plan, name: &str, id: Option<&str>, why: &str, detail: Option<&str>) {
    let mut value = json!({"dir": name, "generation_id": id, "why": why});
    if let Some(detail) = detail {
        value["detail"] = detail.into();
    }
    plan.kept_generations.push(value);
}

fn scan_records(
    store: &Store,
    request: &Request<'_>,
    plan: &mut Plan,
    keep: &Retention,
) -> Result<BTreeMap<String, Value>, Error> {
    let mut records = BTreeMap::new();
    let mut all_valid = true;
    let directory = store.artifacts_dir();
    if let Some(_directory) = usable(store, plan, "artifacts", &directory) {
        for entry in files::entries(&directory)? {
            poll(request.cancel)?;
            let name = name(&entry);
            let path = entry.path();
            let key = hex_suffix(&name, ".json", 64);
            let regular = fs::symlink_metadata(&path).is_ok_and(|info| files::real_file(&info));
            if let Some(key) = key.filter(|_| regular) {
                match store.read_artifact(key) {
                    Ok(Some(record)) => {
                        records.insert(key.to_owned(), record.record().clone());
                    }
                    Ok(None) => {}
                    Err(problem) => {
                        unclassified(
                            plan,
                            Class::Records.name(),
                            &name,
                            &problem.to_string(),
                            "unclassified",
                        );
                        all_valid = false;
                    }
                }
            } else if !classes::temp_record(&name) {
                unclassified(
                    plan,
                    Class::Records.name(),
                    &name,
                    "not an artifact record (<64 hex>.json, a regular file)",
                    "unclassified",
                );
                all_valid &= key.is_none();
            }
        }
    } else if plan.refused_dirs.contains("artifacts") {
        all_valid = false;
    }
    if !all_valid {
        plan.notes.push(
            "an artifact record is unreadable or invalid, so all records and objects were kept"
                .into(),
        );
    }
    if keep.unknown || !all_valid {
        plan.kept_records = records.len();
        classes::scan_objects(store, request, plan, None)?;
        return Ok(records);
    }
    let wanted = dependency_closure(&records, &keep.keys);
    for key in records.keys() {
        if wanted.contains(key.as_str()) {
            plan.kept_records += 1;
        } else {
            let name = format!("{key}.json");
            let path = directory.join(&name);
            let bytes = files::bytes(&path);
            plan.push(Class::Records, Entry::new(name, path, bytes, None));
        }
    }
    let objects = {
        records
            .iter()
            .filter(|(key, _)| wanted.contains(key.as_str()))
            .flat_map(|(_, record)| array(&record["outputs"]))
            .map(|output| text(&output["sha256"]))
            .collect()
    };
    classes::scan_objects(store, request, plan, Some(&objects))?;
    Ok(records)
}

fn dependency_closure<'a>(
    records: &'a BTreeMap<String, Value>,
    want: &'a BTreeSet<String>,
) -> BTreeSet<&'a str> {
    let mut wanted: BTreeSet<_> = want.iter().map(String::as_str).collect();
    let mut pending: Vec<_> = wanted.iter().copied().collect();
    while let Some(key) = pending.pop() {
        if let Some(record) = records.get(key) {
            for dependency in array(&record["dependencies"]) {
                let key = text(&dependency["build_key"]);
                if wanted.insert(key) {
                    pending.push(key);
                }
            }
        }
    }
    wanted
}

pub fn unit_node_digest(options: &Value) -> Result<String, Error> {
    let options = crate::python_json::dumps(
        options,
        crate::python_json::Style {
            compact: true,
            ..crate::python_json::GRAPH
        },
    )
    .map_err(|error| Error::new(6, FAILED, error.to_string(), json!({})))?;
    Ok(canonical::sha256_bytes(options.as_bytes()))
}

pub(super) fn usable(
    store: &Store,
    plan: &mut Plan,
    class: &'static str,
    path: &Path,
) -> Option<Vec<Directory>> {
    match files::pin_to(store.root(), path, false) {
        Ok(guard) => Some(guard),
        Err(error) if error.kind() == io::ErrorKind::NotFound => None,
        Err(_) => {
            if plan.refused_dirs.insert(class) {
                unclassified(
                    plan,
                    class,
                    class,
                    "is a link, or resolves outside the store: left alone whole",
                    "unclassified",
                );
            }
            None
        }
    }
}

pub(super) fn unclassified(plan: &mut Plan, class: &str, name: &str, detail: &str, why: &str) {
    plan.kept_other
        .push(json!({"class": class, "name": name, "why": why, "detail": detail}));
}

pub(super) fn name(entry: &fs::DirEntry) -> String {
    entry.file_name().to_string_lossy().into_owned()
}

pub(super) fn hex(name: &str, len: usize) -> bool {
    name.len() == len
        && name
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

pub(super) fn hex_suffix<'a>(name: &'a str, suffix: &str, length: usize) -> Option<&'a str> {
    name.strip_suffix(suffix).filter(|name| hex(name, length))
}

pub(super) fn run_id(name: &str) -> bool {
    let mut bytes = name.bytes();
    name.len() <= 64
        && bytes
            .next()
            .is_some_and(|byte| byte.is_ascii_alphanumeric())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

pub(super) fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

fn array(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}

pub(super) fn mtime(path: &Path) -> Result<std::time::SystemTime, Error> {
    fs::symlink_metadata(path)
        .and_then(|metadata| metadata.modified())
        .map_err(|error| io_failure(path, &error))
}
