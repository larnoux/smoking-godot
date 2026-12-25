// SPDX-License-Identifier: GPL-2.0-or-later
use crate::{canvas::Canvas, package::Result};
use x11rb::{
    connection::Connection,
    properties::WmSizeHints,
    protocol::{Event, xproto::*},
    rust_connection::RustConnection,
    wrapper::ConnectionExt as _,
};

x11rb::atom_manager! {
    Atoms: AtomsCookie { WM_PROTOCOLS, WM_DELETE_WINDOW, }
}

const WIDTH: usize = 600;
const HEIGHT: usize = 460;
const INK: u32 = 0x281e25;
const MUTED: u32 = 0x645964;
const ACCENT: u32 = 0x993e22;
const WHITE: u32 = 0xffffff;
const LEFT: usize = 140;
const RIGHT: usize = 572;

#[derive(Default)]
pub struct Page {
    pub title: String,
    pub detail: String,
    pub path: String,
    pub rows: Vec<(&'static str, String)>,
    pub note: String,
    pub buttons: Vec<(&'static str, &'static str)>,
    pub checks: Vec<String>,
}

pub struct Dialog {
    conn: RustConnection,
    window: Window,
    gc: Gcontext,
    atoms: Atoms,
    canvas: Canvas,
    keys: GetKeyboardMappingReply,
    min_key: u8,
}

struct Control {
    x: usize,
    y: usize,
    w: usize,
    h: usize,
}

impl Control {
    fn fill(&self, canvas: &mut Canvas, inset: usize, color: u32) {
        canvas.rect(
            self.x + inset,
            self.y + inset,
            self.w - 2 * inset,
            self.h - 2 * inset,
            color,
        );
    }
    fn contains(&self, x: i16, y: i16) -> bool {
        (self.x..self.x + self.w).contains(&(x as usize))
            && (self.y..self.y + self.h).contains(&(y as usize))
    }
}

impl Dialog {
    pub fn open() -> Result<Self> {
        let (conn, index) = x11rb::connect(None)?;
        let setup = conn.setup();
        let screen = &setup.roots[index];
        if screen.root_depth != 24
            || !setup
                .pixmap_formats
                .iter()
                .any(|format| format.depth == 24 && format.bits_per_pixel == 32)
            || setup.image_byte_order != ImageOrder::LSB_FIRST
        {
            return Err("Setup requires a 24-bit TrueColor display.".into());
        }
        let min_key = setup.min_keycode;
        let keys = conn
            .get_keyboard_mapping(min_key, setup.max_keycode - min_key + 1)?
            .reply()?;
        let atoms = Atoms::new(&conn)?.reply()?;
        let window = conn.generate_id()?;
        let gc = conn.generate_id()?;
        let events = EventMask::EXPOSURE
            | EventMask::BUTTON_PRESS
            | EventMask::BUTTON_RELEASE
            | EventMask::KEY_PRESS
            | EventMask::POINTER_MOTION
            | EventMask::LEAVE_WINDOW;
        conn.create_window(
            24,
            window,
            screen.root,
            0,
            0,
            WIDTH as u16,
            HEIGHT as u16,
            0,
            WindowClass::INPUT_OUTPUT,
            screen.root_visual,
            &CreateWindowAux::new()
                .background_pixel(WHITE)
                .event_mask(events),
        )?
        .check()?;
        conn.create_gc(gc, window, &CreateGCAux::new())?;
        conn.change_property8(
            PropMode::REPLACE,
            window,
            AtomEnum::WM_NAME,
            AtomEnum::STRING,
            b"Smokin' Guns Setup",
        )?;
        conn.change_property8(
            PropMode::REPLACE,
            window,
            AtomEnum::WM_CLASS,
            AtomEnum::STRING,
            b"smokin-guns-setup\0SmokinGunsSetup\0",
        )?;
        conn.change_property32(
            PropMode::REPLACE,
            window,
            atoms.WM_PROTOCOLS,
            AtomEnum::ATOM,
            &[atoms.WM_DELETE_WINDOW],
        )?;
        let size = Some((WIDTH as i32, HEIGHT as i32));
        WmSizeHints {
            min_size: size,
            max_size: size,
            ..Default::default()
        }
        .set_normal_hints(&conn, window)?;
        let canvas = Canvas::new()?;
        conn.map_window(window)?;
        Ok(Self {
            conn,
            window,
            gc,
            atoms,
            canvas,
            keys,
            min_key,
        })
    }

    fn flush(&self) -> Result<()> {
        let stride = WIDTH * 4;
        for (n, bytes) in self.canvas.pixels.chunks(stride * 24).enumerate() {
            self.conn.put_image(
                ImageFormat::Z_PIXMAP,
                self.window,
                self.gc,
                WIDTH as u16,
                (bytes.len() / stride) as u16,
                0,
                (n * 24) as i16,
                0,
                24,
                bytes,
            )?;
        }
        self.conn.flush()?;
        Ok(())
    }

    fn draw(
        &mut self,
        page: &Page,
        checked: &[bool],
        focus: usize,
        hover: Option<usize>,
    ) -> Result<Vec<Control>> {
        let c = &mut self.canvas;
        c.clear();
        let width = RIGHT - LEFT;
        c.text(
            LEFT,
            27,
            "SMOKIN' GUNS    /    LINUX SETUP",
            12,
            true,
            ACCENT,
            width,
        );
        c.text(LEFT, 54, &page.title, 25, true, INK, width);
        let mut y = 97;
        for line in wrap(c, &page.detail, width, 15).iter().take(5) {
            c.text(LEFT, y, line, 15, false, MUTED, width);
            y += 21;
        }
        y += 14;
        if !page.path.is_empty() {
            c.text(LEFT, y, "Installation folder", 13, true, INK, width);
            y += 22;
            c.rect(LEFT, y, width, 33, 0xf4f1ef);
            c.text(LEFT + 9, y + 8, &page.path, 14, false, INK, width - 18);
            y += 48;
        }
        for (label, value) in &page.rows {
            c.text(LEFT, y, label, 14, false, MUTED, 260);
            let x = RIGHT - c.width(value, 14, true).min(169);
            c.text(x, y, value, 14, true, INK, RIGHT - x);
            y += 25;
        }
        let mut controls = Vec::new();
        for (i, label) in page.checks.iter().enumerate() {
            let area = Control {
                x: LEFT,
                y,
                w: width,
                h: 37,
            };
            if hover == Some(i) || focus == i {
                area.fill(c, 0, 0xf8eee7);
            }
            c.rect(
                LEFT + 6,
                y + 10,
                18,
                18,
                if focus == i || checked[i] {
                    ACCENT
                } else {
                    MUTED
                },
            );
            c.rect(LEFT + 8, y + 12, 14, 14, WHITE);
            if checked[i] {
                c.rect(LEFT + 10, y + 14, 10, 10, ACCENT);
            }
            c.text(LEFT + 34, y + 9, label, 15, false, INK, width - 36);
            controls.push(area);
            y += 39;
        }
        for line in wrap(c, &page.note, width, 14).iter().take(3) {
            c.text(LEFT, y + 6, line, 14, false, MUTED, width);
            y += 19;
        }
        c.rect(112, 392, WIDTH - 112, 1, 0xe2dcda);
        c.rect(112, 393, WIDTH - 112, 67, 0xf8f6f5);
        let mut x = RIGHT;
        for (i, (_, label)) in page.buttons.iter().enumerate() {
            let id = controls.len();
            let area = if i < 2 {
                let w = (c.width(label, 15, true) + 38).max(104);
                x -= w;
                let area = Control {
                    x,
                    y: 407,
                    w,
                    h: 38,
                };
                x -= 10;
                area
            } else {
                let col = (i - 2) % 2;
                Control {
                    x: LEFT + col * 220,
                    y: 388 - 42 * ((page.buttons.len() - 2).div_ceil(2) - (i - 2) / 2),
                    w: if i + 1 == page.buttons.len() && col == 0 {
                        width
                    } else {
                        width / 2 - 4
                    },
                    h: 36,
                }
            };
            let over = hover == Some(id);
            let fill = match (i == 0, over) {
                (true, true) => 0x782c17,
                (true, false) => ACCENT,
                (false, true) => 0xf8eee7,
                _ => WHITE,
            };
            area.fill(
                c,
                0,
                if focus == id {
                    INK
                } else if i == 0 {
                    fill
                } else {
                    0xd2cbca
                },
            );
            area.fill(c, if focus == id { 2 } else { 1 }, fill);
            let start = if i < 2 {
                area.x + (area.w - c.width(label, 15, true)) / 2
            } else {
                area.x + 12
            };
            c.text(
                start,
                area.y + 9,
                label,
                15,
                true,
                if i == 0 { WHITE } else { INK },
                area.w - 15,
            );
            controls.push(area);
        }
        self.flush()?;
        Ok(controls)
    }

    pub fn busy(&mut self, title: &str) -> Result<()> {
        self.draw(
            &Page {
                title: title.into(),
                detail: "Please wait while Setup checks your files.".into(),
                ..Default::default()
            },
            &[],
            0,
            None,
        )?;
        Ok(())
    }

    pub fn ask(&mut self, page: &Page, checked: &mut [bool]) -> Result<&'static str> {
        let mut focus = checked.len() + usize::from(page.buttons[0].0 == "remove");
        let mut hover = None;
        let mut pressed = None;
        let areas = self.draw(page, checked, focus, hover)?;
        let hit = |x, y| areas.iter().position(|area| area.contains(x, y));
        loop {
            let event = self.conn.wait_for_event()?;
            let activate = match event {
                Event::ClientMessage(e)
                    if e.type_ == self.atoms.WM_PROTOCOLS
                        && e.data.as_data32()[0] == self.atoms.WM_DELETE_WINDOW =>
                {
                    return Ok("quit");
                }
                Event::Expose(e) if e.count == 0 => {
                    self.flush()?;
                    continue;
                }
                Event::KeyPress(e) => {
                    let index = e.detail.saturating_sub(self.min_key) as usize
                        * self.keys.keysyms_per_keycode as usize;
                    match self.keys.keysyms.get(index).copied() {
                        Some(0xff1b) => return Ok("quit"),
                        Some(0xff0d | 0xff8d | 0x20) => Some(focus),
                        Some(sym @ (0xff09 | 0xff51..=0xff54)) => {
                            let back = matches!(sym, 0xff51 | 0xff52)
                                || e.state.contains(KeyButMask::SHIFT);
                            focus = (focus + if back { areas.len() - 1 } else { 1 }) % areas.len();
                            None
                        }
                        _ => continue,
                    }
                }
                Event::MotionNotify(e) => {
                    let next = hit(e.event_x, e.event_y);
                    if next == hover {
                        continue;
                    }
                    hover = next;
                    None
                }
                Event::LeaveNotify(_) => {
                    hover = None;
                    None
                }
                Event::ButtonPress(e) if e.detail == 1 => {
                    pressed = hit(e.event_x, e.event_y);
                    if let Some(i) = pressed {
                        focus = i;
                    }
                    None
                }
                Event::ButtonRelease(e) if e.detail == 1 => pressed
                    .take()
                    .filter(|&i| hit(e.event_x, e.event_y) == Some(i)),
                _ => continue,
            };
            if let Some(i) = activate {
                if i >= checked.len() {
                    return Ok(page.buttons[i - checked.len()].0);
                }
                checked[i] = !checked[i];
            }
            self.draw(page, checked, focus, hover)?;
        }
    }
}

fn wrap(canvas: &Canvas, text: &str, width: usize, size: usize) -> Vec<String> {
    let mut lines = Vec::new();
    let mut line = String::new();
    for word in text.split_whitespace() {
        if !line.is_empty() && canvas.width(&format!("{line} {word}"), size, false) > width {
            lines.push(std::mem::take(&mut line));
        }
        if !line.is_empty() {
            line.push(' ');
        }
        line.push_str(word);
    }
    if !line.is_empty() {
        lines.push(line);
    }
    lines
}
