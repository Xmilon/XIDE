//! Draws XIDE's interface on the GPU. The host (OVRender's GPUCompositor.swift)
//! loads this library at run time and passes each frame's display list as
//! 64-bit words; scene.rs turns them into quads, draw.rs draws the quads with
//! Vulkan and window.rs shows the picture. The device, its pipelines and all
//! masks and images are shared by the windows of the process.

mod atlas;
mod cache;
mod draw;
mod gpu;
mod scene;
mod shape;
#[cfg_attr(windows, path = "no_wayland.rs")]
mod wayland;
mod window;

use std::ffi::{c_char, c_void, CStr};

use draw::{caught, slice, Host, Put};
use window::Window;

pub struct Handle { window: Window, name: std::ffi::CString }

/// Runs f; an error or panic becomes -1 and a message.
unsafe fn guarded(err: *mut c_char, len: usize, f: impl FnOnce() -> Result<i32, String>) -> i32 {
    caught(f).unwrap_or_else(|text| {
        if !err.is_null() && len > 0 {
            let n = text.len().min(len - 1);
            err.cast::<u8>().copy_from_nonoverlapping(text.as_ptr(), n);
            *err.add(n) = 0;
        }
        -1
    })
}

/// The version of this interface.
#[no_mangle]
pub extern "C" fn xr_version() -> u32 { 2 }

/// Makes what all windows share, for a thread to call before the first window.
/// A window made meanwhile waits for it.
#[no_mangle]
pub unsafe extern "C" fn xr_warm_up() {
    let _ahead = gpu::AHEAD.read();
    guarded(std::ptr::null_mut(), 0, || gpu::Gpu::shared(&[]).map(|_| 0));
}

/// A renderer for a window (its instance extensions) or, without extensions,
/// for an offscreen picture. Null and a message when there is no usable device.
#[no_mangle]
pub unsafe extern "C" fn xr_create(extensions: *const *const c_char, count: usize, err: *mut c_char, err_len: usize) -> *mut Handle {
    let mut out = std::ptr::null_mut();
    guarded(err, err_len, || {
        let names: Vec<&CStr> = slice(extensions, count).iter().map(|p| CStr::from_ptr(*p)).collect();
        let window = Window::new(gpu::Gpu::shared(&names)?)?;
        let name = window.gpu.name.clone() + if window.gpu.is_cpu { " (CPU)" } else { "" };
        out = Box::into_raw(Box::new(Handle { window, name: std::ffi::CString::new(name).unwrap_or_default() }));
        Ok(0)
    });
    out
}

#[no_mangle]
pub unsafe extern "C" fn xr_destroy(h: *mut Handle) {
    guarded(std::ptr::null_mut(), 0, || { drop(Box::from_raw(h)); Ok(0) });
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_name(h: *const Handle) -> *const c_char { (*h).name.as_ptr() }

/// The VkInstance to make the window's surface with.
#[no_mangle]
pub unsafe extern "C" fn xr_instance(h: *const Handle) -> *mut c_void {
    use ash::vk::Handle;
    (&(*h)).window.gpu.instance.handle().as_raw() as *mut _
}

/// Takes over a VkSurfaceKHR. On Wayland also the window's wl_display and
/// wl_surface (else null), which stay the host's and outlive the renderer.
#[no_mangle]
pub unsafe extern "C" fn xr_attach(h: *mut Handle, surface: u64, display: *mut c_void, wl_surface: *mut c_void, err: *mut c_char, err_len: usize) -> i32 {
    guarded(err, err_len, || (*h).window.attach(surface, [display, wl_surface]).map(|_| 0))
}

/// The window's size may have changed.
#[no_mangle]
pub unsafe extern "C" fn xr_resized(h: *mut Handle) { (*h).window.resized() }

/// An image no longer exists.
#[no_mangle]
pub unsafe extern "C" fn xr_drop_image(h: *mut Handle, serial: u64) { gpu::lock(&(&(*h)).window.gpu.gone).push(serial) }

/// Draws and shows a frame. The functions (see Host) are called with context
/// before it returns. 0: the picture was up to date; 1: drawn; 2: the window
/// is not shown now, try again later; -1: failed, the renderer is of no more
/// use (a new one may be).
#[no_mangle]
pub unsafe extern "C" fn xr_render(h: *mut Handle, words: *const u64, count: usize, width: i32, height: i32, scale: f64, background: *const f32,
                                   context: *mut c_void, outline: unsafe extern "C" fn(*mut c_void, u32, u32, Put, *mut c_void),
                                   image: unsafe extern "C" fn(*mut c_void, u64, Put, *mut c_void),
                                   sheet: unsafe extern "C" fn(*mut c_void, *const u64, usize, i32, i32, Put, *mut c_void),
                                   err: *mut c_char, err_len: usize) -> i32 {
    guarded(err, err_len, || {
        let b = slice(background, 4);
        let host = Host { context, outline, image, sheet };
        (*h).window.render(slice(words, count), width.max(1), height.max(1), scale, [b[0], b[1], b[2], b[3]], &host).map(|s| s as i32)
    })
}

/// The size of the pictures being drawn.
#[no_mangle]
pub unsafe extern "C" fn xr_size(h: *const Handle, width: *mut i32, height: *mut i32) { (*width, *height) = (*h).window.size }

/// The last frame's pixels (premultiplied RGBA), drawn again: the functions
/// are those of xr_render.
#[no_mangle]
pub unsafe extern "C" fn xr_readback(h: *mut Handle, rgba: *mut u8, len: usize,
                                     context: *mut c_void, outline: unsafe extern "C" fn(*mut c_void, u32, u32, Put, *mut c_void),
                                     image: unsafe extern "C" fn(*mut c_void, u64, Put, *mut c_void),
                                     sheet: unsafe extern "C" fn(*mut c_void, *const u64, usize, i32, i32, Put, *mut c_void),
                                     err: *mut c_char, err_len: usize) -> i32 {
    guarded(err, err_len, || (*h).window.readback(std::slice::from_raw_parts_mut(rgba, len), &Host { context, outline, image, sheet }).map(|_| 0))
}
