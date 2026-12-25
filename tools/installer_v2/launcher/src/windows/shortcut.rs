//! Current-user Windows shell links. New links never overwrite an existing name.
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::ErrorKind;
use std::os::windows::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use windows::Win32::System::Com::{
    CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED, CoCreateInstance, CoInitializeEx,
    CoTaskMemFree, CoUninitialize, IPersistFile, STGM_READ,
};
use windows::Win32::UI::Shell::{
    FOLDERID_Desktop, FOLDERID_Programs, IShellLinkW, KF_FLAG_DEFAULT, SHGetKnownFolderPath,
    SLGP_RAWPATH, ShellLink,
};
use windows::core::{GUID, Interface, PCWSTR};

const DESKTOP_LINK: &str = "Smokin' Guns.lnk";
const MENU_FOLDER: &str = "Smokin' Guns";
const PLAY_LINK: &str = "Play Smokin' Guns.lnk";
const MANAGE_LINK: &str = "Manage Smokin' Guns.lnk";
const MANAGE_ARG: &str = "--manage";
const MANAGE_ICON: &str = "GameData/Setup/manage.ico";

struct ComGuard(bool);
impl ComGuard {
    fn init() -> Result<Self, String> {
        // An existing apartment of another type is usable and is not ours to uninitialize.
        let hr = unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED) };
        if hr.is_ok() {
            Ok(Self(true))
        } else if hr.0 as u32 == 0x80010106 {
            Ok(Self(false))
        } else {
            Err(format!("Could not initialize Windows shortcuts. {hr:?}"))
        }
    }
}
impl Drop for ComGuard {
    fn drop(&mut self) {
        if self.0 {
            unsafe { CoUninitialize() }
        }
    }
}

pub(super) fn wide(value: &OsStr) -> Result<Vec<u16>, String> {
    let mut value: Vec<u16> = value.encode_wide().collect();
    if value.contains(&0) {
        return Err("The Windows path or value contains a null character.".into());
    }
    value.push(0);
    Ok(value)
}

pub(super) fn fixture_root() -> Result<Option<PathBuf>, String> {
    fixture_root_from(
        std::env::var_os("SMOKING_HIDDEN_RUN").is_some_and(|v| v == "1"),
        std::env::var_os("SG_WIN_FIXTURE"),
    )
}

fn fixture_root_from(hidden: bool, path: Option<OsString>) -> Result<Option<PathBuf>, String> {
    match (hidden, path) {
        (false, None) => Ok(None),
        (true, Some(path)) => {
            let path = PathBuf::from(path);
            if !path.is_absolute() || !path.is_dir() {
                return Err("SG_WIN_FIXTURE must name an existing absolute directory.".into());
            }
            Ok(Some(path))
        }
        (true, None) => Err("A hidden run needs SG_WIN_FIXTURE for Windows integration.".into()),
        (false, Some(_)) => Err("SG_WIN_FIXTURE requires SMOKING_HIDDEN_RUN=1.".into()),
    }
}

pub(crate) fn known_folder(id: &GUID, label: &str) -> Result<PathBuf, String> {
    unsafe {
        let ptr = SHGetKnownFolderPath(id, KF_FLAG_DEFAULT, None)
            .map_err(|e| format!("Could not find your {label}. {e}"))?;
        let path = PathBuf::from(OsString::from_wide(ptr.as_wide()));
        CoTaskMemFree(Some(ptr.0.cast()));
        Ok(path)
    }
}

fn desktop(fixture: Option<&Path>) -> Result<PathBuf, String> {
    match fixture {
        Some(root) => Ok(root.join("Desktop")),
        None => known_folder(&FOLDERID_Desktop, "Desktop"),
    }
}

fn start_menu(fixture: Option<&Path>) -> Result<PathBuf, String> {
    let programs = match fixture {
        Some(root) => root.join("Programs"),
        None => known_folder(&FOLDERID_Programs, "Start menu")?,
    };
    Ok(programs.join(MENU_FOLDER))
}

fn shell_link() -> Result<IShellLinkW, String> {
    unsafe { CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER) }
        .map_err(|e| format!("Could not open Windows shortcut service. {e}"))
}

fn from_buffer(value: &[u16]) -> OsString {
    let len = value.iter().position(|&c| c == 0).unwrap_or(value.len());
    OsString::from_wide(&value[..len])
}

pub(super) fn same_path(left: &Path, right: &Path) -> bool {
    left == right
        || match (left.canonicalize(), right.canonicalize()) {
            (Ok(a), Ok(b)) => a == b,
            _ => false,
        }
}

fn matching(link_path: &Path, exe: &Path, arguments: &str) -> bool {
    if !fs::symlink_metadata(link_path).is_ok_and(|m| m.is_file()) {
        return false;
    }
    let Ok(path_wide) = wide(link_path.as_os_str()) else {
        return false;
    };
    let Ok(link) = shell_link() else { return false };
    let Ok(persist) = link.cast::<IPersistFile>() else {
        return false;
    };
    unsafe {
        if persist.Load(PCWSTR(path_wide.as_ptr()), STGM_READ).is_err() {
            return false;
        }
        let mut target = vec![0u16; 32768];
        let mut args = vec![0u16; 32768];
        if link
            .GetPath(&mut target, std::ptr::null_mut(), SLGP_RAWPATH.0 as u32)
            .is_err()
            || link.GetArguments(&mut args).is_err()
        {
            return false;
        }
        let target = PathBuf::from(from_buffer(&target));
        target.is_absolute() && same_path(&target, exe) && from_buffer(&args) == arguments
    }
}

fn existing_in(folder: &Path, exe: &Path) -> Option<PathBuf> {
    let _com = ComGuard::init().ok()?;
    let path = folder.join(DESKTOP_LINK);
    matching(&path, exe, "").then_some(path)
}

/// Find a no-argument shortcut to this executable on the current user's desktop.
pub fn existing(exe: &Path) -> Option<PathBuf> {
    existing_in(&desktop(fixture_root().ok()?.as_deref()).ok()?, exe)
}

fn create_link(target: &Path, exe: &Path, arguments: &str, icon: &Path) -> Result<(), String> {
    if !exe.is_absolute() || !exe.is_file() {
        return Err("The game application could not be found at its expected location.".into());
    }
    let workdir = exe
        .parent()
        .ok_or("The application folder could not be found.")?;
    let folder = target
        .parent()
        .ok_or("The shortcut folder could not be found.")?;
    fs::create_dir_all(folder).map_err(|e| {
        format!(
            "Could not open the shortcut folder {}. {e}",
            folder.display()
        )
    })?;
    let temporary = tempfile::Builder::new()
        .prefix(".sg-shortcut-")
        .suffix(".lnk")
        .tempfile_in(folder)
        .map_err(|e| format!("Could not prepare a shortcut. {e}"))?
        .into_temp_path();
    let link = shell_link()?;
    let exe_wide = wide(exe.as_os_str())?;
    let work_wide = wide(workdir.as_os_str())?;
    let args_wide = wide(OsStr::new(arguments))?;
    let icon_wide = wide(icon.as_os_str())?;
    let temp_wide = wide(temporary.as_os_str())?;
    unsafe {
        link.SetPath(PCWSTR(exe_wide.as_ptr()))
            .map_err(|e| e.to_string())?;
        link.SetWorkingDirectory(PCWSTR(work_wide.as_ptr()))
            .map_err(|e| e.to_string())?;
        link.SetArguments(PCWSTR(args_wide.as_ptr()))
            .map_err(|e| e.to_string())?;
        link.SetIconLocation(PCWSTR(icon_wide.as_ptr()), 0)
            .map_err(|e| e.to_string())?;
        let persist: IPersistFile = link
            .cast()
            .map_err(|e| format!("Could not save shortcut. {e}"))?;
        persist
            .Save(PCWSTR(temp_wide.as_ptr()), false)
            .map_err(|e| format!("Could not save shortcut. {e}"))?;
    }
    temporary.persist_noclobber(target).map_err(|e| {
        if e.error.kind() == ErrorKind::AlreadyExists {
            format!(
                "A file already exists at {}. Please rename it and try again.",
                target.display()
            )
        } else {
            format!(
                "Could not create the shortcut {}. {}",
                target.display(),
                e.error
            )
        }
    })
}

fn create_in(folder: &Path, exe: &Path) -> Result<PathBuf, String> {
    let _com = ComGuard::init()?;
    let target = folder.join(DESKTOP_LINK);
    create_link(&target, exe, "", exe)?;
    Ok(target)
}

/// Create the desktop link without overwriting any existing file.
pub fn create(exe: &Path) -> Result<PathBuf, String> {
    create_in(&desktop(fixture_root()?.as_deref())?, exe)
}

fn remove_matching(path: &Path, exe: &Path, args: &str) -> Result<bool, String> {
    if !matching(path, exe, args) {
        return Ok(false);
    }
    match fs::remove_file(path) {
        Ok(()) => Ok(true),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(false),
        Err(e) => Err(format!("Could not remove shortcut {}. {e}", path.display())),
    }
}

pub(super) struct NewLinks<'a> {
    _com: ComGuard,
    exe: &'a Path,
    menu: PathBuf,
    menu_existed: bool,
    added: Vec<(PathBuf, &'static str)>,
}

impl NewLinks<'_> {
    fn ensure(&mut self, path: PathBuf, args: &'static str, icon: &Path) -> Result<(), String> {
        if !matching(&path, self.exe, args) {
            create_link(&path, self.exe, args, icon)?;
            self.added.push((path, args));
        }
        Ok(())
    }

    pub(super) fn commit(mut self) {
        self.added.clear();
        self.menu_existed = true;
    }
}

impl Drop for NewLinks<'_> {
    fn drop(&mut self) {
        for (path, args) in &self.added {
            let _ = remove_matching(path, self.exe, args);
        }
        if !self.menu_existed {
            let _ = fs::remove_dir(&self.menu);
        }
    }
}

pub(super) fn install<'a>(
    fixture: Option<&Path>,
    exe: &'a Path,
    add_desktop: bool,
) -> Result<NewLinks<'a>, String> {
    let menu = start_menu(fixture)?;
    let icon = exe.with_file_name(MANAGE_ICON);
    if !icon.is_file() {
        return Err(format!(
            "The Manage shortcut icon is missing at {}.",
            icon.display()
        ));
    }
    let mut new_links = NewLinks {
        _com: ComGuard::init()?,
        exe,
        menu_existed: menu.exists(),
        menu,
        added: Vec::new(),
    };
    new_links.ensure(new_links.menu.join(PLAY_LINK), "", exe)?;
    new_links.ensure(new_links.menu.join(MANAGE_LINK), MANAGE_ARG, &icon)?;
    if add_desktop {
        let path = desktop(fixture)?.join(DESKTOP_LINK);
        if !path.try_exists().map_err(|e| e.to_string())? || matching(&path, exe, "") {
            new_links.ensure(path, "", exe)?;
        }
    }
    Ok(new_links)
}

pub(super) fn remove(fixture: Option<&Path>, exe: &Path) -> Result<(), String> {
    let _com = ComGuard::init()?;
    let menu = start_menu(fixture)?;
    let play = remove_matching(&menu.join(PLAY_LINK), exe, "")?;
    let manage = remove_matching(&menu.join(MANAGE_LINK), exe, MANAGE_ARG)?;
    if play || manage {
        // A group containing unrelated shortcuts belongs to the user.
        let _ = fs::remove_dir(&menu);
    }
    remove_matching(&desktop(fixture)?.join(DESKTOP_LINK), exe, "")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_unicode_spaces_and_conflict() {
        let temp = tempfile::tempdir().unwrap();
        let desktop = temp.path().join("Desktop ü");
        let folder = temp.path().join("Game 中文 space");
        fs::create_dir(&desktop).unwrap();
        fs::create_dir(&folder).unwrap();
        let exe = folder.join("Smokin' Guns.exe");
        fs::write(&exe, b"fixture").unwrap();
        let path = create_in(&desktop, &exe).unwrap();
        assert_eq!(existing_in(&desktop, &exe), Some(path.clone()));
        let before = fs::read(&path).unwrap();
        assert!(
            create_in(&desktop, &exe)
                .unwrap_err()
                .contains("already exists")
        );
        assert_eq!(fs::read(path).unwrap(), before);
    }

    #[test]
    fn unrelated_file_is_not_overwritten() {
        let temp = tempfile::tempdir().unwrap();
        let exe = temp.path().join("game.exe");
        fs::write(&exe, b"fixture").unwrap();
        let conflict = temp.path().join(DESKTOP_LINK);
        fs::write(&conflict, b"keep me").unwrap();
        assert!(existing_in(temp.path(), &exe).is_none());
        assert!(create_in(temp.path(), &exe).is_err());
        assert_eq!(fs::read(conflict).unwrap(), b"keep me");
    }

    #[test]
    fn fixture_requires_hidden_run_and_absolute_directory() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().as_os_str().to_os_string();
        assert!(fixture_root_from(false, None).unwrap().is_none());
        assert!(fixture_root_from(true, None).is_err());
        assert!(fixture_root_from(false, Some(path.clone())).is_err());
        assert!(fixture_root_from(true, Some("relative".into())).is_err());
        assert_eq!(
            fixture_root_from(true, Some(path)).unwrap().as_deref(),
            Some(temp.path())
        );
    }

    #[test]
    fn start_links_include_manage_arguments_and_icon() {
        let temp = tempfile::tempdir().unwrap();
        let exe = temp.path().join("Game with spaces/Smokin' Guns.exe");
        let icon = exe.with_file_name(MANAGE_ICON);
        fs::create_dir_all(icon.parent().unwrap()).unwrap();
        fs::write(&exe, b"fixture").unwrap();
        fs::write(&icon, b"icon").unwrap();
        let fixture = Some(temp.path());
        install(fixture, &exe, false).unwrap().commit();
        let menu = start_menu(fixture).unwrap();
        let desktop = desktop(fixture).unwrap();
        assert!(!desktop.exists());

        let _com = ComGuard::init().unwrap();
        let manage = menu.join(MANAGE_LINK);
        assert!(matching(&menu.join(PLAY_LINK), &exe, ""));
        assert!(matching(&manage, &exe, MANAGE_ARG));
        assert!(!matching(&manage, &exe, ""));
        let link = shell_link().unwrap();
        let persist: IPersistFile = link.cast().unwrap();
        let path = wide(manage.as_os_str()).unwrap();
        let mut location = vec![0; 32768];
        let mut index = -1;
        unsafe {
            persist.Load(PCWSTR(path.as_ptr()), STGM_READ).unwrap();
            link.GetIconLocation(&mut location, &mut index).unwrap();
        }
        assert!(same_path(Path::new(&from_buffer(&location)), &icon));
        assert_eq!(index, 0);
        drop(persist);
        drop(link);

        let before = fs::read(&manage).unwrap();
        install(fixture, &exe, true).unwrap().commit();
        assert_eq!(fs::read(&manage).unwrap(), before);
        assert!(existing_in(&desktop, &exe).is_some());

        // Replace one entry with a shortcut the user intentionally gave other arguments.
        fs::remove_file(&manage).unwrap();
        create_link(&manage, &exe, "--other", &icon).unwrap();
        let unrelated = desktop.join("User.lnk");
        fs::write(&unrelated, b"keep me").unwrap();
        remove(fixture, &exe).unwrap();
        assert!(!menu.join(PLAY_LINK).exists());
        assert!(matching(&manage, &exe, "--other"));
        assert!(!desktop.join(DESKTOP_LINK).exists());
        assert_eq!(fs::read(unrelated).unwrap(), b"keep me");
    }

    #[test]
    fn shortcut_collision_rolls_back_only_the_new_links() {
        let temp = tempfile::tempdir().unwrap();
        let exe = temp.path().join("Smokin' Guns.exe");
        let icon = exe.with_file_name(MANAGE_ICON);
        fs::create_dir_all(icon.parent().unwrap()).unwrap();
        fs::write(&exe, b"fixture").unwrap();
        fs::write(&icon, b"icon").unwrap();
        let fixture = Some(temp.path());
        let menu = start_menu(fixture).unwrap();
        fs::create_dir_all(&menu).unwrap();
        let conflict = menu.join(MANAGE_LINK);
        fs::write(&conflict, b"keep me").unwrap();
        assert!(install(fixture, &exe, true).is_err());
        assert!(!menu.join(PLAY_LINK).exists());
        assert!(!desktop(fixture).unwrap().exists());
        assert_eq!(fs::read(conflict).unwrap(), b"keep me");
    }
}
