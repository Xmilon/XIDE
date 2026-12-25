//! Frame callbacks: the compositor says when it has used a window's last frame
//! and is ready for another. It says nothing while the window is hidden.
//!
//! The window presents only after that. Presenting earlier is not an option
//! with NVIDIA's driver: a FIFO present then blocks until the window is shown
//! again, with the surface half set up, and any commit the toolkit makes
//! meanwhile (it closes or resizes the window) is a protocol error that ends
//! the application's connection.

use std::cell::{Cell, RefCell};
use std::ffi::{c_char, c_int, c_short, c_ulong, c_void};
use std::time::{Duration, Instant};

type Ptr = *mut c_void;
type Done = unsafe extern "C" fn(*const State, Ptr, u32);

#[repr(C)]
struct PollFd { fd: c_int, events: c_short, revents: c_short }
const POLLIN: c_short = 1;
extern "C" { fn poll(fds: *mut PollFd, count: c_ulong, milliseconds: c_int) -> c_int; }

/// What the callback's listener sees.
struct State { ready: Cell<bool>, asked: Cell<Instant>, open: RefCell<Vec<Ptr>>, destroy: unsafe extern "C" fn(Ptr) }

pub struct FrameClock {
    state: Box<State>,
    display: Ptr,
    /// The window's wl_surface on our own event queue.
    surface: Ptr,
    queue: Ptr,
    listener: Box<[Done; 1]>,
    callback_interface: *const c_void,
    marshal: unsafe extern "C" fn(Ptr, u32, *const c_void, u32, u32, ...) -> Ptr,
    version: unsafe extern "C" fn(Ptr) -> u32,
    listen: unsafe extern "C" fn(Ptr, *const Done, *const State) -> c_int,
    dispatch: unsafe extern "C" fn(Ptr, Ptr) -> c_int,
    prepare_read: unsafe extern "C" fn(Ptr, Ptr) -> c_int,
    cancel_read: unsafe extern "C" fn(Ptr),
    read: unsafe extern "C" fn(Ptr) -> c_int,
    flush: unsafe extern "C" fn(Ptr) -> c_int,
    fd: unsafe extern "C" fn(Ptr) -> c_int,
    destroy_wrapper: unsafe extern "C" fn(Ptr),
    destroy_queue: unsafe extern "C" fn(Ptr),
    _library: libloading::Library,
}

unsafe extern "C" fn done(state: *const State, callback: Ptr, _time: u32) {
    let state = &*state;
    state.ready.set(true);
    state.open.borrow_mut().retain(|c| *c != callback);
    (state.destroy)(callback);
}

const SURFACE_FRAME: u32 = 3;

impl FrameClock {
    pub unsafe fn new(display: Ptr, surface: Ptr) -> Option<FrameClock> {
        let l = libloading::Library::new("libwayland-client.so.0").ok()?;
        unsafe fn f<T: Copy>(l: &libloading::Library, name: &str) -> Option<T> { l.get::<T>(name.as_bytes()).ok().map(|s| *s) }
        let destroy = f(&l, "wl_proxy_destroy")?;
        let create_queue: unsafe extern "C" fn(Ptr) -> Ptr = f(&l, "wl_display_create_queue")?;
        let wrap: unsafe extern "C" fn(Ptr) -> Ptr = f(&l, "wl_proxy_create_wrapper")?;
        let set_queue: unsafe extern "C" fn(Ptr, Ptr) = f(&l, "wl_proxy_set_queue")?;
        let mut clock = FrameClock {
            state: Box::new(State { ready: Cell::new(true), asked: Cell::new(Instant::now()), open: RefCell::default(), destroy }),
            display, surface: std::ptr::null_mut(), queue: std::ptr::null_mut(), listener: Box::new([done]),
            callback_interface: l.get::<*const c_char>(b"wl_callback_interface").ok()?.into_raw().into_raw(),
            marshal: f(&l, "wl_proxy_marshal_flags")?, version: f(&l, "wl_proxy_get_version")?, listen: f(&l, "wl_proxy_add_listener")?,
            dispatch: f(&l, "wl_display_dispatch_queue_pending")?, prepare_read: f(&l, "wl_display_prepare_read_queue")?,
            cancel_read: f(&l, "wl_display_cancel_read")?, read: f(&l, "wl_display_read_events")?, flush: f(&l, "wl_display_flush")?,
            fd: f(&l, "wl_display_get_fd")?, destroy_wrapper: f(&l, "wl_proxy_wrapper_destroy")?, destroy_queue: f(&l, "wl_event_queue_destroy")?, _library: l,
        };
        clock.surface = wrap(surface);
        clock.queue = create_queue(display);
        if clock.surface.is_null() || clock.queue.is_null() { return None }
        set_queue(clock.surface, clock.queue);
        Some(clock)
    }

    /// Asks for the callback of the frame that is presented next.
    pub fn ask(&self) {
        unsafe {
            let c = (self.marshal)(self.surface, SURFACE_FRAME, self.callback_interface, (self.version)(self.surface), 0, std::ptr::null::<c_void>());
            if c.is_null() { return }
            (self.listen)(c, self.listener.as_ptr(), &*self.state);
            self.state.open.borrow_mut().push(c);
        }
        self.state.asked.set(Instant::now());
        self.state.ready.set(false);
    }

    /// The next frame need not wait: the last one was not shown, or the
    /// window has changed.
    pub fn skip(&self) { self.state.ready.set(true) }

    /// Whether the last frame's callback is still due.
    pub fn waiting(&self) -> bool { !self.state.ready.get() }

    /// Whether the window can take a frame, waiting at most this long.
    pub fn ready(&self, patience: Duration) -> bool {
        let end = Instant::now() + patience;
        loop {
            unsafe { (self.dispatch)(self.display, self.queue) };
            // Once a second a hidden window gets a frame anyway, in case its
            // callback was lost (the toolkit unmapped the surface).
            if self.state.ready.get() || self.state.asked.get().elapsed() > Duration::from_secs(1) { return true }
            let left = end.saturating_duration_since(Instant::now());
            if left.is_zero() { return false }
            // Not wl_display_dispatch_queue_timeout: libwayland has it only since 1.23.
            unsafe {
                if (self.prepare_read)(self.display, self.queue) != 0 { continue }
                (self.flush)(self.display);
                let mut fd = PollFd { fd: (self.fd)(self.display), events: POLLIN, revents: 0 };
                if poll(&mut fd, 1, left.as_millis().max(1) as c_int) <= 0 { (self.cancel_read)(self.display) }
                // The connection is broken: the toolkit reports that.
                else if (self.read)(self.display) < 0 { return false }
            }
        }
    }
}

impl Drop for FrameClock {
    fn drop(&mut self) {
        unsafe {
            for c in self.state.open.borrow_mut().drain(..) { (self.state.destroy)(c) }
            if !self.surface.is_null() { (self.destroy_wrapper)(self.surface) }
            if !self.queue.is_null() { (self.destroy_queue)(self.queue) }
        }
    }
}
