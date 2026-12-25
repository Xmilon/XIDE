//! Paths as the host encodes them (a verb, then its points), and the shapes
//! among them that the shader draws without a mask.

pub const MOVE: u8 = 0;
pub const LINE: u8 = 1;
pub const QUAD: u8 = 2;
pub const CUBIC: u8 = 3;
pub const CLOSE: u8 = 4;

/// Calls f with each verb and its points (control points first).
pub fn for_elements(w: &[u64], mut f: impl FnMut(u8, &[[u64; 2]])) {
    let mut at = 0;
    while at < w.len() {
        let verb = w[at] as u8;
        let n = match verb { QUAD => 2, CUBIC => 3, CLOSE => 0, _ => 1 };
        let mut pts = [[0; 2]; 3];
        for (i, p) in pts[..n].iter_mut().enumerate() { *p = [w[at + 1 + 2 * i], w[at + 2 + 2 * i]] }
        f(verb, &pts[..n]);
        at += 1 + 2 * n;
    }
}

pub fn for_points(w: &[u64], mut f: impl FnMut([f64; 2])) {
    for_elements(w, |_, pts| for p in pts { f([f64::from_bits(p[0]), f64::from_bits(p[1])]) })
}

pub fn add(b: &mut [f64; 4], p: [f64; 2]) {
    *b = [b[0].min(p[0]), b[1].min(p[1]), b[2].max(p[0]), b[3].max(p[1])]
}

/// Two independent 64-bit hashes: a collision would show a wrong picture.
#[derive(Default)]
pub struct Hash128(pub u64, pub u64);
impl Hash128 {
    pub fn add(&mut self, v: u64) {
        self.0 = (self.0.rotate_left(5) ^ v).wrapping_mul(0x517c_c1b7_2722_0a95);
        self.1 = (self.1 ^ v).wrapping_mul(0x9e37_79b9_7f4a_7c15).rotate_left(29).wrapping_add(v);
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Shape {
    /// plain: written as four lines and a close, which ThorVG snaps to pixels.
    Rect { r: [f64; 4], plain: bool },
    /// Corner extents clockwise from the top left; every corner is a cubic
    /// whose handles end k of the extent before the corner.
    Rounded { r: [f64; 4], rx: [f64; 4], ry: [f64; 4], k: f64 },
    Line { a: [f64; 2], b: [f64; 2] },
}

impl Shape {
    pub fn has_sharp_corner(&self) -> bool {
        match self { Shape::Rounded { rx, .. } => rx.contains(&0.0), Shape::Rect { .. } => true, Shape::Line { .. } => false }
    }
}

const NEAR: f64 = 1e-3;
fn near(a: f64, b: f64) -> bool { (a - b).abs() < NEAR }

/// The shape of a path in device pixels, if it is one of these. For strokes
/// the outline has to be closed.
pub fn recognise(verbs: &[u8], pts: &[[f64; 2]], stroked: bool) -> Option<Shape> {
    if verbs.first() != Some(&MOVE) || verbs.len() > 12 { return None }
    if verbs == [MOVE, LINE] { return Some(Shape::Line { a: pts[0], b: pts[1] }) }
    let closed = verbs.last() == Some(&CLOSE);
    if stroked && !closed { return None }
    let mut r = crate::scene::NOTHING;
    let mut at = 0;
    for v in verbs {
        at += match *v { CUBIC => 3, CLOSE => continue, QUAD => return None, _ => 1 };
        add(&mut r, pts[at - 1]);
    }
    let on_edge = |a: [f64; 2], b: [f64; 2]| {
        near(a[0], b[0]) && (near(a[0], r[0]) || near(a[0], r[2])) || near(a[1], b[1]) && (near(a[1], r[1]) || near(a[1], r[3]))
    };
    let (mut rx, mut ry, mut k) = ([0.0; 4], [0.0; 4], None);
    let start = pts[0];
    let (mut cur, mut area, mut at) = (start, 0.0, 1);
    let mut step = |cur: &mut [f64; 2], p: [f64; 2]| {
        area += cur[0] * p[1] - p[0] * cur[1];
        *cur = p;
    };
    for (i, v) in verbs.iter().enumerate().skip(1) {
        match *v {
            LINE => {
                if !on_edge(cur, pts[at]) { return None }
                step(&mut cur, pts[at]);
                at += 1;
            }
            CUBIC => {
                let (a, c1, c2, b) = (cur, pts[at], pts[at + 1], pts[at + 2]);
                at += 3;
                let corner = if near(c1[1], a[1]) && near(c2[0], b[0]) { [b[0], a[1]] }
                    else if near(c1[0], a[0]) && near(c2[1], b[1]) { [a[0], b[1]] } else { return None };
                let c = match (near(corner[0], r[0]), near(corner[0], r[2]), near(corner[1], r[1]), near(corner[1], r[3])) {
                    (true, _, true, _) => 0, (_, true, true, _) => 1, (_, true, _, true) => 2, (true, _, _, true) => 3,
                    _ => return None,
                };
                let (w, h) = ((a[0] - b[0]).abs(), (a[1] - b[1]).abs());
                step(&mut cur, b);
                if w < NEAR || h < NEAR { continue }
                if rx[c] != 0.0 { return None }
                (rx[c], ry[c]) = (w, h);
                let part = |p: [f64; 2], end: [f64; 2]| ((p[0] - corner[0]).abs() + (p[1] - corner[1]).abs())
                    / ((end[0] - corner[0]).abs() + (end[1] - corner[1]).abs());
                for q in [part(c1, a), part(c2, b)] {
                    if (q - *k.get_or_insert(q)).abs() > 0.01 { return None }
                }
            }
            CLOSE if i + 1 == verbs.len() => {}
            _ => return None,
        }
    }
    if !on_edge(cur, start) { return None }
    step(&mut cur, start);
    let (w, h) = (r[2] - r[0], r[3] - r[1]);
    let cut: f64 = (0..4).map(|i| rx[i] * ry[i]).sum::<f64>() * 0.5;
    if (area.abs() * 0.5 - (w * h - cut)).abs() > NEAR * (w + h + 1.0) { return None }
    Some(match k {
        None => Shape::Rect { r, plain: verbs[1..].len() == 4 && (closed || near(pts[4][0], start[0]) && near(pts[4][1], start[1])) },
        Some(k) => Shape::Rounded { r, rx, ry, k },
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shapes() {
        let rect = [[1.0, 2.0], [5.0, 2.0], [5.0, 8.0], [1.0, 8.0]];
        assert_eq!(recognise(&[0, 1, 1, 1, 4], &rect, false), Some(Shape::Rect { r: [1.0, 2.0, 5.0, 8.0], plain: true }));
        // Two edges crossing the middle: no rectangle.
        assert_eq!(recognise(&[0, 1, 1, 1, 4], &[rect[0], rect[2], rect[1], rect[3]], false), None);
        // A triangle in a corner of its bounds.
        assert_eq!(recognise(&[0, 1, 1, 4], &rect[..3], false), None);
        let k = 0.4477;
        let circle = [[2.0, 1.0], [2.0, 2.0 - k], [2.0 - k, 2.0], [1.0, 2.0], [k, 2.0], [0.0, 2.0 - k], [0.0, 1.0],
                      [0.0, k], [k, 0.0], [1.0, 0.0], [2.0 - k, 0.0], [2.0, k], [2.0, 1.0]];
        match recognise(&[0, 3, 3, 3, 3, 4], &circle, true) {
            Some(Shape::Rounded { r, rx, k: q, .. }) => {
                assert_eq!((r, rx), ([0.0, 0.0, 2.0, 2.0], [1.0; 4]));
                assert!((q - k).abs() < 1e-9);
            }
            s => panic!("{s:?}"),
        }
        // Three quarters of a circle.
        assert_eq!(recognise(&[0, 3, 3, 3, 4], &circle[..10], false), None);
    }
}
