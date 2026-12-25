use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::canonical::sha256_file;
use crate::directories::{Directory, pin_absolute, pin_to, regular, reparse};

fn copy_regular(source: &Path, target: &Path) -> io::Result<File> {
    let mut input = regular(source, false)?;
    let mut output = File::create_new(target)?;
    io::copy(&mut input, &mut output)?;
    Ok(output)
}
use crate::map_input::units::unit_key;

use super::record::is_hex;
use super::scheduler::Job;
use super::{STORE_PREFIX, relative_is_safe};

const SCHEMA: &str = "sg.maps.unit/1";
const MAX_RECORD: u64 = 16 * 1024 * 1024;
static SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[must_use]
pub fn cache_dir(store: &Path) -> PathBuf {
    store.join("cache/units")
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct Row {
    path: String,
    file: String,
    size: u64,
    sha256: String,
}

impl Row {
    fn matches(&self, path: &Path) -> bool {
        sha256_file(path).is_ok_and(|(size, digest)| self.size == size && self.sha256 == digest)
    }
}

#[derive(Debug, Deserialize, Serialize)]
struct Document {
    schema: String,
    key: String,
    unit: String,
    kind: String,
    map: Option<String>,
    node: Value,
    seconds: f64,
    outputs: Vec<Row>,
    facts: Value,
}

struct TempDir(PathBuf);

impl TempDir {
    fn new(base: &Path, prefix: &str) -> io::Result<Self> {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let seq = SEQUENCE.fetch_add(1, Ordering::Relaxed).rotate_left(32);
        let nonce =
            (nanos & u128::from(u64::MAX)) ^ u128::from(seq ^ u64::from(std::process::id()));
        let path = base.join(format!("{prefix}-{nonce:016x}"));
        fs::create_dir(&path)?;
        Ok(Self(path))
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = crate::cleanup::remove_tree(&self.0);
    }
}

pub(super) struct UnitCache {
    root: PathBuf,
    node: Value,
    identity: Value,
    keys: Mutex<BTreeMap<String, String>>,
    restore_lock: Mutex<()>,
}

impl UnitCache {
    pub(super) fn new(root: &Path, node: Value, identity: Value) -> Self {
        Self {
            root: root.into(),
            node,
            identity,
            keys: Mutex::default(),
            restore_lock: Mutex::default(),
        }
    }

    fn keys(&self) -> MutexGuard<'_, BTreeMap<String, String>> {
        self.keys.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(super) fn key(
        &self,
        job: &Job<'_>,
        profile: &str,
        inputs: &Value,
        deps: &[String],
    ) -> Option<String> {
        let mut keys = self.keys();
        let dependencies: BTreeMap<_, _> = deps
            .iter()
            .map(|name| keys.get(name).map(|value| (name.clone(), value.clone())))
            .collect::<Option<_>>()?;
        let key = unit_key(
            &self.identity,
            &job.id,
            job.kind,
            profile,
            inputs,
            &dependencies,
        )
        .ok()?;
        keys.insert(job.id.clone(), key.clone());
        Some(key)
    }

    fn read_entry(&self, key: &str) -> Option<Document> {
        let dir = self.root.join(key);
        let _held = pin_to(&self.root, &dir, false).ok()?;
        let path = dir.join("unit.json");
        if reparse(&fs::symlink_metadata(&path).ok()?) {
            return None;
        }
        let mut data = Vec::new();
        regular(&path, false)
            .ok()?
            .take(MAX_RECORD + 1)
            .read_to_end(&mut data)
            .ok()?;
        if data.len() as u64 > MAX_RECORD {
            return None;
        }
        let record: Document = serde_json::from_slice(&data).ok()?;
        (record.schema == SCHEMA && record.key == key).then_some(record)
    }

    fn lock_key(&self, key: &str) -> io::Result<(File, Vec<Directory>)> {
        if !is_hex(key, 64) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid unit key",
            ));
        }
        let mut held = pin_absolute(&self.root, true)?;
        let parent = self.root.parent().unwrap_or(&self.root);
        let locks = parent.join("unit_locks");
        held.extend(pin_to(parent, &locks, true)?);
        let file = regular(&locks.join(&key[..2]), true)?;
        file.lock()?;
        Ok((file, held))
    }

    fn invalidate(&self, key: &str) {
        let dir = self.root.join(key);
        let _ = crate::cleanup::remove_tree(&dir);
    }

    fn sweep_parts(&self, key: &str) {
        let prefix = format!(".tmp-{key}-");
        if let Ok(entries) = fs::read_dir(&self.root) {
            for entry in entries.flatten() {
                if entry
                    .file_name()
                    .to_str()
                    .is_some_and(|name| name.starts_with(&prefix))
                {
                    let _ = crate::cleanup::remove_tree(&entry.path());
                }
            }
        }
    }

    pub(super) fn restore(
        &self,
        key: &str,
        job: &Job<'_>,
        base: &Path,
        required: &[String],
        store_extras: bool,
    ) -> Option<(f64, Value)> {
        let _key = self.lock_key(key).ok()?;
        self.sweep_parts(key);
        let record = self.read_entry(key);
        let valid = record.as_ref().is_some_and(|record| {
            let paths: BTreeSet<_> = record.outputs.iter().map(|row| row.path.as_str()).collect();
            let required: BTreeSet<_> = required.iter().map(String::as_str).collect();
            let valid_extras = paths.difference(&required).all(|path| {
                store_extras
                    && path
                        .strip_prefix("root/")
                        .is_some_and(|path| path.starts_with(STORE_PREFIX))
                    && path.strip_suffix(".res").is_some()
                    && !path.ends_with(".tmp.res")
            });
            record.unit == job.id
                && record.kind == job.kind
                && record.map.as_deref() == job.map
                && record.facts.is_object()
                && record.seconds.is_finite()
                && record.seconds >= 0.0
                && paths.len() == record.outputs.len()
                && required.is_subset(&paths)
                && valid_extras
                && record.outputs.iter().enumerate().all(|(i, row)| {
                    row.file == format!("outputs/{i}")
                        && relative_is_safe(&row.path)
                        && is_hex(&row.sha256, 64)
                })
        });
        if !valid {
            self.invalidate(key);
            return None;
        }
        let record = record?;
        let staged = TempDir::new(base, ".unit-restore").ok()?;
        let cached = self.root.join(key);
        let Ok(held) = pin_to(&self.root, &cached.join("outputs"), false) else {
            self.invalidate(key);
            return None;
        };
        let mut copies = Vec::new();
        for (index, row) in record.outputs.iter().enumerate() {
            let temporary = staged.0.join(index.to_string());
            let source = cached.join(&row.file);
            if !fs::symlink_metadata(&source)
                .is_ok_and(|info| info.is_file() && !reparse(&info) && info.len() == row.size)
                || copy_regular(&source, &temporary).is_err()
                || !row.matches(&temporary)
            {
                drop(held);
                self.invalidate(key);
                return None;
            }
            copies.push(temporary);
        }
        let _restore = self
            .restore_lock
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        place_outputs(base, &record.outputs, copies).ok()?;
        Some((record.seconds, record.facts))
    }

    pub(super) fn commit(
        &self,
        key: &str,
        job: &Job<'_>,
        base: &Path,
        paths: &[String],
        seconds: f64,
        facts: &Value,
    ) -> bool {
        self.commit_entry(key, job, base, paths, seconds, facts)
            .is_ok()
    }

    fn commit_entry(
        &self,
        key: &str,
        job: &Job<'_>,
        base: &Path,
        paths: &[String],
        seconds: f64,
        facts: &Value,
    ) -> io::Result<()> {
        let _key = self.lock_key(key)?;
        self.sweep_parts(key);
        self.invalidate(key);
        let staged = TempDir::new(&self.root, &format!(".tmp-{key}"))?;
        fs::create_dir(staged.0.join("outputs"))?;
        let mut outputs = Vec::new();
        let mut seen = BTreeSet::new();
        for path in paths.iter().filter(|path| seen.insert(path.as_str())) {
            if !relative_is_safe(path) {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "unsafe unit output path",
                ));
            }
            let file = format!("outputs/{}", outputs.len());
            let target = staged.0.join(&file);
            let source = base.join(path);
            let _parent = pin_to(
                base,
                source
                    .parent()
                    .ok_or_else(|| io::Error::other("missing unit source parent"))?,
                false,
            )?;
            copy_regular(&source, &target)?.sync_all()?;
            let (size, sha256) = sha256_file(&target)?;
            outputs.push(Row {
                path: path.clone(),
                file,
                size,
                sha256,
            });
        }
        let record = json!({
            "schema": SCHEMA, "key": key, "unit": job.id, "kind": job.kind, "map": job.map,
            "node": self.node, "seconds": seconds, "outputs": outputs, "facts": facts,
        });
        let data = serde_json::to_vec(&record)?;
        if data.len() as u64 > MAX_RECORD {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "unit cache record too large",
            ));
        }
        let mut file = File::create_new(staged.0.join("unit.json"))?;
        file.write_all(&data)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&staged.0, self.root.join(key))
    }
}

fn place_outputs(base: &Path, rows: &[Row], copies: Vec<PathBuf>) -> io::Result<()> {
    let mut pending = Vec::new();
    for (row, temp) in rows.iter().zip(copies) {
        let target = base.join(&row.path);
        let guard = pin_to(
            base,
            target
                .parent()
                .ok_or_else(|| io::Error::other("missing unit parent"))?,
            true,
        )?;
        match fs::symlink_metadata(&target) {
            Ok(info) if !info.is_file() || reparse(&info) => {
                return Err(io::Error::other("refused a non-file unit output"));
            }
            Ok(_) if row.matches(&target) => continue,
            Ok(_) => (),
            Err(error) if error.kind() == io::ErrorKind::NotFound => (),
            Err(error) => return Err(error),
        }
        pending.push((temp, target, guard));
    }
    let mut placed = Vec::new();
    for (temp, target, _) in &pending {
        if let Err(error) = fs::rename(temp, target) {
            for path in placed {
                let _ = fs::remove_file(path);
            }
            return Err(error);
        }
        placed.push(target);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cache_restores_all_outputs_or_rebuilds_after_corruption()
    -> Result<(), Box<dyn std::error::Error>> {
        let temp = tempfile::tempdir()?;
        let cache = UnitCache::new(&temp.path().join("cache"), json!({}), json!({"test": true}));
        let origin = temp.path().join("origin");
        let target = temp.path().join("target");
        fs::create_dir_all(origin.join("root"))?;
        fs::create_dir(&target)?;
        fs::write(origin.join("root/a"), b"cached A")?;
        fs::write(origin.join("root/b"), b"cached B")?;
        let job = Job {
            id: "trace:fixture".into(),
            kind: "trace",
            map: Some("fixture"),
            deps: vec![],
        };
        let key = cache.key(&job, "", &json!({}), &[]).ok_or("missing key")?;
        let paths = vec!["root/a".into(), "root/b".into()];
        assert!(cache.commit(&key, &job, &origin, &paths, 1.0, &json!({"run": "trace"})));
        assert_eq!(
            cache.restore(&key, &job, &target, &paths, false),
            Some((1.0, json!({"run": "trace"})))
        );
        assert_eq!(fs::read(target.join("root/a"))?, b"cached A");
        fs::remove_file(target.join("root/a"))?;
        fs::remove_file(target.join("root/b"))?;
        crate::cleanup::remove_tree(&cache.root.join(&key).join("outputs"))?;
        assert!(cache.restore(&key, &job, &target, &paths, false).is_none());
        assert!(!cache.root.join(&key).exists());
        assert!(cache.commit(&key, &job, &origin, &paths, 1.0, &json!({})));
        fs::write(cache.root.join(&key).join("outputs/1"), b"bad data")?;
        assert!(cache.restore(&key, &job, &target, &paths, false).is_none());
        assert!(!target.join("root/a").exists());
        assert!(!cache.root.join(&key).exists());
        assert!(cache.commit(&key, &job, &origin, &paths, 1.0, &json!({})));
        fs::write(target.join("root/a"), b"old")?;
        assert!(cache.restore(&key, &job, &target, &paths, false).is_some());
        assert_eq!(fs::read(target.join("root/a"))?, b"cached A");
        Ok(())
    }
}
