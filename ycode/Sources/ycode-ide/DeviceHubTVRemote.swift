#if os(Linux)
import Foundation
import SwiftUI
import YcodeDeviceModel
import YcodeDeviceViews
import YcodeIDEShell
import YcodeRemoteViewer

/// An Apple TV's on-screen remote in the Linux IDE's Device Hub (b7-tvos;
/// docs/beta7/b7-tvos.md §2.2): the shapes the macOS hub and the device
/// window draw (`TVRemoteGeometry.paints`), beside the TV picture where the
/// shared geometry puts it, the pressed control in the accent colour. The
/// canvas's pointer reaches it through the session (`RemoteDeviceSession`'s
/// remote hooks).
enum DeviceHubTVRemote {
    static func draw(in ctx: inout GraphicsContext, layout l: ViewerLayout, pressed: TVRemoteControl?, dark: Bool) {
        guard let r = l.geometry.remote else { return }
        let w = l.window(r)
        let g = TVRemoteGeometry(rect: CGRect(x: w.x, y: w.y, width: w.width, height: w.height))
        for p in g.paints(pressed: pressed, dark: dark) {
            switch p {
            case .fill(let pts, let c, let a):
                ctx.fill(path(pts, closed: true), with: .color(Color(chromeHex: c, opacity: a)))
            case .stroke(let pts, let width, let closed, let c, let a):
                ctx.stroke(path(pts, closed: closed), with: .color(Color(chromeHex: c, opacity: a)),
                           style: StrokeStyle(lineWidth: CGFloat(width), lineCap: .round, lineJoin: .round))
            }
        }
    }

    static func path(_ pts: [TVRemoteGeometry.Point], closed: Bool) -> Path {
        var p = Path()
        for (i, q) in pts.enumerated() {
            let c = CGPoint(x: q.x, y: q.y)
            if i == 0 { p.move(to: c) } else { p.addLine(to: c) }
        }
        if closed { p.closeSubpath() }
        return p
    }
}

/// More Actions ▸ Show / Hide Remote for an Apple TV (the macOS View menu's item).
struct DeviceHubTVMenuItems: View {
    var model: DeviceHubShellModel
    var device: DeviceHubDevice

    var body: some View {
        if device.spec.family == .tv {
            Button(tr(model.showsRemote ? "Hide Remote" : "Show Remote")) { model.perform(.toggleRemote) }
        }
    }
}

/// Keys on a TV in the hub's canvas: the arrows, Return, Escape and Space
/// are the remote's buttons (down and up); other keys are typed.
/// The canvas takes the keyboard when a live TV appears and whenever its
/// remote is pressed (OpenViews gives a plain view focus only this way).
struct DeviceHubTVKeys: ViewModifier {
    var screen: DeviceHubScreen
    var isTV: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if isTV {
            content
                .focusable()
                .focused($focused)
                .onAppear { focused = true }
                .onChange(of: screen.remotePressed) { _, p in if p != nil { focused = true } }
                .onKeyPress(phases: [.down, .up]) { press in
                    guard !press.modifiers.contains(.command) else { return .ignored }
                    let ch = press.key.character
                    let usage = DeviceHubScreen.usage(namedKey: ch)
                    screen.tvKey(usage: usage, character: usage == nil ? press.characters.first : nil, down: press.phase == .down)
                    return .handled
                }
        } else {
            content
        }
    }
}
#endif
