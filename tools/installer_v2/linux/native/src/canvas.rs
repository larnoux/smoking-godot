// SPDX-License-Identifier: GPL-2.0-or-later
use crate::package::Result;
use ab_glyph::{Font, FontArc, PxScaleFont, ScaleFont, point};
use std::fs;
use std::process::Command;

const WIDTH: usize = 600;
const HEIGHT: usize = 460;
const SIDEBAR: usize = 112;

pub struct Canvas {
    pub pixels: Vec<u8>,
    regular: FontArc,
    bold: FontArc,
}

fn load_font(bold: bool) -> Result<FontArc> {
    let suffix = if bold { "-Bold" } else { "" };
    let style = if bold { "Bold" } else { "Regular" };
    let candidates = [
        format!("/usr/share/fonts/truetype/dejavu/DejaVuSans{suffix}.ttf"),
        format!("/usr/share/fonts/dejavu-sans-fonts/DejaVuSans{suffix}.ttf"),
        format!("/usr/share/fonts/TTF/DejaVuSans{suffix}.ttf"),
        format!("/usr/share/fonts/truetype/liberation2/LiberationSans-{style}.ttf"),
        format!("/usr/share/fonts/truetype/liberation/LiberationSans-{style}.ttf"),
        format!("/usr/share/fonts/liberation-sans/LiberationSans-{style}.ttf"),
        format!("/usr/share/fonts/truetype/noto/NotoSans-{style}.ttf"),
    ];
    for path in candidates {
        if let Ok(bytes) = fs::read(path) {
            if let Ok(font) = FontArc::try_from_vec(bytes) {
                return Ok(font);
            }
        }
    }
    if let Ok(output) = Command::new("fc-match")
        .args(["-f", "%{file}", &format!("sans-serif:style={style}")])
        .output()
    {
        if output.status.success() {
            if let Ok(path) = std::str::from_utf8(&output.stdout) {
                if let Ok(bytes) = fs::read(path) {
                    if let Ok(font) = FontArc::try_from_vec(bytes) {
                        return Ok(font);
                    }
                }
            }
        }
    }
    Err(format!("Cannot find a usable {style} sans-serif font.").into())
}

fn bgrx(color: u32) -> [u8; 4] {
    [color as u8, (color >> 8) as u8, (color >> 16) as u8, 0]
}

fn measure(font: &PxScaleFont<&FontArc>, s: &str) -> f32 {
    let mut end = 0.0;
    let mut previous = None;
    for ch in s.chars() {
        let id = font.glyph_id(ch);
        if let Some(last) = previous {
            end += font.kern(last, id);
        }
        end += font.h_advance(id);
        previous = Some(id);
    }
    end
}

impl Canvas {
    pub fn new() -> Result<Self> {
        let mut canvas = Self {
            pixels: vec![0; WIDTH * HEIGHT * 4],
            regular: load_font(false)?,
            bold: load_font(true)?,
        };
        canvas.clear();
        Ok(canvas)
    }

    pub fn clear(&mut self) {
        self.rect(0, 0, WIDTH, HEIGHT, 0xffffff);
        #[cfg(feature = "tabletop")]
        {
            let sidebar: &[u8; SIDEBAR * HEIGHT * 4] = include_bytes!(env!("SG_SETUP_TABLE"));
            for (row, image) in self
                .pixels
                .chunks_exact_mut(WIDTH * 4)
                .zip(sidebar.chunks_exact(SIDEBAR * 4))
            {
                row[..image.len()].copy_from_slice(image);
            }
        }
        #[cfg(not(feature = "tabletop"))]
        self.rect(0, 0, SIDEBAR, HEIGHT, 0x281e25);
    }

    pub fn rect(&mut self, x: usize, y: usize, w: usize, h: usize, color: u32) {
        let end_x = x.saturating_add(w).min(WIDTH);
        let end_y = y.saturating_add(h).min(HEIGHT);
        if x >= end_x || y >= end_y {
            return;
        }
        let pixel = bgrx(color);
        for row in y..end_y {
            for dst in
                self.pixels[(row * WIDTH + x) * 4..(row * WIDTH + end_x) * 4].chunks_exact_mut(4)
            {
                dst.copy_from_slice(&pixel);
            }
        }
    }

    fn font(&self, size: usize, bold: bool) -> PxScaleFont<&FontArc> {
        let font = if bold { &self.bold } else { &self.regular };
        let scale = size as f32 * font.height_unscaled() / font.units_per_em().unwrap_or(1000.0);
        font.as_scaled(scale)
    }

    pub fn width(&self, s: &str, size: usize, bold: bool) -> usize {
        measure(&self.font(size, bold), s.lines().next().unwrap_or("")).ceil() as usize
    }

    pub fn text(
        &mut self,
        x: usize,
        y: usize,
        s: &str,
        size: usize,
        bold: bool,
        color: u32,
        width: usize,
    ) {
        if x >= WIDTH || y >= HEIGHT || size == 0 || width == 0 {
            return;
        }
        let right = x.saturating_add(width).min(WIDTH);
        let limit = (right - x) as f32;
        let s = s.lines().next().unwrap_or("");
        let font = self.font(size, bold);
        let mut text = s.to_owned();
        if measure(&font, s) > limit {
            text.clear();
            let ellipsis = "…";
            if measure(&font, ellipsis) > limit {
                return;
            }
            for ch in s.chars() {
                text.push(ch);
                text.push_str(ellipsis);
                if measure(&font, &text) > limit {
                    text.pop();
                    text.pop();
                    break;
                }
                text.pop();
            }
            text.push_str(ellipsis);
        }
        let mut pen = x as f32;
        let baseline = y as f32 + font.ascent();
        let mut previous = None;
        let mut outlines = Vec::new();
        for ch in text.chars() {
            let id = font.glyph_id(ch);
            if let Some(last) = previous {
                pen += font.kern(last, id);
            }
            let glyph = id.with_scale_and_position(font.scale(), point(pen, baseline));
            if let Some(outline) = font.outline_glyph(glyph) {
                outlines.push(outline);
            }
            pen += font.h_advance(id);
            previous = Some(id);
        }
        let pixel = bgrx(color);
        for outline in outlines {
            let bounds = outline.px_bounds();
            outline.draw(|gx, gy, coverage| {
                let px = bounds.min.x as i32 + gx as i32;
                let py = bounds.min.y as i32 + gy as i32;
                if px >= x as i32 && px < right as i32 && py >= y as i32 && py < HEIGHT as i32 {
                    let offset = (py as usize * WIDTH + px as usize) * 4;
                    let t = coverage.clamp(0.0, 1.0);
                    for channel in 0..3 {
                        let old = self.pixels[offset + channel] as f32;
                        self.pixels[offset + channel] =
                            (old + (pixel[channel] as f32 - old) * t).round() as u8;
                    }
                }
            });
        }
    }
}
