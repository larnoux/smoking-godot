//! Install from a pinned, length-delimited LZMS payload embedded in Setup.exe.
//! Staging is on the destination volume. Never unpack into a live game.
use crate::{PIN, maintenance, owned, package, registration, shortcut, wizard};
use sha2::{Digest, Sha256};
use std::{
    env, fs,
    io::{Read, Seek, SeekFrom, Write},
    os::windows::fs::MetadataExt,
    path::{Component, Path, PathBuf, Prefix},
    process::Command,
    ptr,
};
use windows_sys::Win32::Storage::{Compression::*, FileSystem::FILE_ATTRIBUTE_REPARSE_POINT};

pub const GAME: &str = "Smokin' Guns.exe";
pub const BUNDLE: &str = match option_env!("SG_SETUP_PAYLOAD") {
    Some(hash) => hash,
    None => "",
};
pub(crate) const RELEASE_VERSION: &str = match option_env!("SG_RELEASE_VERSION") {
    Some(version) => version,
    None => "Alpha 8",
};
pub(crate) const CHANGED: &str = "The installation folder contains files Setup cannot verify.";
const PENDING: &str = ".sg-installing";
const RECEIPT: &str = "Installation.json";
const DAMAGED: &str = "Setup is incomplete or damaged. Download Smokin' Guns Setup.exe again.";
const BUSY: &str = "Close the game and check the installation folder's permissions and free space.";
const RECOVER: &str = "The previous installation could not be identified safely. Keep that folder and check its files before trying again.";

fn hash(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

fn payload(exe: &Path) -> Option<Vec<u8>> {
    let mut file = fs::File::open(exe).ok()?;
    let end = file.seek(SeekFrom::End(-8)).ok()?;
    let mut word = [0; 8];
    file.read_exact(&mut word).ok()?;
    let size = u64::from_le_bytes(word);
    if !(9..=512_000_000).contains(&size) || size >= end {
        return None;
    }
    file.seek(SeekFrom::Start(end - size)).ok()?;
    let mut input = vec![0; size as usize];
    file.read_exact(&mut input).ok()?;
    if hash(&input) != BUNDLE {
        return None;
    }
    let size = u64::from_le_bytes(input[..8].try_into().ok()?) as usize;
    if !(4..=512_000_000).contains(&size) {
        return None;
    }
    let mut raw = vec![0u8; size];
    let mut handle = ptr::null_mut();
    let mut written = 0;
    // SAFETY: contiguous, distinct buffers outlive the synchronous Windows calls.
    unsafe {
        if CreateDecompressor(COMPRESS_ALGORITHM_LZMS, ptr::null(), &mut handle) == 0 {
            return None;
        }
        let ok = Decompress(
            handle,
            input[8..].as_ptr().cast(),
            input.len() - 8,
            raw.as_mut_ptr().cast(),
            size,
            &mut written,
        );
        CloseDecompressor(handle);
        if ok == 0 || written != size {
            return None;
        }
    }
    Some(raw)
}

fn extract(raw: &[u8], dest: &Path) -> Result<(), String> {
    let len = u32::from_le_bytes(raw.get(..4).ok_or(DAMAGED)?.try_into().unwrap()) as usize;
    let header = raw.get(4..4 + len).ok_or(DAMAGED)?;
    let entries: Vec<(String, usize)> = serde_json::from_slice(header).map_err(|_| DAMAGED)?;
    let mut rest = &raw[4 + len..];
    for (name, size) in entries {
        if (name != GAME && !name.starts_with("GameData/"))
            || name.contains([':', '\\'])
            || name
                .split('/')
                .any(|p| p.is_empty() || p.ends_with(['.', ' ']))
        {
            return Err(DAMAGED.into());
        }
        let path = dest.join(name);
        let bytes = rest.get(..size).ok_or(DAMAGED)?;
        fs::create_dir_all(path.parent().unwrap()).map_err(|_| BUSY)?;
        fs::File::create_new(path)
            .and_then(|mut f| f.write_all(bytes))
            .map_err(|_| BUSY)?;
        rest = &rest[size..];
    }
    if !rest.is_empty() {
        return Err(DAMAGED.into());
    }
    Ok(())
}

// Restrict both setup and cleanup to normal directories on a local drive.
pub fn valid(app: &Path) -> Result<(), String> {
    let bad = "Choose a short local folder without links, for example D:\\Games.";
    if app.as_os_str().to_string_lossy().encode_utf16().count() > 84
        || !matches!(app.components().next(),Some(Component::Prefix(p)) if matches!(p.kind(),Prefix::Disk(_)))
        || !app.is_absolute()
        || app.file_name().is_none()
    {
        return Err(bad.into());
    }
    for dir in app.ancestors() {
        if let Some(name) = dir.file_name()
            && name.to_string_lossy().ends_with(['.', ' '])
        {
            return Err(bad.into());
        }
        match fs::symlink_metadata(dir) {
            Ok(m) if m.is_dir() && m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0 => (),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
            _ => return Err(bad.into()),
        }
    }
    Ok(())
}

fn read_plain(path: &Path, limit: u64) -> Result<Vec<u8>, String> {
    let m = fs::symlink_metadata(path).map_err(|_| RECOVER)?;
    if !m.is_file() || m.len() > limit || m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Err(RECOVER.into());
    }
    fs::read(path).map_err(|_| RECOVER.into())
}

fn receipt(app: &Path) -> Result<[String; 2], String> {
    let data = read_plain(&app.join(RECEIPT), 1024)?;
    let pair: [String; 2] = serde_json::from_slice(&data).map_err(|_| RECOVER)?;
    if pair
        .iter()
        .any(|v| v.len() != 64 || !v.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return Err(RECOVER.into());
    }
    Ok(pair)
}

fn clean_dirs(root: &Path, manifest: &package::Manifest) {
    let mut dirs = std::collections::BTreeSet::new();
    for name in manifest.files.keys() {
        for part in Path::new(name).ancestors().skip(1) {
            dirs.insert(root.join(part));
        }
    }
    for dir in dirs.iter().rev() {
        if valid_parents(dir) {
            let _ = fs::remove_dir(dir);
        }
    }
}

fn valid_parents(path: &Path) -> bool {
    path.ancestors().all(|d| {
        fs::symlink_metadata(d)
            .is_ok_and(|m| m.is_dir() && m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0)
    })
}

// Old payloads may contain user additions or changed files. Keep those in
// a named backup beside the application, never in the runtime search path.
fn retire(old: &Path, pin: &str, launcher: &str) -> Result<(), String> {
    let data = old.join("GameData");
    if data.exists() {
        let manifest = package::load(&data, pin)?;
        let report = maintenance::uninstall(&old.join(GAME), &manifest, pin)?;
        if !report.preserved.is_empty() {
            return Err(RECOVER.into());
        }
        clean_dirs(&data, &manifest);
    }
    let exe = old.join(GAME);
    if exe.exists() {
        if hash(&read_plain(&exe, 16_000_000)?) != launcher {
            return Err(RECOVER.into());
        }
        fs::remove_file(exe).map_err(|_| BUSY)?;
    }
    fs::remove_file(old.join(RECEIPT)).map_err(|_| BUSY)?;
    fs::remove_dir(old).map_err(|_| RECOVER.into())
}

// Uninstall may preserve pre-existing, empty content directories. Reuse only
// the known layout in place. Never walk arbitrary trees or follow redirects.
fn empty_layout(dir: &Path, depth: u8) -> Result<bool, String> {
    for entry in fs::read_dir(dir).map_err(|_| BUSY)? {
        let entry = entry.map_err(|_| BUSY)?;
        let name = entry.file_name();
        if !matches!(
            (depth, name.to_str()),
            (0, Some("Content")) | (1, Some("generations" | "leases"))
        ) {
            return Ok(false);
        }
        let meta = entry.metadata().map_err(|_| BUSY)?;
        if !meta.is_dir()
            || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
            || !empty_layout(&entry.path(), depth + 1)?
        {
            return Ok(false);
        }
    }
    Ok(true)
}

fn resuming(app: &Path) -> Result<bool, String> {
    let marker = app.join(PENDING);
    Ok(!PIN.is_empty()
        && marker.try_exists().map_err(|_| BUSY)?
        && read_plain(&marker, 128)? == PIN.as_bytes())
}

fn reusable(app: &Path) -> Result<bool, String> {
    Ok(empty_layout(app, 0)? || owned::retained(app, false))
}

pub fn occupied(app: &Path) -> Result<bool, String> {
    valid(app)?;
    Ok(app.try_exists().map_err(|_| BUSY)? && !resuming(app).unwrap_or(false) && !reusable(app)?)
}

pub fn install(app: &Path, desktop: bool, update: bool) -> Result<Option<PathBuf>, String> {
    valid(app)?;
    if registration::location()? != update.then(|| app.to_owned()) {
        return Err(RECOVER.into());
    }
    if update {
        let installed = inspect_registered(app).ok().map(|(_, version)| version);
        prevent_downgrade(app, installed.as_deref())?;
    }
    let parent = app.parent().ok_or(BUSY)?;
    fs::create_dir_all(parent).map_err(|_| BUSY)?;
    let marker = app.join(PENDING);
    let resuming = resuming(app)?;
    if !update && !resuming && app.try_exists().map_err(|_| BUSY)? && !reusable(app)? {
        return Err("That folder already contains files. Choose another location.".into());
    }
    let stage = tempfile::Builder::new()
        .prefix(".sg-stage-")
        .tempdir_in(parent)
        .map_err(|_| BUSY)?;
    let dest = stage.path();
    extract(
        &payload(&env::current_exe().map_err(|_| DAMAGED)?).ok_or(DAMAGED)?,
        dest,
    )?;
    let data = dest.join("GameData");
    let manifest = package::load(&data, PIN)?;
    if option_env!("SG_RELEASE_VERSION").is_some_and(|version| manifest.version != version) {
        return Err(DAMAGED.into());
    }
    package::preflight(&data, &manifest, true)?;
    let launcher = hash(&read_plain(&dest.join(GAME), 16_000_000)?);
    fs::write(
        dest.join(RECEIPT),
        serde_json::to_vec(&[PIN, &launcher]).unwrap(),
    )
    .map_err(|_| BUSY)?;
    let previous = if update && !resuming {
        Some(receipt(app)?)
    } else {
        None
    };
    let desktop = desktop || shortcut::existing(&app.join(GAME)).is_some();
    fs::create_dir_all(app).map_err(|_| BUSY)?;
    // Files could have appeared while Setup was unpacking the payload.
    valid(app)?;
    if !update && !resuming && !empty_layout(app, 0)? && !owned::retained(app, true) {
        return Err(CHANGED.into());
    }
    let backup = tempfile::Builder::new()
        .prefix("Smokin Guns previous-")
        .tempdir_in(parent)
        .map_err(|_| BUSY)?
        .keep();
    let mut moved = Vec::new();
    let mut placed = Vec::new();
    // Write and flush a pinned intent before moving anything. After process
    // interruption, Setup can restage this build even if the receipt is absent.
    if !resuming {
        let mut f = fs::File::create_new(&marker).map_err(|_| BUSY)?;
        f.write_all(PIN.as_bytes())
            .and_then(|_| f.sync_all())
            .map_err(|_| BUSY)?;
    }
    let result = (|| -> Result<(), String> {
        for name in ["GameData", GAME, RECEIPT] {
            let target = app.join(name);
            if (update || resuming) && target.try_exists().map_err(|_| BUSY)? {
                let meta = fs::symlink_metadata(&target).map_err(|_| BUSY)?;
                if meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
                    || meta.is_dir() != (name == "GameData")
                {
                    return Err(RECOVER.into());
                }
                fs::rename(&target, backup.join(name)).map_err(|_| BUSY)?;
                moved.push(name);
            }
            if target.try_exists().map_err(|_| BUSY)? {
                return Err(BUSY.into());
            }
            fs::rename(dest.join(name), target).map_err(|_| BUSY)?;
            placed.push(name);
        }
        registration::install(app, &manifest.version, desktop)
    })();
    if let Err(e) = result {
        for name in placed.iter().rev() {
            fs::rename(app.join(name), dest.join(name))
                .map_err(|_| format!("{BUSY}\nPrevious files: {}", backup.display()))?;
        }
        for name in moved.iter().rev() {
            fs::rename(backup.join(name), app.join(name))
                .map_err(|_| format!("{BUSY}\nPrevious files: {}", backup.display()))?;
        }
        let _ = fs::remove_dir(backup);
        if !resuming {
            let _ = fs::remove_file(&marker);
        }
        return Err(e);
    }
    fs::remove_file(&marker).map_err(|_| BUSY)?;
    if resuming && !moved.is_empty() {
        return Ok(Some(backup));
    }
    if let Some([pin, launcher]) = previous {
        if retire(&backup, &pin, &launcher).is_err() {
            return Ok(Some(backup));
        }
    } else {
        let _ = fs::remove_dir(backup);
    }
    Ok(None)
}

pub fn installed(app: &Path) -> Result<bool, String> {
    Ok(app.join(RECEIPT).try_exists().map_err(|_| RECOVER)?
        && registration::location()?.is_some_and(|p| shortcut::same_path(&p, app)))
}

pub fn fixture() -> Option<PathBuf> {
    if env::var_os("SMOKING_HIDDEN_RUN")?.to_str()? != "1" {
        return None;
    }
    let root = PathBuf::from(env::var_os("SG_WIN_FIXTURE")?);
    (root.is_absolute() && root.join(".setup-win-test").is_file() && valid_parents(&root))
        .then_some(root)
}

// Only known inventory and launcher pairs can run before an update.
const PREVIOUS: &[(&str, &str)] = &[
    (
        "b35dbd02b5dff6fd25a72674f5bddcdbea9b63189908e09a534c3fa5f36fb96e",
        "f9d69ded04d2e6d1d6dff1c943134bb0c2880d086b95749b361b7bef9ab53a33",
    ),
    (
        "fc4b03a7d8933220bae833296eb19863fcd41ef6276fab62bcd56f276f83e1c8",
        "8445334fd4051203ea11a0a378f8c211d9d38e188267e089591ffa456e82c440",
    ),
    (
        "539f9f73ae171977d80e566c7c3d73bbc8a2bd0fee70a03b5b317de51b5a3994",
        "1ccb1a34676c55eeba7ad76d46ab65046c82bae64916dcf8b1e2271fbf9598a5",
    ),
    (
        "d7f7d14b9f7ef33b32b38e574371848d2a0fa2da6628fd01557d94bda7350a06",
        "1fa4c7b114350edf4c76073a82910ee9d91edc540dd1fc153a6a8af3a2c9b3d6",
    ),
    (
        "10e28d2e68af22fb9ea54637e86032f9dddeae0b9dd7639726303c08efa4da57",
        "f0982585f5910a49f45fbf94c603d6960428446c057be6241d828ecbce066ae5",
    ),
    (
        "905737e36183dc101fc01661b5014a707f52de4a3ad83eaaac8e5846bffcc43a",
        "e5fac3713db43d9b7d7ff689e3d3d98d635f26664d9eccbae0966b1ecc74220f",
    ),
    (
        "e8aaf07ad926180c687fbcc881f63c91f6dced0b5d9b5b3d97830e629530a394",
        "a9cd72919a1b86d75044eb7fdf06f23d41bfb590e522eb6aecfac017795cf1c7",
    ),
    (
        "7c57015f5b101c9e68458750bc8e34605c3a2aae8c47c24930a8de93bb3ba52b",
        "704d1f8ed9e56bafbafca77068ba02adfd4168ca351d702e48263a66c92b515c",
    ),
];

fn recognized(pin: &str, launcher: &str) -> bool {
    (pin == PIN && Some(launcher) == option_env!("SG_GAME_HASH"))
        || PREVIOUS.contains(&(pin, launcher))
        || previous_pair(
            option_env!("SG_PREVIOUS_RELEASES").unwrap_or(""),
            pin,
            launcher,
        )
}

fn previous_pair(releases: &str, pin: &str, launcher: &str) -> bool {
    releases
        .lines()
        .filter_map(|line| line.split_once(':'))
        .any(|pair| pair == (pin, launcher))
}

fn release_number(version: &str) -> Option<[u32; 4]> {
    if matches!(version, "Alpha 8" | "Alpha 8 · Setup v2 preview") {
        return Some([0, 1, 0, 8]);
    }
    let mut parts = version.split('.');
    let mut number = [0; 4];
    for component in &mut number {
        let part = parts.next()?;
        if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        *component = part.parse().ok()?;
    }
    parts.next().is_none().then_some(number)
}

fn is_downgrade(candidate: &str, installed: &str) -> bool {
    match (release_number(candidate), release_number(installed)) {
        (Some(candidate), Some(installed)) => candidate < installed,
        _ => false,
    }
}

fn prevent_downgrade(app: &Path, verified: Option<&str>) -> Result<(), String> {
    let display_version = registration::display_version(app);
    if verified
        .into_iter()
        .chain(display_version.as_deref())
        .any(|version| is_downgrade(RELEASE_VERSION, version))
    {
        return Err(
            "A newer Smokin' Guns release is already installed. Download the current Setup.exe."
                .into(),
        );
    }
    Ok(())
}

fn verified_identity(app: &Path) -> Result<[String; 2], String> {
    valid(app)?;
    if app.join(PENDING).try_exists().map_err(|_| BUSY)? {
        return Err(RECOVER.into());
    }
    let [pin, launcher] = receipt(app)?;
    if !recognized(&pin, &launcher) || hash(&read_plain(&app.join(GAME), 16_000_000)?) != launcher {
        return Err(RECOVER.into());
    }
    Ok([pin, launcher])
}

// Inspect without preparing runtime files, writing links or refreshing the
// registration. The user can still cancel from the first Windows dialog.
fn inspect_registered(app: &Path) -> Result<([String; 2], String), String> {
    let identity = verified_identity(app)?;
    let data = app.join("GameData");
    let manifest = package::load(&data, &identity[0])?;
    package::verify_installed(&data, &manifest)?;
    Ok((identity, manifest.version))
}

pub fn setup(quiet: bool, lock: *mut std::ffi::c_void) -> Result<(), String> {
    use wizard::{Action, Mode};
    let current = registration::location()?;
    let app = if quiet {
        let app = fixture()
            .ok_or("Setup requires an isolated fixture.")?
            .join("Smokin' Guns");
        if current.as_ref().is_some_and(|p| *p != app) {
            return Err(RECOVER.into());
        }
        // Unattended deployment is restricted to a marked, hidden test fixture.
        if env::var_os("SG_WIN_WIZARD").is_none() {
            install(&app, true, current.is_some())?;
            return Ok(());
        }
        app
    } else if let Some(path) = &current {
        path.clone()
    } else {
        PathBuf::from(env::var_os("LOCALAPPDATA").ok_or(BUSY)?)
            .join("Programs")
            .join("Smokin' Guns")
    };

    let inspected = current
        .as_ref()
        .and_then(|path| inspect_registered(path).ok());
    let installed_version = inspected.as_ref().map(|(_, version)| version.as_str());
    if current.is_some() {
        prevent_downgrade(&app, installed_version)?;
    }
    let mode = match &inspected {
        Some(([pin, launcher], _))
            if pin == PIN && Some(launcher.as_str()) == option_env!("SG_GAME_HASH") =>
        {
            Mode::Current
        }
        Some(_) => Mode::Update,
        None if current.is_some() => Mode::Repair,
        None => Mode::Install,
    };
    let dest = match wizard::show_versioned(app, mode, None, installed_version.map(str::to_owned))?
    {
        Action::Cancel => return Ok(()),
        Action::Play(path) => path,
    };
    check_install(&dest)?;
    // Release the guard only when handing off to the game supervisor.
    unsafe {
        windows_sys::Win32::Foundation::CloseHandle(lock);
    }
    let mut play = Command::new(dest.join(GAME));
    play.current_dir(&dest);
    if quiet {
        // A marked fixture exercises the real Play handoff without a window.
        if !play.arg("--headless").status().map_err(|_| BUSY)?.success() {
            return Err("Hidden Play check failed.".into());
        }
    } else {
        play.spawn()
            .map_err(|_| "Installed. Open Smokin' Guns from Start.")?;
    }
    Ok(())
}

// Re-check the target after the dialog has been open, before starting a
// packaged program. Only Setup accepts older, explicitly approved builds.
pub fn check_install(app: &Path) -> Result<(), String> {
    if !installed(app)? {
        return Err(RECOVER.into());
    }
    if !BUNDLE.is_empty() {
        inspect_registered(app)?;
    } else {
        valid(app)?;
        let data = app.join("GameData");
        package::verify_installed(&data, &package::load(&data, PIN)?)?;
    }
    Ok(())
}

// Start the installed Manage window outside the application folder from
// the outset. The shortcut process exits before the dialog acquires the
// guard, so even the installed EXE can be removed without replacing the UI.
// Standalone Setup is already outside the installation and stays in place.
pub fn request_manage(app: &Path, quiet: bool, flags: &[std::ffi::OsString]) -> Result<(), String> {
    start_helper(app, quiet, "--finish-manage", flags)
}

pub fn request_removal(app: &Path, quiet: bool) -> Result<(), String> {
    start_helper(app, quiet, "--finish-uninstall", &[])
}

fn start_helper(
    app: &Path,
    quiet: bool,
    action: &str,
    flags: &[std::ffi::OsString],
) -> Result<(), String> {
    valid(app)?;
    if !installed(app)?
        || (quiet && !fixture().is_some_and(|p| shortcut::same_path(&p.join("Smokin' Guns"), app)))
    {
        return Err(RECOVER.into());
    }
    let [pin, launcher] = receipt(app)?;
    let bytes = read_plain(&env::current_exe().map_err(|_| BUSY)?, 16_000_000)?;
    if pin != PIN || hash(&bytes) != launcher {
        return Err(RECOVER.into());
    }
    let dir = env::temp_dir();
    let (path, _pinned) = prepare_helper(&dir, &bytes, &launcher)?;
    Command::new(&path)
        .arg(action)
        .args(flags)
        .current_dir(dir)
        .spawn()
        .map_err(|_| BUSY)?;
    Ok(())
}

// Never replace an unknown file in Temp. Pin the verified copy against
// writes until spawn. If the cache is damaged, use a new private file.
fn prepare_helper(dir: &Path, bytes: &[u8], launcher: &str) -> Result<(PathBuf, fs::File), String> {
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::{FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ};
    let pin = |path: &Path| -> Option<fs::File> {
        let mut file = fs::OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)
            .ok()?;
        maintenance::checked_info(&file, false).ok()?;
        maintenance::verifies(&mut file, Some(bytes.len() as u64), launcher)
            .ok()?
            .then_some(file)
    };
    let cache = dir.join(format!("sg-manage-{launcher}.exe"));
    if let Some(file) = pin(&cache) {
        return Ok((cache, file));
    }
    let mut tmp = tempfile::Builder::new()
        .prefix("sg-manage-")
        .suffix(".exe")
        .tempfile_in(dir)
        .map_err(|_| BUSY)?;
    tmp.write_all(bytes).map_err(|_| BUSY)?;
    let path = match tmp.persist_noclobber(&cache) {
        Ok(_) => cache,
        Err(error) => error.file.keep().map_err(|_| BUSY)?.1,
    };
    let file = pin(&path).ok_or(RECOVER)?;
    Ok((path, file))
}

pub fn helper_install(quiet: bool) -> Result<PathBuf, String> {
    let app = registration::location()?.ok_or(RECOVER)?;
    if quiet && !fixture().is_some_and(|p| p.join("Smokin' Guns") == app) {
        return Err(RECOVER.into());
    }
    removal_identity(&app)?;
    Ok(app)
}

pub fn finish_removal(quiet: bool) -> Result<(), String> {
    let app = helper_install(quiet)?;
    if !quiet || env::var_os("SG_WIN_WIZARD").is_some() {
        return wizard::confirm(&app);
    }
    // Fixture-only unattended removal never acts on profile data.
    remove_registered(&app, &removal_identity(&app)?, true).map(|_| ())
}

// Setup verifies known pairs (including prior releases). The standalone
// helper must instead match the installed supervisor and its own package pin.
pub(crate) fn removal_identity(app: &Path) -> Result<[String; 2], String> {
    valid(app)?;
    if !installed(app)? || app.join(PENDING).try_exists().map_err(|_| BUSY)? {
        return Err(RECOVER.into());
    }
    if !BUNDLE.is_empty() {
        return verified_identity(app);
    }
    let exe = app.join(GAME);
    let helper = env::current_exe().map_err(|_| BUSY)?;
    let [pin, launcher] = receipt(app)?;
    if pin != PIN
        || shortcut::same_path(&exe, &helper)
        || hash(&read_plain(&helper, 16_000_000)?) != launcher
        || hash(&read_plain(&exe, 16_000_000)?) != launcher
    {
        return Err(RECOVER.into());
    }
    Ok([pin, launcher])
}

pub(crate) fn remove_registered(
    app: &Path,
    identity: &[String; 2],
    remove_imports: bool,
) -> Result<usize, String> {
    if &removal_identity(app)? != identity {
        return Err(RECOVER.into());
    }
    let [pin, launcher] = identity;
    let exe = app.join(GAME);
    let data = app.join("GameData");
    let manifest = package::load(&data, pin)?;
    let preserved = if remove_imports {
        owned::remove(app)?
    } else {
        owned::remove_selected(app, false)?
    };
    let report = maintenance::remove_payload(&exe, &manifest, pin, true)?;
    if !report.preserved.is_empty() {
        return Err(format!(
            "Some files are in use or have changed. Close other programs and run Uninstall again. Setup can repair the game.\n{}",
            app.display()
        ));
    }
    // Keep the registered launch path, receipt and package pin usable until
    // even the last shell operation succeeds. Locked files allow a later retry.
    finalize(app, pin, launcher)?;
    clean_dirs(&data, &manifest);
    let _ = fs::remove_dir(app);
    Ok(preserved)
}

fn finalize(app: &Path, pin: &str, launcher: &str) -> Result<(), String> {
    use std::ffi::OsStr;
    use windows_sys::Win32::Storage::FileSystem::{DELETE, FILE_READ_ATTRIBUTES, FILE_READ_DATA};
    shortcut::remove(shortcut::fixture_root()?.as_deref(), &app.join(GAME))?;
    let dirs = maintenance::open_application(app).map_err(|_| BUSY)?;
    let base = dirs.last().unwrap();
    let data = maintenance::open_directory(base, OsStr::new("GameData")).map_err(|_| BUSY)?;
    let named = maintenance::volume_has_named_streams(base).map_err(|_| BUSY)?;
    let receipt_hash = hash(&serde_json::to_vec(&[pin, launcher]).unwrap());
    let entries = [
        (&data, "package.json", pin),
        (base, RECEIPT, &receipt_hash),
        (base, GAME, launcher),
    ];
    let mut handles = Vec::new();
    for (parent, name, digest) in entries {
        let mut file = maintenance::open_child(
            parent,
            OsStr::new(name),
            FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
            0,
        )
        .map_err(|_| BUSY)?;
        if !maintenance::verifies(&mut file, None, digest).map_err(|_| BUSY)? {
            return Err(RECOVER.into());
        }
        handles.push(file);
    }
    let result = (|| {
        for ((parent, name, _), file) in entries.iter().zip(&handles) {
            maintenance::mark_verified_file(parent, OsStr::new(name), file, named, 1)?;
        }
        registration::remove(app)
    })();
    if result.is_err() {
        for file in &handles {
            maintenance::set_disposition(file, false)?;
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn temporary_helper_reuses_only_the_verified_copy() {
        let dir = tempfile::tempdir().unwrap();
        let bytes = b"test supervisor";
        let sha = hash(bytes);
        let cache = prepare_helper(dir.path(), bytes, &sha).unwrap().0;
        assert_eq!(prepare_helper(dir.path(), bytes, &sha).unwrap().0, cache);
        fs::write(&cache, b"unrelated file!").unwrap();
        let fallback = prepare_helper(dir.path(), bytes, &sha).unwrap().0;
        assert_ne!(cache, fallback);
        assert_eq!(fs::read(cache).unwrap(), b"unrelated file!");
        assert_eq!(fs::read(fallback).unwrap(), bytes);
    }

    #[test]
    fn manage_requires_a_known_inventory_and_launcher_pair() {
        for &(pin, launcher) in PREVIOUS {
            assert!(recognized(pin, launcher));
        }
        assert!(!recognized(PREVIOUS[0].0, PREVIOUS[1].1));
        assert!(!recognized(PREVIOUS[1].0, &"f".repeat(64)));
        assert!(!recognized(&"f".repeat(64), PREVIOUS[0].1));
    }

    #[test]
    fn previous_pairs_are_matched_without_crossing_releases() {
        let releases = "inventory1:launcher1\ninventory2:launcher2\ninvalid";
        assert!(previous_pair(releases, "inventory2", "launcher2"));
        assert!(!previous_pair(releases, "inventory1", "launcher2"));
        assert!(!previous_pair(releases, "invalid", ""));
    }

    #[test]
    fn release_comparison_is_numeric_and_accepts_the_legacy_preview() {
        assert!(is_downgrade("0.1.0.9", "0.1.0.10"));
        assert!(!is_downgrade("0.1.0.10", "0.1.0.9"));
        assert!(!is_downgrade("0.1.0.9", "0.1.0.9"));
        assert!(is_downgrade("Alpha 8", "0.1.0.9"));
        assert!(!is_downgrade("0.1.0.9", "Alpha 8 · Setup v2 preview"));
        assert!(!is_downgrade("0.1.0.9", "invalid"));
        assert!(!is_downgrade("0.1.0.9", "0.1.0.10.1"));
        assert!(!is_downgrade("0.1.0.9", "0.1.0.+10"));
    }

    #[test]
    fn reinstall_only_accepts_the_empty_content_layout() {
        let tmp = tempfile::tempdir().unwrap();
        let app = tmp.path().join("game");
        fs::create_dir(&app).unwrap();
        assert!(empty_layout(&app, 0).unwrap());
        for name in ["Content", "Content/generations", "Content/leases"] {
            fs::create_dir(app.join(name)).unwrap();
            assert!(empty_layout(&app, 0).unwrap());
        }
        for name in ["GameData", "Content/extra", "Content/generations/other"] {
            fs::create_dir(app.join(name)).unwrap();
            assert!(!empty_layout(&app, 0).unwrap());
            fs::remove_dir(app.join(name)).unwrap();
        }
        for name in [
            GAME,
            RECEIPT,
            PENDING,
            "Content/active.json",
            "Content/leases/keep.txt",
        ] {
            fs::write(app.join(name), b"original").unwrap();
            assert!(!empty_layout(&app, 0).unwrap());
            assert_eq!(fs::read(app.join(name)).unwrap(), b"original");
            fs::remove_file(app.join(name)).unwrap();
        }
        let outside = tmp.path().join("outside");
        fs::create_dir(&outside).unwrap();
        let link = app.join("Content/leases");
        fs::remove_dir(&link).unwrap();
        maintenance::tests::create_junction(&link, &outside);
        let blocked = !empty_layout(&app, 0).unwrap();
        fs::remove_dir(&link).unwrap();
        assert!(blocked);
    }

    #[test]
    fn no_extraction_escape() {
        let tmp = tempfile::tempdir().unwrap();
        for path in [
            "../outside",
            "GameData/../other",
            "GameData/a:b",
            "GameData/a.",
        ] {
            let json = serde_json::to_vec(&[(path, 1)]).unwrap();
            let mut data = (json.len() as u32).to_le_bytes().to_vec();
            data.extend(json);
            data.push(0);
            assert!(extract(&data, tmp.path()).is_err());
        }
    }
}
