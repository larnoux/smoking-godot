//! Native Card edge presentation. The dialog procedure owns all application state;
//! this module positions and paints the real Win32 controls for the current page.
use crate::wide;
use std::{
    cell::{Cell, RefCell},
    ptr,
};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::LibraryLoader::GetModuleHandleW,
    UI::{Controls::*, WindowsAndMessaging::*},
};

#[derive(Clone, Default, PartialEq, Eq)]
pub struct Page {
    pub title: String,
    pub detail: String,
    pub path: Option<(String, String, Option<String>)>,
    pub rows: Vec<(String, String)>,
    pub source_link: Option<String>,
    pub note: String,
    pub check: Option<(String, bool)>,
    pub removal: [Option<(String, String, bool)>; crate::uninstall::COUNT],
    pub choices: Vec<String>,
    pub progress: Option<u8>,
    pub count: String,
    pub time: (String, String),
    pub groups: Vec<(String, u32, u32)>,
    pub primary: String,
    pub secondary: String,
    pub tertiary: String,
    pub cancel: String,
}

const TITLE: i32 = 1001;
const DETAIL: i32 = 1002;
const PATH_CAPTION: i32 = 1003;
const PATH: i32 = 1004;
const BROWSE: i32 = 1005;
const CHECK: i32 = 1006;
pub const REMOVE: i32 = 1020;
const BYTES: i32 = 1030;
const NOTE: i32 = 1007;
const SECONDARY: i32 = 1008;
pub const TERTIARY: i32 = 1011;
const PERCENT: i32 = 1009;
const PROGRESS: i32 = 1010;
pub const SOURCE_LINK: i32 = 1015;
const COUNT: i32 = 1012;
const ELAPSED: i32 = 1013;
const REMAINING: i32 = 1014;
const GROUP: i32 = 1210;
const GROUP_Y: i32 = 183;
const GROUP_SPACING: i32 = 23;
const GROUPS: usize = 6;
const CHOICE: i32 = 1100;
const METRIC: i32 = 1200;

// Logical pixels from the 524 x 450 study, excluding its mock title bar.
const WIDTH: i32 = 524;
const HEIGHT: i32 = 417;
const FOOTER_Y: i32 = 359;
const EDGE_W: i32 = 96;
const CONTENT_X: i32 = 115;
const RIGHT: i32 = 504;
const CONTENT_W: i32 = RIGHT - CONTENT_X;

const fn rgb(r: u32, g: u32, b: u32) -> COLORREF {
    r | (g << 8) | (b << 16)
}
const WHITE: COLORREF = rgb(255, 255, 255);
const FOOTER: COLORREF = rgb(245, 245, 245);
const EDIT: COLORREF = rgb(250, 250, 250);
const TEXT: COLORREF = rgb(27, 27, 27);
const MUTED: COLORREF = rgb(85, 89, 95);
const LINE: COLORREF = rgb(225, 226, 228);
const BLUE: COLORREF = rgb(0, 103, 192);

#[derive(Clone, Copy)]
enum Glyph {
    Download,
    Manage,
    Update,
    Check,
    Warning,
}
impl Glyph {
    fn from_page(page: &Page) -> Self {
        let title = page.title.to_lowercase();
        if title.starts_with("manage") {
            return Self::Manage;
        }
        if page.primary == "&Update" || page.tertiary == "&Update" {
            return Self::Update;
        }
        if page.primary == "&Import assets" && page.path.is_some() {
            return Self::Check;
        }
        if title.contains("uninstalled")
            || title.starts_with("ready")
            || title.ends_with("is installed")
        {
            Self::Check
        } else if title.starts_with("choose another folder")
            || title.contains("repair")
            || title.contains("cancelled")
            || title.contains("interrupted")
            || title.contains("failed")
            || title.contains("uninstall")
            || title.contains("not enough")
        {
            Self::Warning
        } else if title.contains("update") {
            Self::Update
        } else {
            Self::Download
        }
    }
}

pub struct View {
    hwnd: HWND,
    width: i32,
    height: i32,
    body_font: HFONT,
    title_font: HFONT,
    bold_font: HFONT,
    small_font: HFONT,
    white: HBRUSH,
    footer: HBRUSH,
    edit: HBRUSH,
    art: HBITMAP,
    art_size: BITMAP,
    glyph: Cell<Glyph>,
    metric_lines: Cell<Option<(i32, usize)>>,
    progress: Cell<Option<u8>>,
    bars: Cell<[(u32, u32); GROUPS]>,
    last_page: RefCell<Option<Page>>,
}

impl View {
    pub fn new(hwnd: HWND) -> Self {
        // SAFETY: Init is performed on the thread owning the live dialog.
        // All resources created here are released by Drop.
        unsafe {
            let mut client = RECT::default();
            GetClientRect(hwnd, &mut client);
            // The system dialog font controls the physical height (and hence DPI).
            // Preserve the study aspect even when that font's dialog units differ.
            let target_width = (client.bottom * WIDTH + HEIGHT / 2) / HEIGHT;
            let difference = target_width - client.right;
            if difference != 0 {
                let mut window = RECT::default();
                GetWindowRect(hwnd, &mut window);
                SetWindowPos(
                    hwnd,
                    ptr::null_mut(),
                    window.left - difference / 2,
                    window.top,
                    window.right - window.left + difference,
                    window.bottom - window.top,
                    SWP_NOACTIVATE | SWP_NOZORDER,
                );
                GetClientRect(hwnd, &mut client);
            }
            let font = |height: i32, weight: u32| {
                CreateFontW(
                    -((height * client.bottom + HEIGHT / 2) / HEIGHT),
                    0,
                    0,
                    0,
                    weight as i32,
                    0,
                    0,
                    0,
                    DEFAULT_CHARSET as u32,
                    OUT_DEFAULT_PRECIS as u32,
                    CLIP_DEFAULT_PRECIS as u32,
                    CLEARTYPE_QUALITY as u32,
                    DEFAULT_PITCH as u32,
                    wide("Segoe UI").as_ptr(),
                )
            };
            let module = GetModuleHandleW(ptr::null());
            let art = LoadImageW(
                module,
                102usize as *const u16,
                IMAGE_BITMAP,
                0,
                0,
                LR_CREATEDIBSECTION,
            );
            let mut art_size = BITMAP::default();
            if !art.is_null() {
                GetObjectW(
                    art,
                    std::mem::size_of::<BITMAP>() as i32,
                    (&mut art_size as *mut BITMAP).cast(),
                );
            }
            let icon = LoadIconW(module, ptr::without_provenance(1));
            if !icon.is_null() {
                SendMessageW(hwnd, WM_SETICON, ICON_SMALL as usize, icon as isize);
            }
            let view = Self {
                hwnd,
                width: client.right,
                height: client.bottom,
                body_font: font(14, FW_NORMAL),
                title_font: font(21, FW_SEMIBOLD),
                bold_font: font(14, FW_SEMIBOLD),
                small_font: font(13, FW_NORMAL),
                white: CreateSolidBrush(WHITE),
                footer: CreateSolidBrush(FOOTER),
                edit: CreateSolidBrush(EDIT),
                art,
                art_size,
                glyph: Cell::new(Glyph::Download),
                metric_lines: Cell::new(None),
                progress: Cell::new(None),
                bars: Cell::new([(0, 0); GROUPS]),
                last_page: RefCell::new(None),
            };
            for (id, font) in [
                (TITLE, view.title_font),
                (DETAIL, view.small_font),
                (PATH_CAPTION, view.bold_font),
                (PATH, view.small_font),
                (BROWSE, view.body_font),
                (CHECK, view.body_font),
                (NOTE, view.small_font),
                (PERCENT, view.bold_font),
                (COUNT, view.bold_font),
                (SOURCE_LINK, view.small_font),
                (ELAPSED, view.small_font),
                (REMAINING, view.small_font),
                (IDOK, view.body_font),
                (IDCANCEL, view.body_font),
                (SECONDARY, view.body_font),
                (TERTIARY, view.body_font),
            ] {
                view.set_font(id, font);
            }
            for i in 0..3 {
                view.set_font(REMOVE + i, view.body_font);
                view.set_font(BYTES + i, view.bold_font);
                view.set_font(METRIC + i * 2, view.small_font);
                view.set_font(METRIC + i * 2 + 1, view.bold_font);
            }
            for i in 0..4 {
                view.set_font(CHOICE + i, view.bold_font);
            }
            for i in 0..GROUPS as i32 * 2 {
                view.set_font(GROUP + i, view.small_font);
            }
            let margin = view.x(7) as isize;
            SendDlgItemMessageW(
                hwnd,
                PATH,
                EM_SETMARGINS,
                (EC_LEFTMARGIN | EC_RIGHTMARGIN) as usize,
                margin | (margin << 16),
            );
            view
        }
    }

    fn x(&self, x: i32) -> i32 {
        (x * self.width + WIDTH / 2) / WIDTH
    }
    fn y(&self, y: i32) -> i32 {
        (y * self.height + HEIGHT / 2) / HEIGHT
    }
    fn rect(&self, x: i32, y: i32, w: i32, h: i32) -> RECT {
        RECT {
            left: self.x(x),
            top: self.y(y),
            right: self.x(x + w),
            bottom: self.y(y + h),
        }
    }

    fn set_font(&self, id: i32, font: HFONT) {
        if !font.is_null() {
            // SAFETY: Control handles and font belong to this dialog.
            unsafe {
                SendDlgItemMessageW(self.hwnd, id, WM_SETFONT, font as usize, 0);
            }
        }
    }

    fn control(&self, id: i32, text: Option<&str>, x: i32, y: i32, w: i32, h: i32) {
        // SAFETY: Control IDs are the controls declared in dialog template 101.
        unsafe {
            let child = GetDlgItem(self.hwnd, id);
            if let Some(text) = text {
                let next = wide(text);
                let mut old = vec![0; (GetWindowTextLengthW(child) + 1) as usize];
                GetWindowTextW(child, old.as_mut_ptr(), old.len() as i32);
                if next != old {
                    SetWindowTextW(child, next.as_ptr());
                }
                let rect = self.rect(x, y, w, h);
                MoveWindow(
                    child,
                    rect.left,
                    rect.top,
                    rect.right - rect.left,
                    rect.bottom - rect.top,
                    0,
                );
                ShowWindow(child, SW_SHOWNA);
            } else {
                ShowWindow(child, SW_HIDE);
            }
        }
    }

    fn label(&self, id: i32, text: &str, x: i32, y: i32, w: i32, h: i32) {
        self.control(id, (!text.is_empty()).then_some(text), x, y, w, h);
    }

    fn button(&self, id: i32, text: &str, right: i32) -> i32 {
        if text.is_empty() {
            self.control(id, None, 0, 0, 0, 0);
            return right;
        }
        let width = (text.chars().filter(|&c| c != '&').count() as i32 * 8 + 22).clamp(89, 186);
        let left = right - width;
        self.label(id, text, left, 372, width, 32);
        left - 8
    }

    pub fn render(&self, page: &Page) {
        if let Some(mut prior) = self.last_page.replace(Some(page.clone())) {
            if prior == *page {
                return;
            }
            // Polling only the percentage should not relayout controls or paint the edge art.
            if prior.progress.is_some() && page.progress.is_some() {
                let update_time = prior.time != page.time;
                let update_percent = prior.progress != page.progress;
                prior.time.clone_from(&page.time);
                prior.progress = page.progress;
                if prior == *page {
                    let value = page.progress.unwrap_or(0).min(100);
                    self.progress.set(Some(value));
                    // SAFETY: Both controls belong to this dialog.
                    unsafe {
                        if update_time {
                            SetDlgItemTextW(self.hwnd, ELAPSED, wide(&page.time.0).as_ptr());
                            self.label(REMAINING, &page.time.1, RIGHT - 200, 149, 200, 20);
                        }
                        if update_percent {
                            SetDlgItemTextW(
                                self.hwnd,
                                PERCENT,
                                wide(&format!("{value}%")).as_ptr(),
                            );
                            InvalidateRect(GetDlgItem(self.hwnd, PROGRESS), ptr::null(), 0);
                        }
                    }
                    return;
                }
            }
        }
        self.glyph.set(Glyph::from_page(page));
        self.progress.set(page.progress.map(|v| v.min(100)));
        self.label(TITLE, &page.title, 152, 20, 352, 28);
        self.label(DETAIL, &page.detail, 152, 49, 352, 50);

        let mut y = 105;
        if let Some((caption, path, button)) = &page.path {
            self.label(PATH_CAPTION, caption, CONTENT_X, y, CONTENT_W, 21);
            let path_button = button.as_deref().filter(|s| !s.is_empty());
            let button_width = path_button
                .map(|s| (s.chars().count() as i32 * 7 + 24).clamp(85, 112))
                .unwrap_or(0);
            let path_width = CONTENT_W - button_width - if button_width > 0 { 8 } else { 0 };
            // Let the native edit control measure wrapping in the actual
            // display font. Retain the complete copyable path and keyboard
            // scrolling when a very long source needs more than three lines.
            self.control(PATH, Some(path), CONTENT_X, y + 23, path_width, 29);
            let lines = unsafe { SendDlgItemMessageW(self.hwnd, PATH, EM_GETLINECOUNT, 0, 0) }
                .clamp(1, 3) as i32;
            let extra = (lines - 1) * 17;
            if extra > 0 {
                self.control(PATH, Some(path), CONTENT_X, y + 23, path_width, 29 + extra);
            }
            unsafe {
                let edit = GetDlgItem(self.hwnd, PATH);
                let inset = self.x(7);
                let rect = RECT {
                    left: inset,
                    top: self.y(5),
                    right: self.x(path_width) - inset,
                    bottom: self.y(27 + extra),
                };
                SendMessageW(edit, EM_SETRECTNP, 0, (&raw const rect) as isize);
            }
            self.control(
                BROWSE,
                path_button,
                RIGHT - button_width,
                y + 21 + extra / 2,
                button_width,
                32,
            );
            y += 65 + extra;
        } else {
            for id in [PATH_CAPTION, PATH, BROWSE] {
                self.control(id, None, 0, 0, 0, 0);
            }
        }

        self.control(
            SOURCE_LINK,
            page.source_link.as_deref(),
            CONTENT_X + 120,
            y + 4,
            CONTENT_W - 120,
            21,
        );
        let rows = page.rows.len().min(3);
        self.metric_lines.set((rows != 0).then_some((y, rows)));
        for i in 0..3 {
            let id = METRIC + i * 2;
            if let Some((name, value)) = page.rows.get(i as usize) {
                let width = if i == 0 && page.source_link.is_some() {
                    118
                } else {
                    224
                };
                self.label(id, name, CONTENT_X, y + 4, width, 19);
                self.label(id + 1, value, CONTENT_X + 230, y + 3, CONTENT_W - 230, 22);
                y += 26;
            } else {
                self.control(id, None, 0, 0, 0, 0);
                self.control(id + 1, None, 0, 0, 0, 0);
            }
        }
        if rows != 0 {
            y += 8;
        }
        for i in 0..4 {
            let choice = page.choices.get(i as usize).map(String::as_str);
            self.control(CHOICE + i, choice, CONTENT_X, y, CONTENT_W, 40);
            if choice.is_some() {
                y += 43;
            }
        }
        if let Some(v) = self.progress.get() {
            self.label(COUNT, &page.count, CONTENT_X, y, CONTENT_W - 65, 21);
            self.label(PERCENT, &format!("{v}%"), RIGHT - 60, y, 60, 21);
            self.control(PROGRESS, Some(""), CONTENT_X, y + 26, CONTENT_W, 7);
            self.label(ELAPSED, &page.time.0, CONTENT_X, 149, 170, 20);
            self.label(REMAINING, &page.time.1, RIGHT - 200, 149, 200, 20);
            y = GROUP_Y;
        } else {
            for id in [PERCENT, PROGRESS, COUNT, ELAPSED, REMAINING] {
                self.control(id, None, 0, 0, 0, 0);
            }
        }
        let mut bars = [(0, 0); GROUPS];
        for (index, bar) in bars.iter_mut().enumerate() {
            let id = GROUP + index as i32 * 2;
            if let Some((name, done, total)) = page.groups.get(index) {
                self.label(id, name, CONTENT_X, y, 161, 21);
                self.label(id + 1, &format!("{done} / {total}"), RIGHT - 85, y, 85, 21);
                *bar = (*done, *total);
                y += GROUP_SPACING;
            } else {
                self.control(id, None, 0, 0, 0, 0);
                self.control(id + 1, None, 0, 0, 0, 0);
            }
        }
        self.bars.set(bars);
        if !page.groups.is_empty() {
            y += 3;
        }

        for (i, row) in page.removal.iter().enumerate() {
            let id = REMOVE + i as i32;
            let amount = BYTES + i as i32;
            if let Some((name, size, checked)) = row {
                self.label(id, name, CONTENT_X, y, CONTENT_W - 94, 23);
                self.label(amount, size, RIGHT - 93, y + 2, 93, 21);
                // SAFETY: These are native checkbox controls from dialog 101.
                unsafe {
                    CheckDlgButton(
                        self.hwnd,
                        id,
                        if *checked { BST_CHECKED } else { BST_UNCHECKED },
                    );
                }
                y += 27;
            } else {
                self.control(id, None, 0, 0, 0, 0);
                self.control(amount, None, 0, 0, 0, 0);
            }
        }
        if page.removal.iter().any(Option::is_some) {
            y += 6;
        }
        let note_bottom = if page.check.is_some() { 313 } else { 349 };
        // Keep the optional note above the desktop checkbox and above the footer.
        self.label(
            NOTE,
            &page.note,
            CONTENT_X,
            y,
            CONTENT_W,
            (note_bottom - y).max(0),
        );
        if let Some((caption, checked)) = &page.check {
            self.label(CHECK, caption, CONTENT_X, 319, CONTENT_W, 24);
            // SAFETY: CHECK remains a native auto-checkbox with ordinary keyboard handling.
            unsafe {
                CheckDlgButton(
                    self.hwnd,
                    CHECK,
                    if *checked { BST_CHECKED } else { BST_UNCHECKED },
                );
            }
        } else {
            self.control(CHECK, None, 0, 0, 0, 0);
        }

        let right = self.button(IDCANCEL, &page.cancel, RIGHT);
        let right = self.button(IDOK, &page.primary, right);
        let right = self.button(SECONDARY, &page.secondary, right);
        self.button(TERTIARY, &page.tertiary, right);
        // SAFETY: All controls and the dialog belong to this UI thread.
        unsafe {
            RedrawWindow(
                self.hwnd,
                ptr::null(),
                ptr::null_mut(),
                RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_ERASE,
            );
        }
    }

    /// Returns a dialog-procedure result for presentation messages only.
    pub fn message(&self, msg: u32, w: usize, l: isize) -> Option<isize> {
        // SAFETY: The dispatcher supplies intact Win32 message arguments on the UI thread.
        unsafe {
            match msg {
                WM_ERASEBKGND => Some(1),
                WM_PRINTCLIENT => {
                    self.paint(w as HDC);
                    Some(1)
                }
                WM_PAINT => {
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(self.hwnd, &mut paint);
                    self.paint(dc);
                    EndPaint(self.hwnd, &paint);
                    Some(1)
                }
                WM_CTLCOLORDLG => Some(self.white as isize),
                WM_CTLCOLORSTATIC | WM_CTLCOLOREDIT | WM_CTLCOLORBTN => {
                    let dc = w as HDC;
                    let id = GetDlgCtrlID(l as HWND);
                    let background = match id {
                        PATH => EDIT,
                        IDOK | IDCANCEL | SECONDARY | TERTIARY => FOOTER,
                        _ => WHITE,
                    };
                    let foreground = match id {
                        DETAIL | NOTE | ELAPSED => MUTED,
                        i if (METRIC..METRIC + 6).contains(&i) && i % 2 == 0 => MUTED,
                        _ => TEXT,
                    };
                    SetTextColor(dc, foreground);
                    SetBkColor(dc, background);
                    SetBkMode(dc, OPAQUE as i32);
                    Some(match background {
                        EDIT => self.edit,
                        FOOTER => self.footer,
                        _ => self.white,
                    } as isize)
                }
                WM_DRAWITEM if l != 0 => {
                    let item = &*(l as *const DRAWITEMSTRUCT);
                    if item.CtlID as i32 == PROGRESS {
                        self.paint_progress(item.hDC, item.rcItem);
                    } else {
                        self.paint_button(item);
                    }
                    Some(1)
                }
                _ => None,
            }
        }
    }

    fn paint(&self, dc: HDC) {
        // SAFETY: dc is valid during BeginPaint/EndPaint.
        unsafe {
            FillRect(dc, &self.rect(0, 0, WIDTH, HEIGHT), self.white);
            let edge = self.rect(0, 0, EDGE_W, FOOTER_Y);
            solid(dc, edge, rgb(83, 63, 44));
            if self.art_size.bmWidth > 0 && self.art_size.bmHeight > 0 {
                let memory = CreateCompatibleDC(dc);
                if !memory.is_null() {
                    let old = SelectObject(memory, self.art);
                    SetStretchBltMode(dc, HALFTONE);
                    SetBrushOrgEx(dc, 0, 0, ptr::null_mut());
                    StretchBlt(
                        dc,
                        edge.left,
                        edge.top,
                        edge.right,
                        edge.bottom,
                        memory,
                        0,
                        0,
                        self.art_size.bmWidth,
                        self.art_size.bmHeight,
                        SRCCOPY,
                    );
                    SelectObject(memory, old);
                    DeleteDC(memory);
                }
            }
            FillRect(
                dc,
                &self.rect(0, FOOTER_Y, WIDTH, HEIGHT - FOOTER_Y),
                self.footer,
            );
            solid(dc, self.rect(0, FOOTER_Y, WIDTH, 1), LINE);
            if let Some((y, rows)) = self.metric_lines.get() {
                for i in 0..rows {
                    solid(
                        dc,
                        self.rect(CONTENT_X, y + i as i32 * 26, CONTENT_W, 1),
                        LINE,
                    );
                }
            }
            for (index, (done, total)) in self.bars.get().into_iter().enumerate() {
                if total == 0 {
                    continue;
                }
                let track = self.rect(
                    CONTENT_X + 164,
                    GROUP_Y + index as i32 * GROUP_SPACING + 7,
                    136,
                    5,
                );
                solid(dc, track, rgb(224, 230, 235));
                let width = i64::from(track.right - track.left) * i64::from(done.min(total))
                    / i64::from(total);
                solid(
                    dc,
                    RECT {
                        right: track.left + width as i32,
                        ..track
                    },
                    if done >= total {
                        rgb(55, 131, 89)
                    } else {
                        BLUE
                    },
                );
            }
            self.paint_glyph(dc);
        }
    }

    fn paint_glyph(&self, dc: HDC) {
        let glyph = self.glyph.get();
        let color = match glyph {
            Glyph::Check => rgb(16, 124, 65),
            Glyph::Warning => rgb(180, 94, 6),
            _ => BLUE,
        };
        // SAFETY: All GDI objects are restored before disposing the temporary pen.
        unsafe {
            let saved = SaveDC(dc);
            SelectObject(dc, GetStockObject(DC_BRUSH));
            SelectObject(dc, GetStockObject(NULL_PEN));
            SetDCBrushColor(dc, color);
            let rect = self.rect(CONTENT_X, 21, 29, 29);
            Ellipse(dc, rect.left, rect.top, rect.right, rect.bottom);
            let pen = CreatePen(PS_SOLID, self.x(2).max(1), WHITE);
            SelectObject(dc, pen);
            let stroke = |points: &[(i32, i32)]| {
                let points: Vec<_> = points
                    .iter()
                    .map(|&(x, y)| POINT {
                        x: self.x(CONTENT_X + x),
                        y: self.y(21 + y),
                    })
                    .collect();
                Polyline(dc, points.as_ptr(), points.len() as i32);
            };
            match glyph {
                Glyph::Check => stroke(&[(7, 15), (12, 20), (22, 9)]),
                Glyph::Warning => {
                    stroke(&[(14, 7), (14, 17)]);
                    stroke(&[(14, 20), (14, 22)]);
                }
                Glyph::Manage => {
                    stroke(&[(7, 10), (22, 10)]);
                    stroke(&[(7, 19), (22, 19)]);
                    stroke(&[(11, 7), (11, 13)]);
                    stroke(&[(18, 16), (18, 22)]);
                }
                Glyph::Download => {
                    stroke(&[(14, 6), (14, 18)]);
                    stroke(&[(8, 12), (14, 18), (20, 12)]);
                    stroke(&[(7, 19), (7, 23), (22, 23), (22, 19)]);
                }
                Glyph::Update => {
                    stroke(&[(14, 22), (14, 7)]);
                    stroke(&[(8, 13), (14, 7), (20, 13)]);
                }
            }
            RestoreDC(dc, saved);
            DeleteObject(pen);
        }
    }

    fn paint_button(&self, item: &DRAWITEMSTRUCT) {
        let id = item.CtlID as i32;
        let choice = (CHOICE..CHOICE + 4).contains(&id);
        let primary = id == IDOK;
        let pressed = item.itemState & ODS_SELECTED != 0;
        let disabled = item.itemState & ODS_DISABLED != 0;
        let hot = item.itemState & ODS_HOTLIGHT != 0;
        let focus = item.itemState & ODS_FOCUS != 0;
        let (fill, border, foreground) = if disabled {
            (rgb(242, 242, 242), LINE, rgb(145, 145, 145))
        } else if primary {
            let fill = if pressed {
                rgb(0, 76, 149)
            } else if hot {
                rgb(21, 118, 200)
            } else {
                BLUE
            };
            (fill, rgb(0, 93, 169), WHITE)
        } else {
            let fill = if pressed {
                rgb(235, 237, 239)
            } else if hot {
                rgb(246, 248, 250)
            } else {
                WHITE
            };
            let mut label = [0u16; 16];
            let len = unsafe { GetWindowTextW(item.hwndItem, label.as_mut_ptr(), 16) };
            let remove = id == SECONDARY
                && String::from_utf16_lossy(&label[..len as usize]).starts_with("Uninstall");
            (
                fill,
                rgb(207, 210, 213),
                if remove { rgb(164, 38, 44) } else { TEXT },
            )
        };
        // SAFETY: Owner-draw uses the borrowed DRAWITEMSTRUCT and its DC.
        unsafe {
            let dc = item.hDC;
            let saved = SaveDC(dc);
            let area = item.rcItem;
            FillRect(
                dc,
                &area,
                if choice || id == BROWSE {
                    self.white
                } else {
                    self.footer
                },
            );
            rounded(dc, area, self.x(8), self.y(8), fill, border);

            let mut text_rect = RECT {
                left: area.left + self.x(if choice { 12 } else { 7 }),
                right: area.right - self.x(if choice { 26 } else { 7 }),
                ..area
            };
            let mut text = vec![0; (GetWindowTextLengthW(item.hwndItem) + 1) as usize];
            let len = GetWindowTextW(item.hwndItem, text.as_mut_ptr(), text.len() as i32);
            SelectObject(
                dc,
                if choice {
                    self.bold_font
                } else {
                    self.body_font
                },
            );
            SetTextColor(dc, foreground);
            SetBkMode(dc, TRANSPARENT as i32);
            let align = if choice { DT_LEFT } else { DT_CENTER };
            DrawTextW(
                dc,
                text.as_ptr(),
                len,
                &mut text_rect,
                align
                    | DT_SINGLELINE
                    | DT_VCENTER
                    | DT_END_ELLIPSIS
                    | if item.itemState & ODS_NOACCEL != 0 {
                        DT_HIDEPREFIX
                    } else {
                        0
                    },
            );

            if choice {
                let cx = area.right - self.x(15);
                let cy = (area.top + area.bottom) / 2;
                SelectObject(dc, GetStockObject(DC_PEN));
                SetDCPenColor(dc, MUTED);
                let points = [
                    POINT {
                        x: cx - self.x(3),
                        y: cy - self.y(5),
                    },
                    POINT {
                        x: cx + self.x(2),
                        y: cy,
                    },
                    POINT {
                        x: cx - self.x(3),
                        y: cy + self.y(5),
                    },
                ];
                Polyline(dc, points.as_ptr(), points.len() as i32);
            }
            if focus && item.itemState & ODS_NOFOCUSRECT == 0 {
                let inset = self.x(3).max(2);
                let focus_rect = RECT {
                    left: area.left + inset,
                    right: area.right - inset,
                    top: area.top + inset,
                    bottom: area.bottom - inset,
                };
                DrawFocusRect(dc, &focus_rect);
            }
            RestoreDC(dc, saved);
        }
    }

    fn paint_progress(&self, dc: HDC, area: RECT) {
        solid(dc, area, rgb(224, 230, 235));
        let progress = i32::from(self.progress.get().unwrap_or(0));
        let right = area.left + (area.right - area.left) * progress / 100;
        solid(dc, RECT { right, ..area }, BLUE);
    }
}

impl Drop for View {
    fn drop(&mut self) {
        // SAFETY: The dialog is finished; none of these resources is selected into a live DC.
        unsafe {
            for object in [
                self.body_font,
                self.title_font,
                self.bold_font,
                self.small_font,
                self.white,
                self.footer,
                self.edit,
                self.art,
            ] {
                if !object.is_null() {
                    DeleteObject(object);
                }
            }
        }
    }
}

fn solid(dc: HDC, area: RECT, color: COLORREF) {
    // SAFETY: The stock brush is owned by Windows and can be recolored for the supplied DC.
    unsafe {
        SetDCBrushColor(dc, color);
        FillRect(dc, &area, GetStockObject(DC_BRUSH));
    }
}

fn rounded(dc: HDC, area: RECT, rx: i32, ry: i32, fill: COLORREF, border: COLORREF) {
    // SAFETY: The DC is valid and the caller restores its selections after painting.
    unsafe {
        SelectObject(dc, GetStockObject(DC_BRUSH));
        SelectObject(dc, GetStockObject(DC_PEN));
        SetDCBrushColor(dc, fill);
        SetDCPenColor(dc, border);
        RoundRect(dc, area.left, area.top, area.right, area.bottom, rx, ry);
    }
}
