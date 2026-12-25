//! `decode`: H.264 on standard input, RGBA pictures at the panel's size on standard output. A process of its own, so that
//! a damaged stream cannot take XIDE or the connection to the iPhone down.

use openh264::{OpenH264API, decoder::{Decoder, DecoderConfig, Flush}, formats::YUVSource};
use std::io::{self, Read, Write};

/// XIDE ends each picture with this access unit delimiter.
const END: [u8; 6] = [0, 0, 0, 1, 0x09, 0xf0];
const ONE: u32 = 1 << 12;

/// OpenH264 keeps each picture of a High profile stream until the next one, in case their order changes. The iPhone sends them
/// in order. Named Scalable Baseline, whose setup is written the same way, they come out at once.
fn without_delay(data: &mut [u8]) {
    // Only what is before the picture itself, which can be large.
    let picture = data.windows(4).position(|w| w[..3] == [0, 0, 1] && matches!(w[3] & 0x1f, 1..=5)).unwrap_or(data.len());
    let mut from = 0;
    while let Some(at) = data[from..picture].windows(5).position(|w| w[..3] == [0, 0, 1] && w[3] & 0x1f == 7 && w[4] == 100) {
        data[from + at + 4] = 83;
        from += at + 5;
    }
}

/// For each output place: where its source starts, and how much each source sample from there counts (ONE in total).
fn shares(from: usize, to: usize) -> Vec<(usize, Vec<u32>)> {
    let step = from as f64 / to as f64;
    (0..to).map(|i| {
        let (a, b) = (i as f64 * step, ((i + 1) as f64 * step).min(from as f64));
        let first = a as usize;
        // Rounded sums, so that the shares always add up exactly.
        let upto = |x: f64| ((x.clamp(a, b) - a) / (b - a) * f64::from(ONE)).round() as u32;
        let last = (b.ceil() as usize).clamp(first + 1, from);
        (first, (first..last).map(|s| upto((s + 1) as f64) - upto(s as f64)).collect())
    }).collect()
}

/// Shrinks one plane by averaging the area under each output sample.
struct Scaler {
    rows: Vec<(usize, Vec<u32>)>,
    /// The k-th source sample of every output column and its weight; columns with fewer samples have weight 0.
    taps: Vec<(Vec<u32>, Vec<u32>)>,
    width: usize, sums: Vec<u32>, line: Vec<u32>, out: Vec<u8>,
}

impl Scaler {
    fn new(from: (usize, usize), to: (usize, usize)) -> Self {
        let columns = shares(from.0, to.0);
        let most = columns.iter().map(|(_, w)| w.len()).max().unwrap_or(1);
        let taps = (0..most).map(|k| columns.iter().map(|(first, w)| (first + k.min(w.len() - 1), w.get(k).copied().unwrap_or(0))).map(|(at, w)| (at as u32, w)).unzip()).collect();
        Self { rows: shares(from.1, to.1), taps, width: from.0, sums: vec![0; from.0], line: vec![0; to.0], out: vec![0; to.0 * to.1] }
    }

    #[inline(always)]
    fn scale(&mut self, plane: &[u8], stride: usize) {
        for ((top, weights), out) in self.rows.iter().zip(self.out.chunks_exact_mut(self.line.len())) {
            self.sums.fill(0);
            for (row, weight) in weights.iter().enumerate() {
                let line = &plane[(top + row) * stride..][..self.width];
                for (sum, v) in self.sums.iter_mut().zip(line) { *sum += u32::from(*v) * weight; }
            }
            self.line.fill(1 << 23);
            for (places, weights) in &self.taps {
                for ((sum, at), weight) in self.line.iter_mut().zip(places).zip(weights) { *sum += self.sums[*at as usize] * weight; }
            }
            for (out, sum) in out.iter_mut().zip(&self.line) { *out = (sum >> 24) as u8; }
        }
    }
}

/// BT.601 with the full range: the iPhone names no matrix, and this is what FFmpeg takes then.
#[inline(always)]
fn rgba(y: &[u8], u: &[u8], v: &[u8], out: &mut [u8]) {
    for (((y, u), v), out) in y.iter().zip(u).zip(v).zip(out.chunks_exact_mut(4)) {
        let (y, u, v) = ((i32::from(*y) << 16) + 32768, i32::from(*u) - 128, i32::from(*v) - 128);
        let part = |x: i32| (x >> 16).clamp(0, 255) as u8;
        out.copy_from_slice(&[part(y + 91881 * v), part(y - 22554 * u - 46802 * v), part(y + 116130 * u), 255]);
    }
}

struct Painter { luma: Scaler, blue: Scaler, red: Scaler, picture: Vec<u8> }

impl Painter {
    #[inline(always)]
    fn paint_any(&mut self, planes: [&[u8]; 3], strides: (usize, usize, usize)) {
        self.luma.scale(planes[0], strides.0);
        self.blue.scale(planes[1], strides.1);
        self.red.scale(planes[2], strides.2);
        rgba(&self.luma.out, &self.blue.out, &self.red.out, &mut self.picture);
    }

    /// The same code, built for processors since 2013, which take half the time for it.
    #[cfg(target_arch = "x86_64")]
    #[target_feature(enable = "avx2")]
    fn paint_avx2(&mut self, planes: [&[u8]; 3], strides: (usize, usize, usize)) { self.paint_any(planes, strides) }

    fn paint(&mut self, planes: [&[u8]; 3], strides: (usize, usize, usize)) {
        #[cfg(target_arch = "x86_64")]
        // SAFETY: only called on a processor that has AVX2.
        if is_x86_feature_detected!("avx2") { return unsafe { self.paint_avx2(planes, strides) }; }
        self.paint_any(planes, strides)
    }
}

/// `screen` is the part of the video that is the screen, from its top left corner.
pub fn run(screen: (usize, usize), size: (usize, usize)) -> Result<(), Box<dyn std::error::Error>> {
    if [screen.0, screen.1, size.0, size.1].iter().any(|n| !(2..=8192).contains(n)) { return Err("a size is not between 2 and 8192".into()); }
    let mut fast = if std::env::var_os("XIDE_NO_FFMPEG").is_some() { None } else { crate::ffmpeg::Decoder::new() };
    // The crate's own flushing makes OpenH264 run out of buffers on the iPhone's video.
    let mut slow = Decoder::with_api_config(OpenH264API::from_source(), DecoderConfig::new().flush_after_decode(Flush::NoFlush))?;
    let half = (screen.0.div_ceil(2), screen.1.div_ceil(2));
    let mut painter = Painter { luma: Scaler::new(screen, size), blue: Scaler::new(half, size), red: Scaler::new(half, size), picture: vec![0; size.0 * size.1 * 4] };
    let mut shown = Vec::new();
    let (mut input, mut output) = (io::stdin().lock(), io::stdout().lock());
    let (mut data, mut buffer) = (Vec::new(), vec![0; 1 << 18]);
    loop {
        let n = input.read(&mut buffer)?;
        if n == 0 { return Ok(()); }
        let mut from = data.len().saturating_sub(END.len() - 1);
        data.extend_from_slice(&buffer[..n]);
        while let Some(at) = data[from..].windows(END.len()).position(|w| w == END) {
            let end = from + at;
            // Behind: every picture must be decoded, but only the newest is shown.
            let is_newest = !data[end + END.len()..].windows(END.len()).any(|w| w == END);
            // After a damaged picture all others would be smeared until the next key frame. So this ends: XIDE then starts
            // another decoder, and the new connection asks the iPhone for a key frame.
            let slow_frame;
            let picture = if let Some(fast) = &mut fast { fast.decode(&data[..end])? } else {
                without_delay(&mut data[..end]);
                slow_frame = slow.decode(&data[..end])?;
                slow_frame.as_ref().map(|f| crate::ffmpeg::Picture { planes: [f.y(), f.u(), f.v()], strides: f.strides(), size: f.dimensions() })
            };
            if let Some(p) = picture && p.size.0 >= screen.0 && p.size.1 >= screen.1 && is_newest {
                painter.paint(p.planes, p.strides);
                // The iPhone also sends a still screen over 40 times a second: XIDE need not draw it again.
                if painter.picture != shown {
                    output.write_all(&painter.picture)?;
                    output.flush()?;
                    shown.clone_from(&painter.picture);
                }
            }
            data.drain(..end + END.len());
            from = 0;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shares_cover_everything_once() {
        for (from, to) in [(1296, 601), (648, 601), (7, 7), (5, 9), (2800, 1301)] {
            let all = shares(from, to);
            assert!(all.iter().all(|(first, w)| w.iter().sum::<u32>() == ONE && first + w.len() <= from), "{from} {to}");
        }
    }

    #[test]
    fn only_the_setup_is_renamed() {
        let mut data = [0, 0, 0, 1, 0x27, 100, 0, 51, 0, 0, 0, 1, 0x28, 100, 0, 0, 0, 1, 0x25, 100, 0, 0, 1, 0x27, 100];
        let mut expected = data;
        expected[5] = 83;
        without_delay(&mut data);
        assert_eq!(data, expected);
    }

    #[test]
    fn colors_and_sizes() {
        let mut s = Scaler::new((4, 2), (2, 1));
        s.scale(&[0, 100, 200, 200, 9, 100, 200, 200, 200, 9], 5);
        assert_eq!(s.out, [100, 200]);
        let mut out = [0; 12];
        rgba(&[0, 255, 76], &[128, 128, 85], &[128, 128, 255], &mut out);
        assert_eq!(out[..8], [0, 0, 0, 255, 255, 255, 255, 255]);
        assert!(out[8] > 250 && out[9] < 5 && out[10] < 5, "{out:?}"); // red
    }
}
