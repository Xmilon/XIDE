//! The Vulkan device all windows share, and small helpers for its objects.

use ash::vk;
use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, RwLock};
use std::time::Duration;

use crate::cache;
use crate::draw::Drawing;
use crate::scene::{Inst, Pipe};

pub type Res<T> = Result<T, String>;

pub fn vk_err(what: &'static str) -> impl Fn(vk::Result) -> String { move |r| format!("{what} failed ({r:?})") }

/// The value also after a panic of another holder.
pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> { m.lock().unwrap_or_else(|e| e.into_inner()) }

struct Shared { entry: ash::Entry, instance: ash::Instance, extensions: Vec<CString>, gpu: Option<Arc<Gpu>> }
static SHARED: Mutex<Option<Shared>> = Mutex::new(None);

/// Read-locked while a thread works ahead of the first window. At exit the
/// driver takes itself apart and would crash such a thread.
pub static AHEAD: RwLock<()> = RwLock::new(());

extern "C" fn wait_for_threads() {
    for _ in 0..3000 {
        if AHEAD.try_write().is_ok() { return }
        std::thread::sleep(Duration::from_millis(1));
    }
}

/// Has exit wait for the threads. The functions of exit run in reverse order,
/// so this has to come after the loading of each part of the driver.
/// shortcut: an exit in the first 0.1 s of xr_warm_up, before the driver is
/// loaded, still crashes, matters if the host warms up for a run without windows.
/// Not on Windows: there the threads are gone before any library is taken apart.
fn wait_at_exit() {
    extern "C" { fn atexit(f: extern "C" fn()) -> std::ffi::c_int; }
    if cfg!(not(windows)) { unsafe { atexit(wait_for_threads); } }
}

/// The ways of making a window's surface that this library is used with.
const SURFACES: [&CStr; 6] = [ash::khr::surface::NAME, ash::khr::wayland_surface::NAME, ash::khr::xcb_surface::NAME, ash::khr::xlib_surface::NAME, ash::khr::win32_surface::NAME, ash::ext::headless_surface::NAME];
/// The formats of windows and of offscreen pictures.
const FORMATS: [vk::Format; 2] = [vk::Format::B8G8R8A8_UNORM, vk::Format::R8G8B8A8_UNORM];

pub struct Gpu {
    pub entry: ash::Entry,
    pub instance: ash::Instance,
    pub phys: vk::PhysicalDevice,
    pub device: ash::Device,
    /// What all windows draw with. Its lock is also the queue's.
    /// One queue does: each further one costs 20 ms with NVIDIA's driver.
    pub drawing: Mutex<Drawing>,
    pub queue: vk::Queue,
    /// Counts the drawing queue's finished submits.
    pub timeline: vk::Semaphore,
    /// Images that no longer exist, for the next frame to forget.
    pub gone: Mutex<Vec<u64>>,
    pub family: u32,
    pub name: String,
    pub is_cpu: bool,
    /// Every window has to change to a new device.
    pub lost: AtomicBool,
    memory: vk::PhysicalDeviceMemoryProperties,
    pub frame_layout: vk::DescriptorSetLayout,
    pub tex_layout: vk::DescriptorSetLayout,
    pub layout: vk::PipelineLayout,
    modules: [vk::ShaderModule; 2],
    pipelines: Mutex<HashMap<(vk::Format, u8), Arc<OnceLock<Res<vk::Pipeline>>>>>,
    cache: vk::PipelineCache,
    cache_file: Option<PathBuf>,
    /// The length of the data cache_file had.
    cached: usize,
}

fn load_entry() -> Res<ash::Entry> {
    let own = ["OV_VULKAN_LIBRARY", "YCODE_VULKAN_LIBRARY"].iter().filter_map(|n| std::env::var(n).ok()).filter(|p| !p.is_empty());
    let system: &[&str] = if cfg!(windows) { &["vulkan-1.dll"] } else { &["libvulkan.so.1", "libvulkan.so"] };
    for path in own.chain(system.iter().map(|n| n.to_string())) {
        // SAFETY: loading the system's Vulkan loader.
        if let Ok(e) = unsafe { ash::Entry::load_from(&path) } { return Ok(e) }
    }
    Err("no Vulkan loader (libvulkan) on this host".into())
}

impl Shared {
    /// One instance for every kind of window, so that it can be made before
    /// the first one. It is never destroyed: with NVIDIA's driver on Wayland
    /// that breaks the swapchains of other instances (see ov_vulkan.c).
    fn new() -> Res<Shared> {
        let entry = load_entry()?;
        let known = unsafe { entry.enumerate_instance_extension_properties(None) }.map_err(vk_err("vkEnumerateInstanceExtensionProperties"))?;
        let extensions: Vec<CString> = SURFACES.into_iter().filter(|s| known.iter().any(|k| k.extension_name_as_c_str() == Ok(s))).map(CString::from).collect();
        let app = vk::ApplicationInfo::default().api_version(vk::API_VERSION_1_3).engine_name(c"OVRender");
        let names: Vec<_> = extensions.iter().map(|e| e.as_ptr()).collect();
        let info = vk::InstanceCreateInfo::default().application_info(&app).enabled_extension_names(&names);
        let instance = unsafe { entry.create_instance(&info, None) }.map_err(vk_err("vkCreateInstance"))?;
        wait_at_exit();
        Ok(Shared { entry, instance, extensions, gpu: None })
    }
}

impl Gpu {
    /// The device of the process, for a window that needs these instance
    /// extensions. It stays until it is lost.
    pub fn shared(extensions: &[&CStr]) -> Res<Arc<Gpu>> {
        let mut guard = lock(&SHARED);
        let shared = match &mut *guard { Some(s) => s, none => none.insert(Shared::new()?) };
        if let Some(e) = extensions.iter().find(|e| !shared.extensions.iter().any(|x| x.as_c_str() == **e)) {
            return Err(format!("Vulkan on this host has no {}", e.to_string_lossy()));
        }
        if let Some(g) = shared.gpu.as_ref().filter(|g| !g.lost.load(Ordering::Relaxed)) { return Ok(g.clone()) }
        let gpu = Arc::new(Gpu::open(shared.entry.clone(), shared.instance.clone(), !shared.extensions.is_empty())?);
        shared.gpu = Some(gpu.clone());
        let g = gpu.clone();
        // Without the thread each pipeline is made when a frame needs it.
        let _ = std::thread::Builder::new().name("xide-pipelines".into()).spawn(move || g.make_pipelines());
        Ok(gpu)
    }

    /// Makes all pipelines now, rather than in the first frame that needs
    /// them, and saves what the driver compiled.
    fn make_pipelines(&self) {
        let _ahead = AHEAD.read();
        std::thread::scope(|s| for pipe in [Pipe::Over, Pipe::Mask, Pipe::Blend] {
            let _ = std::thread::Builder::new().spawn_scoped(s, move || FORMATS.map(|f| self.pipeline(f, pipe).is_ok()));
        });
        let Some(file) = &self.cache_file else { return };
        // Mesa returns the same pipelines in another order each time, but no
        // longer data. A file that cannot be written only costs time at the next start.
        if let Ok(data) = unsafe { self.device.get_pipeline_cache_data(self.cache) } { if data.len() != self.cached { let _ = cache::save(file, &data); } }
    }

    /// Runs f with the queue for itself.
    pub fn with_queue<T>(&self, f: impl FnOnce(vk::Queue) -> T) -> T {
        let _drawing = lock(&self.drawing);
        f(self.queue)
    }

    /// Whether the GPU has finished the submit with this number, waiting at most this long.
    pub fn reached(&self, submit: u64, patience: Duration) -> Res<bool> {
        let (semaphores, values) = ([self.timeline], [submit]);
        match unsafe { self.device.wait_semaphores(&vk::SemaphoreWaitInfo::default().semaphores(&semaphores).values(&values), patience.as_nanos() as u64) } {
            Ok(()) => Ok(true),
            Err(vk::Result::TIMEOUT) => Ok(false),
            Err(r) => Err(self.check("vkWaitSemaphores", r)),
        }
    }

    fn open(entry: ash::Entry, instance: ash::Instance, swapchain: bool) -> Res<Gpu> {
        let wanted = std::env::var("OV_VULKAN_DEVICE").unwrap_or_default().to_lowercase();
        let mut best: Option<(i32, vk::PhysicalDevice, u32)> = None;
        for phys in unsafe { instance.enumerate_physical_devices() }.map_err(vk_err("vkEnumeratePhysicalDevices"))? {
            let p = unsafe { instance.get_physical_device_properties(phys) };
            if p.api_version < vk::API_VERSION_1_3 { continue }
            let families = unsafe { instance.get_physical_device_queue_family_properties(phys) };
            let Some(family) = families.iter().position(|q| q.queue_flags.contains(vk::QueueFlags::GRAPHICS)) else { continue };
            if swapchain {
                let ext = unsafe { instance.enumerate_device_extension_properties(phys) }.unwrap_or_default();
                if !ext.iter().any(|e| e.extension_name_as_c_str() == Ok(ash::khr::swapchain::NAME)) { continue }
            }
            let name = p.device_name_as_c_str().unwrap_or_default().to_string_lossy().to_lowercase();
            let cpu = p.device_type == vk::PhysicalDeviceType::CPU;
            let score = match wanted.as_str() {
                "" | "gpu" if cpu => if wanted.is_empty() { 1 } else { -1 },
                "" | "gpu" => match p.device_type {
                    vk::PhysicalDeviceType::DISCRETE_GPU => 4,
                    vk::PhysicalDeviceType::INTEGRATED_GPU => 3,
                    vk::PhysicalDeviceType::VIRTUAL_GPU => 2,
                    _ => 0,
                },
                "cpu" => if cpu { 10 } else { -1 },
                w => if name.contains(w) { 10 } else { -1 },
            };
            if score >= 0 && best.is_none_or(|b| score > b.0) { best = Some((score, phys, family as u32)) }
        }
        let (_, phys, family) = best.ok_or("no Vulkan 1.3 device with a graphics queue")?;
        let props = unsafe { instance.get_physical_device_properties(phys) };
        let queues = [vk::DeviceQueueCreateInfo::default().queue_family_index(family).queue_priorities(&[1.0])];
        let mut f12 = vk::PhysicalDeviceVulkan12Features::default().timeline_semaphore(true);
        let mut f13 = vk::PhysicalDeviceVulkan13Features::default().dynamic_rendering(true);
        let names = [ash::khr::swapchain::NAME.as_ptr()];
        let info = vk::DeviceCreateInfo::default().queue_create_infos(&queues).push_next(&mut f12).push_next(&mut f13)
            .enabled_extension_names(if swapchain { &names } else { &[] });
        let device = unsafe { instance.create_device(phys, &info, None) }.map_err(vk_err("vkCreateDevice"))?;
        wait_at_exit();
        let mut gpu = Gpu {
            drawing: Mutex::default(), gone: Mutex::default(), timeline: vk::Semaphore::null(),
            queue: unsafe { device.get_device_queue(family, 0) },
            memory: unsafe { instance.get_physical_device_memory_properties(phys) },
            name: props.device_name_as_c_str().unwrap_or_default().to_string_lossy().into_owned(),
            is_cpu: props.device_type == vk::PhysicalDeviceType::CPU,
            lost: AtomicBool::new(false),
            entry, instance, phys, device, family,
            frame_layout: vk::DescriptorSetLayout::null(), tex_layout: vk::DescriptorSetLayout::null(),
            layout: vk::PipelineLayout::null(), modules: [vk::ShaderModule::null(); 2], pipelines: Mutex::default(),
            cache: vk::PipelineCache::null(), cache_file: cache::path(&props), cached: 0,
        };
        let mut kind = vk::SemaphoreTypeCreateInfo::default().semaphore_type(vk::SemaphoreType::TIMELINE);
        gpu.timeline = unsafe { gpu.device.create_semaphore(&vk::SemaphoreCreateInfo::default().push_next(&mut kind), None) }.map_err(vk_err("vkCreateSemaphore"))?;
        let saved = gpu.cache_file.as_ref().and_then(|f| cache::load(f, &props)).unwrap_or_default();
        let make = |data| unsafe { gpu.device.create_pipeline_cache(&vk::PipelineCacheCreateInfo::default().initial_data(data), None) };
        gpu.cache = make(&saved).or_else(|_| make(&[])).unwrap_or_default();
        gpu.cached = saved.len();
        gpu.make_layouts()?;
        let drawing = Drawing::new(&gpu)?;
        *lock(&gpu.drawing) = drawing;
        Ok(gpu)
    }

    fn make_layouts(&mut self) -> Res<()> {
        let e = vk_err("creating the pipeline layout");
        let b = |n, t| vk::DescriptorSetLayoutBinding::default().binding(n).descriptor_type(t).descriptor_count(1)
            .stage_flags(vk::ShaderStageFlags::FRAGMENT);
        let frame = [b(0, vk::DescriptorType::STORAGE_BUFFER), b(1, vk::DescriptorType::SAMPLED_IMAGE)];
        let tex = [b(0, vk::DescriptorType::SAMPLED_IMAGE)];
        let push = [vk::PushConstantRange::default().stage_flags(vk::ShaderStageFlags::VERTEX).size(8)];
        unsafe {
            self.frame_layout = self.device.create_descriptor_set_layout(&vk::DescriptorSetLayoutCreateInfo::default().bindings(&frame), None).map_err(&e)?;
            self.tex_layout = self.device.create_descriptor_set_layout(&vk::DescriptorSetLayoutCreateInfo::default().bindings(&tex), None).map_err(&e)?;
            let sets = [self.frame_layout, self.tex_layout, self.tex_layout];
            self.layout = self.device.create_pipeline_layout(&vk::PipelineLayoutCreateInfo::default().set_layouts(&sets).push_constant_ranges(&push), None).map_err(&e)?;
            for (i, bytes) in [&include_bytes!("../shaders/ui.vert.spv")[..], &include_bytes!("../shaders/ui.frag.spv")[..]].iter().enumerate() {
                let code: Vec<u32> = bytes.chunks_exact(4).map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
                self.modules[i] = self.device.create_shader_module(&vk::ShaderModuleCreateInfo::default().code(&code), None).map_err(vk_err("vkCreateShaderModule"))?;
            }
        }
        Ok(())
    }

    /// The pipeline, once it is made: a frame waits only for those it needs.
    pub fn pipeline(&self, format: vk::Format, pipe: Pipe) -> Res<vk::Pipeline> {
        let p = lock(&self.pipelines).entry((format, pipe as u8)).or_default().clone();
        p.get_or_init(|| self.make_pipeline(format, pipe)).clone()
    }

    fn make_pipeline(&self, format: vk::Format, pipe: Pipe) -> Res<vk::Pipeline> {
        let stages = [(vk::ShaderStageFlags::VERTEX, self.modules[0]), (vk::ShaderStageFlags::FRAGMENT, self.modules[1])]
            .map(|(s, m)| vk::PipelineShaderStageCreateInfo::default().stage(s).module(m).name(c"main"));
        let bindings = [vk::VertexInputBindingDescription { binding: 0, stride: size_of::<Inst>() as u32, input_rate: vk::VertexInputRate::INSTANCE }];
        let attributes = [(vk::Format::R16G16B16A16_SINT, 0), (vk::Format::R16G16_UINT, 8), (vk::Format::R8G8B8A8_UNORM, 12), (vk::Format::R32G32B32_UINT, 16)];
        let attributes: Vec<_> = attributes.iter().enumerate()
            .map(|(i, &(format, offset))| vk::VertexInputAttributeDescription { location: i as u32, binding: 0, format, offset }).collect();
        let vertex = vk::PipelineVertexInputStateCreateInfo::default().vertex_binding_descriptions(&bindings).vertex_attribute_descriptions(&attributes);
        let assembly = vk::PipelineInputAssemblyStateCreateInfo::default().topology(vk::PrimitiveTopology::TRIANGLE_STRIP);
        let viewport = vk::PipelineViewportStateCreateInfo::default().viewport_count(1).scissor_count(1);
        let raster = vk::PipelineRasterizationStateCreateInfo::default().line_width(1.0);
        let samples = vk::PipelineMultisampleStateCreateInfo::default().rasterization_samples(vk::SampleCountFlags::TYPE_1);
        let (src, dst) = if pipe == Pipe::Mask { (vk::BlendFactor::ZERO, vk::BlendFactor::SRC_ALPHA) } else { (vk::BlendFactor::ONE, vk::BlendFactor::ONE_MINUS_SRC_ALPHA) };
        let blends = [vk::PipelineColorBlendAttachmentState::default().blend_enable(pipe != Pipe::Blend)
            .src_color_blend_factor(src).dst_color_blend_factor(dst).src_alpha_blend_factor(src).dst_alpha_blend_factor(dst)
            .color_write_mask(vk::ColorComponentFlags::RGBA)];
        let blend = vk::PipelineColorBlendStateCreateInfo::default().attachments(&blends);
        let dynamic = vk::PipelineDynamicStateCreateInfo::default().dynamic_states(&[vk::DynamicState::VIEWPORT, vk::DynamicState::SCISSOR]);
        let formats = [format];
        let mut rendering = vk::PipelineRenderingCreateInfo::default().color_attachment_formats(&formats);
        let info = vk::GraphicsPipelineCreateInfo::default().stages(&stages).vertex_input_state(&vertex).input_assembly_state(&assembly)
            .viewport_state(&viewport).rasterization_state(&raster).multisample_state(&samples).color_blend_state(&blend)
            .dynamic_state(&dynamic).layout(self.layout).push_next(&mut rendering);
        Ok(unsafe { self.device.create_graphics_pipelines(self.cache, &[info], None) }
            .map_err(|(_, r)| vk_err("vkCreateGraphicsPipelines")(r))?[0])
    }

    fn allocate(&self, req: vk::MemoryRequirements, wanted: &[vk::MemoryPropertyFlags]) -> Res<vk::DeviceMemory> {
        let types = &self.memory.memory_types[..self.memory.memory_type_count as usize];
        for flags in wanted {
            for (i, t) in types.iter().enumerate() {
                if req.memory_type_bits & 1 << i == 0 || !t.property_flags.contains(*flags) { continue }
                let info = vk::MemoryAllocateInfo::default().allocation_size(req.size).memory_type_index(i as u32);
                if let Ok(m) = unsafe { self.device.allocate_memory(&info, None) } { return Ok(m) }
            }
        }
        Err(format!("no graphics memory for {} bytes", req.size))
    }

    pub fn buffer(&self, size: usize, usage: vk::BufferUsageFlags, read: bool) -> Res<Buffer> {
        let info = vk::BufferCreateInfo::default().size(size as u64).usage(usage);
        let host = vk::MemoryPropertyFlags::HOST_VISIBLE | vk::MemoryPropertyFlags::HOST_COHERENT;
        unsafe {
            let buffer = self.device.create_buffer(&info, None).map_err(vk_err("vkCreateBuffer"))?;
            let cached = host | vk::MemoryPropertyFlags::HOST_CACHED;
            let mut b = Buffer { buffer, memory: vk::DeviceMemory::null(), mapped: std::ptr::null_mut(), size };
            let made = self.allocate(self.device.get_buffer_memory_requirements(buffer), &[if read { cached } else { host }, host])
                .and_then(|m| {
                    b.memory = m;
                    self.device.bind_buffer_memory(buffer, m, 0).map_err(vk_err("vkBindBufferMemory"))?;
                    self.device.map_memory(m, 0, vk::WHOLE_SIZE, vk::MemoryMapFlags::empty()).map_err(vk_err("vkMapMemory"))
                });
            match made {
                Ok(p) => b.mapped = p as *mut u8,
                Err(e) => {
                    self.destroy_buffer(b);
                    return Err(e);
                }
            }
            Ok(b)
        }
    }

    pub fn destroy_buffer(&self, b: Buffer) {
        unsafe {
            self.device.destroy_buffer(b.buffer, None);
            self.device.free_memory(b.memory, None);
        }
    }

    /// A texture; layers 0 makes a plain 2D one, otherwise an array. Only a
    /// 2D one that gets a descriptor set from pool can be sampled as such.
    pub fn texture(&self, pool: Option<vk::DescriptorPool>, w: i32, h: i32, layers: u32, format: vk::Format, usage: vk::ImageUsageFlags) -> Res<Texture> {
        let info = vk::ImageCreateInfo::default().image_type(vk::ImageType::TYPE_2D).format(format)
            .extent(vk::Extent3D { width: w as u32, height: h as u32, depth: 1 }).mip_levels(1).array_layers(layers.max(1))
            .samples(vk::SampleCountFlags::TYPE_1).usage(usage | vk::ImageUsageFlags::SAMPLED);
        let mut t = Texture { image: vk::Image::null(), memory: vk::DeviceMemory::null(), view: vk::ImageView::null(), set: vk::DescriptorSet::null(), w, h, layers: layers.max(1), fresh: true };
        let made = (|| unsafe {
            t.image = self.device.create_image(&info, None).map_err(vk_err("vkCreateImage"))?;
            t.memory = self.allocate(self.device.get_image_memory_requirements(t.image), &[vk::MemoryPropertyFlags::DEVICE_LOCAL, vk::MemoryPropertyFlags::empty()])?;
            self.device.bind_image_memory(t.image, t.memory, 0).map_err(vk_err("vkBindImageMemory"))?;
            let view = vk::ImageViewCreateInfo::default().image(t.image).format(format).subresource_range(range())
                .view_type(if layers == 0 { vk::ImageViewType::TYPE_2D } else { vk::ImageViewType::TYPE_2D_ARRAY });
            t.view = self.device.create_image_view(&view, None).map_err(vk_err("vkCreateImageView"))?;
            if let Some(pool) = pool.filter(|_| layers == 0) {
                let sets = [self.tex_layout];
                let alloc = vk::DescriptorSetAllocateInfo::default().descriptor_pool(pool).set_layouts(&sets);
                t.set = self.device.allocate_descriptor_sets(&alloc).map_err(vk_err("vkAllocateDescriptorSets"))?[0];
                self.write_texture(t.set, 0, t.view);
            }
            Ok(())
        })();
        match made {
            Ok(()) => Ok(t),
            Err(e) => {
                self.destroy_texture(pool, t);
                Err(e)
            }
        }
    }

    pub fn write_texture(&self, set: vk::DescriptorSet, binding: u32, view: vk::ImageView) {
        let info = [vk::DescriptorImageInfo { sampler: vk::Sampler::null(), image_view: view, image_layout: vk::ImageLayout::SHADER_READ_ONLY_OPTIMAL }];
        let write = vk::WriteDescriptorSet::default().dst_set(set).dst_binding(binding).descriptor_type(vk::DescriptorType::SAMPLED_IMAGE).image_info(&info);
        unsafe { self.device.update_descriptor_sets(&[write], &[]) }
    }

    pub fn destroy_texture(&self, pool: Option<vk::DescriptorPool>, t: Texture) {
        unsafe {
            if let Some(pool) = pool.filter(|_| t.set != vk::DescriptorSet::null()) { let _ = self.device.free_descriptor_sets(pool, &[t.set]); }
            self.device.destroy_image_view(t.view, None);
            self.device.destroy_image(t.image, None);
            self.device.free_memory(t.memory, None);
        }
    }

    /// Notes a lost device, so that the windows open a new one.
    pub fn check(&self, what: &'static str, r: vk::Result) -> String {
        if r == vk::Result::ERROR_DEVICE_LOST { self.lost.store(true, Ordering::Relaxed) }
        vk_err(what)(r)
    }
}

impl Drop for Gpu {
    fn drop(&mut self) {
        unsafe {
            let _ = self.device.device_wait_idle();
            let drawing = std::mem::take(&mut *lock(&self.drawing));
            drawing.destroy(self);
            self.device.destroy_semaphore(self.timeline, None);
            self.device.destroy_pipeline_cache(self.cache, None);
            for p in lock(&self.pipelines).values() { if let Some(Ok(p)) = p.get() { self.device.destroy_pipeline(*p, None) } }
            for m in self.modules { self.device.destroy_shader_module(m, None) }
            self.device.destroy_pipeline_layout(self.layout, None);
            self.device.destroy_descriptor_set_layout(self.frame_layout, None);
            self.device.destroy_descriptor_set_layout(self.tex_layout, None);
            self.device.destroy_device(None);
        }
    }
}

pub struct Buffer { pub buffer: vk::Buffer, pub memory: vk::DeviceMemory, pub mapped: *mut u8, pub size: usize }
// SAFETY: the mapping belongs to the buffer, not to a thread.
unsafe impl Send for Buffer {}

#[derive(Clone, Copy)]
pub struct Texture {
    pub image: vk::Image,
    pub memory: vk::DeviceMemory,
    pub view: vk::ImageView,
    pub set: vk::DescriptorSet,
    pub w: i32,
    pub h: i32,
    pub layers: u32,
    /// Nothing has been drawn or copied into it yet.
    pub fresh: bool,
}

pub fn range() -> vk::ImageSubresourceRange {
    vk::ImageSubresourceRange { aspect_mask: vk::ImageAspectFlags::COLOR, base_mip_level: 0, level_count: vk::REMAINING_MIP_LEVELS, base_array_layer: 0, layer_count: vk::REMAINING_ARRAY_LAYERS }
}
