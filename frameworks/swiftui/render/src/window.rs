//! One window or offscreen picture: its surface, its swapchain and two frames
//! in flight. All else belongs to the device (Gpu, Drawing).

use ash::vk;
use std::ffi::c_void;
use std::sync::atomic::Ordering;
use std::sync::{mpsc, Arc, MutexGuard, TryLockError};
use std::time::{Duration, Instant};

use crate::draw::{caught, Drawing, Goal, Host, Picture, RGBA};
use crate::gpu::{range, vk_err, Gpu, Res, Texture};
use crate::wayland::FrameClock;

/// How long the first wait for a hidden window may take.
const PATIENCE: Duration = Duration::from_millis(100);
/// The same until the window shows again. Not zero: some drivers release
/// images only in the wait.
const AGAIN: Duration = Duration::from_millis(2);
/// The limit for the GPU itself.
const WAIT: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, PartialEq, Debug)]
#[repr(i32)]
pub enum Status { Unchanged = 0, Drawn = 1, NotShown = 2 }

struct Swapchain {
    handle: vk::SwapchainKHR,
    images: Vec<vk::Image>,
    views: Vec<vk::ImageView>,
    /// One per image: an image's last present may still wait for it when the
    /// next frame starts.
    rendered: Vec<vk::Semaphore>,
}

/// A frame in flight.
struct Slot {
    acquired: vk::Semaphore,
    submit: u64,
    /// Swapchains to destroy when the slot is used again.
    retired: Vec<Swapchain>,
}

struct Surface { api: ash::khr::surface::Instance, swap_api: ash::khr::swapchain::Device, handle: vk::SurfaceKHR, presenter: Presenter, clock: Option<FrameClock> }

/// Presents on a thread of its own: vkQueuePresentKHR has no time limit, and
/// with FIFO presentation the driver may block there until the window is shown
/// again. While it runs, the swapchain is the thread's; everything else first
/// waits, with a limit, for its result.
/// shortcut: a hidden window without a frame clock then holds up all windows,
/// matters only for drivers that know no other present mode than FIFO.
struct Presenter { jobs: mpsc::Sender<Present>, results: mpsc::Receiver<ash::prelude::VkResult<bool>>, busy: bool, thread: std::thread::JoinHandle<()> }
struct Present { chain: vk::SwapchainKHR, index: u32, rendered: vk::Semaphore }

impl Presenter {
    fn new(gpu: Arc<Gpu>, api: ash::khr::swapchain::Device) -> Res<Presenter> {
        let ((jobs, todo), (done, results)) = (mpsc::channel::<Present>(), mpsc::channel());
        let run = move || {
            for p in todo {
                let (wait, chains, indices) = ([p.rendered], [p.chain], [p.index]);
                let info = vk::PresentInfoKHR::default().wait_semaphores(&wait).swapchains(&chains).image_indices(&indices);
                if done.send(gpu.with_queue(|q| unsafe { api.queue_present(q, &info) })).is_err() { return }
            }
        };
        let thread = std::thread::Builder::new().name("xide-present".into()).spawn(run).map_err(|e| e.to_string())?;
        Ok(Presenter { jobs, results, busy: false, thread })
    }
}

/// The drawing state, waiting at most this long for another window's thread.
fn drawing_within(gpu: &Gpu, patience: Duration) -> Option<MutexGuard<'_, Drawing>> {
    let end = Instant::now() + patience;
    loop {
        match gpu.drawing.try_lock() {
            Ok(d) => return Some(d),
            Err(TryLockError::Poisoned(e)) => return Some(e.into_inner()),
            Err(TryLockError::WouldBlock) if Instant::now() >= end => return None,
            Err(TryLockError::WouldBlock) => std::thread::sleep(Duration::from_micros(200)),
        }
    }
}

pub struct Window {
    pub gpu: Arc<Gpu>,
    surface: Option<Surface>,
    swapchain: Option<Swapchain>,
    format: vk::Format,
    can_copy: bool,
    offscreen: Option<Texture>,
    pub size: (i32, i32),
    requested: (i32, i32),
    slots: [Slot; 2],
    slot: usize,
    image_index: Option<u32>,
    hidden: bool,
    outdated: bool,
    /// The settings of the last frame that was shown; none: draw in any case.
    last: Option<(f64, [f32; 4], (i32, i32))>,
    /// The last frame drawn.
    words: Vec<u64>,
    settings: (f64, [f32; 4]),
}

impl Window {
    pub fn new(gpu: Arc<Gpu>) -> Res<Window> {
        let slot = || {
            let acquired = unsafe { gpu.device.create_semaphore(&vk::SemaphoreCreateInfo::default(), None) }.map_err(vk_err("vkCreateSemaphore"))?;
            Ok::<_, String>(Slot { acquired, submit: 0, retired: Vec::new() })
        };
        let slots = [slot()?, slot()?];
        Ok(Window {
            gpu, surface: None, swapchain: None, format: RGBA, can_copy: true, offscreen: None, size: (0, 0), requested: (0, 0), slots, slot: 0,
            image_index: None, hidden: false, outdated: true, last: None, words: Vec::new(), settings: (0.0, [0.0; 4]),
        })
    }

    /// Takes over a surface; wayland: the window's wl_display and wl_surface, or nulls.
    pub fn attach(&mut self, surface: u64, wayland: [*mut c_void; 2]) -> Res<()> {
        use vk::Handle;
        let gpu = &self.gpu;
        let swap_api = ash::khr::swapchain::Device::new(&gpu.instance, &gpu.device);
        let s = Surface {
            api: ash::khr::surface::Instance::new(&gpu.entry, &gpu.instance),
            presenter: Presenter::new(gpu.clone(), swap_api.clone())?,
            clock: if wayland.contains(&std::ptr::null_mut()) { None } else { unsafe { FrameClock::new(wayland[0], wayland[1]) } },
            swap_api, handle: vk::SurfaceKHR::from_raw(surface),
        };
        let ok = unsafe { s.api.get_physical_device_surface_support(gpu.phys, gpu.family, s.handle) };
        self.surface = Some(s);
        if ok == Ok(true) { Ok(()) } else { Err("the device's queue cannot present to this surface".into()) }
    }

    fn clock(&self) -> Option<&FrameClock> { self.surface.as_ref()?.clock.as_ref() }

    fn last_submit(&self) -> u64 { self.slots[0].submit.max(self.slots[1].submit) }

    pub fn resized(&mut self) {
        if let Some(c) = self.clock() { c.skip() }
        self.outdated = true;
        self.last = None;
    }

    /// Waits for the last frame's present and takes its result. False: it
    /// still runs, because the window is hidden.
    fn settle(&mut self, patience: Duration) -> Res<bool> {
        let Some(p) = self.surface.as_mut().map(|s| &mut s.presenter).filter(|p| p.busy) else { return Ok(true) };
        let shown = match p.results.recv_timeout(patience) {
            Ok(r) => r,
            Err(mpsc::RecvTimeoutError::Timeout) => return Ok(false),
            Err(_) => return Err("the presenting thread ended".into()),
        };
        p.busy = false;
        match shown {
            Ok(true) => self.note_suboptimal(),
            Ok(false) => {}
            Err(vk::Result::ERROR_OUT_OF_DATE_KHR) => {
                self.outdated = true;
                if let Some(c) = self.clock() { c.skip() }
            }
            Err(r) => return Err(self.gpu.check("vkQueuePresentKHR", r)),
        }
        Ok(true)
    }

    /// Makes the target fit the wanted size. False: the window has no size now.
    fn make_target(&mut self) -> Res<bool> {
        let (w, h) = self.requested;
        let Some(s) = &self.surface else {
            if self.size != self.requested || self.offscreen.is_none() {
                let t = self.gpu.texture(None, w, h, 0, RGBA, vk::ImageUsageFlags::COLOR_ATTACHMENT | vk::ImageUsageFlags::TRANSFER_SRC)?;
                if let Some(old) = self.offscreen.replace(t) {
                    let last = self.last_submit();
                    if self.gpu.reached(last, WAIT)? { self.gpu.destroy_texture(None, old) }
                }
                self.size = self.requested;
            }
            self.outdated = false;
            return Ok(true);
        };
        let gpu = &self.gpu;
        let e = vk_err("creating the swapchain");
        unsafe {
            let caps = s.api.get_physical_device_surface_capabilities(gpu.phys, s.handle).map_err(|r| gpu.check("vkGetPhysicalDeviceSurfaceCapabilitiesKHR", r))?;
            let mut extent = caps.current_extent;
            if extent.width == u32::MAX { extent = vk::Extent2D { width: w as u32, height: h as u32 } }
            extent.width = extent.width.max(caps.min_image_extent.width).min(caps.max_image_extent.width);
            extent.height = extent.height.max(caps.min_image_extent.height).min(caps.max_image_extent.height);
            if extent.width == 0 || extent.height == 0 { return Ok(false) }
            // The colours are sRGB-encoded already, so they are stored as they are.
            let formats = s.api.get_physical_device_surface_formats(gpu.phys, s.handle).map_err(&e)?;
            let format = *formats.iter().find(|f| [vk::Format::B8G8R8A8_UNORM, RGBA].contains(&f.format) && f.color_space == vk::ColorSpaceKHR::SRGB_NONLINEAR)
                .or(formats.first()).ok_or("the surface has no formats")?;
            let mut count = caps.min_image_count + 1;
            if caps.max_image_count > 0 { count = count.min(caps.max_image_count) }
            let bits = caps.supported_composite_alpha.as_raw();
            let alpha = if caps.supported_composite_alpha.contains(vk::CompositeAlphaFlagsKHR::OPAQUE) { vk::CompositeAlphaFlagsKHR::OPAQUE }
                else { vk::CompositeAlphaFlagsKHR::from_raw(bits & bits.wrapping_neg()) };
            self.can_copy = caps.supported_usage_flags.contains(vk::ImageUsageFlags::TRANSFER_SRC);
            let modes = s.api.get_physical_device_surface_present_modes(gpu.phys, s.handle).map_err(&e)?;
            // The frame callbacks, or on X11 the host's timer, keep the pace: FIFO blocks for hidden windows,
            // and NVIDIA's driver corrupted memory when several X11 windows used it on one queue.
            let mode = [vk::PresentModeKHR::MAILBOX, vk::PresentModeKHR::IMMEDIATE].into_iter().find(|m| modes.contains(m)).unwrap_or(vk::PresentModeKHR::FIFO);
            let usage = if self.can_copy { vk::ImageUsageFlags::TRANSFER_SRC } else { vk::ImageUsageFlags::empty() };
            let info = vk::SwapchainCreateInfoKHR::default().surface(s.handle).min_image_count(count).image_format(format.format)
                .image_color_space(format.color_space).image_extent(extent).image_array_layers(1)
                .image_usage(vk::ImageUsageFlags::COLOR_ATTACHMENT | usage).pre_transform(caps.current_transform).composite_alpha(alpha)
                .present_mode(mode).clipped(true)
                .old_swapchain(self.swapchain.as_ref().map_or(vk::SwapchainKHR::null(), |s| s.handle));
            let handle = s.swap_api.create_swapchain(&info, None).map_err(|r| gpu.check("vkCreateSwapchainKHR", r))?;
            let mut new = Swapchain { handle, images: Vec::new(), views: Vec::new(), rendered: Vec::new() };
            // From here on the old swapchain is retired, whatever happens.
            let made = (|| {
                new.images = s.swap_api.get_swapchain_images(handle).map_err(&e)?;
                for image in &new.images {
                    let view = vk::ImageViewCreateInfo::default().image(*image).format(format.format).view_type(vk::ImageViewType::TYPE_2D).subresource_range(range());
                    new.views.push(gpu.device.create_image_view(&view, None).map_err(&e)?);
                    new.rendered.push(gpu.device.create_semaphore(&vk::SemaphoreCreateInfo::default(), None).map_err(&e)?);
                }
                Ok(())
            })();
            if let Some(old) = self.swapchain.replace(new) { self.slots[self.slot].retired.push(old) }
            made.map_err(|e: String| e)?;
            self.format = format.format;
            self.size = (extent.width as i32, extent.height as i32);
            self.outdated = false;
        }
        Ok(true)
    }

    fn destroy_swapchain(&self, c: Swapchain) {
        unsafe {
            for v in c.views { self.gpu.device.destroy_image_view(v, None) }
            for r in c.rendered { self.gpu.device.destroy_semaphore(r, None) }
            if let Some(s) = &self.surface { s.swap_api.destroy_swapchain(c.handle, None) }
        }
    }

    /// Draws the list in words. Waits for the window with a limit; nothing has
    /// changed when it is not shown.
    pub fn render(&mut self, words: &[u64], w: i32, h: i32, scale: f64, background: [f32; 4], host: &Host) -> Res<Status> {
        if self.gpu.lost.load(Ordering::Relaxed) { return Err("the graphics device was lost".into()) }
        if (w, h) != self.requested {
            self.requested = (w, h);
            self.outdated = true;
        }
        self.settle(Duration::ZERO)?;
        if !self.outdated && self.last == Some((scale, background, self.size)) && self.words == words { return Ok(Status::Unchanged) }
        let patience = if self.hidden { AGAIN } else { PATIENCE };
        if !self.settle(patience)? || !self.clock().is_none_or(|c| c.ready(patience)) || !self.gpu.reached(self.slots[self.slot].submit, patience)? {
            self.hidden = true;
            return Ok(Status::NotShown);
        }
        for c in std::mem::take(&mut self.slots[self.slot].retired) { self.destroy_swapchain(c) }
        if self.image_index.is_none() && self.outdated && !self.make_target()? { return Ok(Status::NotShown) }
        if self.image_index.is_none() && self.surface.is_some() && !self.acquire(patience)? { return Ok(Status::NotShown) }
        let gpu = self.gpu.clone();
        let Some(mut drawing) = drawing_within(&gpu, patience) else { return Ok(Status::NotShown) };
        // A frame for a window that is still hidden (see FrameClock::ready) keeps the short waits.
        self.hidden = self.clock().is_some_and(|c| c.waiting());
        self.last = None;
        self.words.clear();
        self.words.extend_from_slice(words);
        self.settings = (scale, background);
        let (goal, window) = match (&self.swapchain, self.image_index) {
            (Some(s), Some(i)) => {
                let i = i as usize;
                (Goal { image: s.images[i], view: s.views[i], format: self.format, last_layout: vk::ImageLayout::PRESENT_SRC_KHR, can_copy: self.can_copy },
                 Some([self.slots[self.slot].acquired, s.rendered[i]]))
            }
            _ => (offscreen_goal(self.offscreen.as_ref().unwrap()), None),
        };
        let submit = self.draw(&mut drawing, goal, window, None, host)?;
        drop(drawing);
        self.slots[self.slot].submit = submit;
        self.slot = (self.slot + 1) % self.slots.len();
        if let (Some(s), Some(c), Some(index), Some(w)) = (&mut self.surface, &self.swapchain, self.image_index.take(), window) {
            if let Some(clock) = &s.clock { clock.ask() }
            s.presenter.jobs.send(Present { chain: c.handle, index, rendered: w[1] }).map_err(|e| e.to_string())?;
            s.presenter.busy = true;
        }
        self.last = Some((scale, background, self.size));
        Ok(Status::Drawn)
    }

    /// Draws self.words. A failure leaves what all windows share in an
    /// unknown state, so it counts as the loss of the device.
    fn draw(&self, drawing: &mut Drawing, goal: Goal, window: Option<[vk::Semaphore; 2]>, copy: Option<vk::Buffer>, host: &Host) -> Res<u64> {
        let picture = Picture { words: &self.words, size: self.size, scale: self.settings.0, background: self.settings.1, goal, window, copy };
        caught(|| drawing.draw(&self.gpu, &picture, host)).inspect_err(|_| self.gpu.lost.store(true, Ordering::Relaxed))
    }

    /// Takes the swapchain's next image. False: the window is not shown.
    fn acquire(&mut self, patience: Duration) -> Res<bool> {
        for attempt in 0.. {
            let (s, c) = (self.surface.as_ref().unwrap(), self.swapchain.as_ref().unwrap());
            let r = unsafe { s.swap_api.acquire_next_image(c.handle, patience.as_nanos() as u64, self.slots[self.slot].acquired, vk::Fence::null()) };
            match r {
                Ok((i, suboptimal)) => {
                    self.image_index = Some(i);
                    if suboptimal { self.note_suboptimal() }
                    break;
                }
                Err(vk::Result::TIMEOUT | vk::Result::NOT_READY) => {
                    self.hidden = true;
                    return Ok(false);
                }
                Err(vk::Result::ERROR_OUT_OF_DATE_KHR) if attempt == 0 => if !self.make_target()? { return Ok(false) },
                Err(vk::Result::ERROR_OUT_OF_DATE_KHR) => {
                    self.outdated = true;
                    return Ok(false);
                }
                Err(r) => return Err(self.gpu.check("vkAcquireNextImageKHR", r)),
            }
        }
        Ok(true)
    }

    /// Some compositors call every frame suboptimal: only a new size counts.
    fn note_suboptimal(&mut self) {
        let Some(s) = &self.surface else { return };
        if let Ok(c) = unsafe { s.api.get_physical_device_surface_capabilities(self.gpu.phys, s.handle) } {
            let e = c.current_extent;
            if e.width != u32::MAX && (e.width as i32, e.height as i32) != self.size { self.outdated = true }
        }
    }

    /// Draws the last frame again into memory (RGBA, premultiplied).
    pub fn readback(&mut self, out: &mut [u8], host: &Host) -> Res<()> {
        let (w, h) = self.size;
        if self.words.is_empty() || out.len() != w as usize * h as usize * 4 { return Err("no frame of this size to read".into()) }
        let gpu = self.gpu.clone();
        let t = gpu.texture(None, w, h, 0, RGBA, vk::ImageUsageFlags::COLOR_ATTACHMENT | vk::ImageUsageFlags::TRANSFER_SRC)?;
        let buffer = match gpu.buffer(out.len(), vk::BufferUsageFlags::TRANSFER_DST, true) {
            Ok(b) => b,
            Err(e) => {
                gpu.destroy_texture(None, t);
                return Err(e);
            }
        };
        let done = drawing_within(&gpu, WAIT).ok_or("another window is drawing".to_string())
            .and_then(|mut d| self.draw(&mut d, offscreen_goal(&t), None, Some(buffer.buffer), host))
            .and_then(|submit| gpu.reached(submit, WAIT));
        // Still in use by the GPU: the texture and the buffer are left alone.
        if done == Ok(false) { return Err("the GPU did not finish in time".into()) }
        // SAFETY: the buffer is as long as out.
        if done.is_ok() { unsafe { out.as_mut_ptr().copy_from_nonoverlapping(buffer.mapped, out.len()) } }
        gpu.destroy_buffer(buffer);
        gpu.destroy_texture(None, t);
        done.map(|_| ())
    }
}

fn offscreen_goal(t: &Texture) -> Goal {
    Goal { image: t.image, view: t.view, format: RGBA, last_layout: vk::ImageLayout::TRANSFER_SRC_OPTIMAL, can_copy: true }
}

impl Drop for Window {
    fn drop(&mut self) {
        let idle = self.settle(PATIENCE).unwrap_or(true) && self.gpu.reached(self.last_submit(), Duration::from_secs(1)) != Ok(false);
        if !idle {
            // The driver still holds a frame of the hidden window. Its objects
            // stay (with the device) rather than hang the application.
            std::mem::forget(self.gpu.clone());
            return;
        }
        let _ = self.gpu.with_queue(|q| unsafe { self.gpu.device.queue_wait_idle(q) });
        for i in 0..self.slots.len() {
            for c in std::mem::take(&mut self.slots[i].retired) { self.destroy_swapchain(c) }
            unsafe { self.gpu.device.destroy_semaphore(self.slots[i].acquired, None) }
        }
        if let Some(c) = self.swapchain.take() { self.destroy_swapchain(c) }
        if let Some(t) = self.offscreen.take() { self.gpu.destroy_texture(None, t) }
        if let Some(s) = self.surface.take() {
            unsafe { s.api.destroy_surface(s.handle, None) }
            drop(s.presenter.jobs);
            let _ = s.presenter.thread.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    unsafe extern "C" fn no_outline(_: *mut c_void, _: u32, _: u32, _: crate::draw::Put, _: *mut c_void) {}
    unsafe extern "C" fn no_image(_: *mut c_void, _: u64, _: crate::draw::Put, _: *mut c_void) {}
    unsafe extern "C" fn no_sheet(_: *mut c_void, _: *const u64, _: usize, _: i32, _: i32, _: crate::draw::Put, _: *mut c_void) {}

    /// One red rectangle over the left half of 8 × 4 pixels.
    fn draw(w: &mut Window) -> Res<Vec<u8>> {
        let n = |v: f64| v.to_bits();
        let mut words = vec![1, 0, 0xff00_00ff << 32, 0, n(0.0), n(0.0), 1, n(4.0), n(0.0), 1, n(4.0), n(4.0), 1, n(0.0), n(4.0), 4];
        words[1] = words.len() as u64;
        let host = Host { context: std::ptr::null_mut(), outline: no_outline, image: no_image, sheet: no_sheet };
        w.render(&words, 8, 4, 1.0, [0.0, 0.0, 1.0, 1.0], &host)?;
        let mut out = vec![0; 8 * 4 * 4];
        w.readback(&mut out, &host)?;
        Ok(out)
    }

    #[test]
    fn windows_share_a_device_and_survive_its_loss() {
        let Ok(gpu) = Gpu::shared(&[]) else { return eprintln!("skipped: no Vulkan device") };
        let mut windows: Vec<Window> = (0..3).map(|_| Window::new(gpu.clone()).unwrap()).collect();
        let good: Vec<u8> = (0..32).flat_map(|i| if i % 8 < 4 { [255, 0, 0, 255] } else { [0, 0, 255, 255] }).collect();
        for w in &mut windows { assert_eq!(draw(w).unwrap(), good) }
        windows.remove(1);
        for w in &mut windows { assert_eq!(draw(w).unwrap(), good) }

        gpu.lost.store(true, Ordering::Relaxed);
        drop(gpu);
        for w in &mut windows {
            assert!(w.render(&[], 8, 4, 1.0, [0.0; 4], &Host { context: std::ptr::null_mut(), outline: no_outline, image: no_image, sheet: no_sheet }).is_err());
            *w = Window::new(Gpu::shared(&[]).unwrap()).unwrap();
        }
        assert!(Arc::ptr_eq(&windows[0].gpu, &windows[1].gpu));
        for w in &mut windows { assert_eq!(draw(w).unwrap(), good) }
    }
}
