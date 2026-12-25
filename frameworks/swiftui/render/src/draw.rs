//! What all windows draw with: the scene, the textures of its masks, images and
//! layers, and the frames in flight. It is behind the drawing queue's lock.

use ash::vk;
use std::collections::HashMap;
use std::ffi::c_void;
use std::panic::{catch_unwind, AssertUnwindSafe};

use crate::atlas::PAGE;
use crate::gpu::{lock, range, vk_err, Buffer, Gpu, Res, Texture};
use crate::scene::{ImageInfo, Inst, Pipe, Scene, Tex};

pub const RGBA: vk::Format = vk::Format::R8G8B8A8_UNORM;
const STAGING: usize = 1 << 20;

/// Runs f; a panic becomes an error.
pub fn caught<T>(f: impl FnOnce() -> Res<T>) -> Res<T> {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|p| {
        Err(p.downcast_ref::<String>().cloned().or(p.downcast_ref::<&str>().map(|s| s.to_string())).unwrap_or("internal error".into()))
    })
}

pub unsafe fn slice<'a, T>(p: *const T, n: usize) -> &'a [T] { if n == 0 { &[] } else { std::slice::from_raw_parts(p, n) } }

/// Takes data from the host: words × 1, or an RGBA picture of w × h.
pub type Put = unsafe extern "C" fn(to: *mut c_void, data: *const c_void, w: i32, h: i32);

/// The host's functions that supply what a frame needs for the first time.
/// Each hands it to put, with to, before it returns.
pub struct Host {
    pub context: *mut c_void,
    /// The outline of a source's glyph in design units; no words for an empty one.
    pub outline: unsafe extern "C" fn(*mut c_void, u32, u32, Put, *mut c_void),
    /// The pixels of an image (premultiplied); nothing when it cannot be drawn.
    pub image: unsafe extern "C" fn(*mut c_void, u64, Put, *mut c_void),
    /// The jobs' drawings (words, count) in white on a transparent sheet of w × h.
    pub sheet: unsafe extern "C" fn(*mut c_void, *const u64, usize, i32, i32, Put, *mut c_void),
}

struct Taker<'a> { take: &'a mut dyn FnMut(*const c_void, i32, i32) -> Res<()>, done: Res<()> }

/// Calls ask, which has the host call put, and gives take what put gets.
fn supplied(mut take: impl FnMut(*const c_void, i32, i32) -> Res<()>, ask: impl FnOnce(Put, *mut c_void)) -> Res<()> {
    unsafe extern "C" fn put(to: *mut c_void, data: *const c_void, w: i32, h: i32) {
        let t = &mut *to.cast::<Taker>();
        // A panic must not reach the host's code.
        t.done = caught(|| (t.take)(data, w, h));
    }
    let mut t = Taker { take: &mut take, done: Ok(()) };
    ask(put, (&raw mut t).cast());
    t.done
}

struct Frame {
    pool: vk::CommandPool,
    cmd: vk::CommandBuffer,
    set: vk::DescriptorSet,
    insts: Option<Buffer>,
    params: Option<Buffer>,
    staging: Vec<Buffer>,
    staging_used: usize,
    /// The number of its last submit.
    submit: u64,
}

/// Texture work that comes before the frame's drawing, in order.
enum Upload {
    Pixels { tex: vk::Image, buffer: vk::Buffer, regions: Vec<vk::BufferImageCopy>, fresh: bool },
    /// A new atlas texture takes over the content of the old one.
    Atlas { from: Option<Texture>, to: Texture },
    /// A texture that is only ever bound, never filled.
    Blank(vk::Image),
}

#[derive(Clone, Copy)]
pub struct Goal { pub image: vk::Image, pub view: vk::ImageView, pub format: vk::Format, pub last_layout: vk::ImageLayout, pub can_copy: bool }

pub struct Picture<'a> {
    pub words: &'a [u64],
    pub size: (i32, i32),
    pub scale: f64,
    pub background: [f32; 4],
    pub goal: Goal,
    /// For a swapchain's image: signalled when it is free, and when it can be presented.
    pub window: Option<[vk::Semaphore; 2]>,
    /// Where the pixels go as well.
    pub copy: Option<vk::Buffer>,
}

#[derive(Default)]
pub struct Drawing {
    scene: Scene,
    submits: u64,
    frames: Vec<Frame>,
    /// The frame being drawn.
    slot: usize,
    /// Textures the GPU may use until it has finished the submit with this number.
    garbage: Vec<(u64, Texture)>,
    pool: vk::DescriptorPool,
    atlas: Option<Texture>,
    images: HashMap<u64, Texture>,
    spare: Vec<Texture>,
    layers: Vec<(Texture, u64)>,
    backdrops: Vec<(Texture, vk::Format)>,
    blank: Option<Texture>,
    uploads: Vec<Upload>,
    offsets: Vec<u32>,
}

impl Drawing {
    pub fn new(gpu: &Gpu) -> Res<Drawing> {
        let sizes = [vk::DescriptorPoolSize { ty: vk::DescriptorType::SAMPLED_IMAGE, descriptor_count: 1100 },
                     vk::DescriptorPoolSize { ty: vk::DescriptorType::STORAGE_BUFFER, descriptor_count: 128 }];
        let info = vk::DescriptorPoolCreateInfo::default().max_sets(1100).pool_sizes(&sizes).flags(vk::DescriptorPoolCreateFlags::FREE_DESCRIPTOR_SET);
        let pool = unsafe { gpu.device.create_descriptor_pool(&info, None) }.map_err(vk_err("vkCreateDescriptorPool"))?;
        let blank = gpu.texture(Some(pool), 1, 1, 0, RGBA, vk::ImageUsageFlags::TRANSFER_DST)?;
        Ok(Drawing { pool, blank: Some(blank), uploads: vec![Upload::Blank(blank.image)], ..Drawing::default() })
    }

    /// Draws a picture and returns the number of its submit. After an error
    /// the shared textures are in an unknown state: the device has to go.
    pub fn draw(&mut self, gpu: &Gpu, p: &Picture, host: &Host) -> Res<u64> {
        self.begin(gpu)?;
        while !self.scene.build(p.words, p.size.0, p.size.1, p.scale) { self.supply(gpu, host)? }
        self.draw_masks(gpu, host)?;
        self.fit_atlas(gpu)?;
        self.prepare_layers(gpu)?;
        self.prepare_backdrop(gpu, p.goal.format)?;
        self.write_buffers(gpu)?;
        self.submit(gpu, p)
    }

    fn begin(&mut self, gpu: &Gpu) -> Res<()> {
        let done = unsafe { gpu.device.get_semaphore_counter_value(gpu.timeline) }.map_err(|r| gpu.check("vkGetSemaphoreCounterValue", r))?;
        for (_, t) in self.garbage.extract_if(.., |g| g.0 <= done) { gpu.destroy_texture(Some(self.pool), t) }
        self.scene.begin();
        if self.scene.frame % 256 == 0 {
            while self.frames.len() > 2 && self.frames.last().is_some_and(|f| f.submit <= done) { self.destroy_frame(gpu) }
        }
        self.slot = match self.frames.iter().position(|f| f.submit <= done) {
            Some(i) => i,
            None => {
                let f = self.new_frame(gpu)?;
                self.frames.push(f);
                self.frames.len() - 1
            }
        };
        self.frames[self.slot].staging_used = 0;
        for serial in std::mem::take(&mut *lock(&gpu.gone)) { self.drop_image(serial) }
        self.trim(gpu);
        Ok(())
    }

    fn new_frame(&self, gpu: &Gpu) -> Res<Frame> {
        let d = &gpu.device;
        let e = vk_err("creating a frame's objects");
        unsafe {
            let pool = d.create_command_pool(&vk::CommandPoolCreateInfo::default().queue_family_index(gpu.family), None).map_err(&e)?;
            let cmd = d.allocate_command_buffers(&vk::CommandBufferAllocateInfo::default().command_pool(pool).command_buffer_count(1)).map_err(&e)?[0];
            let sets = [gpu.frame_layout];
            let set = d.allocate_descriptor_sets(&vk::DescriptorSetAllocateInfo::default().descriptor_pool(self.pool).set_layouts(&sets)).map_err(&e)?[0];
            Ok(Frame { pool, cmd, set, insts: None, params: None, staging: Vec::new(), staging_used: 0, submit: 0 })
        }
    }

    fn destroy_frame(&mut self, gpu: &Gpu) {
        let Some(f) = self.frames.pop() else { return };
        for b in f.insts.into_iter().chain(f.params).chain(f.staging) { gpu.destroy_buffer(b) }
        unsafe {
            let _ = gpu.device.free_descriptor_sets(self.pool, &[f.set]);
            gpu.device.destroy_command_pool(f.pool, None);
        }
    }

    /// For the end of the device, which is idle.
    pub fn destroy(mut self, gpu: &Gpu) {
        while !self.frames.is_empty() { self.destroy_frame(gpu) }
        let layers = self.layers.into_iter().map(|l| l.0).chain(self.backdrops.into_iter().map(|b| b.0));
        let textures = self.garbage.into_iter().map(|g| g.1).chain(self.images.into_values()).chain(self.spare).chain(layers).chain(self.atlas).chain(self.blank);
        for t in textures { gpu.destroy_texture(Some(self.pool), t) }
        unsafe { gpu.device.destroy_descriptor_pool(self.pool, None) }
    }

    /// Frees textures once the GPU has finished the frame being drawn.
    fn discard(&mut self, textures: impl IntoIterator<Item = Texture>) {
        let submit = self.submits + 1;
        self.garbage.extend(textures.into_iter().map(|t| (submit, t)));
    }

    /// Frees what no recent frame has used.
    fn trim(&mut self, gpu: &Gpu) {
        let now = self.scene.frame;
        let mut total: usize = self.images.values().map(|t| (t.w * t.h * 4) as usize).sum();
        if now % 64 == 0 || total > 128 << 20 || self.images.len() > 900 {
            let mut old: Vec<(u64, u64)> = self.scene.images.iter().map(|(k, i)| (i.last_use, *k)).filter(|(u, _)| u + 1 < now).collect();
            old.sort_unstable();
            for (used, key) in old {
                if used + 600 > now && total <= 128 << 20 && self.images.len() <= 900 { break }
                if let Some(t) = self.images.get(&key) { total -= (t.w * t.h * 4) as usize }
                self.drop_image(key);
            }
        }
        if now % 256 == 0 {
            let spare = std::mem::take(&mut self.spare);
            self.discard(spare);
        }
        while self.layers.last().is_some_and(|l| l.1 + 120 < now) {
            let layer = self.layers.pop();
            self.discard(layer.map(|l| l.0));
        }
        let staging = &mut self.frames[self.slot].staging;
        if staging.iter().map(|b| b.size).sum::<usize>() > 32 << 20 {
            for b in std::mem::take(staging) { gpu.destroy_buffer(b) }
        }
        if self.scene.atlas.shrink(now) { self.scene.forget_stale() }
    }

    /// The host's image is gone: its texture can serve the next one of its size
    /// (a live picture is a new image every time).
    fn drop_image(&mut self, serial: u64) {
        self.scene.images.remove(&serial);
        if let Some(t) = self.images.remove(&serial) {
            self.spare.push(t);
            if self.spare.len() > 2 {
                let t = self.spare.remove(0);
                self.discard([t]);
            }
        }
    }

    /// Asks the host for the outlines and images the scene lacks. What the
    /// host does not supply stays empty.
    fn supply(&mut self, gpu: &Gpu, host: &Host) -> Res<()> {
        for [source, glyph] in std::mem::take(&mut self.scene.need_outlines) {
            self.scene.put_outline(source, glyph, &[]);
            supplied(|words, n, _| {
                self.scene.put_outline(source, glyph, unsafe { slice(words.cast(), n as usize) });
                Ok(())
            }, |put, to| unsafe { (host.outline)(host.context, source, glyph, put, to) })?;
        }
        for serial in std::mem::take(&mut self.scene.need_images) {
            self.scene.images.insert(serial, ImageInfo { w: 0, h: 0, last_use: self.scene.frame });
            supplied(|rgba, w, h| self.put_image(gpu, serial, w, h, unsafe { slice(rgba.cast(), w as usize * h as usize * 4) }),
                     |put, to| unsafe { (host.image)(host.context, serial, put, to) })?;
        }
        Ok(())
    }

    /// Has the host rasterise the masks the frame needs for the first time.
    fn draw_masks(&mut self, gpu: &Gpu, host: &Host) -> Res<()> {
        let (w, h) = self.scene.finish_jobs();
        if h == 0 { return Ok(()) }
        let jobs = std::mem::take(&mut self.scene.jobs);
        let done = supplied(|rgba, _, _| self.put_sheet(gpu, unsafe { slice(rgba.cast(), w as usize * h as usize * 4) }),
                            |put, to| unsafe { (host.sheet)(host.context, jobs.as_ptr(), jobs.len(), w, h, put, to) });
        self.scene.jobs = jobs;
        done
    }

    fn stage(&mut self, gpu: &Gpu, size: usize) -> Res<(vk::Buffer, u64, *mut u8)> {
        let f = &mut self.frames[self.slot];
        if f.staging.last().is_none_or(|b| f.staging_used + size > b.size) {
            f.staging.push(gpu.buffer(size.max(STAGING), vk::BufferUsageFlags::TRANSFER_SRC, false)?);
            f.staging_used = 0;
        }
        let b = f.staging.last().unwrap();
        let at = f.staging_used;
        f.staging_used += size.next_multiple_of(16);
        // SAFETY: at + size is inside the mapped buffer.
        Ok((b.buffer, at as u64, unsafe { b.mapped.add(at) }))
    }

    /// The pixels of an image (RGBA, premultiplied).
    fn put_image(&mut self, gpu: &Gpu, serial: u64, w: i32, h: i32, rgba: &[u8]) -> Res<()> {
        if rgba.is_empty() { return Ok(()) }
        let (buffer, offset, to) = self.stage(gpu, rgba.len())?;
        // SAFETY: stage reserved rgba.len() bytes.
        unsafe { to.copy_from_nonoverlapping(rgba.as_ptr(), rgba.len()) }
        let t = match self.spare.iter().position(|t| (t.w, t.h) == (w, h)) {
            Some(i) => self.spare.remove(i),
            None => match gpu.texture(Some(self.pool), w, h, 0, RGBA, vk::ImageUsageFlags::TRANSFER_DST) {
                Ok(t) => t,
                // No memory for it: the picture goes without this image.
                Err(_) => return Ok(()),
            },
        };
        self.uploads.push(Upload::Pixels { tex: t.image, buffer, regions: vec![copy_region(offset, w, (0, 0), 0, w, h)], fresh: t.fresh });
        self.images.insert(serial, Texture { fresh: false, ..t });
        self.scene.images.insert(serial, ImageInfo { w, h, last_use: self.scene.frame });
        Ok(())
    }

    /// The rasterised masks: a sheet as wide as an atlas page.
    fn put_sheet(&mut self, gpu: &Gpu, rgba: &[u8]) -> Res<()> {
        let cells = std::mem::take(&mut self.scene.cells);
        let size: usize = cells.iter().map(|c| (c.slot.w as usize * c.slot.h as usize).next_multiple_of(4)).sum();
        if size > 0 {
            self.fit_atlas(gpu)?;
            let (buffer, offset, to) = self.stage(gpu, size)?;
            let mut regions = Vec::with_capacity(cells.len());
            let mut at = 0;
            for c in &cells {
                let (w, h) = (c.slot.w as usize, c.slot.h as usize);
                regions.push(copy_region(offset + at as u64, w as i32, (c.slot.u as i32, c.slot.v as i32), c.slot.page as u32, w as i32, h as i32));
                for y in 0..h {
                    let row = ((c.y as usize + y) * PAGE as usize + c.x as usize) * 4;
                    let row = &rgba[row..row + w * 4];
                    // SAFETY: the cells' sizes add up to what was reserved.
                    let out = unsafe { std::slice::from_raw_parts_mut(to.add(at + y * w), w) };
                    for (o, p) in out.iter_mut().zip(row.chunks_exact(4)) { *o = p[3] }
                }
                at += (w * h).next_multiple_of(4);
            }
            let atlas = self.atlas.as_ref().unwrap();
            self.uploads.push(Upload::Pixels { tex: atlas.image, buffer, regions, fresh: false });
        }
        self.scene.cells = cells;
        self.scene.cells.clear();
        Ok(())
    }

    /// Makes the atlas texture as large as the atlas.
    fn fit_atlas(&mut self, gpu: &Gpu) -> Res<()> {
        let pages = (self.scene.atlas.pages().max(1) as u32).next_power_of_two();
        if self.atlas.is_some_and(|a| a.layers == pages) { return Ok(()) }
        let new = gpu.texture(None, PAGE, PAGE, pages, vk::Format::R8_UNORM, vk::ImageUsageFlags::TRANSFER_DST | vk::ImageUsageFlags::TRANSFER_SRC)?;
        let old = self.atlas.replace(new);
        self.uploads.push(Upload::Atlas { from: old, to: new });
        self.discard(old);
        Ok(())
    }

    fn prepare_layers(&mut self, gpu: &Gpu) -> Res<()> {
        let round = |v: i32| (v + 127) / 128 * 128;
        for i in 1..self.scene.target_count {
            let t = &self.scene.targets[i];
            let (w, h) = (round(t.w), round(t.h));
            let new = match self.layers.get(i - 1) {
                Some((l, _)) if l.w >= w && l.h >= h => None,
                old => Some((w.max(old.map_or(0, |l| l.0.w)), h.max(old.map_or(0, |l| l.0.h)))),
            };
            if let Some((w, h)) = new {
                let usage = vk::ImageUsageFlags::COLOR_ATTACHMENT | vk::ImageUsageFlags::TRANSFER_SRC;
                let t = gpu.texture(Some(self.pool), w, h, 0, RGBA, usage)?;
                if i - 1 < self.layers.len() {
                    let old = std::mem::replace(&mut self.layers[i - 1], (t, 0));
                    self.discard([old.0]);
                } else {
                    self.layers.push((t, 0));
                }
            }
            self.layers[i - 1].1 = self.scene.frame;
        }
        Ok(())
    }

    /// Room for a copy of what lies behind a blended group.
    fn prepare_backdrop(&mut self, gpu: &Gpu, format: vk::Format) -> Res<()> {
        let targets = &self.scene.targets[..self.scene.target_count];
        let blends = |t: &crate::scene::Target| t.batches.iter().any(|b| b.pipe == Pipe::Blend);
        for (i, t) in targets.iter().enumerate() {
            let format = if i == 0 { format } else { RGBA };
            if !blends(t) || self.backdrops.iter().any(|(b, f)| *f == format && b.w >= t.w && b.h >= t.h) { continue }
            let new = gpu.texture(Some(self.pool), t.w, t.h, 0, format, vk::ImageUsageFlags::TRANSFER_DST)?;
            self.backdrops.push((new, format));
        }
        if self.scene.frame % 256 == 0 && !targets.iter().any(blends) {
            let unused = std::mem::take(&mut self.backdrops);
            self.discard(unused.into_iter().map(|b| b.0));
        }
        Ok(())
    }

    /// Copies the quads and parameters to the frame's buffers.
    fn write_buffers(&mut self, gpu: &Gpu) -> Res<()> {
        let targets = &self.scene.targets[..self.scene.target_count];
        self.offsets.clear();
        let mut count = 0;
        for t in targets {
            self.offsets.push(count);
            count += t.insts.len() as u32;
        }
        let f = &mut self.frames[self.slot];
        let fit = |b: &mut Option<Buffer>, bytes: usize, usage| -> Res<*mut u8> {
            if b.as_ref().is_none_or(|b| b.size < bytes) {
                let new = gpu.buffer(bytes.next_power_of_two().max(65536), usage, false)?;
                // The GPU is done with this frame, so the old one is free.
                if let Some(old) = b.replace(new) { gpu.destroy_buffer(old) }
            }
            Ok(b.as_ref().unwrap().mapped)
        };
        let to = fit(&mut f.insts, count as usize * size_of::<Inst>(), vk::BufferUsageFlags::VERTEX_BUFFER)? as *mut Inst;
        for (t, at) in targets.iter().zip(&self.offsets) {
            // SAFETY: the buffer holds count instances.
            unsafe { to.add(*at as usize).copy_from_nonoverlapping(t.insts.as_ptr(), t.insts.len()) }
        }
        let params = &self.scene.params;
        let to = fit(&mut f.params, size_of_val(&params[..]), vk::BufferUsageFlags::STORAGE_BUFFER)? as *mut [f32; 4];
        unsafe { to.copy_from_nonoverlapping(params.as_ptr(), params.len()) }
        let info = [vk::DescriptorBufferInfo { buffer: f.params.as_ref().unwrap().buffer, offset: 0, range: vk::WHOLE_SIZE }];
        let write = vk::WriteDescriptorSet::default().dst_set(f.set).dst_binding(0).descriptor_type(vk::DescriptorType::STORAGE_BUFFER).buffer_info(&info);
        unsafe { gpu.device.update_descriptor_sets(&[write], &[]) }
        gpu.write_texture(f.set, 1, self.atlas.unwrap().view);
        Ok(())
    }

    /// Records the frame and hands it to the GPU.
    fn submit(&mut self, gpu: &Gpu, p: &Picture) -> Res<u64> {
        let d = &gpu.device;
        let (pool, cmd) = (self.frames[self.slot].pool, self.frames[self.slot].cmd);
        let number = self.submits + 1;
        unsafe {
            d.reset_command_pool(pool, vk::CommandPoolResetFlags::empty()).map_err(vk_err("vkResetCommandPool"))?;
            d.begin_command_buffer(cmd, &vk::CommandBufferBeginInfo::default().flags(vk::CommandBufferUsageFlags::ONE_TIME_SUBMIT)).map_err(vk_err("vkBeginCommandBuffer"))?;
            self.record_uploads(gpu, cmd);
            self.record(gpu, cmd, p.goal, p.background)?;
            if let Some(buffer) = p.copy {
                d.cmd_copy_image_to_buffer(cmd, p.goal.image, p.goal.last_layout, buffer, &[copy_region(0, p.size.0, (0, 0), 0, p.size.0, p.size.1)]);
                let host = [vk::MemoryBarrier::default().src_access_mask(vk::AccessFlags::TRANSFER_WRITE).dst_access_mask(vk::AccessFlags::HOST_READ)];
                d.cmd_pipeline_barrier(cmd, vk::PipelineStageFlags::TRANSFER, vk::PipelineStageFlags::HOST, vk::DependencyFlags::empty(), &host, &[], &[]);
            }
            d.end_command_buffer(cmd).map_err(vk_err("vkEndCommandBuffer"))?;
            let cmds = [cmd];
            // The value of a semaphore that is no timeline is ignored.
            let ([wait, rendered], n) = p.window.map_or(([vk::Semaphore::null(); 2], 0), |w| (w, 1));
            let (waits, stages, signals, values) = ([wait], [vk::PipelineStageFlags::COLOR_ATTACHMENT_OUTPUT], [gpu.timeline, rendered], [number, 0]);
            let mut timeline = vk::TimelineSemaphoreSubmitInfo::default().wait_semaphore_values(&values[1..1 + n]).signal_semaphore_values(&values[..1 + n]);
            let submit = vk::SubmitInfo::default().command_buffers(&cmds).wait_semaphores(&waits[..n]).wait_dst_stage_mask(&stages[..n])
                .signal_semaphores(&signals[..1 + n]).push_next(&mut timeline);
            d.queue_submit(gpu.queue, &[submit], vk::Fence::null()).map_err(|r| gpu.check("vkQueueSubmit", r))?;
        }
        self.submits = number;
        self.frames[self.slot].submit = number;
        Ok(number)
    }

    fn record_uploads(&mut self, gpu: &Gpu, cmd: vk::CommandBuffer) {
        use vk::ImageLayout as L;
        let d = &gpu.device;
        for u in std::mem::take(&mut self.uploads) {
            match u {
                Upload::Blank(image) => barrier(gpu, cmd, image, L::UNDEFINED, L::SHADER_READ_ONLY_OPTIMAL),
                Upload::Pixels { tex, buffer, regions, fresh } => {
                    barrier(gpu, cmd, tex, if fresh { L::UNDEFINED } else { L::SHADER_READ_ONLY_OPTIMAL }, L::TRANSFER_DST_OPTIMAL);
                    unsafe { d.cmd_copy_buffer_to_image(cmd, buffer, tex, L::TRANSFER_DST_OPTIMAL, &regions) }
                    barrier(gpu, cmd, tex, L::TRANSFER_DST_OPTIMAL, L::SHADER_READ_ONLY_OPTIMAL);
                }
                Upload::Atlas { from, to } => {
                    barrier(gpu, cmd, to.image, L::UNDEFINED, L::TRANSFER_DST_OPTIMAL);
                    if let Some(from) = from {
                        barrier(gpu, cmd, from.image, L::SHADER_READ_ONLY_OPTIMAL, L::TRANSFER_SRC_OPTIMAL);
                        let part = vk::ImageSubresourceLayers { aspect_mask: vk::ImageAspectFlags::COLOR, mip_level: 0, base_array_layer: 0, layer_count: from.layers.min(to.layers) };
                        let all = vk::ImageCopy { src_subresource: part, dst_subresource: part, extent: vk::Extent3D { width: PAGE as u32, height: PAGE as u32, depth: 1 }, ..Default::default() };
                        unsafe { d.cmd_copy_image(cmd, from.image, L::TRANSFER_SRC_OPTIMAL, to.image, L::TRANSFER_DST_OPTIMAL, &[all]) }
                    }
                    barrier(gpu, cmd, to.image, L::TRANSFER_DST_OPTIMAL, L::SHADER_READ_ONLY_OPTIMAL);
                }
            }
        }
    }

    /// Draws the scene: the deepest offscreen pictures first, the window last.
    fn record(&self, gpu: &Gpu, cmd: vk::CommandBuffer, goal: Goal, background: [f32; 4]) -> Res<()> {
        use vk::ImageLayout as L;
        let d = &gpu.device;
        let graphics = vk::PipelineBindPoint::GRAPHICS;
        let mut order: Vec<usize> = (0..self.scene.target_count).collect();
        order.sort_by_key(|i| std::cmp::Reverse(self.scene.targets[*i].level));
        let blank = self.blank.unwrap().set;
        let (set, insts) = (self.frames[self.slot].set, self.frames[self.slot].insts.as_ref().unwrap().buffer);
        unsafe {
            d.cmd_bind_descriptor_sets(cmd, graphics, gpu.layout, 0, &[set, blank, blank], &[]);
            for i in order {
                let t = &self.scene.targets[i];
                let on = if i == 0 { goal } else {
                    let l = &self.layers[i - 1].0;
                    Goal { image: l.image, view: l.view, format: RGBA, last_layout: L::SHADER_READ_ONLY_OPTIMAL, can_copy: true }
                };
                let clear = if i == 0 { background } else { [0.0; 4] };
                let start = |load| {
                    let color = [vk::RenderingAttachmentInfo::default().image_view(on.view).image_layout(L::COLOR_ATTACHMENT_OPTIMAL)
                        .load_op(load).store_op(vk::AttachmentStoreOp::STORE)
                        .clear_value(vk::ClearValue { color: vk::ClearColorValue { float32: clear } })];
                    let area = vk::Rect2D { offset: vk::Offset2D::default(), extent: vk::Extent2D { width: t.w as u32, height: t.h as u32 } };
                    d.cmd_begin_rendering(cmd, &vk::RenderingInfo::default().render_area(area).layer_count(1).color_attachments(&color));
                    d.cmd_set_scissor(cmd, 0, &[area]);
                };
                barrier(gpu, cmd, on.image, L::UNDEFINED, L::COLOR_ATTACHMENT_OPTIMAL);
                start(vk::AttachmentLoadOp::CLEAR);
                d.cmd_set_viewport(cmd, 0, &[vk::Viewport { x: 0.0, y: 0.0, width: t.w as f32, height: t.h as f32, min_depth: 0.0, max_depth: 1.0 }]);
                let size = [(t.w as f32).to_ne_bytes(), (t.h as f32).to_ne_bytes()].concat();
                d.cmd_push_constants(cmd, gpu.layout, vk::ShaderStageFlags::VERTEX, 0, &size);
                d.cmd_bind_vertex_buffers(cmd, 0, &[insts], &[self.offsets[i] as u64 * size_of::<Inst>() as u64]);
                let mut bound = None;
                for b in &t.batches {
                    let mut pipe = b.pipe;
                    if pipe == Pipe::Blend && !on.can_copy { pipe = Pipe::Over }
                    if pipe == Pipe::Blend {
                        let back = self.backdrops.iter().find(|(k, f)| *f == on.format && k.w >= t.w && k.h >= t.h).ok_or("no backdrop")?.0;
                        d.cmd_end_rendering(cmd);
                        barrier(gpu, cmd, on.image, L::COLOR_ATTACHMENT_OPTIMAL, L::TRANSFER_SRC_OPTIMAL);
                        barrier(gpu, cmd, back.image, L::UNDEFINED, L::TRANSFER_DST_OPTIMAL);
                        let part = vk::ImageSubresourceLayers { aspect_mask: vk::ImageAspectFlags::COLOR, mip_level: 0, base_array_layer: 0, layer_count: 1 };
                        let at = vk::Offset3D { x: b.rect.x0, y: b.rect.y0, z: 0 };
                        let extent = vk::Extent3D { width: (b.rect.x1 - b.rect.x0) as u32, height: (b.rect.y1 - b.rect.y0) as u32, depth: 1 };
                        let copy = vk::ImageCopy { src_subresource: part, src_offset: at, dst_subresource: part, dst_offset: at, extent };
                        d.cmd_copy_image(cmd, on.image, L::TRANSFER_SRC_OPTIMAL, back.image, L::TRANSFER_DST_OPTIMAL, &[copy]);
                        barrier(gpu, cmd, back.image, L::TRANSFER_DST_OPTIMAL, L::SHADER_READ_ONLY_OPTIMAL);
                        barrier(gpu, cmd, on.image, L::TRANSFER_SRC_OPTIMAL, L::COLOR_ATTACHMENT_OPTIMAL);
                        start(vk::AttachmentLoadOp::LOAD);
                        d.cmd_bind_descriptor_sets(cmd, graphics, gpu.layout, 2, &[back.set], &[]);
                    }
                    if bound != Some(pipe) {
                        d.cmd_bind_pipeline(cmd, graphics, gpu.pipeline(on.format, pipe)?);
                        bound = Some(pipe);
                    }
                    let tex = match b.tex {
                        Tex::None => None,
                        Tex::Image(serial) => self.images.get(&serial).map(|t| t.set),
                        Tex::Target(i) => Some(self.layers[i - 1].0.set),
                    };
                    if let Some(tex) = tex { d.cmd_bind_descriptor_sets(cmd, graphics, gpu.layout, 1, &[tex], &[]) }
                    d.cmd_draw(cmd, 4, b.count, 0, b.first);
                }
                d.cmd_end_rendering(cmd);
                barrier(gpu, cmd, on.image, L::COLOR_ATTACHMENT_OPTIMAL, on.last_layout);
            }
        }
        Ok(())
    }
}

fn barrier(gpu: &Gpu, cmd: vk::CommandBuffer, image: vk::Image, from: vk::ImageLayout, to: vk::ImageLayout) {
    let access = vk::AccessFlags::MEMORY_READ | vk::AccessFlags::MEMORY_WRITE;
    let b = vk::ImageMemoryBarrier::default().image(image).old_layout(from).new_layout(to).subresource_range(range())
        .src_access_mask(vk::AccessFlags::MEMORY_WRITE).dst_access_mask(access)
        .src_queue_family_index(vk::QUEUE_FAMILY_IGNORED).dst_queue_family_index(vk::QUEUE_FAMILY_IGNORED);
    let all = vk::PipelineStageFlags::ALL_COMMANDS;
    unsafe { gpu.device.cmd_pipeline_barrier(cmd, all, all, vk::DependencyFlags::empty(), &[], &[], &[b]) }
}

fn copy_region(offset: u64, row: i32, at: (i32, i32), layer: u32, w: i32, h: i32) -> vk::BufferImageCopy {
    vk::BufferImageCopy {
        buffer_offset: offset, buffer_row_length: row as u32, buffer_image_height: 0,
        image_subresource: vk::ImageSubresourceLayers { aspect_mask: vk::ImageAspectFlags::COLOR, mip_level: 0, base_array_layer: layer, layer_count: 1 },
        image_offset: vk::Offset3D { x: at.0, y: at.1, z: 0 }, image_extent: vk::Extent3D { width: w as u32, height: h as u32, depth: 1 },
    }
}
