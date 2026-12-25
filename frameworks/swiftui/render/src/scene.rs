//! From the encoded display list (GPUCompositor.swift writes it) to quads.
//!
//! Every quad belongs to a target. Target 0 is the window; the others are
//! offscreen textures shared by all groups of one level. A group that needs an
//! offscreen picture is drawn at a deeper level than the place that shows it,
//! so drawing the levels from the deepest up to the window needs one pass per
//! target.

use crate::atlas::{Atlas, Slot, PAGE};
use crate::shape::{self, Shape};
use std::collections::HashMap;
use std::hash::{BuildHasherDefault, Hasher};
use std::ops::Range;

#[derive(Default, Clone, Copy)]
pub struct Fx(u64);
impl Hasher for Fx {
    fn write(&mut self, bytes: &[u8]) {
        for b in bytes { self.write_u64(*b as u64) }
    }
    fn write_u8(&mut self, v: u8) { self.write_u64(v as u64) }
    fn write_u32(&mut self, v: u32) { self.write_u64(v as u64) }
    fn write_u64(&mut self, v: u64) { self.0 = (self.0.rotate_left(5) ^ v).wrapping_mul(0x517c_c1b7_2722_0a95) }
    fn write_usize(&mut self, v: usize) { self.write_u64(v as u64) }
    fn finish(&self) -> u64 { self.0.rotate_left(26) }
}
pub type Map<K, V> = HashMap<K, V, BuildHasherDefault<Fx>>;

/// A quad as the vertex shader reads it.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Inst {
    pub rect: [i16; 4],
    pub uv: [u16; 2],
    pub color: u32,
    pub kind: u32,
    pub param: u32,
    pub clip: u32,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Tex {
    None,
    Image(u64),
    Target(usize),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Pipe {
    Over,
    /// Keeps what is there where the quad is opaque.
    Mask,
    /// Reads what is there and replaces it (blend modes).
    Blend,
}

pub struct Batch {
    pub first: u32,
    pub count: u32,
    pub tex: Tex,
    pub pipe: Pipe,
    pub rect: IRect,
}

#[derive(Default)]
pub struct Target {
    pub level: u32,
    pub w: i32,
    pub h: i32,
    max_h: i32,
    shelf: [i32; 3], // x, y, height
    pub insts: Vec<Inst>,
    pub batches: Vec<Batch>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct IRect { pub x0: i32, pub y0: i32, pub x1: i32, pub y1: i32 }
impl IRect {
    fn and(self, o: IRect) -> IRect {
        IRect { x0: self.x0.max(o.x0), y0: self.y0.max(o.y0), x1: self.x1.min(o.x1), y1: self.y1.min(o.y1) }
    }
    fn or(self, o: IRect) -> IRect {
        IRect { x0: self.x0.min(o.x0), y0: self.y0.min(o.y0), x1: self.x1.max(o.x1), y1: self.y1.max(o.y1) }
    }
    fn empty(self) -> bool { self.x1 <= self.x0 || self.y1 <= self.y0 }
    fn grow(self, x: i32, y: i32) -> IRect { IRect { x0: self.x0 - x, y0: self.y0 - y, x1: self.x1 + x, y1: self.y1 + y } }
    fn shift(self, x: i32, y: i32) -> IRect { IRect { x0: self.x0 + x, y0: self.y0 + y, x1: self.x1 + x, y1: self.y1 + y } }
    fn covering(r: [f64; 4]) -> IRect {
        let c = |v: f64| v.clamp(-1e6, 1e6);
        IRect { x0: c(r[0]).floor() as i32, y0: c(r[1]).floor() as i32, x1: c(r[2]).ceil() as i32, y1: c(r[3]).ceil() as i32 }
    }
    fn w(self) -> i32 { self.x1 - self.x0 }
    fn h(self) -> i32 { self.y1 - self.y0 }
}

/// x' = a·x + c·y + tx, y' = b·x + d·y + ty.
#[derive(Clone, Copy, Debug)]
pub struct Mat { pub a: f64, pub b: f64, pub c: f64, pub d: f64, pub tx: f64, pub ty: f64 }
impl Mat {
    pub fn then_inner(self, i: Mat) -> Mat {
        Mat {
            a: self.a * i.a + self.c * i.b, b: self.b * i.a + self.d * i.b,
            c: self.a * i.c + self.c * i.d, d: self.b * i.c + self.d * i.d,
            tx: self.a * i.tx + self.c * i.ty + self.tx, ty: self.b * i.tx + self.d * i.ty + self.ty,
        }
    }
    pub fn apply(self, p: [f64; 2]) -> [f64; 2] {
        [self.a * p[0] + self.c * p[1] + self.tx, self.b * p[0] + self.d * p[1] + self.ty]
    }
    fn moved(self, x: f64, y: f64) -> Mat { Mat { tx: self.tx + x, ty: self.ty + y, ..self } }
    fn inverse(self) -> Option<Mat> {
        let det = self.a * self.d - self.b * self.c;
        if det == 0.0 || !det.is_finite() { return None }
        let (a, b, c, d) = (self.d / det, -self.b / det, -self.c / det, self.a / det);
        Some(Mat { a, b, c, d, tx: -(a * self.tx + c * self.ty), ty: -(b * self.tx + d * self.ty) })
    }
    /// The factor lengths grow by, when it is the same in all directions.
    fn uniform_scale(self) -> Option<f64> {
        let (x, y) = (self.a.hypot(self.b), self.c.hypot(self.d));
        ((x - y).abs() < 1e-6 * x.max(1.0) && (self.a * self.c + self.b * self.d).abs() < 1e-6 * (x * x).max(1.0)).then_some(x)
    }
    fn bounds(self, r: [f64; 4]) -> [f64; 4] {
        let mut o = NOTHING;
        for p in [[r[0], r[1]], [r[2], r[1]], [r[0], r[3]], [r[2], r[3]]] { shape::add(&mut o, self.apply(p)) }
        o
    }
}
pub const NOTHING: [f64; 4] = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];

/// Glyphs and paths are drawn at positions rounded to 1/16 pixel.
const PHASES: f64 = 16.0;
/// Masks larger than this are cut into tiles.
const TILE: i32 = 512;

const SOLID: u32 = 0;
const BOX: u32 = 1;
const ROUNDED: u32 = 2;
const LINE: u32 = 3;
const MASK: u32 = 4;
const PLAIN: u32 = 0;
const GRADIENT: u32 = 1 << 4;
const IMAGE: u32 = 2 << 4;
const BLUR: u32 = 3 << 4;
const BLEND: u32 = 4 << 4;

/// Where and how items are drawn.
#[derive(Clone, Copy)]
struct State {
    t: Mat,
    target: usize,
    clip: IRect,
    /// First node of the clip chain in the parameters (0: none).
    chain: u32,
    /// Rectangles keep fractional edges below a clip that is no rectangle,
    /// as in ThorVG; elsewhere they snap to pixels.
    smooth: bool,
    alpha: f64,
}

struct Outline { bounds: [f64; 4], words: Range<usize> }

pub struct ImageInfo { pub w: i32, pub h: i32, pub last_use: u64 }

pub struct Stroke { width: f64, cap: u64, join: u64, miter: f64, dashed: bool }

pub struct Cell { pub x: i32, pub y: i32, pub slot: Slot }

#[derive(Default)]
pub struct Scene {
    pub frame: u64,
    pub targets: Vec<Target>,
    pub target_count: usize,
    pub params: Vec<[f32; 4]>,
    pub atlas: Atlas,
    faces: Map<(u32, [u64; 4]), u32>,
    glyphs: Map<(u32, u64), Slot>,
    masks: Map<(u64, u64, u32), Slot>,
    outlines: Map<(u32, u32), Outline>,
    outline_words: Vec<u64>,
    pub images: Map<u64, ImageInfo>,
    /// What the host has to supply before the frame can be built.
    pub need_outlines: Vec<[u32; 2]>,
    pub need_images: Vec<u64>,
    /// The masks to rasterise: drawings on one sheet, and their cells.
    pub jobs: Vec<u64>,
    glyph_job: Vec<u64>,
    pub cells: Vec<Cell>,
    sheet: [i32; 3],
    verbs: Vec<u8>,
    pts: Vec<[f64; 2]>,
}

fn f(w: u64) -> f64 { f64::from_bits(w) }
fn lo(w: u64) -> u32 { w as u32 }
fn hi(w: u64) -> u32 { (w >> 32) as u32 }
fn mat(w: &[u64]) -> Mat { Mat { a: f(w[0]), b: f(w[1]), c: f(w[2]), d: f(w[3]), tx: f(w[4]), ty: f(w[5]) } }
fn with_alpha(color: u32, alpha: f64) -> u32 {
    color & 0x00ff_ffff | (((color >> 24) as f64 * alpha).round() as u32) << 24
}

#[derive(Clone, Copy)]
enum Effect {
    Blur { radii: [i32; 3] },
    Shadow { radii: [i32; 3], color: u32, x: i32, y: i32 },
}
impl Effect {
    fn radii(self) -> [i32; 3] { match self { Effect::Blur { radii } | Effect::Shadow { radii, .. } => radii } }
    fn reach(self) -> i32 { self.radii().iter().sum() }
    /// The pixels an effect can touch around content in r.
    fn spread(self, r: IRect) -> IRect {
        let blurred = r.grow(self.reach(), self.reach());
        match self { Effect::Blur { .. } => blurred, Effect::Shadow { x, y, .. } => blurred.shift(x, y).or(r) }
    }
}

/// The box radii ThorVG blurs with (Kovesi, "Fast almost-Gaussian filtering").
fn box_radii(variance: f64) -> [i32; 3] {
    if variance <= 0.0 { return [0; 3] }
    let mut wl = (4.0 * variance + 1.0).sqrt() as i32;
    if wl % 2 == 0 { wl -= 1 }
    let w = wl as f64;
    let m = ((12.0 * variance - 3.0 * w * w - 12.0 * w - 9.0) / (-4.0 * w - 4.0) + 0.5) as i32;
    std::array::from_fn(|i| (if (i as i32) < m { wl } else { wl + 2 } - 1) / 2)
}

fn kernel(radii: [i32; 3]) -> Vec<f32> {
    let mut k = vec![1.0f64];
    for r in radii {
        let n = 2 * r as usize + 1;
        let mut next = vec![0.0; k.len() + n - 1];
        for (i, v) in k.iter().enumerate() { for o in &mut next[i..i + n] { *o += v / n as f64 } }
        k = next;
    }
    k.into_iter().map(|v| v as f32).collect()
}

impl Scene {
    /// Builds the frame. False: the host has to supply need_outlines and
    /// need_images first, then build again.
    pub fn build(&mut self, words: &[u64], w: i32, h: i32, scale: f64) -> bool {
        self.need_outlines.clear();
        self.need_images.clear();
        self.params.clear();
        self.params.push([0.0; 4]);
        self.target_count = 0;
        self.new_target(0, w, h);
        let st = State {
            t: Mat { a: scale, b: 0.0, c: 0.0, d: scale, tx: 0.0, ty: 0.0 },
            target: 0, clip: IRect { x0: 0, y0: 0, x1: w, y1: h }, chain: 0, smooth: false, alpha: 1.0,
        };
        self.items(words, st);
        self.need_outlines.sort_unstable();
        self.need_outlines.dedup();
        self.need_outlines.is_empty() && self.need_images.is_empty()
    }

    pub fn begin(&mut self) {
        self.frame += 1;
        self.jobs.clear();
        self.glyph_job.clear();
        self.cells.clear();
        self.sheet = [0; 3];
        if self.masks.len() + self.glyphs.len() > 60_000 { self.forget_stale() }
        if self.outline_words.len() > 8_000_000 {
            self.outlines.clear();
            self.outline_words.clear();
        }
        if self.faces.len() > 4096 {
            self.faces.clear();
            self.glyphs.clear();
        }
    }

    /// The size of the sheet the jobs draw on.
    pub fn finish_jobs(&mut self) -> (i32, i32) {
        self.flush_glyph_job();
        (PAGE, self.sheet[1] + self.sheet[2])
    }

    pub fn put_outline(&mut self, source: u32, glyph: u32, path: &[u64]) {
        let start = self.outline_words.len();
        self.outline_words.extend_from_slice(path);
        let mut bounds = NOTHING;
        shape::for_points(path, |p| shape::add(&mut bounds, p));
        self.outlines.insert((source, glyph), Outline { bounds, words: start..start + path.len() });
    }

    // Targets and quads

    fn new_target(&mut self, level: u32, w: i32, h: i32) -> usize {
        let i = self.target_count;
        if i == self.targets.len() { self.targets.push(Target::default()) }
        self.target_count += 1;
        let t = &mut self.targets[i];
        t.level = level;
        t.w = w;
        t.h = if level == 0 { h } else { 0 };
        t.max_h = h;
        t.shelf = [0; 3];
        t.insts.clear();
        t.batches.clear();
        i
    }

    /// Room for an offscreen picture of w × h at a level.
    fn layer(&mut self, level: u32, w: i32, h: i32) -> (usize, IRect) {
        for i in 1..self.target_count {
            let t = &mut self.targets[i];
            if t.level != level || w > t.w { continue }
            if t.shelf[0] + w > t.w { t.shelf = [0, t.shelf[1] + t.shelf[2], 0] }
            if t.shelf[1] + h > t.max_h { continue }
            let (x, y) = (t.shelf[0], t.shelf[1]);
            t.shelf = [x + w, y, t.shelf[2].max(h)];
            t.h = t.h.max(y + h);
            return (i, IRect { x0: x, y0: y, x1: x + w, y1: y + h });
        }
        let (tw, th) = (self.targets[0].w.max(w), self.targets[0].max_h.max(h));
        self.new_target(level, tw, th);
        self.layer(level, w, h)
    }

    fn quad(&mut self, st: &State, rect: IRect, uv: (i32, i32), color: u32, kind: u32, param: usize, tex: Tex, pipe: Pipe) {
        let r = rect.and(st.clip);
        if r.empty() { return }
        let inst = Inst {
            rect: [r.x0 as i16, r.y0 as i16, r.x1 as i16, r.y1 as i16],
            uv: [(uv.0 + r.x0 - rect.x0) as u16, (uv.1 + r.y0 - rect.y0) as u16],
            color, kind, param: param as u32, clip: st.chain,
        };
        let t = &mut self.targets[st.target];
        let first = t.insts.len() as u32;
        t.insts.push(inst);
        if let Some(b) = t.batches.last_mut() {
            if b.pipe == pipe && pipe != Pipe::Blend && (tex == Tex::None || b.tex == Tex::None || b.tex == tex) {
                b.count += 1;
                if tex != Tex::None { b.tex = tex }
                return;
            }
        }
        t.batches.push(Batch { first, count: 1, tex, pipe, rect: r });
    }

    // Items

    fn items(&mut self, w: &[u64], st: State) {
        let mut at = 0;
        while at < w.len() {
            let len = w[at + 1] as usize;
            self.item(&w[at..at + len], &st);
            at += len;
        }
    }

    fn item(&mut self, w: &[u64], st: &State) {
        let flags = lo(w[0]) >> 8;
        match w[0] & 0xff {
            1 => {
                let (paint, n) = self.paint(&w[2..]);
                self.path(&w[2 + n..], flags & 1 != 0, None, paint, st);
            }
            2 => {
                let (stroke, n) = stroke(&w[2..]);
                let (paint, m) = self.paint(&w[2 + n..]);
                self.path(&w[2 + n + m..], false, Some((&stroke, &w[2..2 + n])), paint, st);
            }
            3 => self.glyphs(w, st),
            4 => self.image(w, flags & 1 != 0, st),
            _ => self.group(w, flags, st),
        }
    }

    /// The paint at the start of w and its length.
    fn paint(&self, w: &[u64]) -> (Option<PaintWords>, usize) {
        let kind = w[0] & 0xff;
        if kind == 0 { return ((hi(w[0]) >> 24 > 0).then_some(PaintWords { solid: Some(hi(w[0])), at: std::ptr::null(), len: 0 }), 1) }
        let n = hi(w[0]) as usize;
        let len = 5 + 2 * n;
        let last = lo(w[len - 1]);
        let point = kind == 1 && f(w[1]) == f(w[3]) && f(w[2]) == f(w[4]);
        let paint = if n == 0 { None }
            else if n == 1 || point { Some(PaintWords { solid: Some(last), at: std::ptr::null(), len: 0 }) }
            else { Some(PaintWords { solid: None, at: w.as_ptr(), len }) };
        (paint, len)
    }

    /// Writes the paint's parameters: its kind bits and the quad's colour.
    fn put_paint(&mut self, paint: PaintWords, st: &State) -> Option<(u32, u32)> {
        if let Some(c) = paint.solid { return Some((PLAIN, with_alpha(c, st.alpha))) }
        // SAFETY: at points into the frame's words, which outlive the build.
        let w = unsafe { std::slice::from_raw_parts(paint.at, paint.len) };
        let i = st.t.inverse()?;
        let g = [f(w[1]), f(w[2]), f(w[3]), f(w[4])];
        let kind = w[0] & 0xff;
        let spread = (w[0] >> 8 & 0xff) as f32;
        let n = hi(w[0]) as usize;
        let row = |x: f64, y: f64, z: f64, q: f64| [x as f32, y as f32, z as f32, q as f32];
        if kind == 1 {
            let (vx, vy) = (g[2] - g[0], g[3] - g[1]);
            let l = vx * vx + vy * vy;
            self.params.push([0.0, spread, n as f32, 0.0]);
            self.params.push(row((i.a * vx + i.b * vy) / l, (i.c * vx + i.d * vy) / l, ((i.tx - g[0]) * vx + (i.ty - g[1]) * vy) / l, 0.0));
            self.params.push([0.0; 4]);
        } else {
            let turn = if kind == 3 { (-g[2] / std::f64::consts::TAU) as f32 } else { 0.0 };
            let r1 = g[3].max(0.0001);
            let r0 = g[2].min(r1).max(0.0);
            self.params.push([kind as f32 - 1.0, if kind == 3 { 0.0 } else { spread }, n as f32, turn]);
            self.params.push(row(i.a, i.c, i.tx - g[0], r0));
            self.params.push(row(i.b, i.d, i.ty - g[1], 1.0 / (r1 - r0).max(1e-9)));
        }
        for s in w[5..].chunks_exact(2) { self.params.push([f(s[0]).clamp(0.0, 1.0) as f32, f32::from_bits(lo(s[1])), 0.0, 0.0]) }
        Some((GRADIENT, with_alpha(0xffff_ffff, st.alpha)))
    }

    fn path(&mut self, w: &[u64], even_odd: bool, stroke: Option<(&Stroke, &[u64])>, paint: Option<PaintWords>, st: &State) {
        let Some(paint) = paint else { return };
        if w.is_empty() { return }
        let bounds = self.device_path(w, st.t);
        let margin = stroke.map_or(0.0, |(s, _)| s.margin(st.t));
        let area = IRect::covering([bounds[0] - margin, bounds[1] - margin, bounds[2] + margin, bounds[3] + margin]);
        if area.and(st.clip).empty() { return }
        let start = self.params.len();
        let kind = match (self.recognised(stroke.map(|s| s.0), st), stroke) {
            (Some(Shape::Rect { r, plain }), None) if plain && !st.smooth => {
                let r = IRect { x0: r[0].round() as i32, y0: r[1].round() as i32, x1: r[2].round() as i32, y1: r[3].round() as i32 };
                let Some((bits, color)) = self.put_paint(paint, st) else { return };
                return self.quad(st, r, (0, 0), color, SOLID | bits, start, Tex::None, Pipe::Over);
            }
            (Some(Shape::Rect { r, .. }), None) => {
                self.params.push(r.map(|v| v as f32));
                BOX
            }
            (Some(Shape::Line { a, b }), Some((s, _))) => {
                let scale = st.t.uniform_scale().unwrap_or(1.0);
                self.params.push([a[0] as f32, a[1] as f32, b[0] as f32, b[1] as f32]);
                self.params.push([(s.width * scale * 0.5) as f32, (s.cap == 1) as u32 as f32, 0.0, 0.0]);
                LINE
            }
            (Some(s), _) => {
                self.put_rounded(s, stroke.map_or(0.0, |(s, _)| s.width * st.t.uniform_scale().unwrap_or(1.0) * 0.5));
                ROUNDED
            }
            (None, _) => {
                let Some((bits, color)) = self.put_paint(paint, st) else { return };
                return self.masked(w, even_odd, stroke, bounds, margin, st, |s, rect, slot| {
                    s.quad(st, rect, (slot.u as i32, slot.v as i32), color, MASK | bits | (slot.page as u32) << 8, start, Tex::None, Pipe::Over)
                });
            }
        };
        let Some((bits, color)) = self.put_paint(paint, st) else { return };
        self.quad(st, area, (0, 0), color, kind | bits, start, Tex::None, Pipe::Over);
    }

    /// Transforms the path into self.verbs and self.pts; its control bounds.
    fn device_path(&mut self, w: &[u64], t: Mat) -> [f64; 4] {
        self.verbs.clear();
        self.pts.clear();
        let mut b = NOTHING;
        shape::for_elements(w, |verb, pts| {
            self.verbs.push(verb);
            for p in pts {
                let q = t.apply([f(p[0]), f(p[1])]);
                shape::add(&mut b, q);
                self.pts.push(q);
            }
        });
        b
    }

    /// The shape of the path in self.pts when the shader can draw it.
    fn recognised(&self, stroke: Option<&Stroke>, st: &State) -> Option<Shape> {
        if let Some(s) = stroke {
            if s.dashed || st.t.uniform_scale().is_none() { return None }
        }
        let shape = shape::recognise(&self.verbs, &self.pts, stroke.is_some())?;
        let Some(s) = stroke else { return if matches!(shape, Shape::Line { .. }) { None } else { Some(shape) } };
        match shape {
            Shape::Line { a, b } => {
                let len = (b[0] - a[0]).hypot(b[1] - a[1]);
                if len < 1e-6 { return None }
                if s.cap != 2 { return Some(shape) }
                let e = s.width * st.t.uniform_scale()? * 0.5 / len;
                let (dx, dy) = ((b[0] - a[0]) * e, (b[1] - a[1]) * e);
                Some(Shape::Line { a: [a[0] - dx, a[1] - dy], b: [b[0] + dx, b[1] + dy] })
            }
            _ if shape.has_sharp_corner() && (s.join != 0 || s.miter < 1.4143) => None,
            _ => Some(shape),
        }
    }

    fn put_rounded(&mut self, s: Shape, half_width: f64) {
        let (r, rx, ry, k) = match s {
            Shape::Rounded { r, rx, ry, k } => (r, rx, ry, k),
            Shape::Rect { r, .. } => (r, [0.0; 4], [0.0; 4], 0.5),
            Shape::Line { .. } => unreachable!(),
        };
        for v in [r, rx, ry, [k, half_width, 0.0, 0.0]] { self.params.push(v.map(|v| v as f32)) }
    }

    /// Draws the path in self.pts through cached masks: calls draw with each
    /// visible tile.
    fn masked(&mut self, w: &[u64], even_odd: bool, stroke: Option<(&Stroke, &[u64])>, b: [f64; 4], margin: f64, st: &State,
              mut draw: impl FnMut(&mut Scene, IRect, Slot)) {
        if !b.iter().all(|v| v.is_finite()) { return }
        // The mask's origin is the path's corner, at a rounded position.
        let snap = |v: f64| { let q = (v * PHASES).round(); ((q / PHASES).floor(), q.rem_euclid(PHASES) / PHASES) };
        let ((ox, px), (oy, py)) = (snap(b[0]), snap(b[1]));
        let pad = margin.ceil() as i32;
        let size = [(b[2] - b[0] + px).ceil() as i32 + 1 + 2 * pad, (b[3] - b[1] + py).ceil() as i32 + 1 + 2 * pad];
        let mut h = shape::Hash128::default();
        h.add((px * PHASES) as u64 | ((py * PHASES) as u64) << 8 | (even_odd as u64) << 16 | (stroke.is_some() as u64) << 17);
        for v in &self.verbs { h.add(*v as u64) }
        for p in &self.pts { h.add((((p[0] - b[0]) * 64.0).round() as i32 as u32 as u64) << 32 | ((p[1] - b[1]) * 64.0).round() as i32 as u32 as u64) }
        if let Some((_, sw)) = stroke {
            for v in sw { h.add(*v) }
            for v in [st.t.a, st.t.b, st.t.c, st.t.d] { h.add(v.to_bits()) }
        }
        let origin = IRect { x0: ox as i32 - pad, y0: oy as i32 - pad, x1: ox as i32 - pad + size[0], y1: oy as i32 - pad + size[1] };
        let seen = origin.and(st.clip);
        if seen.empty() { return }
        let tiled = size[0] > TILE || size[1] > TILE;
        for ty in (seen.y0 - origin.y0) / TILE..=(seen.y1 - 1 - origin.y0) / TILE {
            for tx in (seen.x0 - origin.x0) / TILE..=(seen.x1 - 1 - origin.x0) / TILE {
                let rect = IRect { x0: origin.x0 + tx * TILE, y0: origin.y0 + ty * TILE, x1: origin.x0 + (tx + 1) * TILE, y1: origin.y0 + (ty + 1) * TILE }.and(origin);
                let key = (h.0, h.1, (ty as u32) << 16 | tx as u32);
                let slot = match self.masks.get(&key) {
                    Some(s) if self.atlas.touch(s, self.frame) => *s,
                    _ => {
                        let Some((slot, cx, cy)) = self.new_cell(rect.w(), rect.h(), 0, 0) else { return };
                        self.masks.insert(key, slot);
                        // Path corner at its phase inside the cell.
                        let (dx, dy) = ((cx + pad - tx * TILE) as f64 + px - b[0], (cy + pad - ty * TILE) as f64 + py - b[1]);
                        let m = st.t.moved(dx, dy);
                        self.jobs.push(even_odd as u64 | (stroke.is_some() as u64) << 1 | (tiled as u64) << 2);
                        self.jobs.extend([m.a, m.b, m.c, m.d, m.tx, m.ty].map(f64::to_bits));
                        if tiled { self.jobs.extend([cx, cy, rect.w(), rect.h()].map(|v| (v as f64).to_bits())) }
                        if let Some((_, sw)) = stroke { self.jobs.extend_from_slice(sw) }
                        self.jobs.push(w.len() as u64);
                        self.jobs.extend_from_slice(w);
                        slot
                    }
                };
                draw(self, rect, slot);
            }
        }
    }

    /// Room for a new mask in the atlas and on the sheet.
    fn new_cell(&mut self, w: i32, h: i32, ox: i32, oy: i32) -> Option<(Slot, i32, i32)> {
        let slot = self.atlas.alloc(w, h, ox, oy, self.frame)?;
        if self.sheet[0] + w > PAGE { self.sheet = [0, self.sheet[1] + self.sheet[2], 0] }
        let (x, y) = (self.sheet[0], self.sheet[1]);
        self.sheet = [x + w, y, self.sheet[2].max(h)];
        self.cells.push(Cell { x, y, slot });
        Some((slot, x, y))
    }

    pub fn forget_stale(&mut self) {
        let a = &self.atlas;
        self.glyphs.retain(|_, s| a.valid(s));
        self.masks.retain(|_, s| a.valid(s));
    }

    fn glyphs(&mut self, w: &[u64], st: &State) {
        let (source, n) = (lo(w[2]), hi(w[2]) as usize);
        let (paint, m) = self.paint(&w[5..]);
        let Some(paint) = paint else { return };
        let positions = &w[5 + m..5 + m + 2 * n];
        let ids = &w[5 + m + 2 * n..];
        let (size, shear) = (f(w[3]), f(w[4]));
        // Design units (y up) to device pixels.
        let g = st.t.moved(-st.t.tx, -st.t.ty).then_inner(Mat { a: size, b: 0.0, c: -shear * size, d: -size, tx: 0.0, ty: 0.0 });
        let next = self.faces.len() as u32;
        let face = *self.faces.entry((source, [g.a, g.b, g.c, g.d].map(f64::to_bits))).or_insert(next);
        let param = self.params.len();
        let Some((bits, color)) = self.put_paint(paint, st) else { return };
        for i in 0..n {
            let glyph = (ids[i / 2] >> (32 * (i & 1))) as u32;
            let p = st.t.apply([f(positions[2 * i]), f(positions[2 * i + 1])]);
            if !(p[0].abs() < 1e6 && p[1].abs() < 1e6) { continue }
            let (qx, qy) = ((p[0] * PHASES).round() as i64, (p[1] * PHASES).round() as i64);
            let steps = PHASES as i64;
            let (ix, iy) = (qx.div_euclid(steps) as i32, qy.div_euclid(steps) as i32);
            let (px, py) = (qx.rem_euclid(steps), qy.rem_euclid(steps));
            let key = (face, (glyph as u64) << 16 | (px as u64) << 8 | py as u64);
            let slot = match self.glyphs.get(&key) {
                Some(s) if s.w == 0 || self.atlas.touch(s, self.frame) => *s,
                _ => {
                    let Some(o) = self.outlines.get(&(source, glyph)) else {
                        self.need_outlines.push([source, glyph]);
                        continue;
                    };
                    if o.words.is_empty() {
                        self.glyphs.insert(key, Slot::default());
                        continue;
                    }
                    let phase = [px as f64 / PHASES, py as f64 / PHASES];
                    let b = g.moved(phase[0], phase[1]).bounds(o.bounds);
                    let r = IRect::covering(b);
                    if r.and(st.clip.shift(-ix, -iy)).empty() { continue }
                    if r.w() + 1 > TILE || r.h() + 1 > TILE {
                        let path = self.outline_words[o.words.clone()].to_vec();
                        let big = State { t: g.moved(p[0], p[1]), ..*st };
                        let bounds = self.device_path(&path, big.t);
                        self.masked(&path, false, None, bounds, 0.0, &big, |s, rect, slot| {
                            s.quad(st, rect, (slot.u as i32, slot.v as i32), color, MASK | bits | (slot.page as u32) << 8, param, Tex::None, Pipe::Over)
                        });
                        continue;
                    }
                    let words = o.words.clone();
                    let Some((slot, cx, cy)) = self.new_cell(r.w() + 1, r.h() + 1, r.x0, r.y0) else { continue };
                    let m = g.moved(phase[0] + (cx - r.x0) as f64, phase[1] + (cy - r.y0) as f64);
                    let job = &mut self.glyph_job;
                    shape::for_elements(&self.outline_words[words], |verb, pts| {
                        job.push(verb as u64);
                        for p in pts { job.extend(m.apply([f(p[0]), f(p[1])]).map(f64::to_bits)) }
                    });
                    self.glyphs.insert(key, slot);
                    if self.glyph_job.len() > 20_000 { self.flush_glyph_job() }
                    slot
                }
            };
            if slot.w == 0 { continue }
            let (x, y) = (ix + slot.ox as i32, iy + slot.oy as i32);
            let rect = IRect { x0: x, y0: y, x1: x + slot.w as i32, y1: y + slot.h as i32 };
            self.quad(st, rect, (slot.u as i32, slot.v as i32), color, MASK | bits | (slot.page as u32) << 8, param, Tex::None, Pipe::Over);
        }
    }

    fn flush_glyph_job(&mut self) {
        if self.glyph_job.is_empty() { return }
        self.jobs.push(0);
        self.jobs.extend([1.0f64, 0.0, 0.0, 1.0, 0.0, 0.0].map(f64::to_bits));
        // ThorVG would snap a lone rectangle (a dash, a dot) to pixels: with
        // one more move the path is no plain rectangle.
        self.jobs.extend([self.glyph_job.len() as u64 + 3, 0, 0, 0]);
        self.jobs.append(&mut self.glyph_job);
    }

    fn image(&mut self, w: &[u64], nearest: bool, st: &State) {
        let serial = w[2];
        let opacity = f(w[3]).min(1.0) * st.alpha;
        let r = [f(w[4]), f(w[5]), f(w[6]), f(w[7])];
        if opacity <= 0.0 || r[2] <= 0.0 || r[3] <= 0.0 { return }
        let b = st.t.bounds([r[0], r[1], r[0] + r[2], r[1] + r[3]]);
        if IRect::covering(b).and(st.clip).empty() { return }
        let Some(info) = self.images.get_mut(&serial) else {
            if !self.need_images.contains(&serial) { self.need_images.push(serial) }
            return;
        };
        info.last_use = self.frame;
        let (iw, ih) = (info.w as f64, info.h as f64);
        if info.w == 0 { return }
        // Texels to device pixels.
        let m = st.t.then_inner(Mat { a: r[2] / iw, b: 0.0, c: 0.0, d: r[3] / ih, tx: r[0], ty: r[1] });
        let Some(i) = m.inverse() else { return };
        let straight = m.b.abs() < 1e-6 && m.c.abs() < 1e-6;
        let param = self.params.len();
        let whole = straight && (m.a - 1.0).abs() < 1e-6 && (m.d - 1.0).abs() < 1e-6;
        let (rect, row0, row1, mode, n) = if whole {
            let (x, y) = (m.tx.round_ties_even(), m.ty.round_ties_even());
            (IRect { x0: x as i32, y0: y as i32, x1: x as i32 + iw as i32, y1: y as i32 + ih as i32 },
             [0.0, 0.0, -x, iw], [0.0, 0.0, -y, ih], 0.0, 0.0)
        } else {
            let scale = m.a.hypot(m.b);
            let (mode, n) = if !straight { (4.0, 0.0) } else if nearest { (1.0, 0.0) }
                else if scale < 0.5 { (3.0, (0.5 / scale).floor().max(1.0)) } else { (2.0, 0.0) };
            (IRect::covering(b), [i.a, i.c, i.tx, iw], [i.b, i.d, i.ty, ih], mode, n)
        };
        for v in [row0, row1, [mode, n, 0.0, 0.0]] { self.params.push(v.map(|v| v as f32)) }
        self.quad(st, rect, (0, 0), with_alpha(0xffff_ffff, opacity), SOLID | IMAGE, param, Tex::Image(serial), Pipe::Over);
    }

    // Groups

    fn group(&mut self, w: &[u64], blend: u32, st: &State) {
        let opacity = (f(w[8]) * 255.0).round().clamp(0.0, 255.0) / 255.0;
        if opacity <= 0.0 { return }
        let t = st.t.then_inner(mat(&w[2..]));
        let (clip_count, effect_count) = (lo(w[9]) as usize, hi(w[9]) as usize);
        let mask_len = w[10] as usize;
        let mut at = 11;
        let clips_start = at;
        for _ in 0..clip_count { at += w[at + 1] as usize }
        let clips = &w[clips_start..at];
        let mut effects: Vec<Effect> = Vec::new();
        for _ in 0..effect_count {
            effects.extend(effect(&w[at..at + 5], t));
            at += 5;
        }
        let mask = &w[at..at + mask_len];
        let has_mask = hi(w[0]) != 0;
        let children = &w[at + mask_len..];
        if children.is_empty() { return }

        let big_clips: Vec<&[u64]> = split(clips).filter(|c| self.is_big(c, t)).collect();
        if blend == 0 && !has_mask && effects.is_empty() && big_clips.is_empty() && (opacity == 1.0 || is_single(children)) {
            let mut inner = State { t, alpha: st.alpha * opacity, ..*st };
            for c in split(clips) { self.clip(c, &mut inner) }
            if !inner.clip.empty() { self.items(children, inner) }
            return;
        }

        // Offscreen: only the pixels that can matter to what is visible.
        let mut seen = st.clip;
        for e in &effects { seen = seen.grow(e.reach(), e.reach()).or(seen.shift(-e.offset().0, -e.offset().1).grow(e.reach(), e.reach())) }
        let mut content = IRect::covering(self.bounds(children, t)).grow(1, 1).and(seen);
        for c in split(clips) {
            if let Some(r) = self.clip_rect(c, t) { content = content.and(r) }
        }
        if content.empty() { return }
        let direct = blend == 0 && opacity == 1.0 && st.alpha == 1.0 && !effects.is_empty();
        let base = self.targets[st.target].level;
        let level = base + 2 * effects.len() as u32 + !direct as u32;
        let (target, page) = self.layer(level, content.w(), content.h());
        let (dx, dy) = (page.x0 - content.x0, page.y0 - content.y0);
        let moved = t.moved(dx as f64, dy as f64);
        let mut inner = State { t: moved, target, clip: page, chain: 0, smooth: st.smooth, alpha: 1.0 };
        for c in split(clips) {
            if !self.is_big(c, t) { self.clip(c, &mut inner) }
        }
        if !inner.clip.empty() { self.items(children, inner) }

        let whole = State { clip: page, chain: 0, ..inner };
        if has_mask {
            let (m, mp) = self.layer(level + 1, content.w(), content.h());
            let ms = State { t: t.moved((mp.x0 - content.x0) as f64, (mp.y0 - content.y0) as f64), target: m, clip: mp, ..whole };
            self.items(mask, ms);
            self.layer_quad(&whole, page, m, mp, 1.0, false, Pipe::Mask);
        }
        for c in big_clips {
            let (m, mp) = self.layer(level + 1, content.w(), content.h());
            let ms = State { t: t.moved((mp.x0 - content.x0) as f64, (mp.y0 - content.y0) as f64), target: m, clip: mp, smooth: true, ..whole };
            let (even_odd, inverse, sw, path) = clip_parts(c);
            let white = PaintWords { solid: Some(0xffff_ffff), at: std::ptr::null(), len: 0 };
            let s = sw.map(|sw| (stroke(sw).0, sw));
            self.path(path, even_odd, s.as_ref().map(|(s, sw)| (s, *sw)), Some(white), &ms);
            self.layer_quad(&whole, page, m, mp, 1.0, inverse, Pipe::Mask);
        }

        // Each effect moves the picture two levels up.
        let (mut cur, mut cur_page, mut area, mut cur_level) = (target, page, content, level);
        let mut rest = seen;
        for (i, e) in effects.iter().enumerate() {
            let k = kernel(e.radii());
            let reach = e.reach();
            let blurred = area.grow(reach, reach);
            // How much of the result later effects or the window can use.
            rest = if i + 1 == effects.len() { st.clip } else { rest };
            let (h, hp) = self.layer(cur_level - 1, blurred.w(), area.h());
            let hs = State { target: h, clip: hp, ..whole };
            self.blur_quad(&hs, hp, cur, cur_page, (reach, 0), (1, 0), &k, None);
            let out_area = e.spread(area).and(rest.grow(reach, reach));
            let last = i + 1 == effects.len();
            let (out, op, os);
            if last && direct {
                (out, op) = (st.target, out_area);
                os = *st;
            } else {
                if out_area.empty() { return }
                (out, op) = self.layer(cur_level - 2, out_area.w(), out_area.h());
                os = State { target: out, clip: op, ..whole };
            }
            let place = |r: IRect| r.shift(op.x0 - out_area.x0, op.y0 - out_area.y0);
            match *e {
                Effect::Blur { .. } => self.blur_quad(&os, place(blurred), h, hp, (0, reach), (0, 1), &k, None),
                Effect::Shadow { color, x, y, .. } => {
                    self.blur_quad(&os, place(blurred.shift(x, y)), h, hp, (0, reach), (0, 1), &k, Some(color));
                    self.layer_quad(&os, place(area), cur, cur_page, 1.0, false, Pipe::Over);
                }
            }
            (cur, cur_page, area, cur_level) = (out, op, out_area, cur_level - 2);
        }
        if direct { return }
        if blend == 0 {
            self.layer_quad(st, area, cur, cur_page, opacity * st.alpha, false, Pipe::Over);
        } else {
            let param = self.params.len();
            self.params.push([(cur_page.x0 - area.x0) as f32, (cur_page.y0 - area.y0) as f32, blend as f32, 0.0]);
            self.quad(st, area, (0, 0), with_alpha(0xffff_ffff, opacity * st.alpha), SOLID | BLEND, param, Tex::Target(cur), Pipe::Blend);
        }
    }

    /// Shows the picture at page of a target in rect.
    fn layer_quad(&mut self, st: &State, rect: IRect, from: usize, page: IRect, alpha: f64, invert: bool, pipe: Pipe) {
        let param = self.params.len();
        self.params.push([0.0, 0.0, (page.x0 - rect.x0) as f32, page.w() as f32]);
        self.params.push([0.0, 0.0, (page.y0 - rect.y0) as f32, page.h() as f32]);
        self.params.push([0.0, 0.0, invert as u32 as f32, 0.0]);
        self.quad(st, rect, (0, 0), with_alpha(0xffff_ffff, alpha), SOLID | IMAGE, param, Tex::Target(from), pipe);
    }

    fn blur_quad(&mut self, st: &State, rect: IRect, from: usize, page: IRect, inset: (i32, i32), dir: (i32, i32), k: &[f32], tint: Option<u32>) {
        let param = self.params.len();
        self.params.push([(page.x0 - rect.x0 - inset.0) as f32, (page.y0 - rect.y0 - inset.1) as f32, dir.0 as f32, dir.1 as f32]);
        self.params.push([page.x0 as f32, page.y0 as f32, page.x1 as f32, page.y1 as f32]);
        self.params.push([k.len() as f32, tint.is_some() as u32 as f32, 0.0, 0.0]);
        for c in k.chunks(4) { self.params.push(std::array::from_fn(|i| c.get(i).copied().unwrap_or(0.0))) }
        self.quad(st, rect, (0, 0), tint.unwrap_or(0xffff_ffff), SOLID | BLUR, param, Tex::Target(from), Pipe::Over);
    }

    // Clips

    /// The pixels of a rectangular clip.
    fn clip_rect(&mut self, c: &[u64], t: Mat) -> Option<IRect> {
        let (_, inverse, stroke, path) = clip_parts(c);
        if inverse || stroke.is_some() || path.is_empty() { return None }
        self.device_path(path, t);
        let Some(Shape::Rect { r, plain: true }) = shape::recognise(&self.verbs, &self.pts, false) else { return None };
        let n = |v: f64| v.clamp(-1e6, 1e6).round_ties_even() as i32;
        Some(IRect { x0: n(r[0]), y0: n(r[1]), x1: n(r[2]), y1: n(r[3]) })
    }

    /// Whether a clip's mask would not fit one tile.
    fn is_big(&mut self, c: &[u64], t: Mat) -> bool {
        let (_, _, sw, path) = clip_parts(c);
        if path.is_empty() { return false }
        let b = self.device_path(path, t);
        let s = sw.map(|w| stroke(w).0);
        let m = s.as_ref().map_or(0.0, |s| s.margin(t)).ceil();
        if b[2] - b[0] + 2.0 * m + 3.0 <= TILE as f64 && b[3] - b[1] + 2.0 * m + 3.0 <= TILE as f64 { return false }
        let st = State { t, target: 0, clip: IRect { x0: 0, y0: 0, x1: 0, y1: 0 }, chain: 0, smooth: false, alpha: 1.0 };
        !matches!(self.recognised(s.as_ref(), &st), Some(Shape::Rect { .. } | Shape::Rounded { .. }))
    }

    fn clip(&mut self, c: &[u64], st: &mut State) {
        if let Some(r) = self.clip_rect(c, st.t) {
            st.clip = st.clip.and(r);
            return;
        }
        let (even_odd, inverse, sw, path) = clip_parts(c);
        if path.is_empty() { return }
        let b = self.device_path(path, st.t);
        let s = sw.map(|w| stroke(w).0);
        let margin = s.as_ref().map_or(0.0, |s| s.margin(st.t));
        let node = self.params.len();
        let bits = |kind: f32| [kind, st.chain as f32, inverse as u32 as f32, 0.0];
        match self.recognised(s.as_ref(), st) {
            Some(shape @ (Shape::Rect { .. } | Shape::Rounded { .. })) => {
                self.params.push(bits(0.0));
                let half = s.as_ref().map_or(0.0, |s| s.width * st.t.uniform_scale().unwrap_or(1.0) * 0.5);
                self.put_rounded(shape, half);
            }
            _ => {
                self.params.push(bits(1.0));
                self.params.extend([[0.0; 4]; 2]);
                self.masked(path, even_odd, s.as_ref().zip(sw), b, margin, &State { ..*st }, |scene, r, slot| {
                    scene.params[node + 1] = [r.x0 as f32, r.y0 as f32, r.x1 as f32, r.y1 as f32];
                    scene.params[node + 2] = [slot.u as f32, slot.v as f32, slot.page as f32, 0.0];
                });
            }
        }
        st.chain = node as u32;
        if !inverse {
            st.clip = st.clip.and(IRect::covering([b[0] - margin, b[1] - margin, b[2] + margin, b[3] + margin]));
            st.smooth |= s.is_none();
        }
    }

    /// A superset of the pixels items can touch.
    fn bounds(&self, w: &[u64], t: Mat) -> [f64; 4] {
        let mut out = NOTHING;
        for i in split(w) {
            let mut b = NOTHING;
            match i[0] & 0xff {
                1 | 2 => {
                    let (mut at, mut margin) = (2, 0.0);
                    if i[0] & 0xff == 2 {
                        let (s, n) = stroke(&i[2..]);
                        margin = s.width * 0.5 * s.miter.clamp(1.5, 10.0) * (t.a.hypot(t.b)).max(t.c.hypot(t.d));
                        at += n;
                    }
                    at += self.paint(&i[at..]).1;
                    shape::for_points(&i[at..], |p| shape::add(&mut b, t.apply(p)));
                    b = [b[0] - margin, b[1] - margin, b[2] + margin, b[3] + margin];
                }
                3 => {
                    let n = hi(i[2]) as usize;
                    let at = 5 + self.paint(&i[5..]).1;
                    for p in i[at..at + 2 * n].chunks_exact(2) { shape::add(&mut b, t.apply([f(p[0]), f(p[1])])) }
                    // The host sends the size per design unit: 1000 or 2048 units make an em.
                    let em = f(i[3]) * 2048.0 * (1.0 + f(i[4]).abs()) * (t.a.hypot(t.b)).max(t.c.hypot(t.d));
                    b = [b[0] - em, b[1] - em, b[2] + em, b[3] + em];
                }
                4 => b = t.bounds([f(i[4]), f(i[5]), f(i[4]) + f(i[6]), f(i[5]) + f(i[7])]),
                _ => {
                    let it = t.then_inner(mat(&i[2..]));
                    let mut at = 11;
                    for _ in 0..lo(i[9]) { at += i[at + 1] as usize }
                    let effects = &i[at..at + 5 * hi(i[9]) as usize];
                    at += effects.len() + i[10] as usize;
                    b = self.bounds(&i[at..], it);
                    let mut clip_at = 11;
                    for _ in 0..lo(i[9]) {
                        let c = &i[clip_at..clip_at + i[clip_at + 1] as usize];
                        clip_at += c.len();
                        let (_, inverse, s, path) = clip_parts(c);
                        if inverse || s.is_some() || path.is_empty() { continue }
                        let mut r = NOTHING;
                        shape::for_points(path, |p| shape::add(&mut r, it.apply(p)));
                        b = [b[0].max(r[0]), b[1].max(r[1]), b[2].min(r[2]), b[3].min(r[3])];
                    }
                    if b[0] < b[2] && b[1] < b[3] {
                        for e in effects.chunks_exact(5).filter_map(|e| effect(e, it)) {
                            let r = e.spread(IRect::covering(b));
                            b = [r.x0 as f64, r.y0 as f64, r.x1 as f64, r.y1 as f64];
                        }
                    }
                }
            }
            if b[0] <= b[2] && b[1] <= b[3] { out = [out[0].min(b[0]), out[1].min(b[1]), out[2].max(b[2]), out[3].max(b[3])] }
        }
        out
    }
}

/// A paint inside the frame's words.
#[derive(Clone, Copy)]
struct PaintWords { solid: Option<u32>, at: *const u64, len: usize }

impl Effect {
    fn offset(self) -> (i32, i32) { match self { Effect::Blur { .. } => (0, 0), Effect::Shadow { x, y, .. } => (x, y) } }
}

fn effect(w: &[u64], t: Mat) -> Option<Effect> {
    let sigma = (f(w[2]) / 2.0).max(if w[0] == 0 { 0.0 } else { 0.01 });
    let radii = box_radii(sigma * sigma * (t.a * t.a + t.c * t.c));
    if w[0] == 0 { return (radii != [0; 3]).then_some(Effect::Blur { radii }) }
    let (x, y) = (f(w[3]), f(w[4]));
    let color = lo(w[1]);
    (color >> 24 > 0).then_some(Effect::Shadow { radii, color, x: (t.a * x + t.c * y).round() as i32, y: (t.b * x + t.d * y).round() as i32 })
}

/// Even-odd, inverse, stroke words and path words of a clip.
fn clip_parts(c: &[u64]) -> (bool, bool, Option<&[u64]>, &[u64]) {
    let n = if c[0] & 4 != 0 { stroke(&c[2..]).1 } else { 0 };
    (c[0] & 1 != 0, c[0] & 2 != 0, (n > 0).then(|| &c[2..2 + n]), &c[2 + n..])
}

/// The records of w: each one's second word is its length.
fn split(w: &[u64]) -> impl Iterator<Item = &[u64]> {
    let mut rest = w;
    std::iter::from_fn(move || {
        if rest.is_empty() { return None }
        let (a, b) = rest.split_at(rest[1] as usize);
        rest = b;
        Some(a)
    })
}

/// Whether the items are one drawing, so that opacity can go to its paint.
fn is_single(w: &[u64]) -> bool {
    if w.is_empty() || w[1] as usize != w.len() { return false }
    if w[0] & 0xff != 5 { return true }
    let plain = lo(w[0]) >> 8 == 0 && hi(w[0]) == 0 && hi(w[9]) == 0;
    let mut at = 11;
    for _ in 0..lo(w[9]) { at += w[at + 1] as usize }
    plain && is_single(&w[at..])
}

/// A stroke at the start of w, and its length.
fn stroke(w: &[u64]) -> (Stroke, usize) {
    let n = hi(w[1]) as usize;
    (Stroke { width: f(w[0]), cap: w[1] & 0xff, join: w[1] >> 8 & 0xff, miter: f(w[2]).max(1.0), dashed: n > 0 }, 4 + n)
}

impl Stroke {
    fn margin(&self, t: Mat) -> f64 {
        // Miters longer than four half widths are cut: a very sharp corner loses its tip's last pixels.
        let reach = if self.join == 0 { self.miter.min(4.0) } else { 1.0 }.max(if self.cap == 2 { 1.4143 } else { 1.0 });
        self.width * 0.5 * reach * t.a.hypot(t.b).max(t.c.hypot(t.d))
    }
}
