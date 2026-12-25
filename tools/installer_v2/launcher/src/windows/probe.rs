//! Unattended checks require the marked, isolated hidden desktop fixture.
use super::*;
use std::{env, fs};

pub(super) struct Probe {
    root: PathBuf,
    test: String,
    stage: u8,
    hwnd: Option<HWND>,
    held: Option<fs::File>,
}
fn label(hwnd: HWND, id: i32) -> String {
    let mut buffer = [0u16; 512];
    let n = unsafe { GetDlgItemTextW(hwnd, id, buffer.as_mut_ptr(), 512) };
    String::from_utf16_lossy(&buffer[..n as usize])
}

pub(super) fn stage_download(app: &Path) -> Result<(), String> {
    if let Some(root) = install::fixture()
        && env::var("SG_WIN_WIZARD").as_deref() == Ok("import")
    {
        if !shortcut::same_path(app, &root.join(install::GAME.trim_end_matches(".exe"))) {
            return Err("Unexpected fixture path.".into());
        }
        for (src, dst) in [("prepared", "Content"), ("download", "Cache")] {
            fs::rename(root.join(src), app.join(dst)).map_err(|e| e.to_string())?;
        }
        if !app.join("Cache/original").is_dir() {
            return Err("Missing cached fixture.".into());
        }
    }
    Ok(())
}

impl Probe {
    pub(super) fn new() -> Option<Self> {
        Some(Self {
            root: install::fixture()?,
            test: env::var("SG_WIN_WIZARD").unwrap_or_default(),
            stage: 0,
            hwnd: None,
            held: None,
        })
    }
    pub(super) fn drive(&mut self, hwnd: HWND, s: &State) -> Option<isize> {
        let cleanup = matches!(
            self.test.as_str(),
            "full-cleanup" | "retain-imports" | "shared-only"
        );
        let retry = self.test == "previous-retry";
        if (cleanup || retry) && *self.hwnd.get_or_insert(hwnd) != hwnd {
            return Some(-1);
        }
        if env::var_os("SG_WIN_CAPTURE").is_some() {
            let name = match s.step {
                Step::Occupied => "occupied",
                Step::Entry => match s.mode {
                    Mode::Install if s.ready => "reuse",
                    Mode::Install => "install",
                    Mode::Update if s.ready => "playupdate",
                    Mode::Current if s.ready => "play",
                    Mode::Update => "update",
                    Mode::Repair => "repair",
                    _ => "installed",
                },
                Step::Source if s.source.is_some() => "found",
                Step::Source => "missing",
                Step::Manage if s.ready => "maintenance",
                Step::Manage => "manage",
                Step::Download => "download",
                Step::Busy if self.test == "progress" => "",
                Step::Busy if matches!(s.job, Job::Import(_)) => "progress",
                Step::Failure => "failure",
                Step::Ready if matches!(s.job, Job::Install) => "reused",
                Step::Ready => "ready",
                Step::Confirm if self.test == "full-cleanup" && self.stage == 3 => "purge",
                Step::Confirm if self.test == "retain-imports" && self.stage == 3 => "retain",
                Step::Confirm if self.test == "shared-only" => "shared",
                Step::Confirm => "uninstall",
                Step::Removed if self.test == "retain-imports" => "kept",
                Step::Removed => "removed",
                _ => "",
            };
            if !name.is_empty() {
                capture(hwnd, &self.root.join(format!("card-{name}.bmp")))
            }
        }
        let log = |line: &str| {
            if let Some(path) = env::var_os("SG_SETUP_TEST_LOG") {
                let _ = fs::write(path, line);
            }
        };
        // Exercise the existing version directly from Setup. Keep game must
        // return to Manage. Block finalization once, then release the receipt
        // and require a new confirmation before retrying in this same dialog.
        if retry {
            use std::os::windows::fs::OpenOptionsExt;
            use windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ;
            let button = match (&s.step, self.stage) {
                (Step::Entry, 0) if s.mode == Mode::Update => SECONDARY,
                (Step::Manage, 1 | 3) => SECONDARY,
                (Step::Confirm, 2) if label(hwnd, IDOK) == "Keep game" => IDOK,
                (Step::Confirm, 4) => {
                    let Ok(file) = fs::OpenOptions::new()
                        .read(true)
                        .share_mode(FILE_SHARE_READ)
                        .open(s.app.join("Installation.json"))
                    else {
                        return Some(-1);
                    };
                    self.held = Some(file);
                    SECONDARY
                }
                (Step::Failure, 5)
                    if matches!(s.job, Job::Remove) && label(hwnd, IDOK) == "Retry" =>
                {
                    self.held = None;
                    IDOK
                }
                (Step::Confirm, 6) if matches!(s.job, Job::InspectRemoval) => SECONDARY,
                (Step::Removed, 7) => {
                    log("SAME_WINDOW_RETRY_PASS");
                    return Some(0);
                }
                (Step::Busy, _) => return None,
                _ => return Some(-1),
            };
            self.stage += 1;
            unsafe {
                PostMessageW(hwnd, WM_COMMAND, button as usize, 0);
            }
            return None;
        }
        let command = match s.step {
            Step::Occupied if self.test == "occupied" => {
                if label(hwnd, IDOK) != "&Choose folder..."
                    || label(hwnd, FOLDER) != "Open folder"
                    || label(hwnd, SECONDARY) != "Back"
                    || label(hwnd, 1004) != s.app.display().to_string()
                {
                    return Some(-1);
                }
                match self.stage {
                    0 => {
                        self.stage = 1;
                        SECONDARY
                    }
                    2 => {
                        log("FOLDER_PROTECTED");
                        IDCANCEL
                    }
                    _ => return Some(-1),
                }
            }
            Step::Entry => {
                let expected = match s.mode {
                    Mode::Install => "install",
                    Mode::Current => "current",
                    Mode::Update => "update",
                    Mode::Repair => "repair",
                    _ => return Some(-1),
                };
                let is_cancel = self.test == format!("cancel-{expected}");
                let primary = label(hwnd, IDOK);
                let ok = label(hwnd, 1004) == s.app.display().to_string()
                    && if s.mode == Mode::Install {
                        label(hwnd, FOLDER) == "&Browse..."
                            && label(hwnd, 1201)
                                == if s.ready {
                                    "About 125 MB"
                                } else {
                                    "About 1.4 GB"
                                }
                            && label(hwnd, 1203) == if s.ready { "200 MB" } else { "5.0 GB" }
                            && label(hwnd, 1002).contains("No import required.") == s.ready
                            && label(hwnd, 1205).contains(" GB")
                            && primary == "&Install"
                    } else {
                        label(hwnd, FOLDER) == "Open folder"
                            && label(hwnd, 1001) == s.page().title
                            && primary == s.page().primary
                    };
                if !ok || fs::write(self.root.join("wizard-seen.txt"), &self.test).is_err() {
                    return Some(-1);
                }
                if s.ready
                    && s.mode != Mode::Install
                    && (primary != "&Play"
                        || label(hwnd, SECONDARY) != "&Manage"
                        || (s.mode == Mode::Update && label(hwnd, TERTIARY) != "&Update"))
                {
                    return Some(-1);
                }
                if is_cancel {
                    IDCANCEL
                } else {
                    match (self.test.as_str(), s.mode, s.ready) {
                        ("install", Mode::Install, true) => IDOK,
                        ("occupied", Mode::Install, false) if self.stage == 1 => {
                            self.stage = 2;
                            IDOK
                        }
                        ("play", Mode::Current, true) | ("play-previous", Mode::Update, true) => {
                            IDOK
                        }
                        ("retain-imports" | "shared-only", Mode::Current, true)
                            if self.stage == 0 =>
                        {
                            self.stage = 1;
                            SECONDARY
                        }
                        ("manage-ready", Mode::Current, true)
                        | ("manage-previous", Mode::Update, _)
                        | ("manage", Mode::Current, false) => SECONDARY,
                        ("update-ready", Mode::Update, true) => TERTIARY,
                        (_, _, false) if self.test == expected => IDOK,
                        _ => return Some(-1),
                    }
                }
            }
            Step::Confirm => {
                if label(hwnd, IDOK) != "Keep game" || label(hwnd, SECONDARY) != "Uninstall" {
                    return Some(-1);
                }
                if cleanup {
                    if !matches!(s.job, Job::InspectRemoval) {
                        return Some(-1);
                    }
                    let Some(plan) = &s.plan else {
                        return Some(-1);
                    };
                    let rows = plan.rows();
                    let expected_label = if self.test == "shared-only" {
                        "Remove imported game assets"
                    } else {
                        "Remove shared game assets"
                    };
                    if label(hwnd, REMOVE + 1) != expected_label
                        || !label(hwnd, 1007).contains("earlier Alphas")
                    {
                        log("Missing removal option or warning");
                        return Some(-1);
                    }
                    if self.test == "shared-only" {
                        if self.stage != 2
                            || rows[0].is_some()
                            || rows[1].is_none()
                            || rows[2].is_some()
                            || plan.checked != [false; 3]
                            || label(hwnd, 1031).is_empty()
                            || unsafe {
                                IsWindowVisible(GetDlgItem(hwnd, REMOVE)) != 0
                                    || IsWindowVisible(GetDlgItem(hwnd, REMOVE + 1)) == 0
                                    || IsWindowVisible(GetDlgItem(hwnd, REMOVE + 2)) != 0
                                    || IsDlgButtonChecked(hwnd, REMOVE + 1) != BST_UNCHECKED
                            }
                        {
                            return Some(-1);
                        }
                        log("SHARED_ONLY_PASS");
                        return Some(0);
                    }
                    if rows.iter().any(Option::is_none)
                        || (0..3).any(|i| label(hwnd, 1030 + i).is_empty())
                    {
                        log("Missing removal options");
                        return Some(-1);
                    }
                    let full = self.test == "full-cleanup";
                    if self.stage == 2 {
                        if plan.checked != [true, false, false] {
                            return Some(-1);
                        }
                        self.stage = 3;
                        for index in if full { 1..3 } else { 0..1 } {
                            unsafe {
                                let id = REMOVE + index;
                                CheckDlgButton(
                                    hwnd,
                                    id,
                                    if full { BST_CHECKED } else { BST_UNCHECKED },
                                );
                                PostMessageW(hwnd, WM_COMMAND, id as usize, 0);
                            }
                        }
                        return None;
                    }
                    if self.stage != 3 || plan.checked != [full; 3] {
                        return Some(-1);
                    }
                    self.stage = 4;
                    SECONDARY
                } else {
                    IDOK
                }
            }
            Step::Removed => {
                if cleanup
                    && (self.test == "shared-only"
                        || self.stage != 4
                        || !matches!(s.job, Job::Remove))
                {
                    return Some(-1);
                }
                log(&format!("REMOVED {:?}", s.results));
                return Some(0);
            }
            Step::Manage => {
                if label(hwnd, SECONDARY) != "Uninstall..."
                    || label(hwnd, CHOICE) != "Import or repair assets from 1.1"
                    || label(hwnd, CHOICE + 1) != "Open installation folder"
                    || unsafe { IsWindowVisible(GetDlgItem(hwnd, CHOICE + 3)) } != 0
                {
                    return Some(-1);
                }
                if cleanup {
                    let expected = if self.test == "full-cleanup" {
                        s.mode == Mode::Manage && self.stage == 0
                    } else {
                        s.mode == Mode::Current && self.stage == 1
                    };
                    if !expected {
                        return Some(-1);
                    }
                    self.stage = 2;
                    SECONDARY
                } else {
                    log("NATIVE_MANAGE");
                    return Some(0);
                }
            }
            Step::Source if self.test == "progress" && s.source.is_some() => IDOK,
            Step::Busy if self.test == "progress" && matches!(s.job, Job::Import(_)) => {
                if self.stage == 0 && s.progress.percent < 5 {
                    capture(hwnd, &self.root.join("card-start.bmp"));
                }
                // Observe a real conversion, expand and collapse the same job,
                // then cancel it cooperatively without touching the source.
                if self.stage == 0
                    && s.timing.elapsed >= 6
                    && !s.progress.groups.is_empty()
                    && !s.progress.count.is_empty()
                    && (s.progress.eta.is_some() || s.timing.elapsed >= 35)
                {
                    if label(hwnd, SECONDARY) != "Show details"
                        || label(hwnd, 1012) != s.progress.count
                        || label(hwnd, 1013).is_empty()
                    {
                        return Some(-1);
                    }
                    capture(hwnd, &self.root.join("card-activity.bmp"));
                    self.stage = 1;
                    SECONDARY
                } else if self.stage == 1 && s.expanded {
                    if label(hwnd, SECONDARY) != "Hide details" || label(hwnd, 1210).is_empty() {
                        return Some(-1);
                    }
                    capture(hwnd, &self.root.join("card-breakdown.bmp"));
                    self.stage = 2;
                    SECONDARY
                } else if self.stage == 2 && !s.expanded {
                    self.stage = 3;
                    IDCANCEL
                } else {
                    return None;
                }
            }
            Step::Failure if self.test == "progress" && self.stage == 3 && s.message.is_empty() => {
                log("PROGRESS_CANCELLED");
                return Some(0);
            }
            Step::Source if self.test == "import" && self.stage == 0 && s.source.is_none() => {
                self.stage = 1;
                1101
            }
            Step::Download if self.test == "import" && self.stage == 1 => {
                // Read the live SysLink target without opening a browser.
                let mut item = LITEM {
                    mask: LIF_ITEMINDEX | LIF_URL,
                    ..Default::default()
                };
                let found = unsafe {
                    SendDlgItemMessageW(
                        hwnd,
                        SOURCE_LINK,
                        LM_GETITEM,
                        0,
                        (&mut item as *mut LITEM) as isize,
                    )
                };
                if found == 0 || !item.szUrl.starts_with(&wide(&download::release_page())) {
                    return Some(-1);
                }
                self.stage = 2;
                IDOK
            }
            Step::Source if self.test == "import" => return Some(-1),
            Step::Source if self.test.is_empty() => {
                log(&format!(
                    "NATIVE_IMPORT {}",
                    s.app.join("Content").display()
                ));
                return Some(0);
            }
            Step::Failure => {
                log(&s.message);
                return Some(-1);
            }
            Step::Ready if self.test == "import" => {
                log("NATIVE_READY");
                return Some(0);
            }
            Step::Busy if cleanup => {
                if !matches!(
                    (self.stage, &s.job),
                    (2, Job::InspectRemoval) | (4, Job::Remove)
                ) {
                    return Some(-1);
                }
                return None;
            }
            Step::Busy => return None,
            _ if cleanup => return Some(-1),
            _ => return Some(0),
        };
        unsafe {
            PostMessageW(hwnd, WM_COMMAND, command as usize, 0);
        }
        None
    }
}

// Print only this fixture's own client area, never desktop pixels.
fn capture(hwnd: HWND, path: &Path) {
    use std::io::Write;
    use windows_sys::Win32::Graphics::Gdi::*;
    if path.exists() {
        return;
    }
    // SAFETY: The top-down DIB is selected only in our memory DC. Its bytes
    // are copied synchronously before the bitmap and its DC are released.
    unsafe {
        let mut rc = RECT::default();
        GetClientRect(hwnd, &mut rc);
        if !(1..=4096).contains(&rc.right) || !(1..=4096).contains(&rc.bottom) {
            return;
        }
        let len = (rc.right * rc.bottom * 4) as u32;
        let header = BITMAPINFOHEADER {
            biSize: 40,
            biWidth: rc.right,
            biHeight: -rc.bottom,
            biPlanes: 1,
            biBitCount: 32,
            biSizeImage: len,
            ..Default::default()
        };
        let info = BITMAPINFO {
            bmiHeader: header,
            ..Default::default()
        };
        let dc = CreateCompatibleDC(ptr::null_mut());
        if dc.is_null() {
            return;
        }
        let mut pixels = ptr::null_mut();
        let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut pixels, ptr::null_mut(), 0);
        if !bitmap.is_null() {
            let old = SelectObject(dc, bitmap);
            // WM_PRINT's automatic child pass offsets by the invisible
            // title bar on a hidden desktop. Map each child to client space.
            SendMessageW(hwnd, WM_PRINTCLIENT, dc as usize, PRF_CLIENT as isize);
            let mut child = GetWindow(hwnd, GW_CHILD);
            while !child.is_null() {
                if IsWindowVisible(child) != 0 {
                    let mut rect = RECT::default();
                    GetWindowRect(child, &mut rect);
                    let mut origin = POINT {
                        x: rect.left,
                        y: rect.top,
                    };
                    ScreenToClient(hwnd, &mut origin);
                    let saved = SaveDC(dc);
                    SetViewportOrgEx(dc, origin.x, origin.y, ptr::null_mut());
                    IntersectClipRect(dc, 0, 0, rect.right - rect.left, rect.bottom - rect.top);
                    SendMessageW(
                        child,
                        WM_PRINT,
                        dc as usize,
                        (PRF_CLIENT | PRF_NONCLIENT | PRF_ERASEBKGND) as isize,
                    );
                    RestoreDC(dc, saved);
                }
                child = GetWindow(child, GW_HWNDNEXT);
            }
            GdiFlush();
            if let Ok(mut f) = fs::File::create_new(path) {
                let _ = f.write_all(b"BM");
                for v in [
                    54 + len,
                    0,
                    54,
                    40,
                    rc.right as u32,
                    (-rc.bottom) as u32,
                    0x200001,
                    0,
                    len,
                    0,
                    0,
                    0,
                    0,
                ] {
                    let _ = f.write_all(&v.to_le_bytes());
                }
                let _ = f.write_all(std::slice::from_raw_parts(
                    pixels.cast::<u8>(),
                    len as usize,
                ));
            }
            SelectObject(dc, old);
            DeleteObject(bitmap);
        }
        DeleteDC(dc);
    }
}
