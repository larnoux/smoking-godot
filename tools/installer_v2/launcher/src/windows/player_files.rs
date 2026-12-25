//! Remove only player preferences written by the packaged game.

use crate::maintenance::{
    check_streams, checked_info, mark_verified_file, open_application, open_child, verifies,
    volume_has_named_streams,
};
use crate::owned::FileId;
use sha2::{Digest, Sha256};
use std::{
    ffi::OsStr,
    fs::File,
    io::{self, Read},
    path::{Path, PathBuf},
};
use windows_sys::Win32::Storage::FileSystem::{DELETE, FILE_READ_ATTRIBUTES, FILE_READ_DATA};

const FILES: &[&str] = &["controls.cfg", "graphics_settings.cfg", "network_join.cfg"];
const LIMIT: u64 = 1024 * 1024;

struct Entry {
    name: &'static str,
    id: FileId,
    bytes: u64,
    sha256: String,
}

pub(crate) struct PlayerFiles {
    root: PathBuf,
    root_id: Option<FileId>,
    entries: Vec<Entry>,
}

impl PlayerFiles {
    pub(crate) fn inspect(root: &Path) -> Result<Self, String> {
        let mut snapshot = Self {
            root: root.to_owned(),
            root_id: None,
            entries: Vec::new(),
        };
        let directories = match open_application(root) {
            Ok(dirs) => dirs,
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(snapshot),
            Err(err) => return Err(format!("Player settings folder: {err}")),
        };
        let parent = directories.last().unwrap();
        snapshot.root_id = Some(FileId::from(
            &checked_info(parent, true).map_err(|err| err.to_string())?,
        ));
        let named = volume_has_named_streams(parent).map_err(|err| err.to_string())?;
        for &name in FILES {
            if let Some(entry) = inspect_file(parent, name, named)
                .map_err(|err| format!("Player settings ({name}): {err}"))?
            {
                snapshot.entries.push(entry);
            }
        }
        Ok(snapshot)
    }

    pub(crate) fn bytes(&self) -> u64 {
        self.entries.iter().map(|entry| entry.bytes).sum()
    }

    pub(crate) fn remove(self) -> Result<usize, String> {
        if self.entries.is_empty() {
            return Ok(0);
        }
        let directories =
            open_application(&self.root).map_err(|err| format!("Player settings folder: {err}"))?;
        let parent = directories.last().unwrap();
        if Some(FileId::from(
            &checked_info(parent, true).map_err(|err| err.to_string())?,
        )) != self.root_id
        {
            return Err("The player settings folder changed.".into());
        }
        let named = volume_has_named_streams(parent).map_err(|err| err.to_string())?;
        Ok(self
            .entries
            .iter()
            .filter(|entry| remove_file(parent, entry, named).is_err())
            .count())
    }
}

fn inspect_file(parent: &File, name: &'static str, named: bool) -> Result<Option<Entry>, String> {
    let mut file = match open_child(
        parent,
        OsStr::new(name),
        FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        0,
    ) {
        Ok(file) => file,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(err) => return Err(err.to_string()),
    };
    let info = checked_info(&file, false).map_err(|err| err.to_string())?;
    if info.nNumberOfLinks != 1 {
        return Err("The file has additional hard links.".into());
    }
    let mut contents = Vec::new();
    (&mut file)
        .take(LIMIT + 1)
        .read_to_end(&mut contents)
        .map_err(|err| err.to_string())?;
    if contents.len() as u64 > LIMIT || !expected_config(name, &contents) {
        return Err("The file is not a recognized game preference.".into());
    }
    if named {
        drop(check_streams(parent, OsStr::new(name), &file)?);
    }
    Ok(Some(Entry {
        name,
        id: FileId::from(&info),
        bytes: contents.len() as u64,
        sha256: format!("{:x}", Sha256::digest(&contents)),
    }))
}

fn remove_file(parent: &File, entry: &Entry, named: bool) -> Result<(), String> {
    let name = OsStr::new(entry.name);
    let mut file = match open_child(
        parent,
        name,
        FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
        0,
    ) {
        Ok(file) => file,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err.to_string()),
    };
    let info = checked_info(&file, false).map_err(|err| err.to_string())?;
    if info.nNumberOfLinks != 1
        || FileId::from(&info) != entry.id
        || !verifies(&mut file, Some(entry.bytes), &entry.sha256).map_err(|err| err.to_string())?
    {
        return Err("The player settings file changed.".into());
    }
    mark_verified_file(parent, name, &file, named, 1)
}

fn expected_config(name: &str, contents: &[u8]) -> bool {
    let Ok(text) = std::str::from_utf8(contents) else {
        return false;
    };
    let mut section = "";
    let mut identified = false;
    for line in text.lines().map(str::trim) {
        if line.is_empty() || line.starts_with(';') {
            continue;
        }
        if let Some(value) = line
            .strip_prefix('[')
            .and_then(|line| line.strip_suffix(']'))
        {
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
        if key.is_empty() || value.is_empty() || value.chars().any(char::is_control) {
            return false;
        }
        match (name, section) {
            ("graphics_settings.cfg", "graphics") if graphics_key(key) => identified = true,
            ("controls.cfg", "meta") if key == "version" && value == "1" => identified = true,
            ("controls.cfg", "bindings" | "options")
                if key
                    .bytes()
                    .all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == b'_') => {}
            ("network_join.cfg", "join")
                if key == "last_address"
                    && value.len() >= 2
                    && value.starts_with('"')
                    && value.ends_with('"') =>
            {
                identified = true;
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    const CONTROLS: &[u8] = b"[meta]\n\nversion=1\n";
    const GRAPHICS: &[u8] = b"[graphics]\n\nfullscreen=false\n";
    const JOIN: &[u8] = b"[join]\n\nlast_address=\"127.0.0.1\"\n";

    #[test]
    fn removes_only_known_preferences() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("Smoking Godot");
        assert_eq!(PlayerFiles::inspect(&root).unwrap().bytes(), 0);
        fs::create_dir(&root).unwrap();
        for (name, data) in FILES.iter().zip([CONTROLS, GRAPHICS, JOIN]) {
            fs::write(root.join(name), data).unwrap();
        }
        for name in [
            "portable-setup.cfg",
            "override.cfg",
            "suite_graphics_settings.cfg",
            "mod.cfg",
        ] {
            fs::write(root.join(name), CONTROLS).unwrap();
        }
        fs::create_dir(root.join("logs")).unwrap();
        fs::write(root.join("logs/godot.log"), b"keep").unwrap();
        let files = PlayerFiles::inspect(&root).unwrap();
        assert_eq!(
            files.bytes(),
            (CONTROLS.len() + GRAPHICS.len() + JOIN.len()) as u64
        );
        assert_eq!(files.remove().unwrap(), 0);
        for name in FILES {
            assert!(!root.join(name).exists());
        }
        assert_eq!(fs::read_dir(&root).unwrap().count(), 5);
    }

    #[test]
    fn preserves_modified_or_replaced_files() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let controls = root.join(FILES[0]);
        let graphics = root.join(FILES[1]);
        fs::write(&controls, CONTROLS).unwrap();
        fs::write(&graphics, GRAPHICS).unwrap();
        let files = PlayerFiles::inspect(root).unwrap();
        fs::write(
            &controls,
            b"[meta]\nversion=1\n[options]\nmouse_sensitivity=2.0\n",
        )
        .unwrap();
        fs::rename(&graphics, root.join("backup.cfg")).unwrap();
        fs::write(&graphics, GRAPHICS).unwrap();
        assert_eq!(files.remove().unwrap(), 2);
        assert!(graphics.exists());
        assert!(controls.exists());
    }

    #[test]
    fn refuses_unrecognized_files_hardlinks_and_named_streams() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let graphics = root.join(FILES[1]);
        fs::write(&graphics, b"[unrelated]\nfullscreen=false\n").unwrap();
        assert!(PlayerFiles::inspect(root).is_err());
        fs::write(&graphics, GRAPHICS).unwrap();
        let hardlink = root.join("also.cfg");
        fs::hard_link(&graphics, &hardlink).unwrap();
        assert!(PlayerFiles::inspect(root).is_err());
        fs::remove_file(&hardlink).unwrap();
        if fs::write(root.join("graphics_settings.cfg:secret"), b"keep").is_ok() {
            assert!(PlayerFiles::inspect(root).is_err());
        }
        assert_eq!(fs::read(&graphics).unwrap(), GRAPHICS);
    }

    #[test]
    fn refuses_redirected_profile() {
        let tmp = tempfile::tempdir().unwrap();
        let other = tmp.path().join("other");
        let root = tmp.path().join("Smoking Godot");
        fs::create_dir(&other).unwrap();
        fs::write(other.join(FILES[0]), CONTROLS).unwrap();
        crate::maintenance::tests::create_junction(&root, &other);
        let result = PlayerFiles::inspect(&root);
        fs::remove_dir(&root).unwrap();
        assert!(result.is_err());
        assert_eq!(fs::read(other.join(FILES[0])).unwrap(), CONTROLS);
    }
}
