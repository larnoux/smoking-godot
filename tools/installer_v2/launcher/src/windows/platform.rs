//! Local Windows conventions. Conversion is a separate executable.
use crate::{content, install};
use std::{
    env, fs,
    os::windows::{fs::MetadataExt, process::CommandExt},
    path::{Path, PathBuf},
    process::Command,
};
use windows_sys::Win32::{
    Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT, System::Threading::CREATE_NO_WINDOW,
};

// The package uses the same compact custom build for game and worker.
pub const NATIVE_VERSION: &str = env!("SG_NATIVE_VERSION");
pub const TARGET_PLATFORM: &str = "Windows";
pub const TARGET_ARCH: &str = "x86_64";

pub fn command(tool: &Path) -> Command {
    let mut child = Command::new(tool);
    child.creation_flags(CREATE_NO_WINDOW);
    child
}

fn preference(key: &str) -> Option<PathBuf> {
    let file = PathBuf::from(env::var_os("APPDATA")?)
        .join("Godot/app_userdata/Smoking Godot/portable-setup.cfg");
    if fs::metadata(&file).ok()?.len() > 16384 {
        return None;
    }
    let cfg = fs::read_to_string(file).ok()?;
    let mut section = false;
    for line in cfg.lines().map(str::trim) {
        if line.starts_with('[') {
            section = line == "[setup]";
            continue;
        }
        if section
            && let Some((name, raw)) = line.split_once('=')
            && name.trim() == key
        {
            let path: PathBuf = serde_json::from_str(raw.trim()).ok()?;
            if path.is_absolute() && !path.to_string_lossy().starts_with(['\\', '/']) {
                return Some(path);
            }
        }
    }
    None
}
fn profile() -> Option<PathBuf> {
    env::var_os("LOCALAPPDATA").map(|p| PathBuf::from(p).join("SmokinGunsGodot"))
}

pub fn ready(app: &Path) -> bool {
    let store = app.join("Content");
    if store.join("active.json").exists() {
        return content::prepared(&store);
    }
    preference("store")
        .is_some_and(|p| p.ends_with("SmokinGunsGodot/compact47") && content::prepared(&p))
        || profile().is_some_and(|p| {
            ["compact47", "content"]
                .iter()
                .any(|name| content::prepared(&p.join(name)))
        })
}

// Limit discovery to the same named locations as the original folder picker.
// An archive-shaped directory is only a candidate until importer inspection.
fn children(dir: &Path) -> Vec<PathBuf> {
    let mut matches = Vec::new();
    if let Ok(read) = fs::read_dir(dir) {
        for item in read.flatten() {
            let name = item.file_name().to_string_lossy().to_ascii_lowercase();
            if name.starts_with("smokin")
                && name.contains("gun")
                && item.metadata().is_ok_and(|m| {
                    m.is_dir() && m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
                })
            {
                matches.push(item.path());
                if matches.len() == 16 {
                    break;
                }
            }
        }
    }
    matches.sort();
    matches
}
pub fn candidates(app: &Path) -> Vec<PathBuf> {
    let mut paths = vec![app.join("Cache/original")];
    paths.extend(crate::registration::source_hint(app));
    paths.extend(preference("source"));
    paths.extend(profile().map(|p| p.join("original")));
    if install::fixture().is_none() {
        let mut bases = Vec::new();
        for (var, subs) in [
            ("ProgramFiles", &[""][..]),
            ("ProgramFiles(x86)", &[""][..]),
            ("LOCALAPPDATA", &["Programs"][..]),
            (
                "USERPROFILE",
                &["Downloads", "Desktop", "Documents", "Games", ""][..],
            ),
            ("OneDrive", &["Desktop", "Documents"][..]),
            ("SystemDrive", &[r"\Games", r"\"][..]),
        ] {
            if let Some(base) = env::var_os(var) {
                bases.extend(subs.iter().map(|s| Path::new(&base).join(s)));
            }
        }
        if let Ok(exe) = env::current_exe()
            && let Some(base) = exe.parent()
        {
            bases.push(base.into())
        }
        for base in bases {
            for dir in children(&base) {
                paths.extend(children(&dir));
                paths.push(dir);
            }
        }
    }
    paths.retain(|p| {
        p.join("smokinguns/sg_pak0.pk3").is_file() && p.join("baseq3/pak0.pk3").is_file()
    });
    paths
}

#[cfg(test)]
mod tests {
    #[test]
    fn native_version_is_the_reference_engine_string() {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../installer/reference_release.json"
        );
        let pins: serde_json::Value =
            serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
        assert_eq!(pins["engine"]["version"], super::NATIVE_VERSION);
    }
}
