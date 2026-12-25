//! Puts H.264 frames back together from the RTP packets of the iPhone's screen stream (RFC 6184), without decoding them.

/// What comes out: the decoder setup (an avcC record), or one whole picture as length-prefixed NAL units (AVCC).
pub enum Out { Config(Vec<u8>), Frame { key: bool, data: Vec<u8> } }

#[derive(Default)]
pub struct Depacketizer { next: Option<u16>, data: Vec<u8>, key: bool, broken: bool, waiting_for_key: bool }

impl Depacketizer {
    /// The stream comes through a USB tunnel, so packets arrive in order. After a lost one everything waits for
    /// the next key frame instead of showing a smeared picture; `waiting` says when to ask the iPhone for one.
    pub fn push(&mut self, packet: &[u8]) -> Option<Out> {
        if idevice::core_device::is_rtcp(packet) { return None; }
        let rtp = idevice::core_device::RtpPacket::parse(packet)?;
        if self.next.is_some_and(|n| n != rtp.sequence_number) { self.broken = true; }
        self.next = Some(rtp.sequence_number.wrapping_add(1));
        let p = rtp.payload;
        match p.first()? {
            // Not H.264 but Apple's own: a format description that holds the avcC record, sent before key frames.
            0x92 => return avcc(p).map(Out::Config),
            b => match b & 0x1f {
                1..=23 => self.nal(p),
                24 => { // several small NAL units in one packet
                    let mut at = 1;
                    while at + 2 <= p.len() {
                        let size = u16::from_be_bytes([p[at], p[at + 1]]) as usize;
                        let Some(nal) = p.get(at + 2..at + 2 + size) else { break };
                        self.nal(nal);
                        at += 2 + size;
                    }
                }
                28 if p.len() > 2 => { // one NAL unit in several packets
                    if p[1] & 0x80 != 0 { self.nal(&[p[0] & 0xe0 | p[1] & 0x1f]); }
                    self.data.extend_from_slice(&p[2..]);
                    if p[1] & 0x40 != 0 { self.close(); }
                }
                _ => {}
            },
        }
        if !rtp.marker { return None; }
        let (key, data) = (std::mem::take(&mut self.key), std::mem::take(&mut self.data));
        // Also a key frame with a part missing: shown, it would smear everything after it.
        if std::mem::take(&mut self.broken) { self.waiting_for_key = true; return None; }
        if self.waiting_for_key && !key { return None; }
        self.waiting_for_key = false;
        Some(Out::Frame { key, data })
    }

    pub fn waiting(&self) -> bool { self.waiting_for_key }

    /// Starts a NAL unit; its length is filled in by close.
    fn nal(&mut self, start: &[u8]) {
        if start[0] & 0x1f == 5 { self.key = true; }
        self.data.extend_from_slice(&[0; 4]);
        self.data.extend_from_slice(start);
        if start.len() > 1 { self.close(); }
    }

    fn close(&mut self) {
        // The length goes before the last NAL unit: walk the ones before it.
        let mut at = 0;
        loop {
            let size = u32::from_be_bytes(self.data[at..at + 4].try_into().unwrap()) as usize;
            if size == 0 { break; }
            at += 4 + size;
        }
        let size = (self.data.len() - at - 4) as u32;
        self.data[at..at + 4].copy_from_slice(&size.to_be_bytes());
    }
}

/// Only the SPS and PPS part of the record: Apple adds bytes after it that browsers may refuse.
fn avcc(p: &[u8]) -> Option<Vec<u8>> {
    let record = &p[p.windows(4).position(|w| w == b"avcC")? + 4..];
    let mut end = 6;
    for count_at in [5, 0] {
        let count = if count_at == 5 { record.get(5)? & 0x1f } else { end += 1; *record.get(end - 1)? };
        for _ in 0..count { end += 2 + u16::from_be_bytes(record.get(end..end + 2)?.try_into().ok()?) as usize; }
    }
    record.get(..end).map(<[u8]>::to_vec)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rtp(seq: u16, marker: bool, payload: &[u8]) -> Vec<u8> {
        let mut p = vec![0x80, if marker { 0x80 | 123 } else { 123 }, (seq >> 8) as u8, seq as u8, 0, 0, 0, 0, 0, 0, 0, 1];
        p.extend_from_slice(payload);
        p
    }

    #[test]
    fn frames_come_out_whole() {
        let mut d = Depacketizer::default();
        // Apple's description: SPS 27 64, PPS 28, then extra bytes to drop.
        let description = [&[0x92, 0, 0, 0, 0x10][..], b"avcC", &[1, 0x64, 0, 0x33, 0xff, 0xe1, 0, 2, 0x27, 0x64, 1, 0, 1, 0x28, 2, 0, 0, 0]].concat();
        assert!(matches!(d.push(&rtp(1, false, &description)), Some(Out::Config(c)) if c == [1, 0x64, 0, 0x33, 0xff, 0xe1, 0, 2, 0x27, 0x64, 1, 0, 1, 0x28]));
        assert!(d.push(&rtp(2, false, &[0x3c, 0x85, 1, 2])).is_none()); // key frame in three pieces
        assert!(d.push(&rtp(3, false, &[0x3c, 0x05, 3])).is_none());
        assert!(matches!(d.push(&rtp(4, true, &[0x3c, 0x45, 4])), Some(Out::Frame { key: true, data }) if data == [0, 0, 0, 5, 0x25, 1, 2, 3, 4]));
        assert!(matches!(d.push(&rtp(5, true, &[0x21, 9])), Some(Out::Frame { key: false, data }) if data == [0, 0, 0, 2, 0x21, 9]));
        // A lost packet: nothing until the next key frame.
        assert!(d.push(&rtp(7, true, &[0x21, 9])).is_none() && d.waiting());
        assert!(matches!(d.push(&rtp(8, true, &[0x25, 7]))  , Some(Out::Frame { key: true, .. })));
        assert!(!d.waiting());
        // A key frame that lost its middle is no key frame.
        assert!(d.push(&rtp(9, false, &[0x3c, 0x85, 1])).is_none());
        assert!(d.push(&rtp(11, true, &[0x3c, 0x45, 3])).is_none() && d.waiting());
    }
}
