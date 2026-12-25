//! Room for masks on the pages of the atlas texture (rows of similar height).

pub const PAGE: i32 = 1024;
/// shortcut: masks beyond 16 pages in one frame are not drawn, raise this
/// (up to 256, the layers every device has) when a real frame needs more.
const MAX_PAGES: usize = 16;
/// Frames a page has to be unused before new masks may replace its content
/// while the atlas can still grow.
const IDLE: u64 = 120;

#[derive(Clone, Copy, Default, Debug)]
pub struct Slot {
    pub page: u16,
    pub u: u16,
    pub v: u16,
    pub w: u16,
    pub h: u16,
    /// The mask's corner relative to the glyph's whole-pixel origin.
    pub ox: i16,
    pub oy: i16,
    generation: u32,
}

#[derive(Default)]
struct Page {
    rows: Vec<[i32; 3]>, // y, height, used width
    bottom: i32,
    last_use: u64,
    generation: u32,
}

#[derive(Default)]
pub struct Atlas { pages: Vec<Page>, last_shrink: u64 }

impl Atlas {
    pub fn pages(&self) -> usize { self.pages.len() }

    pub fn valid(&self, s: &Slot) -> bool {
        s.w == 0 || self.pages.get(s.page as usize).is_some_and(|p| p.generation == s.generation)
    }

    /// Marks a slot as used; false when its mask is gone.
    pub fn touch(&mut self, s: &Slot, frame: u64) -> bool {
        match self.pages.get_mut(s.page as usize) {
            Some(p) if p.generation == s.generation => {
                p.last_use = frame;
                true
            }
            _ => false,
        }
    }

    pub fn alloc(&mut self, w: i32, h: i32, ox: i32, oy: i32, frame: u64) -> Option<Slot> {
        for i in 0..self.pages.len() {
            if let Some(s) = self.fit(i, w, h, ox, oy, frame) { return Some(s) }
        }
        let oldest = (0..self.pages.len()).min_by_key(|&i| self.pages[i].last_use);
        let i = match oldest {
            Some(i) if self.pages[i].last_use + if self.pages.len() < MAX_PAGES { IDLE } else { 1 } <= frame => {
                let p = &mut self.pages[i];
                p.rows.clear();
                p.bottom = 0;
                p.generation += 1;
                i
            }
            _ if self.pages.len() < MAX_PAGES => {
                // Generations differ between a removed page and its successor.
                self.pages.push(Page { generation: frame as u32, ..Page::default() });
                self.pages.len() - 1
            }
            _ => return None,
        };
        self.fit(i, w, h, ox, oy, frame)
    }

    fn fit(&mut self, i: usize, w: i32, h: i32, ox: i32, oy: i32, frame: u64) -> Option<Slot> {
        let p = &mut self.pages[i];
        let best = p.rows.iter_mut().filter(|r| r[1] >= h && r[1] <= h + h / 4 + 2 && r[2] + w <= PAGE).min_by_key(|r| r[1]);
        let row = match best {
            Some(r) => r,
            None if p.bottom + h <= PAGE && w <= PAGE => {
                p.rows.push([p.bottom, h, 0]);
                p.bottom += h;
                p.rows.last_mut()?
            }
            None => return None,
        };
        let slot = Slot { page: i as u16, u: row[2] as u16, v: row[0] as u16, w: w as u16, h: h as u16, ox: ox as i16, oy: oy as i16, generation: p.generation };
        row[2] += w;
        p.last_use = frame;
        Some(slot)
    }

    /// Drops the last pages when nothing has used them for a while; true when
    /// some went.
    pub fn shrink(&mut self, frame: u64) -> bool {
        if frame < self.last_shrink + IDLE { return false }
        self.last_shrink = frame;
        let n = self.pages.len();
        while self.pages.len() > 1 && self.pages.last().is_some_and(|p| p.last_use + 5 * IDLE < frame) { self.pages.pop(); }
        self.pages.len() < n
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slots_do_not_overlap_and_old_pages_are_reused() {
        let mut a = Atlas::default();
        let mut slots: Vec<Slot> = Vec::new();
        for i in 0..4000 {
            let s = a.alloc(5 + i % 17, 9 + i % 11, 0, 0, 1).unwrap();
            for o in &slots {
                assert!(o.page != s.page || o.u + o.w <= s.u || s.u + s.w <= o.u || o.v + o.h <= s.v || s.v + s.h <= o.v);
            }
            slots.push(s);
        }
        while a.pages() < MAX_PAGES { a.alloc(512, 512, 0, 0, 1).unwrap(); }
        while a.alloc(512, 512, 0, 0, 1).is_some() {}
        let s = a.alloc(512, 512, 0, 0, 2).unwrap();
        assert!(a.valid(&s) && slots.iter().any(|o| !a.valid(o)));
    }
}
