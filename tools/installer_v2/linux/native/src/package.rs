// SPDX-License-Identifier: GPL-2.0-or-later
use flate2::read::GzDecoder;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
pub const LAUNCHER: &str = "smokin-guns";
pub const RECEIPT: &str = "installation.json";
pub const GAME: &str = "SmokinGuns";
pub const IMPORTER: &str = "SmokinGunsContent/SmokinGunsContent";
const WORKER: &str = "SmokinGunsContent/runtime/godot/sg-content-worker";
const MANIFEST_LIMIT: u64 = 4 * 1024 * 1024;

#[derive(Deserialize)]
pub struct Entry {
    bytes: u64,
    sha256: String,
    executable: bool,
}

#[derive(Deserialize)]
pub struct Manifest {
    schema: String,
    pub version: String,
    files: BTreeMap<String, Entry>,
}

pub struct Installation {
    pub app: PathBuf,
    pub manifest: Manifest,
}

pub struct Payload {
    stream: GzDecoder<io::Take<File>>,
    data: Vec<u8>,
    pub manifest: Manifest,
}

fn hex_hash(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn manifest(data: &[u8]) -> Result<Manifest> {
    let record: Manifest = serde_json::from_slice(data)?;
    if record.schema != "sg.linux.install/1" || crate::preflight::version(&record.version).is_err()
    {
        return Err("Unrecognized installation record or version.".into());
    }
    for required in [LAUNCHER, GAME, "SmokinGuns.pck", IMPORTER] {
        if !record.files.contains_key(required) {
            return Err(format!("Missing package file {required}").into());
        }
    }
    for (name, entry) in &record.files {
        if name.contains(['\\', ':'])
            || name.chars().any(char::is_control)
            || name.split('/').any(|p| matches!(p, "" | "." | ".."))
            || name.split('/').next() == Some(RECEIPT)
            || !hex_hash(&entry.sha256)
        {
            return Err(format!("Invalid package entry {name:?}").into());
        }
    }
    Ok(record)
}

impl Payload {
    pub fn open() -> Result<Option<Self>> {
        let mut file = File::open("/proc/self/exe")?;
        let size = file.metadata()?.len();
        if size < 48 {
            return Ok(None);
        }
        file.seek(SeekFrom::End(-48))?;
        let mut footer = [0u8; 48];
        file.read_exact(&mut footer)?;
        if &footer[40..] != b"SGSETUP2" {
            return Ok(None);
        }
        let length = u64::from_le_bytes(footer[32..40].try_into()?);
        let start = size
            .checked_sub(48)
            .and_then(|n| n.checked_sub(length))
            .filter(|&n| n > 0)
            .ok_or("Invalid payload length.")?;
        file.seek(SeekFrom::Start(start))?;
        let mut hash = Sha256::new();
        if io::copy(&mut (&mut file).take(length), &mut hash)? != length
            || hash.finalize()[..] != footer[..32]
        {
            return Err("Installer payload checksum mismatch.".into());
        }
        file.seek(SeekFrom::Start(start))?;
        let mut stream = GzDecoder::new(file.take(length));
        let mut raw_length = [0u8; 8];
        stream.read_exact(&mut raw_length)?;
        let len = u64::from_le_bytes(raw_length);
        if len > MANIFEST_LIMIT {
            return Err("Installation record too large.".into());
        }
        let mut data = vec![0; len as usize];
        stream.read_exact(&mut data)?;
        let manifest = manifest(&data)?;
        let game = &manifest.files[GAME];
        let worker = manifest.files.get(WORKER).ok_or("Missing content worker.")?;
        if !game.executable
            || !worker.executable
            || game.bytes != worker.bytes
            || game.sha256 != worker.sha256
        {
            return Err("Content worker must match the game executable.".into());
        }
        Ok(Some(Self {
            stream,
            data,
            manifest,
        }))
    }

    pub fn bytes(&self) -> u64 {
        self.manifest
            .files
            .values()
            .fold(self.data.len() as u64, |n, entry| {
                n.saturating_add(entry.bytes)
            })
    }

    pub fn required(&self, root: &Path, installed: bool) -> u64 {
        crate::preflight::needed(
            self.bytes(),
            installed || root.join("Content/active.json").is_file(),
        )
    }

    pub fn install(&mut self, root: &Path, previous: Option<Installation>) -> Result<()> {
        use crate::preflight;
        preflight::operation(
            &self.manifest.version,
            previous.as_ref().map(|app| app.manifest.version.as_str()),
        )?;
        preflight::capacity(
            preflight::available(root),
            self.required(root, previous.is_some()),
        )?;
        let hash = format!("{:x}", Sha256::digest(&self.data));
        let app = unique_dir(root, &format!("build-{hash}-"))?;
        let result = self.stage(root, &app);
        if result.is_err() {
            fs::remove_dir_all(&app).ok();
        }
        result?;
        if let Some(previous) = previous {
            previous.retire()?;
        }
        Ok(())
    }

    fn stage(&mut self, root: &Path, app: &Path) -> Result<()> {
        for (name, entry) in &self.manifest.files {
            let path = app.join(name);
            fs::create_dir_all(path.parent().unwrap())?;
            let mut output = OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(if entry.executable { 0o700 } else { 0o600 })
                .open(&path)?;
            let written = if name == WORKER {
                let game = File::open(app.join(GAME))?;
                io::copy(&mut game.take(entry.bytes), &mut output)?
            } else {
                io::copy(&mut (&mut self.stream).take(entry.bytes), &mut output)?
            };
            if written != entry.bytes {
                return Err(format!("Truncated payload at {name}").into());
            }
            output.set_permissions(fs::Permissions::from_mode(if entry.executable {
                0o700
            } else {
                0o600
            }))?;
            output.sync_all()?;
        }
        if self.stream.read(&mut [0u8; 1])? != 0 {
            return Err("Unexpected trailing payload data.".into());
        }
        let mut receipt = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(app.join(RECEIPT))?;
        receipt.write_all(&self.data)?;
        receipt.sync_all()?;
        verify(app, &self.manifest)?;
        let temporary = unique_dir(root, ".link-")?;
        let link = temporary.join(LAUNCHER);
        let switched = symlink(Path::new(app.file_name().unwrap()).join(LAUNCHER), &link)
            .and_then(|_| fs::rename(&link, root.join(LAUNCHER)));
        fs::remove_file(&link).ok();
        fs::remove_dir(&temporary).ok();
        switched?;
        Ok(())
    }
}

fn unique_dir(root: &Path, prefix: &str) -> Result<PathBuf> {
    let ticks = SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos();
    for index in 0..100 {
        let path = root.join(format!("{prefix}{}_{ticks}_{index}", std::process::id()));
        match fs::DirBuilder::new().mode(0o700).create(&path) {
            Ok(()) => return Ok(path),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error.into()),
        }
    }
    Err("Could not allocate a staging directory.".into())
}

pub fn current(root: &Path) -> Result<Option<Installation>> {
    let link = root.join(LAUNCHER);
    match fs::symlink_metadata(&link) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Ok(info) if info.file_type().is_symlink() => (),
        _ => return Err(format!("Occupied path, left untouched: {}", link.display()).into()),
    }
    let target = fs::read_link(&link)?;
    let target_str = target.to_str().ok_or("Invalid installation link.")?;
    let (directory, name) = target_str
        .split_once('/')
        .ok_or("Invalid installation link.")?;
    let (hash, suffix) = directory
        .strip_prefix("build-")
        .and_then(|s| s.split_once('-'))
        .ok_or("Invalid installation link.")?;
    if name != LAUNCHER
        || !hex_hash(hash)
        || suffix.is_empty()
        || !suffix
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
    {
        return Err("Unrecognized installation link.".into());
    }
    let app = root.join(directory);
    let receipt = app.join(RECEIPT);
    if !fs::symlink_metadata(&app)?.is_dir() {
        return Err("Redirected installation directory.".into());
    }
    let info = fs::symlink_metadata(&receipt)?;
    if !info.is_file() || info.len() > MANIFEST_LIMIT {
        return Err("Missing or redirected installation record.".into());
    }
    let data = fs::read(&receipt)?;
    if format!("{:x}", Sha256::digest(&data)) != hash {
        return Err("Changed installation record.".into());
    }
    Ok(Some(Installation {
        app,
        manifest: manifest(&data)?,
    }))
}

fn matches(app: &Path, name: &str, entry: &Entry) -> bool {
    let mut path = app.to_path_buf();
    for part in name.split('/') {
        path.push(part);
        if fs::symlink_metadata(&path).map_or(true, |info| info.file_type().is_symlink()) {
            return false;
        }
    }
    let Ok(info) = fs::symlink_metadata(&path) else {
        return false;
    };
    if !info.is_file()
        || info.len() != entry.bytes
        || (entry.executable && info.permissions().mode() & 0o100 == 0)
    {
        return false;
    }
    let Ok(mut file) = File::open(path) else {
        return false;
    };
    let mut hash = Sha256::new();
    io::copy(&mut file, &mut hash).is_ok() && format!("{:x}", hash.finalize()) == entry.sha256
}

fn verify(app: &Path, record: &Manifest) -> Result<()> {
    for (name, entry) in &record.files {
        if !matches(app, name, entry) {
            return Err(
                format!("Missing or changed file {name}. Run Setup again to repair.").into(),
            );
        }
    }
    for item in fs::read_dir(app)? {
        let item = item?;
        let name = item.file_name();
        let name = name.to_string_lossy();
        if matches!(
            name.to_ascii_lowercase().as_str(),
            "override.cfg" | "project.godot" | "project.binary"
        ) || (name.split('.').skip(1).any(|s| s == "so")
            && !record.files.contains_key(name.as_ref()))
        {
            return Err(
                format!("Unexpected runtime file {name}. Run Setup again to repair.").into(),
            );
        }
    }
    Ok(())
}

impl Installation {
    pub fn verify(&self) -> Result<()> {
        verify(&self.app, &self.manifest)
    }

    pub fn retire(self) -> Result<()> {
        let mut directories = BTreeSet::new();
        for (name, entry) in &self.manifest.files {
            if matches(&self.app, name, entry) {
                let path = self.app.join(name);
                fs::remove_file(&path)?;
                for parent in path.ancestors().skip(1).take_while(|p| *p != self.app) {
                    directories.insert(parent.to_path_buf());
                }
            }
        }
        fs::remove_file(self.app.join(RECEIPT))?;
        for path in directories.iter().rev() {
            fs::remove_dir(path).ok();
        }
        if fs::remove_dir(&self.app).is_err() {
            println!("Kept extra or changed files in {}", self.app.display());
        }
        Ok(())
    }
}
