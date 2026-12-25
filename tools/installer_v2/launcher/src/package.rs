use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, fs, io, os::windows::fs::MetadataExt, path::Path};
use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT;

pub const ENGINE: &str = "SmokinGuns.exe";
pub const WORKER: &str = "SmokinGunsContent/runtime/godot/sg-content-worker.exe";
#[derive(Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub bytes: u64,
    pub sha256: String,
}
#[derive(Deserialize, Debug)]
pub struct Manifest {
    pub files: BTreeMap<String, Entry>,
    pub version: String,
}

fn regular(path: &Path, dir: bool) -> bool {
    fs::symlink_metadata(path).is_ok_and(|m| {
        m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
            && if dir { m.is_dir() } else { m.is_file() }
    })
}
fn folder(root: &Path, relative: &str) -> Result<(), String> {
    let mut path = root.to_owned();
    if !regular(root, true) {
        return Err("The GameData folder is missing or redirected.".into());
    }
    let mut components = relative.split('/').peekable();
    while let Some(part) = components.next() {
        if part.is_empty() || part.contains([':', '\\']) || part.ends_with(['.', ' ']) {
            return Err("Invalid package path.".into());
        }
        if components.peek().is_some() {
            path.push(part);
            if !regular(&path, true) {
                return Err(format!("Missing or redirected folder for {relative}."));
            }
        }
    }
    Ok(())
}
pub fn verify_file(root: &Path, relative: &str, entry: &Entry) -> Result<(), String> {
    folder(root, relative)?;
    let path = root.join(relative);
    let problem = || format!("Missing or changed file\nGameData/{relative}");
    if !regular(&path, false) {
        return Err(problem());
    }
    let mut file = fs::File::open(&path)
        .map_err(|_| format!("Close any program using {relative} and try again."))?;
    let mut hash = Sha256::new();
    if file.metadata().map_err(|_| problem())?.len() != entry.bytes
        || io::copy(&mut file, &mut hash).map_err(|_| problem())? != entry.bytes
        || format!("{:x}", hash.finalize()) != entry.sha256
    {
        return Err(problem());
    }
    Ok(())
}

pub fn load(root: &Path, pin: &str) -> Result<Manifest, String> {
    folder(root, "package.json")?;
    let path = root.join("package.json");
    let error = "GameData/package.json is missing or belongs to a different version.";
    if !regular(&path, false) || fs::metadata(&path).map_err(|_| error)?.len() > 4_000_000 {
        return Err(error.into());
    }
    let bytes = fs::read(path).map_err(|_| error)?;
    if format!("{:x}", Sha256::digest(&bytes)) != pin {
        return Err(error.into());
    }
    let m: Manifest = serde_json::from_slice(&bytes).map_err(|_| error)?;
    if !m.files.contains_key(ENGINE) || m.files.get(ENGINE) != m.files.get(WORKER) {
        return Err(error.into());
    }
    Ok(m)
}

fn prepare(root: &Path, entry: &Entry, link: bool) -> Result<(), String> {
    let worker = root.join(WORKER);
    folder(root, WORKER)?;
    match fs::symlink_metadata(&worker) {
        Ok(_) => return verify_file(root, WORKER, entry),
        Err(e) if e.kind() == io::ErrorKind::NotFound => (),
        Err(_) => return Err("Can't read the game worker. Check your folder permissions.".into()),
    }
    let engine = root.join(ENGINE);
    if !link || fs::hard_link(&engine, &worker).is_err() {
        let message =
            "Can't prepare the game worker here. Use a writable folder with at least 40 MB free.";
        let mut temp =
            tempfile::NamedTempFile::new_in(worker.parent().unwrap()).map_err(|_| message)?;
        io::copy(
            &mut fs::File::open(engine).map_err(|_| message)?,
            temp.as_file_mut(),
        )
        .map_err(|_| message)?;
        verify_file(
            temp.path().parent().unwrap(),
            temp.path().file_name().unwrap().to_str().unwrap(),
            entry,
        )?;
        temp.persist_noclobber(&worker).map_err(|_| message)?;
    }
    verify_file(root, WORKER, entry)
}

pub fn preflight(root: &Path, m: &Manifest, link: bool) -> Result<(), String> {
    verify_file(root, ENGINE, &m.files[ENGINE])?;
    prepare(root, &m.files[WORKER], link)?;
    verify_remaining(root, m)
}

pub fn verify_installed(root: &Path, m: &Manifest) -> Result<(), String> {
    verify_file(root, ENGINE, &m.files[ENGINE])?;
    verify_file(root, WORKER, &m.files[WORKER])?;
    verify_remaining(root, m)
}

fn verify_remaining(root: &Path, m: &Manifest) -> Result<(), String> {
    for (name, entry) in &m.files {
        if name != ENGINE && name != WORKER {
            verify_file(root, name, entry)?
        }
    }
    // A stale Godot override or library in the runtime search path is never a repair.
    for item in fs::read_dir(root).map_err(|_| "Can't read GameData.")? {
        let item = item.map_err(|_| "Can't read GameData.")?;
        let name = item.file_name().to_string_lossy().to_lowercase();
        if matches!(
            name.as_str(),
            "override.cfg" | "project.godot" | "project.binary"
        ) || (name.ends_with(".dll") && !m.files.contains_key(&name))
        {
            return Err(format!("Unexpected runtime file in GameData\n{name}"));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fresh_and_repeat_then_damage() {
        for link in [true, false] {
            let temp = tempfile::tempdir().unwrap();
            let root = temp.path();
            fs::create_dir_all(root.join(WORKER).parent().unwrap()).unwrap();
            fs::write(root.join(ENGINE), b"valid").unwrap();
            let entry = Entry {
                bytes: 5,
                sha256: format!("{:x}", Sha256::digest(b"valid")),
            };
            let m = Manifest {
                files: BTreeMap::from([
                    (ENGINE.into(), entry.clone()),
                    (WORKER.into(), entry.clone()),
                ]),
                version: "test".into(),
            };
            assert!(verify_file(root, "../SmokinGuns.exe", &entry).is_err());
            assert!(verify_installed(root, &m).is_err());
            assert!(!root.join(WORKER).exists());
            preflight(root, &m, link).unwrap();
            verify_installed(root, &m).unwrap();
            preflight(root, &m, link).unwrap();
            fs::remove_file(root.join(WORKER)).unwrap();
            fs::write(root.join(WORKER), b"wrong").unwrap();
            assert!(preflight(root, &m, link).is_err());
            assert_eq!(fs::read(root.join(WORKER)).unwrap(), b"wrong");
            fs::remove_file(root.join(WORKER)).unwrap();
            fs::write(root.join(ENGINE), b"wrong").unwrap();
            assert!(preflight(root, &m, link).is_err());
            assert!(!root.join(WORKER).exists());
        }
    }
}
