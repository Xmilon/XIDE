//! The iPhone's sound on this computer: AAC-ELD (48 kHz, stereo, 480 samples a packet) through the system's FFmpeg to PulseAudio
//! or PipeWire. Both are loaded at run time: without one of them XIDE is only silent.

use crate::ffmpeg::Sound;
use std::{ffi::{c_char, c_int, c_void}, ptr::null, sync::mpsc::{Receiver, RecvTimeoutError, SyncSender, sync_channel}, time::Duration};

type Ptr = *mut c_void;

#[repr(C)]
struct Spec { format: c_int, rate: u32, channels: u8 }
#[repr(C)]
struct Buffer { most: u32, target: u32, before: u32, least: u32, fragment: u32 }

struct Speaker {
    stream: Ptr,
    write: unsafe extern "C" fn(Ptr, *const c_void, usize, *mut c_int) -> c_int,
    free: unsafe extern "C" fn(Ptr),
    _library: libloading::Library,
}

const RATE: u32 = 48000;
const SECOND: u32 = RATE * 2 * 4; // bytes

impl Speaker {
    fn new() -> Option<Self> {
        // SAFETY: PulseAudio's public functions, with the types of its headers.
        unsafe {
            let library = libloading::Library::new(if cfg!(windows) { "libpulse-simple-0.dll" } else { "libpulse-simple.so.0" }).ok()?;
            let open = *library.get::<unsafe extern "C" fn(*const c_char, *const c_char, c_int, *const c_char, *const c_char, *const Spec, *const c_void, *const Buffer, *mut c_int) -> Ptr>(b"pa_simple_new\0").ok()?;
            let write = *library.get(b"pa_simple_write\0").ok()?;
            let free = *library.get(b"pa_simple_free\0").ok()?;
            let spec = Spec { format: 5, rate: RATE, channels: 2 }; // PA_SAMPLE_FLOAT32LE
            let buffer = Buffer { most: SECOND / 5, target: SECOND / 16, before: SECOND / 32, least: u32::MAX, fragment: u32::MAX };
            let stream = open(null(), c"XIDE".as_ptr(), 1, null(), c"iPhone".as_ptr(), &spec, null(), &buffer, std::ptr::null_mut()); // 1: playback
            (!stream.is_null()).then_some(Self { stream, write, free, _library: library })
        }
    }

    fn play(&self, samples: &[f32]) -> bool {
        // SAFETY: the stream is open until drop, and the samples outlive the call.
        unsafe { (self.write)(self.stream, samples.as_ptr().cast(), size_of_val(samples), std::ptr::null_mut()) >= 0 }
    }
}

impl Drop for Speaker {
    // SAFETY: made by pa_simple_new, and freed once.
    fn drop(&mut self) { unsafe { (self.free)(self.stream) } }
}

/// Where the packets go. When the speakers are behind, new ones are dropped: late sound is worse than a gap.
pub fn start() -> SyncSender<Vec<u8>> {
    let (packets, received) = sync_channel(12);
    std::thread::spawn(move || run(received));
    packets
}

fn run(packets: Receiver<Vec<u8>>) {
    let Some(mut decoder) = Sound::new() else { return eprintln!("No sound: FFmpeg is missing.") };
    let mut speaker: Option<Speaker> = None;
    loop {
        match packets.recv_timeout(Duration::from_secs(2)) {
            Ok(packet) => {
                let Some(samples) = decoder.decode(&packet) else { continue };
                if speaker.is_none() {
                    speaker = Speaker::new();
                    if speaker.is_none() { return eprintln!("No sound: PulseAudio or PipeWire is missing."); }
                }
                if !speaker.as_ref().unwrap().play(&samples) { speaker = None; }
            }
            Err(RecvTimeoutError::Timeout) => speaker = None, // nobody watches: leave the sound system alone
            Err(RecvTimeoutError::Disconnected) => return,
        }
    }
}
