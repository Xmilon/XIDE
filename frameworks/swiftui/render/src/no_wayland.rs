//! Windows has no Wayland: a frame clock that never exists.

use std::ffi::c_void;
use std::time::Duration;

pub enum FrameClock {}

impl FrameClock {
    pub unsafe fn new(_display: *mut c_void, _surface: *mut c_void) -> Option<FrameClock> { None }
    pub fn ask(&self) { match *self {} }
    pub fn skip(&self) { match *self {} }
    pub fn waiting(&self) -> bool { match *self {} }
    pub fn ready(&self, _patience: Duration) -> bool { match *self {} }
}
