// SPDX-License-Identifier: GPL-2.0-or-later
mod canvas;
mod desktop;
mod dialog;
mod package;
mod preflight;
mod removal;
use dialog::{Dialog, Page};

use package::{GAME, IMPORTER, Installation, LAUNCHER, Payload, Result};
use rustix::fs::{FlockOperation, Mode, OFlags, flock, open};
use std::env;
use std::ffi::OsString;
use std::fs::{self, DirBuilder};
use std::io::{self, IsTerminal, Write};
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

#[derive(Default)]
struct Args {
    action: String,
    yes: bool,
    text: bool,
    headless: bool,
    source: Option<PathBuf>,
}

fn parse() -> Result<Args> {
    let mut result = Args::default();
    let mut args = env::args_os().skip(1);
    while let Some(arg) = args.next() {
        match arg.to_str() {
            Some("-y" | "--yes") => result.yes = true,
            Some("--text") => result.text = true,
            Some("--headless") => result.headless = true,
            Some("--source") if result.source.is_none() => {
                result.source = Some(PathBuf::from(args.next().ok_or("Supply a source path.")?));
            }
            Some(
                "install" | "verify" | "play" | "manage" | "uninstall" | "import" | "--help" | "-h",
            ) if result.action.is_empty() => {
                result.action = arg.into_string().unwrap();
            }
            _ => return Err(format!("Unknown argument {arg:?}. See --help.").into()),
        }
    }
    if result.yes && !matches!(result.action.as_str(), "install" | "uninstall") {
        return Err("Use --yes with an explicit install or uninstall command.".into());
    }
    if result.headless && result.action != "play" {
        return Err("Use --headless with play.".into());
    }
    if result.source.is_some() != (result.action == "import") {
        return Err("Use import --source PATH.".into());
    }
    Ok(result)
}

fn prompt(message: &str) -> Result<String> {
    print!("{message}");
    io::stdout().flush()?;
    let mut input = String::new();
    io::stdin().read_line(&mut input)?;
    Ok(input.trim().to_owned())
}

fn menu(
    root: &Path,
    installed: Option<&Installation>,
    payload: Option<&Payload>,
    dialog: &mut Option<Dialog>,
) -> Result<String> {
    let current = installed.map(|app| app.manifest.version.as_str());
    let mut page = Page {
        path: root.display().to_string(),
        ..Default::default()
    };
    let mut playable = false;
    if let Some(app) = installed {
        playable = app.verify().is_ok();
        page.title = if playable {
            "Manage Smokin' Guns"
        } else {
            "Repair required"
        }
        .into();
        page.detail = if playable {
            format!("Installed version {}", app.manifest.version)
        } else {
            format!(
                "Version {} has missing or changed files. Run the matching or newer installer to repair them.",
                app.manifest.version
            )
        };
    }
    if let Some(bundle) = payload {
        let candidate = &bundle.manifest.version;
        match preflight::operation(candidate, current) {
            Ok(label) => {
                page.title = format!("{label} Smokin' Guns");
                page.detail = match current {
                    None => format!("Version {candidate} will be installed for your account."),
                    Some(old) if old != candidate => format!(
                        "Update version {old} to {candidate}. Your settings and imported assets will stay in place."
                    ),
                    _ if playable => format!(
                        "Version {candidate} is installed. Repair replaces the application files and keeps your data."
                    ),
                    _ => format!(
                        "Version {candidate} has missing or changed files. Repair restores the application and keeps your data."
                    ),
                };
                if current.is_none() {
                    page.rows
                        .push(("Application files", preflight::size(bundle.bytes())));
                    page.note = if root.join("Content/active.json").is_file() {
                        "Setup will reuse your imported assets."
                    } else {
                        "Next, import from your Smokin’ Guns 1.1 folder. Allow 5 GB in total if you plan to download the originals."
                    }.into();
                }
                page.rows.push((
                    "Space needed",
                    preflight::size(bundle.required(root, current.is_some())),
                ));
                page.buttons.push(("install", label));
            }
            Err(error) => page.detail = error.to_string(),
        }
    }
    page.rows.push((
        "Available",
        preflight::available(root)
            .map(preflight::size)
            .unwrap_or_else(|| "Unknown".into()),
    ));
    if playable {
        page.buttons
            .extend([("play", "Play"), ("assets", "Set up assets")]);
    }
    if installed.is_some() {
        page.buttons
            .extend([("verify", "Verify files"), ("uninstall", "Uninstall…")]);
    }
    if page.buttons.is_empty() {
        return Err("Run the downloaded installer first.".into());
    }
    page.buttons.insert(1, ("quit", "Close"));
    if let Some(window) = dialog {
        return Ok(window.ask(&page, &mut [])?.to_owned());
    }
    println!("\n{}  ·  {}\n{}", page.title, root.display(), page.detail);
    for (label, value) in &page.rows {
        println!("{label}: {value}");
    }
    println!("{}", page.note);
    let mut options = Vec::new();
    for (action, title) in page.buttons {
        if action == "quit" {
            continue;
        }
        let key = if action == "assets" {
            "m"
        } else {
            &action[..1]
        };
        println!("  {}   {title}", key.to_uppercase());
        options.push((key, action));
    }
    let answer = prompt("Choose an option [Enter to cancel]  ")?.to_lowercase();
    Ok(options
        .into_iter()
        .find(|(key, _)| *key == answer)
        .map_or("quit", |(_, action)| action)
        .to_owned())
}

fn confirm_removal(
    root: &Path,
    installed: &Installation,
    dialog: &mut Option<Dialog>,
) -> Result<bool> {
    if let Some(window) = dialog {
        window.busy("Checking removable files…")?;
    }
    let plan = removal::Plan::inspect(root);
    let page = Page {
        title: "Uninstall Smokin' Guns?".into(),
        detail: format!(
            "Remove version {} and its application shortcuts. Your original 1.1 files will stay in place.",
            installed.manifest.version
        ),
        path: root.display().to_string(),
        checks: plan.rows(),
        note: if plan.warning() {
            "Files Setup could not verify and any remaining cache files will be kept."
        } else {
            "Only selected data will be removed with the game."
        }
        .into(),
        buttons: vec![("remove", "Uninstall"), ("quit", "Cancel")],
        ..Default::default()
    };
    let mut checked = vec![false; page.checks.len()];
    if let Some(window) = dialog {
        if window.ask(&page, &mut checked)? != "remove" {
            return Ok(false);
        }
        window.busy("Removing Smokin' Guns…")?;
    } else {
        println!("{}\n{}\n{}", page.detail, page.path, page.note);
        for (label, value) in page.checks.iter().zip(&mut checked) {
            *value = matches!(
                prompt(&format!("{label}? [y/N]  "))?
                    .to_lowercase()
                    .as_str(),
                "y" | "yes"
            );
        }
        if prompt("Type REMOVE to confirm  ")? != "REMOVE" {
            return Ok(false);
        }
    }
    plan.remove(&checked)?;
    Ok(true)
}

fn data_home() -> Result<PathBuf> {
    if let Some(path) = env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
    {
        return Ok(path);
    }
    let home = env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .ok_or("Set HOME or XDG_DATA_HOME.")?;
    Ok(home.join(".local/share"))
}

fn flag(name: &str, path: &Path) -> OsString {
    let mut value = OsString::from(name);
    value.push(path);
    value
}

fn launch(root: &Path, installation: &Installation, args: &Args) -> Result<i32> {
    let app = &installation.app;
    let store = root.join("Content");
    match fs::symlink_metadata(&store) {
        Ok(info) if info.is_dir() => (),
        Err(error) if error.kind() == io::ErrorKind::NotFound => (),
        _ => return Err(format!("Content is not a local directory: {}", store.display()).into()),
    }
    let importer = app.join(IMPORTER);
    let mut command;
    if let Some(source) = &args.source {
        let source = fs::canonicalize(source)?;
        command = Command::new(&importer);
        command
            .current_dir(importer.parent().unwrap())
            .arg("import")
            .arg("--source")
            .arg(source)
            .arg("--store")
            .arg(&store)
            .args(["--profile", "client"]);
    } else {
        command = Command::new(app.join(GAME));
        command.current_dir(app);
        if args.headless {
            command.args([
                "--headless",
                "--audio-driver",
                "Dummy",
                "--quit-after",
                "12",
            ]);
        }
        command
            .arg("--")
            .arg(flag("--content-store=", &store))
            .arg(flag("--content-importer=", &importer));
        if args.action == "assets" || !store.join("active.json").is_file() {
            command.arg("--content-setup");
        }
    }
    for (key, _) in env::vars_os() {
        if key.to_string_lossy().starts_with("SG_SETUP_")
            || key == "SG_WINDOWS_INSTALL"
            || key == "SG_NATIVE_SETUP"
        {
            command.env_remove(key);
        }
    }
    let status = command.status()?;
    Ok(status
        .code()
        .unwrap_or_else(|| 128 + status.signal().unwrap_or(1)))
}

fn execute(mut args: Args, dialog: &mut Option<Dialog>) -> Result<i32> {
    if matches!(args.action.as_str(), "--help" | "-h") {
        println!(
            "Smokin' Guns Linux Setup\nUsage: smokin-guns [--text] [install [-y] | verify | play [--headless] | manage | uninstall [-y] | import --source PATH]"
        );
        return Ok(0);
    }
    if rustix::process::geteuid().is_root() {
        return Err("Run Setup as your desktop user, without sudo.".into());
    }
    let root = data_home()?.join("smokin-guns");
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&root)?;
    let lock = open(
        &root,
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    )?;
    flock(&lock, FlockOperation::NonBlockingLockExclusive)
        .map_err(|_| "Close the game and other Setup windows first.")?;
    let mut installed = package::current(&root)?;
    let mut payload = Payload::open()?;
    if args.action.is_empty() || args.action == "manage" {
        args.action = menu(&root, installed.as_ref(), payload.as_ref(), dialog)?;
    }
    match args.action.as_str() {
        "quit" => return Ok(0),
        "install" => {
            let bundle = payload
                .as_mut()
                .ok_or("Run the downloaded installer to update or repair.")?;
            if let Some(window) = dialog {
                window.busy("Installing Smokin' Guns…")?;
            }
            bundle.install(&root, installed.take())?;
            desktop::sync(&root, false);
            println!(
                "Installed in {}. Open Play Smokin' Guns from your applications menu.",
                root.display()
            );
            let play = if let Some(window) = dialog {
                let ready = root.join("Content/active.json").is_file();
                let complete = Page {
                    title: "Smokin' Guns is installed".into(),
                    detail: if ready {
                        "Setup found your imported game assets."
                    } else {
                        "Open the game to import assets from your Smokin’ Guns 1.1 folder."
                    }.into(),
                    path: root.display().to_string(),
                    note: "You can also use Play Smokin' Guns and Manage Smokin' Guns in your applications menu.".into(),
                    buttons: vec![("play", "Play now"), ("quit", "Close")],
                    ..Default::default()
                };
                window.ask(&complete, &mut [])? == "play"
            } else {
                !args.yes
                    && io::stdin().is_terminal()
                    && matches!(
                        prompt("Play now? [Y/n]  ")?.to_lowercase().as_str(),
                        "" | "y" | "yes"
                    )
            };
            if !play {
                return Ok(0);
            }
            args.action = "play".to_owned();
            installed = package::current(&root)?;
        }
        _ => (),
    }
    let installed = installed.ok_or("Run Setup to install Smokin' Guns first.")?;
    if args.action == "uninstall" {
        if !args.yes && !confirm_removal(&root, &installed, dialog)? {
            return Ok(0);
        }
        desktop::sync(&root, true);
        fs::remove_file(root.join(LAUNCHER))?;
        installed.retire()?;
        message(
            dialog,
            "Uninstall complete",
            "Removed the application. Your original files are unchanged.",
        )?;
        return Ok(0);
    }
    installed.verify()?;
    if args.action == "verify" {
        message(
            dialog,
            "Files verified",
            &format!(
                "Smokin' Guns {} passed all application file checks.",
                installed.manifest.version
            ),
        )?;
        return Ok(0);
    }
    let store = root.join("Content");
    if args.action == "assets" || args.source.is_some() || !store.join("active.json").is_file() {
        let target = if store.is_dir() { &store } else { &root };
        let free = preflight::available(target);
        preflight::capacity(free, preflight::IMPORT)?;
        if args.source.is_none() && !args.headless && free.is_some_and(|n| n < 4_800_000_000) {
            let detail = "There is room for a local import. Downloading the originals can take 4.8 GB. Use Choose folder or free more space first.";
            if let Some(window) = dialog {
                let page = Page {
                    title: "Use a local copy of 1.1".into(),
                    detail: detail.into(),
                    buttons: vec![("play", "Continue"), ("quit", "Close")],
                    ..Default::default()
                };
                if window.ask(&page, &mut [])? != "play" {
                    return Ok(0);
                }
            } else {
                eprintln!("{detail}");
            }
        }
    }
    dialog.take();
    launch(&root, &installed, &args)
}

fn message(dialog: &mut Option<Dialog>, title: &str, detail: &str) -> Result<()> {
    println!("{detail}");
    if let Some(window) = dialog {
        window.ask(
            &Page {
                title: title.into(),
                detail: detail.into(),
                buttons: vec![("quit", "Close")],
                ..Default::default()
            },
            &mut [],
        )?;
    }
    Ok(())
}

fn run() -> Result<i32> {
    let args = parse()?;
    let interactive = args.action.is_empty() || args.action == "manage";
    let graphical = !args.text && !args.headless && env::var_os("DISPLAY").is_some();
    let desktop_play = graphical && args.action == "play" && !io::stdin().is_terminal();
    let mut dialog = if interactive && graphical {
        Dialog::open()
            .map_err(|error| eprintln!("Using terminal setup: {error}"))
            .ok()
    } else {
        None
    };
    let result = execute(args, &mut dialog);
    if result.is_err() && desktop_play {
        dialog = Dialog::open().ok();
    }
    if let Err(error) = &result
        && dialog.is_some()
    {
        let _ = message(&mut dialog, "Setup needs attention", &error.to_string());
    }
    result
}

fn main() -> ExitCode {
    match run() {
        Ok(code) => ExitCode::from(code as u8),
        Err(error) => {
            eprintln!("Smokin' Guns: {error}");
            ExitCode::FAILURE
        }
    }
}
