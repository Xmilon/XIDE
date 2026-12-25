// The Linux Device Hub's row glyph (device-hub.md §5.2): OpenViews' phone
// for phones and the families Ycode has no Linux drawing for yet, and for an
// Apple TV Ycode's own television, the macOS hub's `DeviceGlyph.tv` shape
// (a wide screen outline on a short stand, the screen lit while it runs;
// b7-tvos). No Apple artwork.

#if !os(macOS) && canImport(SwiftUI)
import Foundation
import SwiftUI
import YcodeDeviceModel

public struct HubRowGlyph: View {
    public let family: DeviceFamily
    public let color: Color
    public let lit: Bool
    public let size: CGFloat

    public init(family: DeviceFamily, color: Color, lit: Bool, size: CGFloat) {
        (self.family, self.color, self.lit, self.size) = (family, color, lit, size)
    }

    public var body: some View {
        if family == .tv {
            // 13 points tall at a 1.45 aspect, as the macOS row draws it.
            let h = (size * 13 / 18).rounded(), w = (h * 1.45).rounded()
            Canvas { ctx, sz in Self.drawTV(in: &ctx, size: sz, color: color, lit: lit) }
                .frame(width: w, height: h)
        } else {
            ChromeGlyph(name: "iphone", color: color, size: size)
        }
    }

    /// The television: the screen above a stand (its bottom 18 %), a 1.3-point line.
    public static func drawTV(in ctx: inout GraphicsContext, size: CGSize, color: Color, lit: Bool) {
        let line: CGFloat = 1.3
        let stand = (size.height * 0.18).rounded()
        let body = CGRect(x: line / 2, y: line / 2, width: size.width - line, height: size.height - line - stand)
        let r = min(body.width, body.height) * 0.10
        var foot = Path()
        foot.move(to: CGPoint(x: body.midX - body.width * 0.22, y: size.height - line / 2))
        foot.addLine(to: CGPoint(x: body.midX + body.width * 0.22, y: size.height - line / 2))
        ctx.stroke(foot, with: .color(color), style: StrokeStyle(lineWidth: line, lineCap: .round))
        ctx.stroke(Path(roundedRect: body, cornerRadius: r), with: .color(color), style: StrokeStyle(lineWidth: line))
        let screen = body.insetBy(dx: 2.4, dy: 2.4)
        if lit, screen.width > 0, screen.height > 0 {
            ctx.fill(Path(roundedRect: screen, cornerRadius: max(0, r - 1.2)), with: .color(color.opacity(0.55)))
        }
    }
}
#endif
