//! H.264, and the iPhone's sound, with the system's FFmpeg, when it has one: twice as fast as OpenH264. It is loaded at run time, so XIDE needs none
//! to start. Only what has had the same place in memory since FFmpeg 4 is read from its structures.

use std::ffi::{c_char, c_int, c_void};

type Ptr = *mut c_void;
type Res<T> = Result<T, Box<dyn std::error::Error>>;

#[repr(C)]
struct Packet { buf: Ptr, pts: i64, dts: i64, data: *const u8, size: c_int }
#[repr(C)]
struct Frame { data: [*const u8; 8], strides: [c_int; 8], extended: Ptr, width: c_int, height: c_int, samples: c_int, format: c_int }

pub struct Picture<'a> { pub planes: [&'a [u8]; 3], pub strides: (usize, usize, usize), pub size: (usize, usize) }

pub struct Decoder {
    context: Ptr, packet: *mut Packet, frame: *mut Frame, padded: Vec<u8>,
    send: unsafe extern "C" fn(Ptr, *const Packet) -> c_int,
    receive: unsafe extern "C" fn(Ptr, *mut Frame) -> c_int,
    _library: Libraries,
}

/// libavcodec. On Linux the av_... functions of libavutil are found through it, because it needs them; Windows looks only in the library it is asked about.
struct Libraries { codec: libloading::Library, #[cfg(windows)] util: libloading::Library }

impl Libraries {
    /// Version 58 is FFmpeg 4. libavutil's version is 2 less.
    unsafe fn open() -> Option<Self> {
        // SAFETY: loading FFmpeg runs only its own set-up.
        (58..=63).rev().find_map(|v| unsafe {
            #[cfg(not(windows))]
            return Some(Self { codec: libloading::Library::new(format!("libavcodec.so.{v}")).ok()? });
            #[cfg(windows)]
            return Some(Self { codec: libloading::Library::new(format!("avcodec-{v}.dll")).ok()?, util: libloading::Library::new(format!("avutil-{}.dll", v - 2)).ok()? });
        })
    }

    /// SAFETY: T is the function's type.
    unsafe fn get<T: Copy>(&self, name: &[u8]) -> Option<T> {
        let found = unsafe { self.codec.get::<T>(name) };
        #[cfg(windows)]
        let found = found.or_else(|_| unsafe { self.util.get::<T>(name) });
        found.ok().map(|f| *f)
    }
}

const H264: c_int = 27;
const PADDING: usize = 64;

impl Decoder {
    pub fn new() -> Option<Self> {
        // SAFETY: FFmpeg's public functions, with the types of its headers. The context lives until the process ends.
        unsafe {
            let library = Libraries::open()?;
            macro_rules! get { ($name:literal, $t:ty) => { library.get::<$t>($name)? } }
            get!(b"av_log_set_level\0", unsafe extern "C" fn(c_int))(-8);
            let codec = get!(b"avcodec_find_decoder\0", unsafe extern "C" fn(c_int) -> Ptr)(H264);
            if codec.is_null() { return None; }
            let context = get!(b"avcodec_alloc_context3\0", unsafe extern "C" fn(Ptr) -> Ptr)(codec);
            let set = get!(b"av_opt_set\0", unsafe extern "C" fn(Ptr, *const c_char, *const c_char, c_int) -> c_int);
            // Threads would each keep a picture back. A damaged picture is an error, not a guess.
            for (name, value) in [(c"threads", c"1"), (c"flags", c"low_delay"), (c"err_detect", c"explode")] {
                if context.is_null() || set(context, name.as_ptr(), value.as_ptr(), 0) < 0 { return None; }
            }
            if get!(b"avcodec_open2\0", unsafe extern "C" fn(Ptr, Ptr, Ptr) -> c_int)(context, codec, std::ptr::null_mut()) < 0 { return None; }
            let packet = get!(b"av_packet_alloc\0", unsafe extern "C" fn() -> *mut Packet)();
            let frame = get!(b"av_frame_alloc\0", unsafe extern "C" fn() -> *mut Frame)();
            if packet.is_null() || frame.is_null() { return None; }
            let send = get!(b"avcodec_send_packet\0", unsafe extern "C" fn(Ptr, *const Packet) -> c_int);
            let receive = get!(b"avcodec_receive_frame\0", unsafe extern "C" fn(Ptr, *mut Frame) -> c_int);
            Some(Self { context, packet, frame, padded: Vec::new(), send, receive, _library: library })
        }
    }

    /// One whole picture in; it comes out at once.
    pub fn decode(&mut self, data: &[u8]) -> Res<Option<Picture<'_>>> {
        self.padded.clear();
        self.padded.extend_from_slice(data);
        self.padded.resize(data.len() + PADDING, 0);
        // SAFETY: the packet's data outlives the call (FFmpeg copies it); a frame's planes stay until the next receive.
        unsafe {
            (*self.packet).data = self.padded.as_ptr();
            (*self.packet).size = data.len() as c_int;
            if (self.send)(self.context, self.packet) < 0 { return Err("a damaged picture".into()); }
            match (self.receive)(self.context, self.frame) {
                0 => {}
                n if n == -11 => return Ok(None), // EAGAIN: it needs more
                _ => return Err("a damaged picture".into()),
            }
            let f = &*self.frame;
            // YUV420P, and the same with the full range.
            if ![0, 12].contains(&f.format) || f.width < 1 || f.height < 1 || f.strides[..3].iter().any(|s| *s < 1) { return Err("an unknown picture format".into()); }
            let size = (f.width as usize, f.height as usize);
            let half = size.1.div_ceil(2);
            let plane = |i: usize, rows: usize| std::slice::from_raw_parts(f.data[i], f.strides[i] as usize * (rows - 1) + if i == 0 { size.0 } else { size.0.div_ceil(2) });
            Ok(Some(Picture { planes: [plane(0, size.1), plane(1, half), plane(2, half)], strides: (f.strides[0] as usize, f.strides[1] as usize, f.strides[2] as usize), size }))
        }
    }
}

/// The start of AVCodecParameters, the same since FFmpeg 4.
#[repr(C)]
struct Parameters { kind: c_int, codec: c_int, tag: u32, setup: *const u8, setup_size: c_int }

const AAC: c_int = 0x15002;
/// AudioSpecificConfig (ISO 14496-3): AAC-ELD, 48 kHz, 2 channels, 480 samples a packet, no SBR.
static ELD: [u8; 4 + PADDING] = { let mut b = [0; 4 + PADDING]; b[0] = 0xf8; b[1] = 0xe6; b[2] = 0x50; b };

pub struct Sound {
    context: Ptr, packet: *mut Packet, frame: *mut Frame, padded: Vec<u8>,
    send: unsafe extern "C" fn(Ptr, *const Packet) -> c_int,
    receive: unsafe extern "C" fn(Ptr, *mut Frame) -> c_int,
    _library: Libraries,
}

impl Sound {
    pub fn new() -> Option<Self> {
        // SAFETY: as in Decoder::new. The parameters are never freed, because their setup is ours, not FFmpeg's.
        unsafe {
            let library = Libraries::open()?;
            macro_rules! get { ($name:literal, $t:ty) => { library.get::<$t>($name)? } }
            get!(b"av_log_set_level\0", unsafe extern "C" fn(c_int))(-8);
            let codec = get!(b"avcodec_find_decoder\0", unsafe extern "C" fn(c_int) -> Ptr)(AAC);
            let parameters = get!(b"avcodec_parameters_alloc\0", unsafe extern "C" fn() -> *mut Parameters)();
            if codec.is_null() || parameters.is_null() { return None; }
            let context = get!(b"avcodec_alloc_context3\0", unsafe extern "C" fn(Ptr) -> Ptr)(codec);
            if context.is_null() { return None; }
            (*parameters).kind = 1; // AVMEDIA_TYPE_AUDIO
            (*parameters).codec = AAC;
            (*parameters).setup = ELD.as_ptr();
            (*parameters).setup_size = 4;
            if get!(b"avcodec_parameters_to_context\0", unsafe extern "C" fn(Ptr, *const Parameters) -> c_int)(context, parameters) < 0 { return None; }
            // Some versions reject their own output without these; the second is called "ac" before FFmpeg 5.1.
            let set = get!(b"av_opt_set\0", unsafe extern "C" fn(Ptr, *const c_char, *const c_char, c_int) -> c_int);
            set(context, c"ar".as_ptr(), c"48000".as_ptr(), 0);
            if set(context, c"ch_layout".as_ptr(), c"stereo".as_ptr(), 0) < 0 { set(context, c"ac".as_ptr(), c"2".as_ptr(), 0); }
            if get!(b"avcodec_open2\0", unsafe extern "C" fn(Ptr, Ptr, Ptr) -> c_int)(context, codec, std::ptr::null_mut()) < 0 { return None; }
            let packet = get!(b"av_packet_alloc\0", unsafe extern "C" fn() -> *mut Packet)();
            let frame = get!(b"av_frame_alloc\0", unsafe extern "C" fn() -> *mut Frame)();
            if packet.is_null() || frame.is_null() { return None; }
            let send = get!(b"avcodec_send_packet\0", unsafe extern "C" fn(Ptr, *const Packet) -> c_int);
            let receive = get!(b"avcodec_receive_frame\0", unsafe extern "C" fn(Ptr, *mut Frame) -> c_int);
            Some(Self { context, packet, frame, padded: Vec::new(), send, receive, _library: library })
        }
    }

    /// One packet in, left and right samples in turn out; None for a damaged packet.
    pub fn decode(&mut self, data: &[u8]) -> Option<Vec<f32>> {
        self.padded.clear();
        self.padded.extend_from_slice(data);
        self.padded.resize(data.len() + PADDING, 0);
        // SAFETY: as in Decoder::decode.
        unsafe {
            (*self.packet).data = self.padded.as_ptr();
            (*self.packet).size = data.len() as c_int;
            if (self.send)(self.context, self.packet) < 0 || (self.receive)(self.context, self.frame) != 0 { return None; }
            let f = &*self.frame;
            // Planar 32-bit floats, two channels.
            if f.format != 8 || f.samples < 1 || f.data[0].is_null() || f.data[1].is_null() { return None; }
            let side = |i: usize| std::slice::from_raw_parts(f.data[i].cast::<f32>(), f.samples as usize);
            Some(side(0).iter().zip(side(1)).flat_map(|(l, r)| [*l, *r]).collect())
        }
    }
}
