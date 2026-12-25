// SPDX-License-Identifier: GPL-2.0-or-later
use crate::package::Result;
use rustix::fs::{AtFlags, FlockOperation, Mode, OFlags, flock, open, openat, unlinkat};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{self, Read};
use std::os::fd::AsRawFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};

const DOCUMENT_LIMIT: u64 = 16 * 1024 * 1024;
const SETTINGS: &[&str] = &["controls.cfg", "graphics_settings.cfg", "network_join.cfg"];

#[derive(Clone, PartialEq, Eq)]
struct Stamp {
    dev: u64,
    ino: u64,
    bytes: u64,
    links: u64,
    sha: String,
}

#[derive(PartialEq, Eq)]
struct Entry {
    path: PathBuf,
    parent: (u64, u64),
    stamp: Stamp,
    document: bool,
}

struct Group {
    label: &'static str,
    files: Vec<Entry>,
    locks: Vec<Entry>,
}

pub struct Plan {
    groups: Vec<Group>,
    warning: bool,
}

fn directory(path: &Path) -> Result<File> {
    if !path.is_absolute() {
        return Err("Expected an absolute directory.".into());
    }
    let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC;
    let mut fd = open("/", flags, Mode::empty())?;
    for component in path.components() {
        match component {
            Component::RootDir => (),
            Component::Normal(name) => fd = openat(&fd, name, flags, Mode::empty())?,
            _ => return Err("Unexpected directory path.".into()),
        }
    }
    Ok(File::from(fd))
}

fn parent(path: &Path) -> Result<File> {
    directory(path.parent().ok_or("Missing parent directory.")?)
}

fn identity(file: &File) -> Result<(u64, u64)> {
    let info = file.metadata()?;
    Ok((info.dev(), info.ino()))
}

fn open_file(parent: &File, path: &Path) -> Result<File> {
    let name = path.file_name().ok_or("Missing file name.")?;
    let flags = OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC;
    let file = File::from(openat(parent, name, flags, Mode::empty())?);
    if !file.metadata()?.is_file() {
        return Err("Not a regular file.".into());
    }
    Ok(file)
}

fn inspect_file(path: &Path, document: bool, limit: Option<u64>) -> Result<(Entry, Vec<u8>)> {
    let parent = parent(path)?;
    let mut file = open_file(&parent, path)?;
    let info = file.metadata()?;
    let mut contents = Vec::new();
    let mut hash = Sha256::new();
    let count = if let Some(limit) = limit {
        file.take(limit + 1).read_to_end(&mut contents)?;
        if contents.len() as u64 > limit {
            return Err("Record exceeds size limit.".into());
        }
        hash.update(&contents);
        contents.len() as u64
    } else {
        io::copy(&mut file, &mut hash)?
    };
    if count != info.len() {
        return Err("File changed during reading.".into());
    }
    Ok((
        Entry {
            path: path.to_owned(),
            parent: identity(&parent)?,
            stamp: Stamp {
                dev: info.dev(),
                ino: info.ino(),
                bytes: info.len(),
                links: info.nlink(),
                sha: format!("{:x}", hash.finalize()),
            },
            document,
        },
        contents,
    ))
}

fn hex(value: &str, len: usize) -> bool {
    value.len() == len
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn string(value: &Value) -> Result<&str> {
    value
        .as_str()
        .ok_or_else(|| "Invalid content record.".into())
}

fn digest(value: &Value) -> Result<&str> {
    let text = string(value)?;
    if !hex(text, 64) {
        return Err("Invalid digest.".into());
    }
    Ok(text)
}

fn record(path: &Path, schema: &str) -> Result<(Entry, Value)> {
    let (entry, raw) = inspect_file(path, true, Some(DOCUMENT_LIMIT))?;
    let value: Value = serde_json::from_slice(&raw)?;
    if value["schema"] != schema || entry.stamp.links != 1 {
        return Err("Unrecognized content record.".into());
    }
    Ok((entry, value))
}

fn verified(path: &Path, bytes: u64, sha: &str) -> Result<Entry> {
    let (entry, _) = inspect_file(path, false, None)?;
    if entry.stamp.bytes != bytes || entry.stamp.sha != sha {
        return Err(format!("Changed file: {}", path.display()).into());
    }
    Ok(entry)
}

fn lock_entry(path: &Path) -> Result<Entry> {
    let entry = verified(path, 0, &format!("{:x}", Sha256::digest(b"")))?;
    if entry.stamp.links != 1 {
        return Err("Unexpected lock link.".into());
    }
    Ok(entry)
}

fn registration_id(value: &Value) -> Result<&str> {
    let id = digest(&value["generation_id"])?;
    let source = &value["source"];
    if source["profile_id"] != "sg11"
        || source["profile_version"] != 1
        || digest(&source["source_digest"]).is_err()
        || value["content_abi"] != 1
        || !matches!(value["profile"].as_str(), Some("client" | "server"))
        || !value["builds"].is_array()
        || !value["assets"].is_array()
        || !value["unavailable"].is_array()
    {
        return Err("Unrecognized imported generation.".into());
    }
    let mut body = value.as_object().ok_or("Invalid registration.")?.clone();
    body.remove("generation_id");
    let mut hash = Sha256::new();
    hash.update(b"sg.content.generation/1\0");
    hash.update(serde_json::to_vec(&body)?);
    if format!("{:x}", hash.finalize()) != id {
        return Err("Invalid generation digest.".into());
    }
    Ok(id)
}

fn output_path<'a>(value: &'a Value, builds: &BTreeSet<String>) -> Result<&'a str> {
    let path = string(value)?;
    let parts: Vec<_> = path.split('/').collect();
    if parts.len() < 4
        || parts[0] != "files"
        || !builds.contains(&format!("{}/{}", parts[1], parts[2]))
        || path.chars().any(char::is_control)
        || path.contains(['\\', ':'])
        || parts.iter().any(|p| matches!(*p, "" | "." | ".."))
    {
        return Err("Unexpected output path.".into());
    }
    Ok(path)
}

fn exists(path: &Path) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(err) => Err(err.into()),
    }
}

fn imported(store: &Path) -> Result<Option<Group>> {
    if !exists(store)? {
        return Ok(None);
    }
    directory(store)?;
    let mut group = Group {
        label: "Remove imported game assets",
        files: Vec::new(),
        locks: vec![lock_entry(&store.join("store.lock"))?],
    };
    let mut registrations = BTreeMap::new();
    let mut known_objects = BTreeMap::new();
    let generations = store.join("generations");
    let pinned = directory(&generations)?;
    for item in fs::read_dir(format!("/proc/self/fd/{}", pinned.as_raw_fd()))? {
        let name = item?.file_name();
        let Some(prefix) = name.to_str().filter(|p| hex(p, 16)) else {
            continue;
        };
        let base = generations.join(prefix);
        let (entry, value) = record(&base.join("registration.json"), "sg.content.registration/1")?;
        let id = registration_id(&value)?;
        if !id.starts_with(prefix)
            || registrations
                .insert(id.to_owned(), entry.stamp.sha.clone())
                .is_some()
        {
            return Err("Unexpected generation location.".into());
        }
        let mut builds = BTreeSet::new();
        for build in value["builds"].as_array().unwrap() {
            let module = string(&build["module_id"])?;
            let node = string(&build["node_id"])?;
            if ![module, node].iter().all(|v| {
                !v.is_empty()
                    && v.bytes()
                        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
            }) {
                return Err("Invalid build identifier.".into());
            }
            digest(&build["build_key"])?;
            builds.insert(format!("{module}/{node}"));
        }
        let mut paths = BTreeSet::new();
        for row in value["files"]
            .as_array()
            .filter(|v| !v.is_empty())
            .ok_or("Invalid output inventory.")?
        {
            let relative = output_path(&row["path"], &builds)?;
            let sha = digest(&row["sha256"])?;
            let bytes = row["size"].as_u64().ok_or("Invalid output size.")?;
            if !paths.insert(relative)
                || known_objects
                    .insert(sha.to_owned(), bytes)
                    .is_some_and(|old| old != bytes)
            {
                return Err("Conflicting inventory.".into());
            }
            group
                .files
                .push(verified(&base.join(relative), bytes, sha)?);
        }
        group.files.push(entry);
        group.locks.push(lock_entry(
            &store.join("leases").join(format!("{id}.lock")),
        )?);
    }
    for name in ["active.json", "previous.json"] {
        let path = store.join(name);
        if name == "previous.json" && !exists(&path)? {
            continue;
        }
        let (entry, value) = record(&path, "sg.content.selection/1")?;
        let id = digest(&value["generation_id"])?;
        let sha = digest(&value["registration_sha256"])?;
        if registrations.get(id).map(String::as_str) != Some(sha) {
            return Err("Selection has no matching registration.".into());
        }
        group.files.push(entry);
    }
    for (sha, bytes) in known_objects {
        group.files.push(verified(
            &store.join("objects/sha256").join(&sha),
            bytes,
            &sha,
        )?);
    }
    Ok(Some(group))
}

fn recognized_config(name: &str, raw: &[u8]) -> bool {
    let Ok(text) = std::str::from_utf8(raw) else {
        return false;
    };
    let mut section = "";
    let mut identified = false;
    for line in text.lines().map(str::trim) {
        if line.is_empty() || line.starts_with(';') {
            continue;
        }
        if let Some(value) = line.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
            section = value;
            if !matches!(
                (name, section),
                ("graphics_settings.cfg", "graphics")
                    | ("controls.cfg", "meta" | "bindings" | "options")
                    | ("network_join.cfg", "join")
            ) {
                return false;
            }
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            return false;
        };
        let (key, value) = (key.trim(), value.trim());
        if value.is_empty() || value.chars().any(char::is_control) {
            return false;
        }
        match (name, section) {
            ("controls.cfg", "meta") if key == "version" && value == "1" => identified = true,
            ("controls.cfg", "bindings" | "options")
                if !key.is_empty()
                    && key
                        .bytes()
                        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_') =>
            {
                ()
            }
            ("graphics_settings.cfg", "graphics") if graphics_key(key) => identified = true,
            ("network_join.cfg", "join")
                if key == "last_address"
                    && value.len() >= 2
                    && value.starts_with('"')
                    && value.ends_with('"') =>
            {
                identified = true
            }
            _ => return false,
        }
    }
    identified
}

fn graphics_key(key: &str) -> bool {
    matches!(
        key,
        "windowed_width"
            | "windowed_height"
            | "fullscreen"
            | "msaa"
            | "vsync"
            | "show_performance_overlay"
            | "show_collision_debug"
            | "ragdoll_corpses"
            | "ragdoll_pieces"
            | "ragdoll_seconds"
            | "ragdoll_wakes"
            | "decal_seconds"
            | "decal_budget"
            | "blood_budget"
            | "colt_reflections"
            | "gun_ambient_light"
            | "gunsmoke"
            | "enhanced_muzzle_light"
            | "sight_blur"
            | "gun_bob"
            | "lighting"
            | "shadows"
            | "smooth_other_players"
            | "bot_think_offthread"
            | "aim_mode"
            | "player_shadows"
            | "sun_lighting"
            | "sharper_sun_edges"
            | "detailed_gunsmoke"
    )
}

fn settings(root: &Path) -> Result<Option<Group>> {
    if !exists(root)? {
        return Ok(None);
    }
    directory(root)?;
    let mut group = Group {
        label: "Remove player settings",
        files: Vec::new(),
        locks: Vec::new(),
    };
    for name in SETTINGS {
        let path = root.join(name);
        if !exists(&path)? {
            continue;
        }
        let (entry, raw) = inspect_file(&path, true, Some(1024 * 1024))?;
        if entry.stamp.links != 1 || !recognized_config(name, &raw) {
            return Err("Unrecognized player preference.".into());
        }
        group.files.push(entry);
    }
    Ok((!group.files.is_empty()).then_some(group))
}

impl Entry {
    fn recheck(&self) -> Result<()> {
        let (current, _) = inspect_file(&self.path, self.document, None)?;
        if current.parent != self.parent || current.stamp != self.stamp {
            return Err(format!("Changed file: {}", self.path.display()).into());
        }
        Ok(())
    }

    fn remove(&self) -> Result<()> {
        let parent = parent(&self.path)?;
        if identity(&parent)? != self.parent {
            return Err("Removal directory changed.".into());
        }
        let file = open_file(&parent, &self.path)?;
        let info = file.metadata()?;
        if (info.dev(), info.ino(), info.len())
            != (self.stamp.dev, self.stamp.ino, self.stamp.bytes)
        {
            return Err("Removal file changed.".into());
        }
        let mut hash = Sha256::new();
        io::copy(&mut &file, &mut hash)?;
        if format!("{:x}", hash.finalize()) != self.stamp.sha {
            return Err("Removal file contents changed.".into());
        }
        unlinkat(&parent, self.path.file_name().unwrap(), AtFlags::empty())?;
        Ok(())
    }
}

impl Group {
    fn bytes(&self) -> u64 {
        let mut seen = BTreeSet::new();
        self.files
            .iter()
            .filter(|e| seen.insert((e.stamp.dev, e.stamp.ino)))
            .fold(0u64, |sum, e| sum.saturating_add(e.stamp.bytes))
    }

    fn remove(self) -> Result<()> {
        let mut guards = Vec::new();
        for lock in &self.locks {
            lock.recheck()?;
            let file = open_file(&parent(&lock.path)?, &lock.path)?;
            flock(&file, FlockOperation::NonBlockingLockExclusive)?;
            guards.push(file);
        }
        if let Some(store_lock) = self.locks.first() {
            let store = store_lock.path.parent().ok_or("Missing content store.")?;
            let mut current = imported(store)?.ok_or("Content store disappeared.")?;
            current.files.sort_by(|a, b| a.path.cmp(&b.path));
            current.locks.sort_by(|a, b| a.path.cmp(&b.path));
            let mut expected_files: Vec<_> = self.files.iter().collect();
            let mut expected_locks: Vec<_> = self.locks.iter().collect();
            expected_files.sort_by(|a, b| a.path.cmp(&b.path));
            expected_locks.sort_by(|a, b| a.path.cmp(&b.path));
            if current.files.iter().collect::<Vec<_>>() != expected_files
                || current.locks.iter().collect::<Vec<_>>() != expected_locks
            {
                return Err("The content inventory changed.".into());
            }
        } else {
            for entry in &self.files {
                entry.recheck()?;
            }
        }
        let mut directories = BTreeMap::new();
        if let Some(lock) = self.locks.first() {
            let store = lock.path.parent().unwrap();
            for entry in &self.files {
                for path in entry
                    .path
                    .ancestors()
                    .skip(1)
                    .take_while(|path| *path != store)
                {
                    if path.starts_with(store.join("generations"))
                        && path != store.join("generations")
                    {
                        directories.insert(path.to_owned(), identity(&directory(path)?)?);
                    }
                }
            }
        }
        for document in [false, true] {
            for entry in self.files.iter().filter(|e| e.document == document) {
                entry.remove()?;
            }
        }
        for (path, id) in directories.iter().rev() {
            if directory(path).and_then(|file| identity(&file)).ok() == Some(*id) {
                if let Ok(parent) = parent(path) {
                    let _ = unlinkat(&parent, path.file_name().unwrap(), AtFlags::REMOVEDIR);
                }
            }
        }
        Ok(())
    }
}

impl Plan {
    pub fn inspect(root: &Path) -> Self {
        let mut plan = Self {
            groups: Vec::new(),
            warning: false,
        };
        let store = root.join("Content");
        let settings_root = root
            .parent()
            .unwrap_or(root)
            .join("godot/app_userdata/Smoking Godot");
        for result in [imported(&store), settings(&settings_root)] {
            match result {
                Ok(Some(group)) => plan.groups.push(group),
                Ok(None) => (),
                Err(error) => {
                    eprintln!("Keeping unverified data: {error}");
                    plan.warning = true;
                }
            }
        }
        if ["cache", "artifacts", "reports", "checked", "staging"]
            .iter()
            .any(|name| exists(&store.join(name)).unwrap_or(true))
        {
            plan.warning = true;
        }
        plan
    }

    pub fn rows(&self) -> Vec<String> {
        self.groups
            .iter()
            .map(|group| {
                format!(
                    "{} ({})",
                    group.label,
                    crate::preflight::size(group.bytes())
                )
            })
            .collect()
    }

    pub fn warning(&self) -> bool {
        self.warning
    }

    pub fn remove(self, checked: &[bool]) -> Result<()> {
        if checked.len() != self.groups.len() {
            return Err("Invalid removal selection.".into());
        }
        for (group, selected) in self.groups.into_iter().zip(checked) {
            if *selected {
                group.remove()?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognized_preferences_only() {
        assert!(recognized_config("controls.cfg", b"[meta]\nversion=1\n"));
        assert!(recognized_config(
            "graphics_settings.cfg",
            b"[graphics]\nfullscreen=true\n"
        ));
        assert!(!recognized_config(
            "graphics_settings.cfg",
            b"[graphics]\nuser_data=true\n"
        ));
        assert!(!recognized_config(
            "controls.cfg",
            b"[unrelated]\nversion=1\n"
        ));
    }

    #[test]
    fn recheck_before_removing_any_settings() -> Result<()> {
        let folder = std::env::temp_dir().join(format!("sg-settings-{}", std::process::id()));
        fs::create_dir(&folder)?;
        let a = folder.join("controls.cfg");
        let b = folder.join("graphics_settings.cfg");
        fs::write(&a, b"[meta]\nversion=1\n")?;
        fs::write(&b, b"[graphics]\nfullscreen=true\n")?;
        let group = settings(&folder)?.unwrap();
        fs::write(&b, b"[graphics]\nfullscreen=false\n")?;
        assert!(group.remove().is_err());
        assert!(a.exists() && b.exists());
        fs::remove_file(a)?;
        fs::remove_file(b)?;
        fs::remove_dir(folder)?;
        Ok(())
    }

    #[test]
    fn scope_rejects_traversal_and_unknown_build() {
        let builds = BTreeSet::from(["maps/set".to_string()]);
        assert!(output_path(&Value::String("files/maps/set/map.pck".into()), &builds).is_ok());
        for relative in [
            "files/maps/set/../user",
            "files/maps/other/map.pck",
            "files/maps/set/a\\b",
        ] {
            assert!(output_path(&Value::String(relative.into()), &builds).is_err());
        }
    }
}
