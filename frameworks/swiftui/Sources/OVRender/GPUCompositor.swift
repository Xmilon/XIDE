// Draws display lists on the GPU with libxide_render (frameworks/swiftui/render,
// Rust and Vulkan). The library is loaded at run time: where it is missing
// (previews compile these sources on the user's computer) init throws and the
// caller takes another compositor.
//
// Each frame the display list is written as 64-bit words (ListWriter; the
// reader is render/src/scene.rs). Outlines of new glyphs, pixels of new
// images and masks of paths the shader cannot draw are supplied on request;
// the masks come from SoftwareRasterizer, so text and symbols keep their look.
// All windows of the process share the device and what was supplied once.

import Foundation
import Synchronization
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if os(Windows)
import WinSDK

private let libraryName = "xide_render.dll"

private func openLibrary(_ path: String) -> UnsafeMutableRawPointer? {
    // LoadLibrary does not take the forward slashes of a URL's path.
    path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { LoadLibraryW($0) }.map { UnsafeMutableRawPointer($0) }
}

private func symbol<T>(_ library: UnsafeMutableRawPointer, _ name: String, as _: T.Type) -> T? {
    GetProcAddress(library.assumingMemoryBound(to: HINSTANCE__.self), name).map { unsafeBitCast($0, to: T.self) }
}
#else
private let libraryName = "libxide_render.so"

private func openLibrary(_ path: String) -> UnsafeMutableRawPointer? { dlopen(path, RTLD_NOW | RTLD_LOCAL) }

private func symbol<T>(_ library: UnsafeMutableRawPointer, _ name: String, as _: T.Type) -> T? {
    dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
}
#endif

/// The library's functions (render/src/lib.rs).
private struct RenderLibrary {
    typealias Handle = UnsafeMutableRawPointer
    typealias ErrorText = UnsafeMutablePointer<CChar>
    typealias Create = @convention(c) (UnsafePointer<UnsafePointer<CChar>?>?, Int, ErrorText, Int) -> Handle?
    typealias Plain = @convention(c) (Handle) -> Void
    typealias Name = @convention(c) (Handle) -> UnsafePointer<CChar>
    typealias Instance = @convention(c) (Handle) -> OpaquePointer?
    typealias Attach = @convention(c) (Handle, UInt64, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, ErrorText, Int) -> Int32
    typealias WarmUp = @convention(c) () -> Void
    typealias DropImage = @convention(c) (Handle, UInt64) -> Void
    /// Hands data to the library: words × 1, or an RGBA picture of width × height.
    typealias Put = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, Int32, Int32) -> Void
    typealias Outline = @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32, Put, UnsafeMutableRawPointer?) -> Void
    typealias Image = @convention(c) (UnsafeMutableRawPointer?, UInt64, Put, UnsafeMutableRawPointer?) -> Void
    typealias Sheet = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt64>?, Int, Int32, Int32, Put, UnsafeMutableRawPointer?) -> Void
    typealias Render = @convention(c) (Handle, UnsafePointer<UInt64>?, Int, Int32, Int32, Double, UnsafePointer<Float>,
                                       UnsafeMutableRawPointer, Outline, Image, Sheet, ErrorText, Int) -> Int32
    typealias Size = @convention(c) (Handle, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Void
    typealias Readback = @convention(c) (Handle, UnsafeMutablePointer<UInt8>?, Int, UnsafeMutableRawPointer, Outline, Image, Sheet, ErrorText, Int) -> Int32

    let warmUp: WarmUp, create: Create, destroy: Plain, deviceName: Name, instance: Instance, attach: Attach, resized: Plain
    let dropImage: DropImage, render: Render, size: Size, readback: Readback

    /// XIDE_RENDER_LIBRARY (tests), then ../lib and the folder of the executable.
    static let shared: RenderLibrary? = {
        var paths: [String] = []
        if let p = ProcessInfo.processInfo.environment["XIDE_RENDER_LIBRARY"] {
            paths = [p]
        } else if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let dir = exe.deletingLastPathComponent()
            paths = [dir.deletingLastPathComponent().appendingPathComponent("lib"), dir].map { $0.appendingPathComponent(libraryName).path }
        }
        for p in paths {
            if let lib = openLibrary(p), let functions = RenderLibrary(lib) { return functions }
        }
        return nil
    }()

    private init?(_ lib: UnsafeMutableRawPointer) {
        func f<T>(_ name: String, _ type: T.Type) -> T? { symbol(lib, name, as: type) }
        guard let version = f("xr_version", (@convention(c) () -> UInt32).self), version() == 2, let warmUp = f("xr_warm_up", WarmUp.self),
              let create = f("xr_create", Create.self), let destroy = f("xr_destroy", Plain.self),
              let deviceName = f("xr_device_name", Name.self), let instance = f("xr_instance", Instance.self),
              let attach = f("xr_attach", Attach.self), let resized = f("xr_resized", Plain.self),
              let dropImage = f("xr_drop_image", DropImage.self), let render = f("xr_render", Render.self),
              let size = f("xr_size", Size.self), let readback = f("xr_readback", Readback.self) else { return nil }
        (self.warmUp, self.create, self.destroy, self.deviceName, self.instance) = (warmUp, create, destroy, deviceName, instance)
        (self.attach, self.resized, self.dropImage, self.render, self.size, self.readback) = (attach, resized, dropImage, render, size, readback)
    }
}

/// A Vulkan window that also tells its Wayland objects. With them the
/// compositor asks for frame callbacks, so that it never presents to a hidden
/// window: NVIDIA's driver would block there, and closing or resizing the
/// window meanwhile would end the application's Wayland connection.
public protocol WaylandSurfaceProvider: VulkanSurfaceProvider {
    /// The window's wl_display and wl_surface; nil on X11.
    var waylandHandles: (display: UnsafeMutableRawPointer, surface: UnsafeMutableRawPointer)? { get }
}

public final class GPUCompositor: Compositor {
    private let surface: any RenderSurface
    private let library: RenderLibrary
    private var handle: UnsafeMutableRawPointer?
    private let rasterizer = SoftwareRasterizer()
    private var writer = ListWriter()
    private var sheet = PixelImage(size: PixelSize(width: 0, height: 0))
    private var rasterNanoseconds: UInt64 = 0
    private var error = [CChar](repeating: 0, count: 512)

    public let deviceName: String

    /// Makes what all windows share (device, pipelines) on a thread of its
    /// own. Call it once, before the first window; a window that comes before
    /// it is done waits for it. Does nothing where the library is missing.
    public static func warmUp() {
        Thread.detachNewThread { RenderLibrary.shared?.warmUp() }
    }

    public init(surface: any RenderSurface) throws {
        guard let library = RenderLibrary.shared else { throw CompositorError.unavailable("\(libraryName) was not found") }
        self.surface = surface
        self.library = library
        var error = [CChar](repeating: 0, count: 512)
        func text() -> String { String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        var extensions: [String] = []
        var provider: (any VulkanSurfaceProvider)?
        switch surface.presentation {
        case .vulkan(let p): (provider, extensions) = (p, p.requiredInstanceExtensions)
        case .offscreen: break
        case .software: throw CompositorError.surface("a software surface cannot present Vulkan frames")
        }
        let names = extensions.map { strdup($0) }
        defer { names.forEach { free($0) } }
        guard let h = names.map({ UnsafePointer($0) }).withUnsafeBufferPointer({ library.create($0.baseAddress, $0.count, &error, error.count) }) else {
            throw CompositorError.vulkan(text())
        }
        deviceName = String(cString: library.deviceName(h))
        if let provider {
            do {
                guard let instance = library.instance(h) else { throw CompositorError.vulkan("no instance") }
                let made = try provider.createVulkanSurface(instance: instance)
                let wayland = (provider as? any WaylandSurfaceProvider)?.waylandHandles
                guard library.attach(h, made, wayland?.display, wayland?.surface, &error, error.count) == 0 else { throw CompositorError.vulkan(text()) }
            } catch {
                library.destroy(h)
                throw error
            }
        }
        handle = h
    }

    deinit { invalidate() }

    public var backendDescription: String { "gpu: \(deviceName)" }

    private func failure() -> CompositorError {
        .vulkan(String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    @discardableResult
    public func render(_ frame: RenderFrame) throws -> FrameReport {
        guard let handle else { throw CompositorError.unavailable("the compositor was invalidated") }
        let start = DispatchTime.now().uptimeNanoseconds
        func report(drawn: Bool, presented: Bool = true, raster: UInt64 = 0) -> FrameReport {
            var w: Int32 = 0, h: Int32 = 0
            library.size(handle, &w, &h)
            var r = FrameReport(damage: drawn ? [PixelRect(x: 0, y: 0, width: Int(w), height: Int(h))] : [], layerCount: 1,
                                rasterSeconds: Double(raster) / 1e9,
                                totalSeconds: Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
            r.presented = presented
            return r
        }
        let size = surface.pixelSize
        writer.release()
        for serial in names.withLock({ $0.goneImages() }) { library.dropImage(handle, serial) }
        writer.write(frame.displayList)
        rasterNanoseconds = 0
        let (r, g, b, a) = frame.background.rgba8
        let alpha = Float(a) / 255
        let background = [Float(r) / 255 * alpha, Float(g) / 255 * alpha, Float(b) / 255 * alpha, alpha]
        let state = library.render(handle, writer.words.start, writer.words.count, Int32(clamping: size.width), Int32(clamping: size.height),
                                   frame.scale, background, context, Self.supplyOutline, Self.supplyImage, Self.supplySheet, &error, error.count)
        guard state >= 0 else { throw failure() }
        // The wait for a hidden window ends after 0.1 seconds, and at once while it stays hidden.
        return report(drawn: state == 1, presented: state != 2, raster: rasterNanoseconds)
    }

    // What the library asks for while it draws a frame.

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    private static func from(_ context: UnsafeMutableRawPointer?) -> GPUCompositor { Unmanaged.fromOpaque(context!).takeUnretainedValue() }

    private static let supplyOutline: RenderLibrary.Outline = { context, source, glyph, put, to in
        let words = from(context).writer.outline(source: source, glyph: glyph)
        put(to, words.start, Int32(words.count), 1)
    }

    private static let supplyImage: RenderLibrary.Image = { context, serial, put, to in
        guard let pixels = from(context).writer.image(serial).flatMap({ SoftwareRasterizer.decodePixels($0) }) else { return }
        // Larger images than every device's texture limit are not drawn.
        guard !pixels.size.isEmpty, max(pixels.size.width, pixels.size.height) <= 16384 else { return }
        pixels.rgba.withUnsafeBufferPointer { put(to, $0.baseAddress, Int32(pixels.size.width), Int32(pixels.size.height)) }
    }

    /// Rasterises the masks the frame needs for the first time.
    private static let supplySheet: RenderLibrary.Sheet = { context, words, count, width, height, put, to in
        guard let words else { return }
        let c = from(context), start = DispatchTime.now().uptimeNanoseconds
        let size = PixelSize(width: Int(width), height: Int(height))
        if c.sheet.size != size { c.sheet = PixelImage(size: size) }
        c.rasterizer.render(SheetReader(words: words, count: count).list(), into: &c.sheet, scale: 1, background: .clear, region: nil)
        c.sheet.rgba.withUnsafeBufferPointer { put(to, $0.baseAddress, width, height) }
        if c.sheet.rgba.count > 1 << 20 { c.sheet = PixelImage(size: PixelSize(width: 0, height: 0)) }
        c.rasterNanoseconds += DispatchTime.now().uptimeNanoseconds - start
    }

    public func surfaceDidResize() { if let handle { library.resized(handle) } }

    public func readback() throws -> PixelImage {
        guard let handle else { throw CompositorError.unavailable("the compositor was invalidated") }
        var w: Int32 = 0, h: Int32 = 0
        library.size(handle, &w, &h)
        var image = PixelImage(size: PixelSize(width: Int(w), height: Int(h)))
        let done = image.rgba.withUnsafeMutableBufferPointer {
            library.readback(handle, $0.baseAddress, $0.count, context, Self.supplyOutline, Self.supplyImage, Self.supplySheet, &error, error.count)
        }
        guard done == 0 else { throw failure() }
        return image
    }

    public func invalidate() {
        if let handle { library.destroy(handle) }
        handle = nil
    }
}

/// A growing block of words.
private final class Words {
    private(set) var start = UnsafeMutablePointer<UInt64>.allocate(capacity: 4096)
    private var capacity = 4096
    var count = 0
    deinit { start.deallocate() }

    /// Room for n more words, at the returned address.
    @inline(__always)
    func reserve(_ n: Int) -> UnsafeMutablePointer<UInt64> {
        if count + n > capacity { grow(n) }
        defer { count += n }
        return start + count
    }

    private func grow(_ n: Int) {
        capacity = max(capacity * 2, count + n)
        let new = UnsafeMutablePointer<UInt64>.allocate(capacity: capacity)
        new.update(from: start, count: count)
        start.deallocate()
        start = new
    }

    @inline(__always)
    func add(_ v: UInt64) { reserve(1).pointee = v }
    @inline(__always)
    func add(_ v: Double) { add(v.bitPattern) }

    @inline(__always)
    func add(_ p: CGPoint) {
        let to = reserve(2)
        to[0] = Double(p.x).bitPattern
        to[1] = Double(p.y).bitPattern
    }

    func add(_ path: RenderPath) {
        for e in path.elements {
            switch e {
            case .move(let p):
                add(0 as UInt64)
                add(p)
            case .line(let p):
                add(1 as UInt64)
                add(p)
            case let .quad(p, c):
                add(2 as UInt64)
                add(c)
                add(p)
            case let .cubic(p, c1, c2):
                add(3 as UInt64)
                add(c1)
                add(c2)
                add(p)
            case .close:
                add(4 as UInt64)
            }
        }
    }
}

/// The numbers the library knows glyph sources and images by, the same in
/// all windows.
private struct Names {
    /// Sources live as long as the process (FaceGlyphSource keeps them too).
    private(set) var sources: [GlyphSourceRef] = []
    private var sourceIndex: [ObjectIdentifier: UInt32] = [:]
    private struct ImageEntry {
        weak var image: RenderImage?
        let serial: UInt64
    }
    private var images: [ObjectIdentifier: ImageEntry] = [:]
    private var nextSerial: UInt64 = 1

    /// Serials of images that no longer exist.
    mutating func goneImages() -> [UInt64] {
        let gone = images.filter { $0.value.image == nil }
        for k in gone.keys { images[k] = nil }
        return gone.values.map(\.serial)
    }

    mutating func serial(_ image: RenderImage) -> UInt64 {
        let key = ObjectIdentifier(image)
        if let e = images[key], e.image === image { return e.serial }
        defer { nextSerial += 1 }
        // An entry left by a freed image at the same address is replaced; its texture goes when it is unused for long.
        images[key] = ImageEntry(image: image, serial: nextSerial)
        return nextSerial
    }

    mutating func index(_ ref: GlyphSourceRef) -> UInt32 {
        let key = ObjectIdentifier(ref.source)
        if let i = sourceIndex[key] { return i }
        let i = UInt32(sources.count)
        sources.append(ref)
        sourceIndex[key] = i
        return i
    }
}
private let names = Mutex(Names())

/// Writes display lists for the library. Every item starts with its kind and
/// flags and its length in words.
private final class ListWriter {
    let words = Words()
    private let scratch = Words()
    /// The images of the last list, by serial.
    private var current: [UInt64: RenderImage] = [:]

    func write(_ list: DisplayList) {
        words.count = 0
        for item in list.items { write(item) }
    }

    /// Lets go of the last list's images.
    func release() { current.removeAll(keepingCapacity: true) }

    func image(_ serial: UInt64) -> RenderImage? { current[serial] }

    func outline(source: UInt32, glyph: UInt32) -> Words {
        scratch.count = 0
        if let path = names.withLock({ $0.sources[Int(source)] }).source.outline(of: glyph) { scratch.add(path) }
        return scratch
    }

    private func write(_ item: DisplayItem) {
        let start = words.count
        switch item.content {
        case let .fill(path, paint, rule):
            if path.isEmpty { return }
            header(1, flags: rule == .evenOdd ? 1 : 0)
            write(paint)
            words.add(path)
        case let .stroke(path, paint, stroke):
            if path.isEmpty || !(stroke.lineWidth > 0) { return }
            header(2, flags: 0)
            write(stroke)
            write(paint)
            words.add(path)
        case .glyphs(let run):
            let n = min(run.glyphs.count, run.positions.count)
            if n == 0 { return }
            header(3, flags: 0)
            words.add(UInt64(names.withLock { $0.index(run.source) }) | UInt64(n) << 32)
            words.add(run.size / run.source.source.unitsPerEm)
            words.add(run.shear)
            write(run.paint)
            let to = words.reserve(2 * n)
            run.positions.withUnsafeBufferPointer { p in
                for i in 0..<n {
                    to[2 * i] = Double(p[i].x).bitPattern
                    to[2 * i + 1] = Double(p[i].y).bitPattern
                }
            }
            let ids = words.reserve((n + 1) / 2)
            ids[(n + 1) / 2 - 1] = 0
            run.glyphs.withUnsafeBufferPointer { g in
                UnsafeMutableRawPointer(ids).copyMemory(from: g.baseAddress!, byteCount: 4 * n)
            }
        case let .image(image, rect, interpolation, opacity):
            header(4, flags: interpolation == .none ? 1 : 0)
            let serial = names.withLock { $0.serial(image) }
            current[serial] = image
            words.add(serial)
            words.add(opacity)
            for v in [rect.minX, rect.minY, rect.width, rect.height] { words.add(Double(v)) }
        case .group(let g):
            write(g)
        case .placeholder:
            return
        }
        words.start[start + 1] = UInt64(words.count - start)
    }

    @inline(__always)
    private func header(_ kind: UInt64, flags: UInt64) {
        let to = words.reserve(2)
        to[0] = kind | flags << 8
    }

    private func write(_ g: DisplayGroup) {
        header(5, flags: Self.mode(g.blendMode) | (g.mask != nil ? 1 << 24 : 0))
        write(g.transform)
        words.add(g.opacity)
        words.add(UInt64(g.clips.count) | UInt64(g.effects.count) << 32)
        let maskLength = words.count
        words.add(0 as UInt64)
        for clip in g.clips {
            let start = words.count
            let to = words.reserve(2)
            to[0] = (clip.fillRule == .evenOdd ? 1 : 0) | (clip.inverse ? 2 : 0) | (clip.stroke != nil ? 4 : 0)
            if let s = clip.stroke { write(s) }
            words.add(clip.path)
            words.start[start + 1] = UInt64(words.count - start)
        }
        for e in g.effects {
            switch e {
            case .blur(let radius):
                write(effect: 0, .clear, radius, 0, 0)
            case let .shadow(color, radius, x, y):
                write(effect: 1, color, radius, x, y)
            case .colorMultiply:
                // As in SoftwareRasterizer: the display list's builder multiplies the paints instead.
                write(effect: 0, .clear, 0, 0, 0)
            }
        }
        if let mask = g.mask {
            let start = words.count
            for item in mask.items { write(item) }
            words.start[maskLength] = UInt64(words.count - start)
        }
        for item in g.children { write(item) }
    }

    private func write(effect: UInt64, _ color: RenderColor, _ radius: Double, _ x: Double, _ y: Double) {
        words.add(effect)
        words.add(UInt64(Self.packed(color)))
        words.add(radius)
        words.add(x)
        words.add(y)
    }

    private func write(_ t: RenderTransform) {
        for v in [t.a, t.b, t.c, t.d, t.tx, t.ty] { words.add(v) }
    }

    private func write(_ s: RenderStroke) {
        var dash = s.dash.filter { $0 >= 0 }
        if !dash.contains(where: { $0 > 0 }) { dash = [] }
        words.add(s.lineWidth)
        words.add((s.lineCap == .round ? 1 : s.lineCap == .square ? 2 : 0) | (s.lineJoin == .round ? 1 : s.lineJoin == .bevel ? 2 : 0) << 8
            | UInt64(dash.count) << 32)
        words.add(s.miterLimit)
        words.add(s.dashPhase)
        for d in dash { words.add(d) }
    }

    private static func packed(_ c: RenderColor) -> UInt32 {
        let (r, g, b, a) = c.rgba8
        return UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 | UInt32(a) << 24
    }

    private func write(_ paint: RenderPaint) {
        switch paint {
        case .color(let c):
            words.add(UInt64(Self.packed(c)) << 32)
        case let .linearGradient(stops, a, b, spread):
            write(gradient: 1, spread, stops, Double(a.x), Double(a.y), Double(b.x), Double(b.y))
        case let .radialGradient(stops, c, r0, r1, spread):
            write(gradient: 2, spread, stops, Double(c.x), Double(c.y), r0, r1)
        case let .conicGradient(stops, c, a0, a1):
            write(gradient: 3, .pad, SoftwareRasterizer.conicStops(stops, sweep: a1 - a0), Double(c.x), Double(c.y), a0, a1)
        }
    }

    private func write(gradient kind: UInt64, _ spread: RenderSpread, _ stops: [RenderGradientStop], _ a: Double, _ b: Double, _ c: Double, _ d: Double) {
        words.add(kind | (spread == .repeat ? 1 : spread == .reflect ? 2 : 0) << 8 | UInt64(stops.count) << 32)
        words.add(a)
        words.add(b)
        words.add(c)
        words.add(d)
        for s in stops {
            words.add(s.location)
            words.add(UInt64(Self.packed(s.color)))
        }
    }

    /// The numbers blendColors in render/shaders/ui.frag uses.
    private static func mode(_ m: RenderBlendMode) -> UInt64 {
        switch m {
        case .normal: return 0
        case .multiply: return 1
        case .screen: return 2
        case .overlay: return 3
        case .darken: return 4
        case .lighten: return 5
        case .colorDodge: return 6
        case .colorBurn: return 7
        case .softLight: return 8
        case .hardLight: return 9
        case .difference: return 10
        case .exclusion: return 11
        case .hue: return 12
        case .saturation: return 13
        case .color: return 14
        case .luminosity: return 15
        case .plusLighter: return 16
        }
    }
}

/// Reads the drawings the library wants as masks (scene.rs, jobs).
private struct SheetReader {
    let words: UnsafePointer<UInt64>
    let count: Int

    func list() -> DisplayList {
        var at = 0
        func word() -> UInt64 {
            defer { at += 1 }
            return words[at]
        }
        func number() -> Double { Double(bitPattern: word()) }
        func point() -> CGPoint { CGPoint(x: number(), y: number()) }
        var items: [DisplayItem] = []
        while at < count {
            let flags = word()
            let t = RenderTransform(a: number(), b: number(), c: number(), d: number(), tx: number(), ty: number())
            let clip: CGRect? = flags & 4 != 0 ? CGRect(x: number(), y: number(), width: number(), height: number()) : nil
            var stroke: RenderStroke?
            if flags & 2 != 0 {
                let width = number(), style = word(), miter = number(), phase = number()
                stroke = RenderStroke(lineWidth: width, lineCap: [.butt, .round, .square][Int(style & 0xff)],
                                      lineJoin: [.miter, .round, .bevel][Int(style >> 8 & 0xff)], miterLimit: miter,
                                      dash: (0..<Int(style >> 32)).map { _ in number() }, dashPhase: phase)
            }
            var path = RenderPath()
            let end = Int(word()) + at
            while at < end {
                switch word() {
                case 0: path.move(to: point())
                case 1: path.line(to: point())
                case 2:
                    let c = point()
                    path.quad(to: point(), control: c)
                case 3:
                    let c1 = point(), c2 = point()
                    path.cubic(to: point(), control1: c1, control2: c2)
                default: path.close()
                }
            }
            let id = DisplayItemID(UInt64(items.count))
            var item = DisplayItem(id: id, stroke.map { .stroke(path, .color(.white), $0) }
                ?? .fill(path, .color(.white), flags & 1 != 0 ? .evenOdd : .nonZero))
            if !t.isIdentity { item = DisplayItem(id: id, .group(DisplayGroup(transform: t, children: [item]))) }
            if let clip { item = DisplayItem(id: id, .group(DisplayGroup(clips: [RenderClip(path: RenderPath(rect: clip))], children: [item]))) }
            items.append(item)
        }
        return DisplayList(items)
    }
}
