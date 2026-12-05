//! Draws the floating pill on the CPU with tiny-skia. Frames are only drawn while something
//! changes (the level meter while you talk, the wave while Whisper works); idle costs nothing.

use tiny_skia::{Color, FillRule, LineCap, Paint, PathBuilder, Pixmap, Stroke, Transform};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Phase {
    Idle,
    Listening,
    Thinking,
    /// First-run model download, 0...1.
    Downloading(f32),
    Done,
    Error,
}

pub const BARS: usize = 18;
/// Transparent margin around the pill, in logical pixels.
const PAD: f32 = 2.0;

const INK: (u8, u8, u8) = (20, 20, 20);
const ACCENT: (u8, u8, u8) = (0xF0, 0x60, 0x3C);
const GREEN: (u8, u8, u8) = (61, 214, 140);
const YELLOW: (u8, u8, u8) = (255, 204, 0);

/// The pill's size in logical pixels (without the margin).
fn pill_size(phase: Phase, hover: bool) -> (f32, f32) {
    match phase {
        Phase::Idle if hover => (44.0, 18.0),
        Phase::Idle => (34.0, 10.0),
        Phase::Listening | Phase::Thinking | Phase::Downloading(_) => (136.0, 30.0),
        Phase::Done | Phase::Error => (30.0, 30.0),
    }
}

/// Window size in logical pixels.
pub fn window_size(phase: Phase, hover: bool) -> (f32, f32) {
    let (w, h) = pill_size(phase, hover);
    (w + 2.0 * PAD, h + 2.0 * PAD)
}

fn paint(rgb: (u8, u8, u8), alpha: f32) -> Paint<'static> {
    let mut p = Paint::default();
    p.set_color(Color::from_rgba8(rgb.0, rgb.1, rgb.2, (alpha.clamp(0.0, 1.0) * 255.0) as u8));
    p.anti_alias = true;
    p
}

/// A rectangle with fully rounded ends.
fn capsule(pb: &mut PathBuilder, x: f32, y: f32, w: f32, h: f32) {
    let r = (w.min(h)) / 2.0;
    let k = 0.552_284_8 * r;
    pb.move_to(x + r, y);
    pb.line_to(x + w - r, y);
    pb.cubic_to(x + w - r + k, y, x + w, y + r - k, x + w, y + r);
    pb.line_to(x + w, y + h - r);
    pb.cubic_to(x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h);
    pb.line_to(x + r, y + h);
    pb.cubic_to(x + r - k, y + h, x, y + h - r + k, x, y + h - r);
    pb.line_to(x, y + r);
    pb.cubic_to(x, y + r - k, x + r - k, y, x + r, y);
    pb.close();
}

fn fill_capsule(pm: &mut Pixmap, x: f32, y: f32, w: f32, h: f32, p: &Paint) {
    let mut pb = PathBuilder::new();
    capsule(&mut pb, x, y, w, h);
    if let Some(path) = pb.finish() {
        pm.fill_path(&path, p, FillRule::Winding, Transform::identity(), None);
    }
}

fn fill_circle(pm: &mut Pixmap, cx: f32, cy: f32, r: f32, p: &Paint) {
    if let Some(path) = PathBuilder::from_circle(cx, cy, r) {
        pm.fill_path(&path, p, FillRule::Winding, Transform::identity(), None);
    }
}

/// Draws the pill for `phase`. `levels` are the recent input levels (0...1), `t` is seconds
/// since the phase began (for the thinking wave), `scale` is the display's DPI scale.
pub fn draw(phase: Phase, hover: bool, levels: &[f32], t: f32, scale: f32) -> Option<Pixmap> {
    let (ww, wh) = window_size(phase, hover);
    let (w, h) = ((ww * scale).round() as u32, (wh * scale).round() as u32);
    let mut pm = Pixmap::new(w.max(1), h.max(1))?;
    let s = scale;
    let (pw, ph) = pill_size(phase, hover);
    let (x0, y0) = (PAD * s, PAD * s);

    // Body: faint while idle so it never gets in the way.
    let body_alpha = if phase == Phase::Idle && !hover { 0.45 } else { 0.96 };
    fill_capsule(&mut pm, x0, y0, pw * s, ph * s, &paint(INK, body_alpha));
    if phase != Phase::Idle || hover {
        // Hairline border so the pill stands out on dark backgrounds.
        let mut pb = PathBuilder::new();
        capsule(&mut pb, x0 + 0.5 * s, y0 + 0.5 * s, (pw - 1.0) * s, (ph - 1.0) * s);
        if let Some(path) = pb.finish() {
            let stroke = Stroke { width: 1.0 * s, ..Default::default() };
            pm.stroke_path(&path, &paint((255, 255, 255), 0.18), &stroke, Transform::identity(), None);
        }
    }

    let cy = y0 + ph * s / 2.0;
    match phase {
        Phase::Idle => {
            let r = if hover { 3.0 } else { 2.0 };
            fill_circle(&mut pm, x0 + pw * s / 2.0, cy, r * s, &paint((255, 255, 255), if hover { 1.0 } else { 0.75 }));
        }
        Phase::Listening | Phase::Thinking => {
            let thinking = phase == Phase::Thinking;
            let dot_alpha = if thinking { 0.55 + 0.45 * (0.5 + 0.5 * (t * 5.0).sin()) } else { 1.0 };
            fill_circle(&mut pm, x0 + 14.0 * s, cy, 4.0 * s, &paint(ACCENT, dot_alpha));
            let bar_w = 2.5 * s;
            let gap = 2.0 * s;
            let bars_x = x0 + 26.0 * s;
            for i in 0..BARS {
                let (height, alpha) = if thinking {
                    let ph = (t * 7.0 - i as f32 * 0.42).sin();
                    (4.0 + 9.0 * (0.5 + 0.5 * ph), 0.55 + 0.45 * (0.5 + 0.5 * ph))
                } else {
                    let level = levels.get(i).copied().unwrap_or(0.0);
                    ((level * 18.0).max(3.0), 1.0)
                };
                let bx = bars_x + i as f32 * (bar_w + gap);
                let bh = height * s;
                fill_capsule(&mut pm, bx, cy - bh / 2.0, bar_w, bh, &paint((255, 255, 255), alpha));
            }
            // Stop square on the right.
            let sq = 7.0 * s;
            let sx = x0 + (pw - 16.0) * s - sq / 2.0;
            let mut pb = PathBuilder::new();
            pb.push_rect(tiny_skia::Rect::from_xywh(sx, cy - sq / 2.0, sq, sq)?);
            if let Some(path) = pb.finish() {
                let a = if thinking { 0.25 } else { 0.8 };
                pm.fill_path(&path, &paint((255, 255, 255), a), FillRule::Winding, Transform::identity(), None);
            }
        }
        Phase::Downloading(frac) => {
            // A progress bar: the model is downloading for the first time.
            let (bx, bw, bh) = (x0 + 14.0 * s, (pw - 28.0) * s, 4.0 * s);
            fill_capsule(&mut pm, bx, cy - bh / 2.0, bw, bh, &paint((255, 255, 255), 0.2));
            let fw = (bw * frac.clamp(0.0, 1.0)).max(bh);
            fill_capsule(&mut pm, bx, cy - bh / 2.0, fw, bh, &paint(ACCENT, 1.0));
        }
        Phase::Done => {
            let cx = x0 + pw * s / 2.0;
            let mut pb = PathBuilder::new();
            pb.move_to(cx - 5.0 * s, cy);
            pb.line_to(cx - 1.5 * s, cy + 3.5 * s);
            pb.line_to(cx + 5.0 * s, cy - 4.0 * s);
            if let Some(path) = pb.finish() {
                let stroke = Stroke { width: 2.2 * s, line_cap: LineCap::Round, ..Default::default() };
                pm.stroke_path(&path, &paint(GREEN, 1.0), &stroke, Transform::identity(), None);
            }
        }
        Phase::Error => {
            let cx = x0 + pw * s / 2.0;
            let mut pb = PathBuilder::new();
            pb.move_to(cx, cy - 6.0 * s);
            pb.line_to(cx, cy + 1.5 * s);
            if let Some(path) = pb.finish() {
                let stroke = Stroke { width: 2.4 * s, line_cap: LineCap::Round, ..Default::default() };
                pm.stroke_path(&path, &paint(YELLOW, 1.0), &stroke, Transform::identity(), None);
            }
            fill_circle(&mut pm, cx, cy + 5.5 * s, 1.4 * s, &paint(YELLOW, 1.0));
        }
    }
    Some(pm)
}

/// A 32x32 tray icon: a few coral bars, visible on light and dark taskbars.
#[allow(dead_code)]
pub fn tray_icon_rgba() -> (Vec<u8>, u32, u32) {
    let size = 32u32;
    let mut pm = Pixmap::new(size, size).expect("icon pixmap");
    let heights = [10.0, 18.0, 26.0, 16.0, 8.0];
    for (i, h) in heights.iter().enumerate() {
        let x = 4.0 + i as f32 * 5.0;
        fill_capsule(&mut pm, x, 16.0 - h / 2.0, 3.5, *h, &paint(ACCENT, 1.0));
    }
    // tiny-skia stores premultiplied colors; the tray wants straight RGBA.
    let mut rgba = Vec::with_capacity((size * size * 4) as usize);
    for px in pm.pixels() {
        let c = px.demultiply();
        rgba.extend_from_slice(&[c.red(), c.green(), c.blue(), c.alpha()]);
    }
    (rgba, size, size)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn draws_every_phase() {
        let levels = [0.5f32; BARS];
        for phase in [Phase::Idle, Phase::Listening, Phase::Thinking, Phase::Downloading(0.4), Phase::Done, Phase::Error] {
            for scale in [1.0, 1.5, 2.0] {
                let pm = draw(phase, false, &levels, 0.3, scale).expect("pixmap");
                let (w, _) = window_size(phase, false);
                assert_eq!(pm.width(), (w * scale).round() as u32);
                assert!(pm.data().chunks(4).any(|p| p[3] > 0), "{phase:?} drew nothing");
            }
        }
    }
}
