import Foundation
import OVPlatform
import OVRender
#if OPENVIEWS_RENAMED
import OpenViewsCore
#else
import SwiftUICore
#endif

// Frame presentation through round R5's compositors (`OVRender/Compositor.swift`;
// 09-open-design.md §3.6). Each window is a `RenderSurface`: a window created
// for Vulkan offers `.vulkan` (the compositor creates its instance and asks
// the window for the `VkSurfaceKHR`), any other window `.software` (finished
// CPU frames go to the window's surface). Once per display tick the host
// lowers the laid-out graph to a display list (`ViewGraph.displayList()`) and
// calls `Compositor.render`. If no compositor can be made for a software
// window, frames are rasterised with R5's `SoftwareRasterizer` and presented
// directly. The application host picks Vulkan windows when a Vulkan
// compositor works (AppHost.swift, `OV_RENDERER`).

/// Draws a window's current state.
@MainActor
package protocol FramePresenter: AnyObject {
    func present(_ window: WindowHost)
    /// The window's pixel size or scale changed.
    func surfaceDidResize()
    /// The window is about to be destroyed.
    func invalidate()
    /// The last presented frame, read back.
    func readback() -> PixelBuffer?
}

/// A platform window as R5's render surface. OVRender's protocols are not
/// actor-isolated; the host and its compositor use them on the main thread
/// only (09-open-design.md §3.6), hence the unchecked conformance.
final class WindowRenderSurface: RenderSurface, WaylandSurfaceProvider, SoftwareSurfaceProvider,
    @unchecked Sendable {
    nonisolated(unsafe) let window: any PlatformWindow

    init(_ window: any PlatformWindow) { self.window = window }

    var pixelSize: PixelSize {
        MainActor.assumeIsolated {
            let p = window.pixelSize
            return PixelSize(width: p.width, height: p.height)
        }
    }

    var contentScale: Double { MainActor.assumeIsolated { window.scale } }

    var presentation: SurfacePresentation {
        let vulkan = MainActor.assumeIsolated { window.vulkan != nil }
        return vulkan ? .vulkan(self) : .software(self)
    }

    var requiredInstanceExtensions: [String] {
        MainActor.assumeIsolated { window.vulkan?.requiredInstanceExtensions() ?? [] }
    }

    var waylandHandles: (display: UnsafeMutableRawPointer, surface: UnsafeMutableRawPointer)? {
        let raw = MainActor.assumeIsolated {
            window.vulkan?.waylandHandles.map { (UInt(bitPattern: $0.display), UInt(bitPattern: $0.surface)) }
        }
        guard let raw, let d = UnsafeMutableRawPointer(bitPattern: raw.0), let s = UnsafeMutableRawPointer(bitPattern: raw.1) else { return nil }
        return (d, s)
    }

    func createVulkanSurface(instance: OpaquePointer) throws -> UInt64 {
        let raw = UInt(bitPattern: Int(bitPattern: UnsafeMutableRawPointer(instance)))
        return try MainActor.assumeIsolated {
            guard let v = window.vulkan, let p = UnsafeMutableRawPointer(bitPattern: raw) else {
                throw CompositorError.surface("window has no Vulkan surface")
            }
            return try v.createSurface(instance: p)
        }
    }

    func present(_ frame: PixelImage, damage: [PixelRect]) {
        let buffer = PixelBuffer(width: frame.size.width, height: frame.size.height, bytes: frame.rgba)
        MainActor.assumeIsolated { window.present(buffer) }
    }
}

/// Presents frames through R5's compositor, or R5's CPU rasteriser while no
/// compositor is available.
@MainActor
package final class CompositorPresenter: FramePresenter {
    let surface: WindowRenderSurface
    package private(set) var compositor: (any Compositor)?
    /// Why there is no compositor (the CPU path is used).
    package private(set) var compositorError: String?
    private let rasterizer = SoftwareRasterizer()
    package private(set) var lastFrame: PixelBuffer?

    init(window: any PlatformWindow, preference: CompositorPreference? = nil) {
        surface = WindowRenderSurface(window)
        do {
            // A Vulkan window takes the Vulkan compositor or nothing (a CPU
            // compositor cannot present to it); other windows the software one.
            let pref = preference ?? (window.vulkan != nil ? .vulkan : .automatic)
            compositor = try makeCompositor(for: surface, preference: pref)
        } catch {
            compositorError = "\(error)"
        }
    }

    /// "vulkan: …", "software" (R5's compositors) or "cpu-rasterizer".
    package var description: String { compositor?.backendDescription ?? "cpu-rasterizer" }

    private static func renderColor(_ c: Color.Resolved) -> RenderColor {
        RenderColor(red: Double(c.red), green: Double(c.green), blue: Double(c.blue), alpha: Double(c.opacity))
    }

    package func makeFrame(_ window: WindowHost) -> RenderFrame {
        let env = window.graph.environment
        let list = window.graph.displayList()
        // A pop-up's window is larger than its rounded panel.
        let background: RenderColor = window.isPopup ? .clear : env.colorScheme == .dark ? .black : .white
        return RenderFrame(displayList: list, scale: window.platform.scale, background: background)
    }

    /// B5 (P-200): seconds of the last `present` spent building the display
    /// list (the rest is the compositor's: damage, drawing, presenting).
    package private(set) var lastListSeconds = 0.0

    package func present(_ window: WindowHost) {
        let t0 = ViewGraph.clock()
        let frame = makeFrame(window)
        lastListSeconds = ViewGraph.clock() - t0
        if let compositor {
            do {
                if try !compositor.render(frame).presented { window.frameNotShown() }
                return
            } catch {
                compositorError = "\(error)"
                compositor.invalidate()
                self.compositor = nil
            }
        }
        // A Vulkan window has no CPU surface to fall back to: start again
        // (a lost device or surface must not leave a dead window).
        guard window.platform.vulkan == nil else {
            do { compositor = try makeCompositor(for: surface, preference: .vulkan) } catch { compositorError = "\(error)" }
            window.frameNotShown(retryAfter: compositor == nil ? 1 : 0)
            return
        }
        let image = rasterizer.render(frame, size: surface.pixelSize)
        let buffer = PixelBuffer(width: image.size.width, height: image.size.height, bytes: image.rgba)
        lastFrame = buffer
        window.platform.present(buffer)
    }

    package func surfaceDidResize() { compositor?.surfaceDidResize() }
    package func invalidate() { compositor?.invalidate() }

    package func readback() -> PixelBuffer? {
        if let compositor, let img = try? compositor.readback() {
            return PixelBuffer(width: img.size.width, height: img.size.height, bytes: img.rgba)
        }
        return lastFrame
    }
}
