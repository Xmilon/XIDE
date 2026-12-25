// A device's frame and live screen: Device Hub's (DeviceHubCanvas.swift) and the iPhone's (PhoneMirrorView.swift).
#if !os(macOS)
import Foundation
import SwiftUI
import YcodeDeviceModel
import YcodeDeviceViews
import YcodeIDEShell
import YcodeRemoteViewer

/// The device's frame and screen in the canvas, from the shared geometry
/// laid out by `ViewerLayout` (the device window's drawing, in OpenViews).
struct DeviceHubFrameDrawing: View {
    var layout: ViewerLayout
    var picture: DeviceScreenPicture?
    var problem: String?
    /// An Apple TV's remote: the control drawn pressed (DeviceHubTVRemote.swift).
    var remotePressed: TVRemoteControl?
    @Environment(\.colorScheme) private var scheme

    static func color(_ hex: UInt32) -> Color { Color(chromeHex: hex) }

    static func path(_ pts: [(Double, Double)]) -> Path {
        var p = Path()
        for (i, q) in pts.enumerated() {
            if i == 0 { p.move(to: CGPoint(x: q.0, y: q.1)) } else { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
        }
        p.closeSubpath()
        return p
    }

    var body: some View {
        let image = picture.flatMap { Image(rgbaPixels: $0.rgba, width: $0.width, height: $0.height, scale: CGFloat(layout.pixelDensity)) }
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                let l = layout, g = l.geometry
                typealias P = DeviceFrameGeometry.Palette
                let poly = { (r: CGRect, radii: CornerRadii, steps: Int) in Self.path(ViewerLayout.roundedPolygon(l.window(r), radii: radii, scale: l.scale, steps: steps)) }
                if !g.bandRings.isEmpty {
                    if let step = g.hingeStep { ctx.fill(poly(step, g.hingeStepRadii, 10), with: .color(Self.color(P.step))) }
                    for b in g.buttons where !b.flush { ctx.fill(poly(b.rect, CornerRadii(all: 1.5), 3), with: .color(Self.color(P.button))) }
                    for ring in g.bandRingRects { ctx.fill(poly(ring.rect, ring.radii, 10), with: .color(Self.color(ring.color))) }
                    for b in g.buttons where b.flush {
                        let r = l.window(b.rect)
                        ctx.fill(Path(CGRect(x: r.x, y: r.y, width: r.width, height: r.height)), with: .color(Self.color(P.flushButton)))
                    }
                } else if g.body != g.screen {
                    for b in g.buttons {
                        let r = l.window(b.rect)
                        ctx.fill(Path(CGRect(x: r.x, y: r.y, width: r.width, height: r.height)), with: .color(Color(chromeHex: 0x45464B)))
                    }
                    ctx.fill(poly(g.body, g.bodyRadii, 10), with: .color(Color(chromeHex: 0x4C4C54)))
                    let body = l.window(g.body)
                    let inner = ViewerRect(x: body.x + 1.5, y: body.y + 1.5, width: body.width - 3, height: body.height - 3)
                    ctx.fill(Self.path(ViewerLayout.roundedPolygon(inner, radii: g.bodyRadii.grown(by: -1.5 / max(l.scale, 0.01)), scale: l.scale)),
                             with: .color(Color(chromeHex: 0x0F0F12)))
                }
                let screenPath = Self.path(ViewerLayout.roundedPolygon(l.screen, radii: g.screenRadii, scale: l.scale, steps: 12))
                ctx.fill(screenPath, with: .color(.black))
                if let image {
                    var inner = ctx
                    inner.clip(to: screenPath)
                    // On whole pixels at its own size: the painter then copies it instead of rescaling every frame.
                    let s = l.screen, d = max(l.pixelDensity, 0.01)
                    if let p = picture, abs(Double(p.width) - s.width * d) < 1, abs(Double(p.height) - s.height * d) < 1 {
                        inner.draw(image, in: CGRect(x: (s.x * d).rounded() / d, y: (s.y * d).rounded() / d, width: Double(p.width) / d, height: Double(p.height) / d))
                    } else {
                        inner.draw(image, in: CGRect(x: s.x, y: s.y, width: s.width, height: s.height))
                    }
                }
                if let shade = g.shadedArea {
                    let r = l.window(shade)
                    ctx.fill(Path(CGRect(x: r.x, y: r.y, width: r.width, height: r.height)), with: .color(Color.black.opacity(0.35)))
                }
                #if !os(Windows)
                DeviceHubTVRemote.draw(in: &ctx, layout: l, pressed: remotePressed, dark: scheme == .dark)
                #endif
            }
            if let problem {
                let s = layout.screen
                Text(verbatim: tr(problem)).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(width: max(10, s.width - 24))
                    .offset(x: s.x + 12, y: s.y + s.height / 2 - 8)
                    .shellTarget("hub screen problem")
            }
        }
    }
}
#endif
