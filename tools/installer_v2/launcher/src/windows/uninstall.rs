//! An interactive removal plan never takes a path or consent from the CLI.
//! The earlier Alpha profile is outside the installation's ownership ledger.
use crate::{
    install,
    owned::{self, shared::Shared},
    player_files::PlayerFiles,
    shortcut,
};
use std::path::{Path, PathBuf};
use windows::Win32::UI::Shell::{FOLDERID_LocalAppData, FOLDERID_RoamingAppData};

const OWNED: usize = 0;
const EARLIER: usize = 1;
const SETTINGS: usize = 2;
pub(crate) const COUNT: usize = 3;

pub(crate) struct Plan {
    identity: [String; 2],
    earlier: Vec<Shared>,
    player: Option<PlayerFiles>,
    sizes: [u64; COUNT],
    pub(crate) checked: [bool; COUNT],
    unavailable: bool,
}

fn locations() -> Result<(PathBuf, PathBuf), String> {
    if let Some(root) = shortcut::fixture_root()? {
        if install::fixture().as_ref() != Some(&root) {
            return Err("Invalid test profile.".into());
        }
        // Never follow an inherited test LOCALAPPDATA to the shared test donor.
        return Ok((root.join("Local"), root.join("Roaming")));
    }
    Ok((
        shortcut::known_folder(&FOLDERID_LocalAppData, "local application data")?,
        shortcut::known_folder(&FOLDERID_RoamingAppData, "roaming application data")?,
    ))
}

pub(crate) fn size(bytes: u64) -> String {
    match bytes {
        0..=999 => format!("{bytes} B"),
        1000..=999_999 => format!("{} KB", bytes.div_ceil(1000)),
        1_000_000..=999_999_999 => format!("{:.1} MB", bytes as f64 / 1e6),
        _ => format!("{:.2} GB", bytes as f64 / 1e9),
    }
}

impl Plan {
    pub(crate) fn inspect(app: &Path) -> Result<Self, String> {
        let identity = install::removal_identity(app)?;
        let local = owned::imported_bytes(app)?;
        let mut p = Self {
            identity,
            earlier: Vec::new(),
            player: None,
            sizes: [local, 0, 0],
            checked: [local > 0, false, false],
            unavailable: false,
        };
        let Ok((profile, roaming)) = locations() else {
            p.unavailable = true;
            return Ok(p);
        };
        // Only these two exact profile locations belong to the previous
        // importer. The original sibling and arbitrary preference paths do not.
        for name in ["compact47", "content"] {
            let store = profile.join("SmokinGunsGodot").join(name);
            if !store.join("active.json").exists() {
                continue;
            }
            match Shared::inspect(&store) {
                Ok(item) if item.bytes() > 0 => {
                    p.sizes[EARLIER] = p.sizes[EARLIER].saturating_add(item.bytes());
                    p.earlier.push(item);
                }
                _ => p.unavailable = true,
            }
        }
        match PlayerFiles::inspect(&roaming.join("Godot/app_userdata/Smoking Godot")) {
            Ok(player) => {
                p.sizes[SETTINGS] = player.bytes();
                p.player = Some(player);
            }
            Err(_) => p.unavailable = true,
        }
        Ok(p)
    }

    pub(crate) fn rows(&self) -> [Option<(String, String, bool)>; COUNT] {
        let labels = [
            "Remove this installation's assets",
            if self.sizes[OWNED] > 0 {
                "Remove shared game assets"
            } else {
                "Remove imported game assets"
            },
            "Remove player settings",
        ];
        std::array::from_fn(|i| {
            (self.sizes[i] > 0).then(|| (labels[i].into(), size(self.sizes[i]), self.checked[i]))
        })
    }

    pub(crate) fn note(&self) -> String {
        let mut lines = vec![];
        if !self.earlier.is_empty() {
            lines.push("These game assets are shared with earlier Alphas. Removing them may require another import.");
        }
        if self.unavailable {
            lines.push("Unverified files will stay.");
        }
        lines.push("Original 1.1 files will stay.");
        lines.join(" ")
    }

    pub(crate) fn execute(self, app: &Path) -> Result<Vec<(String, String)>, String> {
        // Finish the registered uninstall first. A failed or cancelled
        // uninstall must not remove shared assets or settings.
        let preserved = install::remove_registered(app, &self.identity, self.checked[OWNED])?;
        let mut rows = Vec::new();
        if self.sizes[OWNED] > 0 {
            rows.push((
                "Installed assets".into(),
                if !self.checked[OWNED] {
                    "Kept"
                } else if preserved > 0 {
                    "Some files kept"
                } else {
                    "Removed"
                }
                .into(),
            ));
        }
        if !self.earlier.is_empty() {
            let mut result = "Kept";
            if self.checked[EARLIER] {
                result = "Removed";
                for item in self.earlier {
                    match item.remove() {
                        Ok(0) => (),
                        Ok(_) => result = "Some files kept",
                        Err(_) => result = "Check shared files",
                    }
                }
            }
            let name = if self.sizes[OWNED] > 0 {
                "Shared game assets"
            } else {
                "Imported game assets"
            };
            rows.push((name.into(), result.into()));
        }
        if let Some(player) = self.player
            && self.sizes[SETTINGS] > 0
        {
            let result = if !self.checked[SETTINGS] {
                "Kept"
            } else {
                match player.remove() {
                    Ok(0) => "Removed",
                    _ => "Check settings",
                }
            };
            rows.push(("Player settings".into(), result.into()));
        }
        Ok(rows)
    }
}
