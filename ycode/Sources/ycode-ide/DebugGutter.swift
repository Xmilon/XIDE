import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
#if !os(macOS)
import OVPlatform
#endif

/// The debugger in the source editor (`specs/ide/debug.md`,
/// `reference-ui-4.md` §5.2): breakpoints in the gutter (a tag pointing
/// right behind the line number, pale when disabled or deactivated, darker
/// when customized), the stopped line's green band with its mark at the
/// gutter's edge, and the stop's annotation at the line's end.
@MainActor
enum DebugGutter {
    /// Wires the editor's gutter gestures to the open file's breakpoints.
    static func connect(_ c: SourceEditorController, model: WorkspaceShellModel) {
        let path = c.document.path
        c.onGutterClick = { [weak model] line in model?.debug.gutterClick(file: path, line: line) }
        c.onGutterDrag = { [weak model] from, to in model?.debug.gutterDrag(file: path, from: from, to: to) }
        c.hasBreakpoint = { [weak model] line in model?.debug.breakpoints.breakpoint(file: path, line: line) != nil }
        c.onGutterDoubleClick = { [weak model, weak c] line in
            guard let model, let c else { return }
            model.debug.editBreakpoint(file: path, line: line, anchor: anchor(c, line: line))
        }
    }

    /// What the breakpoint editor's arrow points at, in window points: the
    /// centre of the line's breakpoint marker (P-126, §8,
    /// `BreakpointEditorLayout.anchor`).
    static func anchor(_ c: SourceEditorController, line: Int) -> CGRect {
        BreakpointEditorLayout.anchor(markerMidX: Double(c.windowOrigin.x + markerMidX(numberRight: c.numberRight)),
                                      lineTop: Double(c.windowOrigin.y + c.lineTop(line - 1) - c.top), lineHeight: Double(c.lineHeight))
    }

    /// The marker's left edge and its centre, from the editor's left edge.
    static let markerMinX: CGFloat = 2
    static func markerMidX(numberRight: CGFloat) -> CGFloat { (markerMinX + arrowTipX(numberRight: numberRight)) / 2 }

    /// The breakpoint tag's tip, from the editor's left edge.
    static func arrowTipX(numberRight: CGFloat) -> CGFloat { numberRight + 7 }

    /// The pointer over the editor: the breakpoint under it in the gutter
    /// (its context menu replaces the editor's).
    static func hover(_ phase: HoverPhase, controller c: SourceEditorController, model: WorkspaceShellModel) {
        switch phase {
        case .active(let p): model.debug.pointerInGutter(file: c.document.path, line: p.x < c.gutterWidth ? c.lineNumber(at: p) : nil)
        case .ended: model.debug.pointerInGutter(file: c.document.path, line: nil)
        }
    }

    #if !os(macOS)
    /// ⌘-click (the Super key) on a breakpoint in the gutter opens its
    /// editor. True when the click was one.
    static func commandClick(_ p: CGPoint, modifiers m: KeyModifiers, controller c: SourceEditorController, model: WorkspaceShellModel) -> Bool {
        guard m.contains(.command), p.x < c.gutterWidth, let line = c.lineNumber(at: p),
              model.debug.breakpoints.breakpoint(file: c.document.path, line: line) != nil else { return false }
        model.debug.editBreakpoint(file: c.document.path, line: line, anchor: anchor(c, line: line))
        return true
    }
    #endif

    /// The breakpoint on a 1-based line, if any; true when one was drawn.
    @discardableResult
    static func drawBreakpoint(_ ctx: inout GraphicsContext, _ m: EditorDebugMarks, line: Int, top: CGFloat, lineHeight: CGFloat,
                               numberRight: CGFloat) -> Bool {
        guard let b = m.breakpoints[line] else { return false }
        let r = CGRect(x: markerMinX, y: top + 1, width: arrowTipX(numberRight: numberRight) - markerMinX, height: lineHeight - 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - 6, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX - 6, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        let base = b.isCustomized ? Color(.sRGB, red: 0, green: 80 / 255, blue: 166 / 255) : DebugColors.breakpoint
        ctx.fill(p, with: .color(base.opacity(b.isEnabled && m.breakpointsActive ? 1 : 0.35)))
        return true
    }

    /// The stopped (or selected frame's) line (P-127, §8): an 18-point band
    /// (dark #263D28, light #E5F8E5) from the gutter's right edge to the
    /// annotation.
    static func drawStoppedLine(_ ctx: inout GraphicsContext, _ m: EditorDebugMarks, lines: Range<Int>, top: (Int) -> CGFloat,
                                lineHeight: CGFloat, width: CGFloat) {
        guard let pc = m.pcLine, lines.contains(pc - 1) else { return }
        let dark = Self.isDark(ctx)
        let h = CGFloat(DebugAreaLook.pcBandHeight)
        var end = width
        if let text = m.annotation { end = annotationBox(&ctx, text: text, top: top(pc - 1), lineHeight: lineHeight, width: width, dark: dark).minX }
        ctx.fill(Path(CGRect(x: 0, y: top(pc - 1) + (lineHeight - h) / 2, width: max(0, end), height: h)),
                 with: .color(color(DebugAreaLook.pcBand(dark: dark))))
    }

    /// The stopped line's mark at the gutter's left edge.
    static func drawPCMark(_ ctx: inout GraphicsContext, _ m: EditorDebugMarks, line: Int, top: CGFloat, lineHeight: CGFloat) {
        guard m.pcLine == line else { return }
        ctx.fill(Path(CGRect(x: 0, y: top, width: 3, height: lineHeight)), with: .color(DebugColors.pcLine.opacity(0.9)))
    }

    /// "Thread 1: breakpoint 1.1 (1)" in full at the line's end (§8): dark
    /// #305833 with text #E8F9E8, light #BCEABC, a green "≡" handle
    /// (15 × 15) at its left.
    static func drawAnnotation(_ ctx: inout GraphicsContext, _ m: EditorDebugMarks, lines: Range<Int>, top: (Int) -> CGFloat,
                               lineHeight: CGFloat, width: CGFloat) {
        guard let pc = m.pcLine, let text = m.annotation, lines.contains(pc - 1) else { return }
        let dark = Self.isDark(ctx)
        let box = annotationBox(&ctx, text: text, top: top(pc - 1), lineHeight: lineHeight, width: width, dark: dark)
        let label = ctx.resolve(Self.label(text, dark: dark))
        let size = label.measure(in: CGSize(width: 10_000, height: lineHeight))
        ctx.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(color(DebugAreaLook.stopFill(dark: dark))))
        let hs = CGFloat(DebugAreaLook.stopHandleSize)
        drawHandle(&ctx, in: CGRect(x: box.minX + 2, y: box.midY - hs / 2, width: hs, height: hs))
        let x = box.minX + hs + CGFloat(DebugAreaLook.stopTextInset)
        ctx.draw(label, in: CGRect(x: x, y: box.minY + (box.height - size.height) / 2, width: size.width, height: size.height))
    }

    /// The annotation's box on its line, as both drawings place it.
    static func annotationBox(_ ctx: inout GraphicsContext, text: String, top: CGFloat, lineHeight: CGFloat, width: CGFloat, dark: Bool) -> CGRect {
        let size = ctx.resolve(label(text, dark: dark)).measure(in: CGSize(width: 10_000, height: lineHeight))
        let w = CGFloat(DebugAreaLook.stopLabelWidth(textWidth: Double(size.width.rounded(.up))))
        // P-127: in full, ending before the text area's right end (`DebugAreaLook`).
        let x = DebugAreaLook.stopLabelX(lineMinX: 0, lineMaxX: Double(width), rightEdge: nil, width: Double(w))
        let h = CGFloat(DebugAreaLook.pcBandHeight)
        return CGRect(x: CGFloat(x), y: top + (lineHeight - h) / 2, width: w, height: h)
    }

    static func label(_ text: String, dark: Bool) -> Text {
        Text(verbatim: text).font(.system(size: 11, weight: .medium)).foregroundStyle(color(DebugAreaLook.stopText(dark: dark)))
    }

    /// Three short green lines ("≡").
    static func drawHandle(_ ctx: inout GraphicsContext, in r: CGRect) {
        let w = r.width * 0.6
        for i in -1...1 {
            let bar = CGRect(x: r.midX - w / 2, y: r.midY + CGFloat(i) * 3.5 - 0.75, width: w, height: 1.5)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 0.75), with: .color(color(DebugAreaLook.stopHandleGreen)))
        }
    }

    static func color(_ c: ThemeColor) -> Color {
        Color(.sRGB, red: Double(c.red) / 255, green: Double(c.green) / 255, blue: Double(c.blue) / 255)
    }

    static func isDark(_ ctx: GraphicsContext) -> Bool { ctx.environment.colorScheme == .dark }
}
