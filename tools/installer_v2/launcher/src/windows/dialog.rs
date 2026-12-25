//! The only owner of the modal Windows setup loop. Transfer and conversion
//! send progress back to this thread and never touch an HWND.
use crate::content::progress::Progress;
use crate::{
    content, download, install, owned, platform, shortcut, uninstall,
    view::{Page, REMOVE, SOURCE_LINK, TERTIARY, View},
    wide,
};
use std::time::Instant;
use std::{
    cell::{OnceCell, RefCell},
    path::{Path, PathBuf},
    ptr,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
};
use windows::Win32::{System::Com::*, UI::Shell::*};
use windows_sys::Win32::{
    Foundation::*,
    Storage::FileSystem::GetDiskFreeSpaceExW,
    System::LibraryLoader::GetModuleHandleW,
    UI::{Controls::*, WindowsAndMessaging::*},
};
#[path = "probe.rs"]
mod probe;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Install,
    Current,
    Update,
    Repair,
    Manage,
    Source,
    Confirm,
}
pub enum Action {
    Cancel,
    Play(PathBuf),
}
#[derive(Clone, Debug)]
enum Job {
    InspectRemoval,
    Remove,
    Install,
    Find,
    Check(PathBuf),
    Import(Option<PathBuf>),
}
enum Step {
    Entry,
    Occupied,
    Manage,
    Source,
    Download,
    Busy,
    Failure,
    Ready,
    Confirm,
    Removed,
}
enum Completed {
    Scanned(Box<uninstall::Plan>),
    Removed(Vec<(String, String)>),
    Installed(Option<PathBuf>),
    Found(Option<PathBuf>),
    Imported,
}
enum Update {
    Transfer(u8, String),
    Import(Progress),
}

// Anchor the estimate to the worker's measurement. The wall clock can
// keep moving even while a single expensive map holds the same percentage.
#[derive(Default)]
struct Timing {
    elapsed: u64,
    estimate: Option<(u64, u32)>,
}
impl Timing {
    fn observe(&mut self, seconds: Option<u32>) {
        self.estimate = seconds.filter(|n| *n > 0).map(|n| (self.elapsed, n));
    }
    fn labels(&self) -> (String, String) {
        let elapsed = format!("Elapsed {}:{:02}", self.elapsed / 60, self.elapsed % 60);
        let remaining = self
            .estimate
            .and_then(|(when, seconds)| {
                let age = self.elapsed.saturating_sub(when);
                if age > 120 {
                    return None;
                }
                let left = u64::from(seconds).checked_sub(age)?;
                Some(match left {
                    0 => return None,
                    1..=59 => "Less than a minute left".into(),
                    _ => format!("About {} min left", (left + 30) / 60),
                })
            })
            .unwrap_or_default();
        (elapsed, remaining)
    }
}
struct Worker {
    cancel: Arc<AtomicBool>,
    events: mpsc::Receiver<Update>,
    started: Instant,
    task: thread::JoinHandle<Result<Completed, String>>,
}
struct State {
    app: PathBuf,
    mode: Mode,
    step: Step,
    ready: bool,
    installed_version: Option<String>,
    desktop: bool,
    source: Option<PathBuf>,
    job: Job,
    worker: Option<Worker>,
    progress: Progress,
    transfer: bool,
    expanded: bool,
    timing: Timing,
    message: String,
    plan: Option<Box<uninstall::Plan>>,
    results: Vec<(String, String)>,
    fixture: Option<probe::Probe>,
}
struct Dialog {
    state: RefCell<State>,
    view: OnceCell<View>,
}
const SECONDARY: i32 = 1008;
const FOLDER: i32 = 1005;
const CHOICE: i32 = 1100;
const TOOL: &str = "GameData/SmokinGunsContent/SmokinGunsContent.exe";

fn run_job(
    app: &Path,
    job: Job,
    update: bool,
    desktop: bool,
    cancel: &AtomicBool,
    emit: &dyn Fn(Update),
) -> Result<Completed, String> {
    if matches!(job, Job::Install) {
        // Allow a local 1.1 import on smaller volumes. Recheck the full
        // download allowance only when the player actually requests it.
        let required = if update || platform::ready(app) {
            200_000_000
        } else {
            3_800_000_000
        };
        check_capacity(available_bytes(app), required)?;
        return install::install(app, desktop, update).map(Completed::Installed);
    }
    install::check_install(app)?;
    let tool = app.join(TOOL);
    match job {
        Job::Install | Job::InspectRemoval | Job::Remove => unreachable!(),
        Job::Find => {
            for path in platform::candidates(app) {
                if cancel.load(Ordering::Acquire) {
                    return Err("Search cancelled.".into());
                }
                if content::inspect(&tool, &path, cancel).is_ok() {
                    return Ok(Completed::Found(Some(path)));
                }
            }
            Ok(Completed::Found(None))
        }
        Job::Check(path) => {
            content::inspect(&tool, &path, cancel)?;
            Ok(Completed::Found(Some(path)))
        }
        Job::Import(source) => {
            let download = source.is_none() && !app.join("Cache/original").exists();
            check_capacity(
                available_bytes(app),
                if download {
                    4_800_000_000
                } else {
                    3_600_000_000
                },
            )?;
            let snapshot = owned::before(app)?;
            let result = (|| {
                let source = match source {
                    Some(path) => path,
                    None => {
                        probe::stage_download(app)?;
                        download::fetch(app, cancel, &|n, label| {
                            emit(Update::Transfer(n, label.into()))
                        })?
                    }
                };
                if cancel.load(Ordering::Acquire) {
                    return Err("Import cancelled.".into());
                }
                emit(Update::Import(Progress {
                    activity: "Checking Smokin' Guns 1.1 files".into(),
                    ..Progress::default()
                }));
                content::import(
                    &tool,
                    &source,
                    &app.join("Content"),
                    cancel,
                    &|mut progress| {
                        // The verified generation still needs its ownership record.
                        progress.percent = progress.percent.min(98);
                        emit(Update::Import(progress));
                    },
                )?;
                if source != app.join("Cache/original") {
                    let _ = crate::registration::remember_source(app, &source);
                }
                Ok::<_, String>(())
            })();
            emit(Update::Import(Progress {
                percent: 99,
                activity: "Recording files and cleaning up".into(),
                ..Progress::default()
            }));
            let recorded = owned::after(app, snapshot, result.is_ok().then_some(0));
            result?;
            recorded?;
            Ok(Completed::Imported)
        }
    }
}
impl State {
    fn start(&mut self, job: Job) {
        let app = self.app.clone();
        let update = self.mode != Mode::Install;
        let desktop = self.desktop;
        let cancel = Arc::new(AtomicBool::new(false));
        let flag = cancel.clone();
        let (send, events) = mpsc::channel();
        self.transfer = matches!(job, Job::Import(None));
        self.expanded = false;
        self.timing = Timing::default();
        self.progress = Progress {
            activity: match &job {
                Job::InspectRemoval => "Checking imported assets and player settings...",
                Job::Remove => "Removing the game and selected files...",
                Job::Install => "Installing application files",
                Job::Find => "Looking for an original 1.1 folder",
                Job::Check(_) => "Checking the selected folder",
                Job::Import(None) => "Checking for a completed download",
                Job::Import(Some(_)) => "Checking original files",
            }
            .into(),
            ..Progress::default()
        };
        self.job = job.clone();
        self.step = Step::Busy;
        let plan = self.plan.take();
        let task = thread::spawn(move || {
            if matches!(job, Job::InspectRemoval) {
                return uninstall::Plan::inspect(&app)
                    .map(Box::new)
                    .map(Completed::Scanned);
            }
            if matches!(job, Job::Remove) {
                return plan
                    .ok_or("Missing uninstall confirmation.")?
                    .execute(&app)
                    .map(Completed::Removed);
            }
            run_job(&app, job, update, desktop, &flag, &|update| {
                let _ = send.send(update);
            })
        });
        self.worker = Some(Worker {
            started: Instant::now(),
            cancel,
            events,
            task,
        });
    }

    fn tick(&mut self) -> bool {
        let Some(w) = &self.worker else { return false };
        let last = w.events.try_iter().last();
        if !w.task.is_finished() {
            let elapsed = w.started.elapsed().as_secs();
            let mut changed = matches!(self.job, Job::Import(_)) && elapsed != self.timing.elapsed;
            self.timing.elapsed = elapsed;
            if let Some(update) = last {
                self.transfer = matches!(update, Update::Transfer(..));
                let p = match update {
                    Update::Transfer(percent, activity) => Progress {
                        percent,
                        activity,
                        ..Progress::default()
                    },
                    Update::Import(progress) => progress,
                };
                self.timing.observe(p.eta);
                changed |= p != self.progress;
                self.progress = p;
            }
            return changed;
        }
        let w = self.worker.take().unwrap();
        match w
            .task
            .join()
            .unwrap_or_else(|_| Err("Setup stopped unexpectedly.".into()))
        {
            Ok(Completed::Scanned(plan)) => {
                self.plan = Some(plan);
                self.step = Step::Confirm;
            }
            Ok(Completed::Removed(rows)) => {
                self.results = rows;
                self.step = Step::Removed;
            }
            Ok(Completed::Installed(backup)) => {
                self.ready = platform::ready(&self.app);
                self.mode = Mode::Current;
                self.installed_version = Some(install::RELEASE_VERSION.into());
                self.message = if let Some(path) = backup {
                    format!("Previous files kept in {}", path.display())
                } else if self.desktop && !self.link() {
                    "An existing shortcut was kept. Open the game from Start.".into()
                } else {
                    String::new()
                };
                if self.ready {
                    self.step = Step::Ready
                } else {
                    self.start(Job::Find)
                }
            }
            Ok(Completed::Found(path)) => {
                self.source = path;
                self.step = Step::Source;
            }
            Ok(Completed::Imported) => {
                self.ready = true;
                self.step = Step::Ready;
                self.message.clear();
            }
            Err(e)
                if matches!(self.job, Job::Install)
                    && self.mode == Mode::Install
                    && (e == install::CHANGED || install::occupied(&self.app).unwrap_or(false)) =>
            {
                self.step = Step::Occupied;
            }
            Err(e) => {
                if matches!(self.job, Job::Find | Job::Check(_)) && w.cancel.load(Ordering::Acquire)
                {
                    self.step = Step::Source;
                } else {
                    self.message = if w.cancel.load(Ordering::Acquire) {
                        String::new()
                    } else {
                        e
                    };
                    self.step = Step::Failure;
                }
            }
        }
        true
    }
    fn link(&self) -> bool {
        shortcut::existing(&self.app.join(install::GAME)).is_some()
    }
    fn page(&self) -> Page {
        let mut p = Page {
            cancel: "Close".into(),
            ..Page::default()
        };
        let path = || {
            Some((
                "Installation folder".into(),
                self.app.display().to_string(),
                Some("Open folder".into()),
            ))
        };
        match self.step {
            Step::Occupied => {
                p.title = "Choose another folder".into();
                p.detail = "This folder contains other items. Setup has left them in place.".into();
                p.path = path();
                p.note = "Select a different location for the new Smokin' Guns folder. You can review it before installing.".into();
                p.primary = "&Choose folder...".into();
                p.secondary = "Back".into();
            }
            Step::Entry if self.mode == Mode::Install => {
                p.title = "Install Smokin' Guns".into();
                p.detail = format!(
                    "No Godot port found. Version {}\n{}",
                    install::RELEASE_VERSION,
                    if self.ready {
                        "Previously imported assets found. No import required."
                    } else {
                        "Next, import assets from Smokin' Guns 1.1."
                    }
                );
                p.path = Some((
                    "Installation folder".into(),
                    self.app.display().to_string(),
                    Some("&Browse...".into()),
                ));
                p.rows = vec![
                    ("Installed size".into(), "About 1.4 GB".into()),
                    ("Space needed during setup".into(), "5.0 GB".into()),
                    (
                        "Available".into(),
                        available_label(available_bytes(&self.app)),
                    ),
                ];
                if self.ready {
                    p.rows[0] = ("Game files".into(), "About 125 MB".into());
                    p.rows[1].1 = "200 MB".into();
                    p.note = if self.app.join("Content/active.json").is_file() {
                        "Setup will reuse the assets kept in this folder."
                    } else {
                        "Setup will reuse assets shared with an earlier Alpha."
                    }
                    .into();
                } else {
                    p.note = "The 5.0 GB includes the installed game.".into();
                }
                p.check = Some(("Create a desktop shortcut".into(), self.desktop));
                p.primary = "&Install".into();
                p.cancel = "Cancel".into();
            }
            Step::Entry => {
                let repair = self.mode == Mode::Repair;
                p.title = if repair {
                    "Repair Smokin' Guns"
                } else {
                    "Smokin' Guns is installed"
                }
                .into();
                p.path = path();
                let (detail, primary, secondary) = match self.mode {
                    Mode::Repair => (
                        "Windows found the Godot port, but some files are missing or changed.",
                        "&Repair",
                        "",
                    ),
                    Mode::Update if self.ready => {
                        p.tertiary = "&Update".into();
                        ("Ready to play. An update is available.", "&Play", "&Manage")
                    }
                    Mode::Update => (
                        "Godot port  /  An update is available.",
                        "&Update",
                        "&Manage",
                    ),
                    _ if self.ready => ("Godot port  /  Ready to play", "&Play", "&Manage"),
                    _ => (
                        "Godot port  /  Original assets required.",
                        "&Import assets",
                        "&Manage",
                    ),
                };
                p.detail = if self.mode == Mode::Update {
                    format!(
                        "Installed: {}\nUpdate available: {}",
                        self.installed_version
                            .as_deref()
                            .unwrap_or("Unknown version"),
                        install::RELEASE_VERSION
                    )
                } else {
                    detail.into()
                };
                p.primary = primary.into();
                p.secondary = secondary.into();
                p.rows = vec![
                    (
                        "Godot port".into(),
                        if repair {
                            "Repair needed"
                        } else {
                            self.installed_version
                                .as_deref()
                                .unwrap_or(install::RELEASE_VERSION)
                        }
                        .into(),
                    ),
                    (
                        "Assets from Smokin' Guns 1.1".into(),
                        if repair {
                            "Kept on repair"
                        } else if self.ready {
                            "Available"
                        } else {
                            "Import needed"
                        }
                        .into(),
                    ),
                    (
                        "Desktop shortcut".into(),
                        if self.link() { "Created" } else { "None" }.into(),
                    ),
                ];
            }
            Step::Manage => {
                p.title = "Manage Smokin' Guns".into();
                p.detail = format!(
                    "Godot port  /  {}",
                    self.installed_version
                        .as_deref()
                        .unwrap_or(install::RELEASE_VERSION)
                );
                p.choices.extend([
                    "Import or repair assets from 1.1".into(),
                    "Open installation folder".into(),
                    if self.link() {
                        "View desktop shortcut"
                    } else {
                        "Create desktop shortcut"
                    }
                    .into(),
                ]);
                p.secondary = "Uninstall...".into();
                if self.mode != Mode::Manage {
                    p.primary = "Back".into()
                }
            }
            Step::Source => {
                p.title = "Import assets from 1.1".into();
                if let Some(path) = &self.source {
                    p.detail = "Original Smokin' Guns 1.1 files found.".into();
                    p.path = Some((
                        "Original Smokin' Guns 1.1 folder".into(),
                        path.display().to_string(),
                        Some("&Browse...".into()),
                    ));
                    p.note = concat!(
                        "Setup copies maps, models, textures and sounds. ",
                        "Your original game, saves and mods stay untouched."
                    )
                    .into();
                    p.primary = "&Import assets".into();
                    p.secondary = "Use a download".into();
                } else {
                    p.detail = "No original Smokin' Guns 1.1 folder found.".into();
                    p.choices = vec![
                        "Browse for Smokin' Guns 1.1".into(),
                        "Download and import".into(),
                    ];
                    p.note = "The Godot port needs the original maps, models, textures and sounds."
                        .into();
                }
                if !self.message.is_empty() {
                    p.note = self.message.clone()
                }
                if self.ready {
                    p.cancel = "Back".into()
                }
            }
            Step::Download => {
                p.title = "Download Smokin' Guns 1.1".into();
                p.detail = "Get the original files from a third-party mirror.".into();
                p.source_link = Some(format!(
                    "<a href=\"{}\">{} \u{00b7} {}</a>",
                    download::release_page(),
                    download::REPOSITORY,
                    download::TAG
                ));
                p.rows = vec![
                    ("Source on GitHub".into(), String::new()),
                    ("Download size".into(), "About 471 MiB".into()),
                ];
                p.note="Setup removes its download after a successful import. If the import fails, you can retry.".into();
                p.primary = "Download and import".into();
                p.cancel = "Back".into();
            }
            Step::Busy => {
                let cancel = self.worker.as_ref().unwrap().cancel.load(Ordering::Acquire);
                p.title = match self.job {
                    Job::InspectRemoval => "Checking installation",
                    Job::Remove => "Uninstalling Smokin' Guns",
                    Job::Install => "Installing Smokin' Guns",
                    Job::Find | Job::Check(_) => "Checking 1.1 files",
                    Job::Import(_) if self.transfer => "Getting Smokin' Guns 1.1",
                    Job::Import(_) => "Importing assets",
                }
                .into();
                p.detail = if cancel {
                    "Cancelling safely...".into()
                } else {
                    self.progress.activity.clone()
                };
                if matches!(self.job, Job::Import(_)) {
                    let progress = &self.progress;
                    p.progress = Some(progress.percent);
                    p.count = progress.count.clone();
                    p.time = self.timing.labels();
                    if !cancel && !progress.groups.is_empty() {
                        p.secondary = if self.expanded {
                            "Hide details"
                        } else {
                            "Show details"
                        }
                        .into();
                        if self.expanded {
                            p.groups = progress.groups.clone();
                        }
                    }
                    if !cancel {
                        p.note = match progress.reused {
                            0 => "You can cancel and resume later.".into(),
                            1 => "1 step reused from an earlier import.".into(),
                            n => format!("{n} steps reused from an earlier import."),
                        };
                    }
                }
                p.cancel = if cancel
                    || matches!(self.job, Job::Install | Job::Remove | Job::InspectRemoval)
                {
                    ""
                } else {
                    "Cancel"
                }
                .into();
            }
            Step::Failure => {
                let cancelled = self.message.is_empty();
                p.title = match self.job {
                    Job::Remove | Job::InspectRemoval => "Uninstall interrupted",
                    Job::Install => "Installation interrupted",
                    Job::Check(_) => "Check the 1.1 folder",
                    Job::Find => "Search interrupted",
                    Job::Import(_) if cancelled => "Import cancelled",
                    Job::Import(_) => "Import interrupted",
                }
                .into();
                p.detail = if cancelled {
                    "Completed work and any finished download are kept for the next attempt.".into()
                } else {
                    self.message.chars().take(130).collect()
                };
                p.primary = if cancelled { "Resume" } else { "Retry" }.into();
                p.secondary = if matches!(self.job, Job::InspectRemoval | Job::Remove) {
                    ""
                } else if matches!(self.job, Job::Install) {
                    "Back"
                } else {
                    "Choose source"
                }
                .into();
                if !cancelled {
                    p.choices.push("Show details".into())
                }
            }
            Step::Ready => {
                p.title = "Ready to play".into();
                p.detail = if matches!(self.job, Job::Install) {
                    "Previously imported assets found. No import required."
                } else {
                    "The Godot port and 1.1 assets are ready."
                }
                .into();
                p.path = path();
                p.rows = vec![("Assets from Smokin' Guns 1.1".into(), "Ready".into())];
                if matches!(self.job, Job::Import(None)) {
                    p.rows.push((
                        "Temporary download".into(),
                        if self.app.join("Cache/original").exists() {
                            "Retained"
                        } else {
                            "Cleared"
                        }
                        .into(),
                    ));
                }
                p.note = self.message.clone();
                p.primary = "Play now".into();
            }
            Step::Confirm => {
                let plan = self.plan.as_ref().expect("scanned before confirmation");
                p.title = "Uninstall Smokin' Guns?".into();
                p.detail =
                    "Remove the game, shortcuts and download cache. Choose what else to remove."
                        .into();
                p.path = Some((
                    "Installation folder".into(),
                    self.app.display().to_string(),
                    None,
                ));
                p.removal = plan.rows();
                p.note = plan.note();
                p.primary = "Keep game".into();
                p.secondary = "Uninstall".into();
                p.cancel.clear();
            }
            Step::Removed => {
                p.title = "Game uninstalled".into();
                p.detail = "Smokin' Guns and its shortcuts have been removed.".into();
                p.rows = self.results.clone();
                p.note = "Original Smokin' Guns 1.1 files were left untouched.".into();
            }
        }
        p
    }

    fn choose(&mut self, hwnd: HWND, id: i32) -> Result<Option<isize>, String> {
        if matches!(self.step, Step::Busy) {
            if id == SECONDARY && !self.progress.groups.is_empty() {
                self.expanded = !self.expanded;
            }
            if id == IDCANCEL
                && !matches!(self.job, Job::Install | Job::Remove | Job::InspectRemoval)
            {
                self.worker
                    .as_ref()
                    .unwrap()
                    .cancel
                    .store(true, Ordering::Release);
            }
            return Ok(None);
        }
        if id == IDCANCEL {
            match self.step {
                Step::Download => self.step = Step::Source,
                Step::Source if self.ready => self.step = Step::Manage,
                _ => return Ok(Some(0)),
            }
            return Ok(None);
        }
        let browse_source = matches!(self.step, Step::Source)
            && (id == FOLDER || (id == CHOICE && self.source.is_none()));
        if browse_source
            || (id == IDOK && matches!(self.step, Step::Occupied))
            || (id == FOLDER && matches!(self.step, Step::Entry) && self.mode == Mode::Install)
        {
            if let Some(path) = browse(hwnd, browse_source).map_err(|e| e.to_string())? {
                if browse_source {
                    self.start(Job::Check(path))
                } else {
                    self.step = destination_step(&path)?;
                    self.ready = matches!(self.step, Step::Entry) && platform::ready(&path);
                    self.app = path
                }
            }
            return Ok(None);
        }
        match (&self.step, id) {
            (Step::Entry | Step::Ready | Step::Occupied, FOLDER) => open(&self.app)?,
            (Step::Occupied, SECONDARY) => self.step = Step::Entry,
            (Step::Entry, IDOK) if self.mode == Mode::Install => {
                self.step = destination_step(&self.app)?;
                if matches!(self.step, Step::Entry) {
                    self.start(Job::Install);
                }
            }
            (Step::Entry, SECONDARY) if matches!(self.mode, Mode::Current | Mode::Update) => {
                self.step = Step::Manage
            }
            (Step::Entry, TERTIARY) if self.mode == Mode::Update && self.ready => {
                self.start(Job::Install)
            }
            (Step::Entry, IDOK) => match self.mode {
                Mode::Current | Mode::Update if self.ready => return Ok(Some(1)),
                Mode::Current => self.start(Job::Find),
                _ => self.start(Job::Install),
            },
            (Step::Manage, SECONDARY) => {
                self.message.clear();
                self.start(Job::InspectRemoval);
            }
            (Step::Confirm, SECONDARY) => self.start(Job::Remove),
            (Step::Confirm, IDOK) if self.mode != Mode::Confirm => {
                self.plan = None;
                self.step = Step::Manage;
            }
            (Step::Confirm, IDOK) => return Ok(Some(0)),
            (Step::Manage, IDOK) if self.mode != Mode::Manage => self.step = Step::Entry,
            (Step::Manage, 1100..=1102) => match id - CHOICE {
                0 => {
                    self.message.clear();
                    self.start(Job::Find)
                }
                1 => open(&self.app)?,
                2 => {
                    install::check_install(&self.app)?;
                    let exe = self.app.join(install::GAME);
                    if let Some(link) = shortcut::existing(&exe) {
                        open(link.parent().ok_or("Desktop folder unavailable.")?)?
                    } else {
                        shortcut::create(&exe)?;
                    }
                }
                _ => (),
            },
            (Step::Source, IDOK) if self.source.is_some() => {
                self.start(Job::Import(self.source.clone()))
            }
            (Step::Source, SECONDARY | 1101) => self.step = Step::Download,
            (Step::Download, IDOK) => self.start(Job::Import(None)),
            (Step::Ready, IDOK) => return Ok(Some(1)),
            (Step::Failure, IDOK) if matches!(self.job, Job::InspectRemoval | Job::Remove) => {
                self.start(Job::InspectRemoval);
            }
            (Step::Failure, IDOK) => self.start(self.job.clone()),
            (Step::Failure, SECONDARY) => {
                self.message.clear();
                self.step = if matches!(self.job, Job::Install) {
                    Step::Entry
                } else {
                    Step::Source
                }
            }
            (Step::Failure, CHOICE) => problem(hwnd, &self.message),
            _ => (),
        }
        Ok(None)
    }
}

fn destination_step(app: &Path) -> Result<Step, String> {
    Ok(if install::occupied(app)? {
        Step::Occupied
    } else {
        Step::Entry
    })
}

fn open(path: &Path) -> Result<(), String> {
    use windows_sys::Win32::UI::Shell::ShellExecuteW;
    if !path.is_dir() {
        return Err("The folder is no longer available.".into());
    }
    let result = unsafe {
        ShellExecuteW(
            ptr::null_mut(),
            wide("open").as_ptr(),
            shortcut::wide(path.as_os_str())?.as_ptr(),
            ptr::null(),
            ptr::null(),
            SW_SHOWNORMAL,
        )
    };
    if result as usize <= 32 {
        Err("Windows could not open this folder.".into())
    } else {
        Ok(())
    }
}
unsafe extern "system" fn proc(hwnd: HWND, msg: u32, w: usize, l: isize) -> isize {
    // DialogBoxParamW owns this stack lifetime. Painting can run recursively
    // during layout, a folder picker or a warning, but never mutates State.
    unsafe {
        if msg == WM_INITDIALOG {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, l);
        }
        let Some(dialog) = (GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const Dialog).as_ref()
        else {
            return 0;
        };
        if let Some(view) = dialog.view.get()
            && let Some(r) = view.message(msg, w, l)
        {
            return r;
        }
        if msg == WM_NOTIFY && w == SOURCE_LINK as usize && l != 0 {
            let notice = &*(l as *const NMHDR);
            if notice.hwndFrom == GetDlgItem(hwnd, SOURCE_LINK)
                && matches!(notice.code, NM_CLICK | NM_RETURN)
                && dialog
                    .state
                    .try_borrow()
                    .is_ok_and(|s| matches!(s.step, Step::Download))
            {
                // Only open the pinned HTTPS page, never an address from a notification.
                let url = download::release_page();
                if windows_sys::Win32::UI::Shell::ShellExecuteW(
                    hwnd,
                    wide("open").as_ptr(),
                    wide(&url).as_ptr(),
                    ptr::null(),
                    ptr::null(),
                    SW_SHOWNORMAL,
                ) as usize
                    <= 32
                {
                    problem(
                        hwnd,
                        &format!("Windows could not open your browser.\n{url}"),
                    );
                }
                return 1;
            }
            return 0;
        }
        if !matches!(msg, WM_INITDIALOG | WM_CLOSE | WM_TIMER | WM_COMMAND) {
            return 0;
        }
        let Ok(mut s) = dialog.state.try_borrow_mut() else {
            return 0;
        };
        match msg {
            WM_INITDIALOG => {
                dialog.view.get_or_init(|| View::new(hwnd));
                if SetTimer(hwnd, 1, 80, None) == 0 {
                    EndDialog(hwnd, -1);
                    return 1;
                }
                if s.mode == Mode::Confirm {
                    s.start(Job::InspectRemoval);
                } else if s.mode == Mode::Source {
                    let job = s.source.take().map(Job::Check).unwrap_or(Job::Find);
                    s.start(job)
                }
            }
            WM_TIMER if w == 1 => {
                if !s.tick() {
                    if let Some(mut probe) = s.fixture.take() {
                        let response = probe.drive(hwnd, &s);
                        s.fixture = Some(probe);
                        if let Some(code) = response {
                            EndDialog(hwnd, code);
                        }
                    }
                    return 1;
                }
            }
            WM_COMMAND | WM_CLOSE => {
                let id = if msg == WM_CLOSE {
                    IDCANCEL
                } else {
                    (w & 0xffff) as i32
                };
                if msg == WM_COMMAND && w >> 16 != 0 {
                    return 0;
                }
                if (REMOVE..REMOVE + uninstall::COUNT as i32).contains(&id) {
                    if let Some(plan) = s.plan.as_mut() {
                        let i = (id - REMOVE) as usize;
                        if plan.rows()[i].is_some() {
                            plan.checked[i] = IsDlgButtonChecked(hwnd, id) == BST_CHECKED;
                        }
                    }
                    return 1;
                }
                if id == 1006 {
                    s.desktop = IsDlgButtonChecked(hwnd, 1006) == BST_CHECKED;
                    return 1;
                }
                if msg == WM_CLOSE && !matches!(s.step, Step::Busy) {
                    EndDialog(hwnd, 0);
                    return 1;
                }
                match s.choose(hwnd, id) {
                    Ok(Some(result)) => {
                        EndDialog(hwnd, result);
                        return 1;
                    }
                    Ok(None) => (),
                    Err(e) => problem(hwnd, &e),
                }
            }
            _ => return 0,
        }
        let page = s.page();
        dialog.view.get().unwrap().render(&page);
        let focus = windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus();
        if msg == WM_INITDIALOG
            || (msg == WM_TIMER && matches!(s.step, Step::Confirm))
            || IsWindowVisible(focus) == 0
            || focus == hwnd
        {
            let id = if !page.primary.is_empty() {
                IDOK
            } else if !page.choices.is_empty() {
                CHOICE
            } else {
                IDCANCEL
            };
            if id != IDCANCEL || !page.cancel.is_empty() {
                SendMessageW(hwnd, WM_NEXTDLGCTL, GetDlgItem(hwnd, id) as usize, 1);
                if msg == WM_INITDIALOG {
                    return 0;
                }
            }
        }
        1
    }
}

pub fn show(app: PathBuf, mode: Mode, source: Option<PathBuf>) -> Result<Action, String> {
    show_versioned(app, mode, source, None)
}

pub fn show_versioned(
    app: PathBuf,
    mode: Mode,
    source: Option<PathBuf>,
    installed_version: Option<String>,
) -> Result<Action, String> {
    window(app, mode, source, installed_version)
}
pub fn confirm(app: &Path) -> Result<(), String> {
    show(app.into(), Mode::Confirm, None).map(|_| ())
}

fn window(
    app: PathBuf,
    mode: Mode,
    source: Option<PathBuf>,
    installed_version: Option<String>,
) -> Result<Action, String> {
    let step = match mode {
        Mode::Install => destination_step(&app).unwrap_or(Step::Entry),
        Mode::Manage => Step::Manage,
        Mode::Source => Step::Source,
        Mode::Confirm => Step::Busy,
        _ => Step::Entry,
    };
    let ready = matches!(
        mode,
        Mode::Manage | Mode::Current | Mode::Update | Mode::Install
    ) && !matches!(step, Step::Occupied)
        && platform::ready(&app);
    let state = State {
        app,
        mode,
        step,
        ready,
        installed_version,
        desktop: mode == Mode::Install,
        source,
        worker: None,
        job: Job::Find,
        progress: Progress::default(),
        transfer: false,
        expanded: false,
        timing: Timing::default(),
        message: String::new(),
        plan: None,
        results: Vec::new(),
        fixture: probe::Probe::new(),
    };
    let dialog = Dialog {
        state: RefCell::new(state),
        view: OnceCell::new(),
    };
    let result = unsafe {
        let controls = INITCOMMONCONTROLSEX {
            dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
            dwICC: ICC_LINK_CLASS,
        };
        if InitCommonControlsEx(&controls) == 0 {
            return Err("Windows could not load Setup controls.".into());
        }
        CoInitializeEx(None, COINIT_APARTMENTTHREADED)
            .ok()
            .map_err(|e| e.to_string())?;
        let r = DialogBoxParamW(
            GetModuleHandleW(ptr::null()),
            101usize as *const u16,
            ptr::null_mut(),
            Some(proc),
            (&dialog as *const Dialog) as isize,
        );
        CoUninitialize();
        r
    };
    let app = dialog.state.into_inner().app;
    match result {
        1 => Ok(Action::Play(app)),
        0 => Ok(Action::Cancel),
        _ => Err("Could not open Smokin' Guns Setup.".into()),
    }
}
fn browse(hwnd: HWND, source: bool) -> windows::core::Result<Option<PathBuf>> {
    // SAFETY: show() keeps the COM apartment alive until the dialog exits.
    unsafe {
        let picker: IFileOpenDialog =
            CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
        picker.SetOptions(
            picker.GetOptions()? | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_DONTADDTORECENT,
        )?;
        if source {
            picker.SetTitle(windows::core::w!(
                "Select the original Smokin' Guns 1.1 folder"
            ))?;
        } else {
            picker.SetTitle(windows::core::w!("Choose where to install Smokin' Guns"))?;
        }
        if let Err(e) = picker.Show(Some(windows::Win32::Foundation::HWND(hwnd))) {
            if e.code().0 as u32 == 0x800704c7 {
                return Ok(None);
            }
            return Err(e);
        }
        let name = picker.GetResult()?.GetDisplayName(SIGDN_FILESYSPATH)?;
        let path = name.to_string();
        CoTaskMemFree(Some(name.0.cast()));
        let mut app = PathBuf::from(path?);
        if !source
            && !app
                .file_name()
                .is_some_and(|n| n.eq_ignore_ascii_case("Smokin' Guns"))
        {
            app.push("Smokin' Guns");
        }
        Ok(Some(app))
    }
}
// A new install directory may not exist yet. Query its closest existing parent,
// which also handles mounted volumes rather than assuming a drive-letter root.
fn existing_ancestor(path: &Path, exists: impl Fn(&Path) -> bool) -> Option<&Path> {
    path.ancestors()
        .find(|p| !p.as_os_str().is_empty() && exists(p))
}

fn available_bytes(path: &Path) -> Option<u64> {
    let parent = existing_ancestor(path, |p| p.is_dir())?;
    let mut free = 0u64;
    let name = wide(&parent.to_string_lossy());
    let ok =
        unsafe { GetDiskFreeSpaceExW(name.as_ptr(), &mut free, ptr::null_mut(), ptr::null_mut()) };
    (ok != 0).then_some(free)
}

fn check_capacity(free: Option<u64>, needed: u64) -> Result<(), String> {
    if let Some(free) = free
        && free < needed
    {
        let missing = (needed - free).div_ceil(100_000_000);
        return Err(format!(
            "Free another {:.1} GB on the installation drive, then select Retry.",
            missing as f64 / 10.0
        ));
    }
    Ok(())
}

fn available_label(bytes: Option<u64>) -> String {
    match bytes {
        Some(n) if n < 5_000_000_000 => format!("{:.1} GB (low)", (n / 100_000_000) as f64 / 10.0),
        Some(n) => format!("{:.1} GB", n as f64 / 1_000_000_000.0),
        None => "Unavailable".to_owned(),
    }
}

fn problem(hwnd: HWND, text: &str) {
    unsafe {
        MessageBoxW(
            hwnd,
            wide(text).as_ptr(),
            wide("Smokin' Guns Setup").as_ptr(),
            MB_OK | MB_ICONWARNING,
        );
    }
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_existing_parent_for_missing_destination() {
        let path = Path::new(r"C:\Games\Smokin' Guns");
        assert_eq!(
            existing_ancestor(path, |p| p == Path::new(r"C:\Games")),
            Some(Path::new(r"C:\Games"))
        );
        assert_eq!(existing_ancestor(path, |_| false), None);
    }

    #[test]
    fn time_is_measured_and_stale_estimates_expire() {
        let mut clock = Timing::default();
        assert_eq!(clock.labels(), ("Elapsed 0:00".into(), String::new()));
        clock.observe(Some(130));
        assert_eq!(clock.labels().1, "About 2 min left");
        clock.elapsed = 78;
        assert_eq!(
            clock.labels(),
            ("Elapsed 1:18".into(), "Less than a minute left".into())
        );
        clock.elapsed = 130;
        assert!(clock.labels().1.is_empty());
        clock.observe(None);
        assert!(clock.labels().1.is_empty());
    }

    #[test]
    fn capacity_rechecks_the_selected_operation() {
        assert!(check_capacity(None, 4_800_000_000).is_ok());
        assert!(check_capacity(Some(3_600_000_000), 3_600_000_000).is_ok());
        assert!(
            check_capacity(Some(3_600_000_000), 4_800_000_000)
                .unwrap_err()
                .contains("1.2 GB")
        );
        assert!(
            check_capacity(Some(4_799_999_999), 4_800_000_000)
                .unwrap_err()
                .contains("0.1 GB")
        );
    }
    #[test]
    fn formats_available_space_and_unknown() {
        assert_eq!(available_label(None), "Unavailable");
        assert_eq!(available_label(Some(4_000_000_000)), "4.0 GB (low)");
        assert_eq!(available_label(Some(4_999_999_999)), "4.9 GB (low)");
        assert_eq!(available_label(Some(5_000_000_000)), "5.0 GB");
        assert_eq!(available_label(Some(12_300_000_000)), "12.3 GB");
    }
}
