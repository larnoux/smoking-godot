//! The per-user Installed Apps entry for the native Windows launcher.
use crate::shortcut::{self, same_path, wide};
use sha2::{Digest, Sha256};
use std::ffi::{OsStr, OsString};
use std::io;
use std::os::windows::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};
use windows_sys::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_SUCCESS};
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, KEY_QUERY_VALUE, KEY_SET_VALUE, REG_CREATED_NEW_KEY,
    REG_OPTION_NON_VOLATILE, REG_OPTION_VOLATILE, REG_SZ, RRF_RT_REG_SZ, RegCloseKey,
    RegCreateKeyExW, RegDeleteKeyW, RegGetValueW, RegOpenKeyExW, RegSetValueExW,
};

const UNINSTALL_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\SmokinGunsGodot";
const EXE: &str = "Smokin' Guns.exe";
const NAME: &str = "Smokin' Guns";
const LOCATION: &str = "InstallLocation";

fn missing(code: u32) -> bool {
    matches!(code, ERROR_FILE_NOT_FOUND | ERROR_PATH_NOT_FOUND)
}

fn check(code: u32, action: &str) -> Result<(), String> {
    if code != ERROR_SUCCESS {
        return Err(format!(
            "Could not {action} the Windows install registration. {}",
            io::Error::from_raw_os_error(code as i32)
        ));
    }
    Ok(())
}

struct Key(HKEY);

impl Drop for Key {
    fn drop(&mut self) {
        unsafe { RegCloseKey(self.0) };
    }
}

impl Key {
    fn get(&self, name: &str) -> Result<OsString, String> {
        let name = wide(OsStr::new(name))?;
        let mut value = vec![0u16; 32768];
        let mut bytes = 65536;
        check(
            unsafe {
                RegGetValueW(
                    self.0,
                    null(),
                    name.as_ptr(),
                    RRF_RT_REG_SZ,
                    null_mut(),
                    value.as_mut_ptr().cast(),
                    &mut bytes,
                )
            },
            "read",
        )?;
        let value = &value[..bytes as usize / 2];
        let value = value
            .strip_suffix(&[0])
            .filter(|value| bytes.is_multiple_of(2) && !value.contains(&0))
            .ok_or("Windows returned an invalid install registration string.")?;
        Ok(OsString::from_wide(value))
    }

    fn set(&self, name: &str, value: &OsStr) -> Result<(), String> {
        let name = wide(OsStr::new(name))?;
        let value = wide(value)?;
        let bytes = u32::try_from(value.len() * 2)
            .map_err(|_| "The Windows install registration value is too large.")?;
        check(
            unsafe {
                RegSetValueExW(
                    self.0,
                    name.as_ptr(),
                    0,
                    REG_SZ,
                    value.as_ptr().cast(),
                    bytes,
                )
            },
            "update",
        )
    }

    fn location(&self) -> Result<PathBuf, String> {
        let path = PathBuf::from(self.get(LOCATION)?);
        if !path.is_absolute() {
            return Err("Windows returned an invalid registered install location.".into());
        }
        Ok(path)
    }
}

struct Registration<'a> {
    name: Vec<u16>,
    fixture: Option<&'a Path>,
}

impl<'a> Registration<'a> {
    fn new(fixture: Option<&'a Path>) -> Result<Self, String> {
        let name = match fixture {
            None => UNINSTALL_KEY.to_owned(),
            Some(root) => {
                let canonical = root
                    .canonicalize()
                    .map_err(|e| format!("Could not open the Windows fixture directory. {e}"))?;
                let mut digest = Sha256::new();
                for unit in canonical.as_os_str().encode_wide() {
                    digest.update(unit.to_le_bytes());
                }
                format!(
                    r"Software\SmokinGunsGodot-Setup-Test-{:x}",
                    digest.finalize()
                )
            }
        };
        Ok(Self {
            name: wide(OsStr::new(&name))?,
            fixture,
        })
    }

    fn open(&self) -> Result<Option<Key>, String> {
        self.open_with(KEY_QUERY_VALUE)
    }

    fn open_with(&self, access: u32) -> Result<Option<Key>, String> {
        let mut key = null_mut();
        let code =
            unsafe { RegOpenKeyExW(HKEY_CURRENT_USER, self.name.as_ptr(), 0, access, &mut key) };
        if missing(code) {
            return Ok(None);
        }
        check(code, "open")?;
        Ok(Some(Key(key)))
    }

    fn create(&self) -> Result<(Key, bool), String> {
        let mut key = null_mut();
        let mut disposition = 0;
        let options = if self.fixture.is_some() {
            REG_OPTION_VOLATILE
        } else {
            REG_OPTION_NON_VOLATILE
        };
        check(
            unsafe {
                RegCreateKeyExW(
                    HKEY_CURRENT_USER,
                    self.name.as_ptr(),
                    0,
                    null(),
                    options,
                    KEY_QUERY_VALUE | KEY_SET_VALUE,
                    null(),
                    &mut key,
                    &mut disposition,
                )
            },
            "create",
        )?;
        Ok((Key(key), disposition == REG_CREATED_NEW_KEY))
    }

    fn delete(&self) -> Result<(), String> {
        // This deletes one key with no subkeys. It never clears the uninstall tree.
        let code = unsafe { RegDeleteKeyW(HKEY_CURRENT_USER, self.name.as_ptr()) };
        if missing(code) {
            return Ok(());
        }
        check(code, "remove")
    }

    fn location(&self) -> Result<Option<PathBuf>, String> {
        self.open()?.map(|key| key.location()).transpose()
    }

    fn display_version(&self, app: &Path) -> Option<String> {
        let key = self.open().ok()??;
        if !same_path(&key.location().ok()?, app) {
            return None;
        }
        key.get("DisplayVersion").ok()?.into_string().ok()
    }

    fn install(&self, app: &Path, version: &str, desktop: bool) -> Result<(), String> {
        if !app.is_absolute() {
            return Err("The install location must be an absolute path.".into());
        }
        if let Some(previous) = self.location()?
            && !same_path(&previous, app)
        {
            return Err(format!(
                "Smokin' Guns is already registered at {}.",
                previous.display()
            ));
        }

        let exe = app.join(EXE);
        let links = shortcut::install(self.fixture, &exe, desktop)?;
        let (key, created) = self.create()?;
        let result = set_install_values(&key, created, app, &exe, version);
        drop(key);
        if let Err(error) = result {
            if created && let Err(cleanup) = self.delete() {
                return Err(format!("{error} {cleanup}"));
            }
            return Err(error);
        }
        links.commit();
        Ok(())
    }

    fn remove(&self, app: &Path) -> Result<(), String> {
        if !app.is_absolute() {
            return Err("The install location must be an absolute path.".into());
        }
        shortcut::remove(self.fixture, &app.join(EXE))?;
        if let Some(previous) = self.location()?
            && same_path(&previous, app)
        {
            self.delete()?;
        }
        Ok(())
    }
}

// Source hints remain local to this registration, never authorize an
// import, and disappear with the uninstall key. Do not create a new key.
pub fn source_hint(app: &Path) -> Option<PathBuf> {
    let key = Registration::new(shortcut::fixture_root().ok()?.as_deref())
        .ok()?
        .open()
        .ok()??;
    if !same_path(&key.location().ok()?, app) {
        return None;
    }
    let path = PathBuf::from(key.get("OriginalSource").ok()?);
    (path.is_absolute() && !path.to_string_lossy().starts_with(['/', '\\'])).then_some(path)
}
pub fn remember_source(app: &Path, path: &Path) -> Result<(), String> {
    if let Some(key) = Registration::new(shortcut::fixture_root()?.as_deref())?
        .open_with(KEY_QUERY_VALUE | KEY_SET_VALUE)?
        && same_path(&key.location()?, app)
        && path.is_absolute()
    {
        key.set("OriginalSource", path.as_os_str())?;
    }
    Ok(())
}

fn set_install_values(
    key: &Key,
    created: bool,
    app: &Path,
    exe: &Path,
    version: &str,
) -> Result<(), String> {
    if !created && !same_path(&key.location()?, app) {
        return Err("The current Windows install registration belongs to another location.".into());
    }

    let mut command = OsString::from("\"");
    command.push(exe);
    command.push("\" --uninstall");
    let mut icon = OsString::from("\"");
    icon.push(exe);
    icon.push("\",0");

    key.set(LOCATION, app.as_os_str())?;
    key.set("UninstallString", &command)?;
    key.set("DisplayIcon", &icon)?;
    key.set("DisplayVersion", OsStr::new(version))?;
    key.set("DisplayName", OsStr::new(NAME))
}

pub fn location() -> Result<Option<PathBuf>, String> {
    Registration::new(shortcut::fixture_root()?.as_deref())?.location()
}

pub fn display_version(app: &Path) -> Option<String> {
    Registration::new(shortcut::fixture_root().ok()?.as_deref())
        .ok()?
        .display_version(app)
}

pub fn install(app: &Path, version: &str, desktop: bool) -> Result<(), String> {
    Registration::new(shortcut::fixture_root()?.as_deref())?.install(app, version, desktop)
}

pub fn remove(app: &Path) -> Result<(), String> {
    Registration::new(shortcut::fixture_root()?.as_deref())?.remove(app)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    struct TestRegistration<'a>(Registration<'a>);

    impl Drop for TestRegistration<'_> {
        fn drop(&mut self) {
            let _ = self.0.delete();
        }
    }

    #[test]
    fn registry_values_are_unicode_and_cleanup_matches_location() {
        let fixture = tempfile::tempdir().unwrap();
        let guard = TestRegistration(Registration::new(Some(fixture.path())).unwrap());
        let registration = &guard.0;
        let app = fixture.path().join("Game 中文 space");
        let exe = app.join(EXE);
        let icon = app.join("GameData/Setup/manage.ico");
        fs::create_dir_all(icon.parent().unwrap()).unwrap();
        fs::write(&exe, b"fixture").unwrap();
        fs::write(icon, b"icon").unwrap();

        assert_eq!(registration.location().unwrap(), None);
        registration.install(&app, "1.2.0", false).unwrap();
        assert_eq!(registration.location().unwrap(), Some(app.clone()));
        let key = registration.open().unwrap().unwrap();
        assert_eq!(key.get("DisplayName").unwrap(), NAME);
        assert_eq!(key.get("DisplayVersion").unwrap(), "1.2.0");
        assert_eq!(
            key.get("UninstallString").unwrap(),
            OsString::from(format!("\"{}\" --uninstall", exe.display()))
        );
        assert_eq!(
            key.get("DisplayIcon").unwrap(),
            OsString::from(format!("\"{}\",0", exe.display()))
        );
        drop(key);

        let other = fixture.path().join("Another App");
        assert!(registration.install(&other, "0.9", true).is_err());
        registration.remove(&other).unwrap();
        assert_eq!(registration.location().unwrap(), Some(app.clone()));

        registration.install(&app, "1.2.1", true).unwrap();
        let key = registration.open().unwrap().unwrap();
        assert_eq!(key.get("DisplayVersion").unwrap(), "1.2.1");
        assert_eq!(registration.display_version(&app).as_deref(), Some("1.2.1"));
        assert_eq!(registration.display_version(&other), None);
        drop(key);
        registration.remove(&app).unwrap();
        assert_eq!(registration.location().unwrap(), None);
        assert!(!fixture.path().join("Programs/Smokin' Guns").exists());
        assert!(!fixture.path().join("Desktop/Smokin' Guns.lnk").exists());
        registration.remove(&app).unwrap();
    }

    #[test]
    fn registry_failure_rolls_back_fresh_shortcuts_and_key() {
        let fixture = tempfile::tempdir().unwrap();
        let guard = TestRegistration(Registration::new(Some(fixture.path())).unwrap());
        let registration = &guard.0;
        let app = fixture.path().join("Game");
        let icon = app.join("GameData/Setup/manage.ico");
        fs::create_dir_all(icon.parent().unwrap()).unwrap();
        fs::write(app.join(EXE), b"fixture").unwrap();
        fs::write(icon, b"icon").unwrap();
        assert!(
            registration
                .install(&app, "invalid\0version", true)
                .is_err()
        );
        assert_eq!(registration.location().unwrap(), None);
        assert!(!fixture.path().join("Programs/Smokin' Guns").exists());
        assert!(!fixture.path().join("Desktop/Smokin' Guns.lnk").exists());
    }
}
