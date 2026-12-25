#![windows_subsystem = "windows"]
mod content;
#[path = "windows/download.rs"]
mod download;
mod download_data;
#[path = "windows/install.rs"]
mod install;
mod maintenance;
mod owned;
mod package;
#[path = "windows/platform.rs"]
mod platform;
#[path = "windows/player_files.rs"]
mod player_files;
#[path = "windows/registration.rs"]
mod registration;
#[path = "windows/shortcut.rs"]
mod shortcut;
#[path = "windows/uninstall.rs"]
mod uninstall;
#[path = "windows/view.rs"]
mod view;
#[path = "windows/dialog.rs"]
mod wizard;
use std::{env, process::Command, ptr};
use windows_sys::Win32::{
    Foundation::*, System::Threading::CreateMutexW, UI::WindowsAndMessaging::*,
};
const PIN: &str = match option_env!("SG_MANIFEST_HASH") {
    Some(s) => s,
    None => "",
};

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
fn dialog(text: &str, flags: u32) -> i32 {
    unsafe {
        MessageBoxW(
            ptr::null_mut(),
            wide(text).as_ptr(),
            wide("Smokin' Guns").as_ptr(),
            flags,
        )
    }
}
fn confirm_removal(exe: &std::path::Path, manifest: &package::Manifest) -> Result<bool, String> {
    let root = exe.parent().unwrap().join("GameData");
    if dialog(
        &format!(
            "Uninstall this copy of Smokin' Guns?\n\nRemove verified game files from\n{}\n\nKeep originals, prepared content, settings, saves and unrelated files. The running launcher and any shortcuts remain for you to delete after closing.",
            root.display()
        ),
        MB_YESNO | MB_DEFBUTTON2 | MB_ICONWARNING,
    ) != IDYES
    {
        return Ok(false);
    }
    let report = maintenance::uninstall(exe, manifest, PIN)?;
    let extra = if let Some((path, why)) = report.preserved.first() {
        format!(
            "\n\n{} package files kept for safety, including {path} ({why}).",
            report.preserved.len()
        )
    } else {
        String::new()
    };
    dialog(
        &format!(
            "Removed {} files from GameData.{extra}\n\nAfter closing, delete Smokin' Guns.exe and its shortcut. Any empty folders can also be removed.",
            report.removed.len()
        ),
        MB_OK | MB_ICONINFORMATION,
    );
    Ok(true)
}
fn play_args(args: &[std::ffi::OsString]) -> Vec<std::ffi::OsString> {
    let mut kept = Vec::new();
    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        if arg == "--content-source" {
            iter.next();
        } else if arg != "--content-setup"
            && !arg.to_string_lossy().starts_with("--content-source=")
        {
            kept.push(arg.clone());
        }
    }
    kept
}

#[test]
fn play_consumes_only_the_setup_request() {
    let raw = [
        "--content-setup",
        "--content-store=D:\\Test",
        "--content-source",
        "C:\\Original",
        "--content-source=other",
        "--content-verify=full",
    ]
    .map(std::ffi::OsString::from);
    assert_eq!(play_args(&raw), vec![raw[1].clone(), raw[5].clone()]);
}

fn run(quiet: bool) -> Result<(), String> {
    let exe = env::current_exe().map_err(|_| "Couldn't find Smokin' Guns.exe.")?;
    let flags: Vec<_> = env::args_os().skip(1).collect();
    if install::BUNDLE.is_empty() && flags.first().is_some_and(|a| a == "--desktop-shortcut") {
        if shortcut::existing(&exe).is_none() {
            shortcut::create(&exe)?;
        }
        return Ok(());
    }
    // All v2 builds in a session share the same download staging names.
    let name = wide("Local\\SmokinGuns-Portable-Setup");
    let finishing = flags.first().is_some_and(|a| a == "--finish-uninstall");
    let managing = flags.first().is_some_and(|a| a == "--finish-manage");
    let mut lock = ptr::null_mut();
    for _ in 0..if finishing || managing { 100 } else { 1 } {
        let candidate = unsafe { CreateMutexW(ptr::null(), 0, name.as_ptr()) };
        if candidate.is_null() {
            break;
        }
        if unsafe { GetLastError() } != ERROR_ALREADY_EXISTS {
            lock = candidate;
            break;
        }
        unsafe {
            CloseHandle(candidate);
        }
        if finishing || managing {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
    }
    if lock.is_null() {
        return Err(
            "Smokin' Guns is already open. Switch to the game or wait for it to close.".into(),
        );
    }
    if !install::BUNDLE.is_empty() {
        return install::setup(quiet, lock);
    }
    if finishing {
        return install::finish_removal(quiet);
    }
    // A Manage shortcut starts its UI from outside the install directory.
    // Resolve the application from the verified registration, never a CLI path.
    let exe = if managing {
        install::helper_install(quiet)?.join(install::GAME)
    } else {
        exe
    };
    let app = exe.parent().ok_or("Couldn't open the game folder.")?;
    let root = app.join("GameData");
    let installed = install::installed(app)?;
    // Explorer can expand short names in a shortcut. Keep the exact registered path
    // for the importer's path budget and the installed store.
    let registered = if installed {
        registration::location()?
    } else {
        None
    };
    let app = registered.as_deref().unwrap_or(app);
    if flags.first().is_some_and(|a| a == "--uninstall") {
        return install::request_removal(app, quiet);
    }
    let manage = managing
        || flags.first().is_some_and(|a| a == "--manage")
        || (!quiet
            && unsafe { windows_sys::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState(16) }
                < 0);
    let manifest = loop {
        match package::load(&root, PIN).and_then(|m| {
            package::preflight(&root, &m, true)?;
            Ok(m)
        }) {
            Ok(m) => break m,
            Err(reason) => {
                if installed {
                    return Err(format!(
                        "{reason}\n\nRun Smokin' Guns Setup.exe again to repair the application. Your original 1.1 files and saves are safe."
                    ));
                }
                if manage
                    && !quiet
                    && let Ok(m) = package::load(&root, PIN)
                    && dialog(
                        &format!(
                            "{reason}\n\nThis copy is incomplete. Extract a fresh ZIP to play. Would you like to review uninstall options for the remaining files?"
                        ),
                        MB_YESNO | MB_DEFBUTTON2 | MB_ICONWARNING,
                    ) == IDYES
                {
                    confirm_removal(&exe, &m)?;
                    return Ok(());
                }
                let detail = format!(
                    "{reason}\n\nExtract the entire Windows ZIP into a new folder. Keep Smokin' Guns.exe next to GameData. Your original game files and saves are safe.\n\nRetry checks this folder again."
                );
                if quiet || dialog(&detail, MB_RETRYCANCEL | MB_ICONWARNING) != IDRETRY {
                    return Err(String::new());
                }
            }
        }
    };
    let mut mode = match flags.first().and_then(|s| s.to_str()) {
        Some("--check-package") => return Ok(()),
        Some("--manage") => "manage",
        Some("--setup") => "setup",
        _ => "play",
    };
    let raw = flags.splitn(2, |a| a == "--").nth(1).unwrap_or_default();
    let mut args: Vec<_> = raw
        .iter()
        .filter(|a| *a != "--content-setup")
        .cloned()
        .collect();
    if raw.iter().any(|a| a == "--content-setup") {
        mode = "setup";
    }
    if manage {
        mode = "manage";
    }
    // The installed UI owns exactly one destination. Keep the existing
    // developer CLI for explicit nonstandard stores and importer overrides,
    // including its own validation and restart contract.
    let native = installed
        && !args.iter().any(|arg| {
            let arg = arg.to_string_lossy();
            matches!(
                arg.split('=').next(),
                Some("--content-store" | "--content-importer")
            )
        });
    if native && mode == "play" && !platform::ready(app) {
        mode = "setup";
    }
    loop {
        if native && mode != "play" {
            if quiet && install::fixture().is_none() {
                return Err("Open Smokin' Guns to complete setup.".into());
            }
            if mode == "manage" && !managing {
                return install::request_manage(app, quiet, &flags);
            }
            let hint = args
                .iter()
                .enumerate()
                .find_map(|(i, a)| {
                    if a == "--content-source" {
                        args.get(i + 1).map(std::path::PathBuf::from)
                    } else {
                        a.to_str()?
                            .strip_prefix("--content-source=")
                            .map(std::path::PathBuf::from)
                    }
                })
                .filter(|p| p.is_absolute());
            let entry = if mode == "manage" {
                wizard::Mode::Manage
            } else {
                wizard::Mode::Source
            };
            match wizard::show(app.into(), entry, hint)? {
                wizard::Action::Cancel => return Ok(()),
                wizard::Action::Play(_) => {
                    install::check_install(app)?;
                    args = play_args(&args);
                    mode = "play";
                }
            }
        }
        let mut child = Command::new(root.join(package::ENGINE));
        child
            .current_dir(&root)
            .env("SG_SETUP_V2", "1")
            .env("SG_SETUP_ART", root.join("Setup"))
            .env("SG_SETUP_APP_ROOT", app)
            .env("SG_SETUP_VERSION", &manifest.version)
            .env(
                "SG_SETUP_SHORTCUT_PATH",
                shortcut::existing(&exe).unwrap_or_default(),
            )
            .env("SG_SETUP_MODE", mode);
        child.env("SG_WINDOWS_INSTALL", if installed { "1" } else { "0" });
        child.env("SG_NATIVE_SETUP", if native { "1" } else { "0" });
        if quiet {
            child.args(["--audio-driver", "Dummy"]);
            for flag in &flags {
                if flag == "--headless" {
                    child.arg(flag);
                }
            }
            if let Some(log) = env::var_os("SG_SETUP_TEST_LOG") {
                child.arg("--log-file").arg(log);
            }
            if let Ok(count) = env::var("SG_SETUP_TEST_FRAMES")
                && let Ok(n) = count.parse::<u32>()
            {
                child.arg("--quit-after").arg(n.to_string());
            }
        }
        child.arg("--");
        if mode != "play" {
            child.arg("--content-setup");
        }
        child.args(&args);
        let initial = if installed {
            owned::before(app).ok()
        } else {
            None
        };
        let result = child
            .status()
            .map_err(|e| format!("Windows couldn't open the game.\n{e}"))?;
        if let Some(snapshot) = initial
            && let Err(e) = owned::after(app, snapshot, result.code())
            && !quiet
        {
            dialog(
                &format!("Some new files may need to be removed manually when you uninstall.\n{e}"),
                MB_OK | MB_ICONWARNING,
            );
        }
        match result.code() {
            Some(0) => return Ok(()),
            Some(40) => {
                args = play_args(&args);
                mode = "play";
            }
            Some(41) => mode = "manage",
            Some(42) => mode = "setup",
            Some(43) if mode == "manage" && !quiet => {
                if installed {
                    return install::request_removal(app, quiet);
                }
                if confirm_removal(&exe, &manifest)? {
                    return Ok(());
                }
            }
            _ => {
                return Err(format!(
                    "The game closed unexpectedly ({result}).\nOpen Smokin' Guns while holding Shift to check setup or repair game content."
                ));
            }
        }
    }
}

fn main() {
    let quiet = env::var_os("SMOKING_HIDDEN_RUN").is_some_and(|v| v == "1")
        || env::args_os().nth(1).is_some_and(|a| {
            a == "--check-package" || a == "--desktop-shortcut" || a == "--headless"
        });
    if let Err(detail) = run(quiet) {
        if quiet && let Some(root) = install::fixture() {
            let _ = std::fs::write(root.join("failure.txt"), &detail);
        }
        if !detail.is_empty() && !quiet {
            dialog(&detail, MB_OK | MB_ICONWARNING);
        }
        std::process::exit(1);
    }
}
