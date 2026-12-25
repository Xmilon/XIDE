// XIDE: the terminal's tab beside the console: draws YcodeTerminal's runs on a
// grid and hands it the keyboard and the pointer.
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeTerminal
#if !os(macOS)
import OVPlatform

struct TerminalPane: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme
    @State private var surface = TerminalSurface()
    @FocusState private var focused: Bool

    var body: some View {
        let c = ShellColors(scheme)
        VStack(spacing: 0) {
            if !model.phone.isShown { AgentBar(model: model) }   // else it is over the iPhone's picture
            Canvas { ctx, size in surface.draw(&ctx, size: size, colors: c) }
                .background { GeometryReader { geo in
                    let origin = geo.frame(in: .global).origin
                    Color.clear.onChange(of: origin, initial: true) { _, o in surface.windowOrigin = o }
                } }
                .contentShape(Rectangle())
                .textSurfacePointer { e in
                    if case .down = e { focused = true }
                    surface.pointer(e)
                }
                .textSurfaceScroll { surface.scroll($0, at: $1) }
                .textSurface(surface, isEnabled: !model.overlayHasKeyboard)
                .focused($focused)
                .accessibilityLabel(tr("Terminal"))
                .shellTarget("terminal")
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button { surface.session?.clear(); focused = true } label: {
                    Image(systemName: "trash").font(.system(size: 15)).foregroundStyle(c.barIcon)
                }
                .buttonStyle(.plain)
                .help("Clear Terminal")
                .accessibilityLabel("Clear Terminal")
                .shellTarget("clear terminal")
                AgentButton(model: model)
                ConsoleTerminalTabs(model: model)
                DebugHalvesToggles(model: model)
            }
            .padding(.horizontal, CGFloat(WorkspaceChrome.bottomBarSideInset))
            .frame(height: CGFloat(WorkspaceChrome.bottomBarHeight))
        }
        .onChange(of: scheme, initial: true) { _, _ in
            surface.attach(model.terminal.session(in: model.assistantFolder), foreground: c.label, background: c.debugPane)
        }
        .task {
            // After the pass that shows the pane: the editor asks for the keyboard as it is laid out anew.
            try? await Task.sleep(nanoseconds: 150_000_000)
            focused = true
        }
    }
}

/// Owns the keyboard and draws the grid.
@MainActor
final class TerminalSurface: TextSurfaceClient {
    static let fontSize: CGFloat = 11   // the console's
    static let inset: CGFloat = 4

    private(set) var session: TerminalSession?
    var windowOrigin = CGPoint.zero
    private var connection: TextSurfaceConnection?
    private var isFocused = false
    private var marked = ""
    private var cell = CGSize(width: 7, height: 15)
    private var grid = (columns: 0, rows: 0, width: 0.0, height: 0.0)
    private var cursor = (column: 0, row: 0)
    private var tracking: CGFloat = 0
    private var scale: CGFloat = 0
    private var texts: [TerminalRun: GraphicsContext.ResolvedText] = [:]
    private var lastDraw = Date.distantPast
    private var drawPending = false
    private var click = (count: 0, time: -1.0, column: -1, row: -1)
    private var altCharacter: (text: String, time: Date)?

    func attach(_ s: TerminalSession, foreground: Color, background: Color) {
        session = s
        s.exitText = tr("[Process ended. Press Return to start again.]")
        s.onChange = { [weak self] in self?.changed() }
        s.onCopy = { ShellClipboard.copy($0) }
        s.setColors(foreground: Self.rgb(foreground), background: Self.rgb(background))
    }

    private static func rgb(_ c: Color) -> TerminalColor {
        let r = c.resolve(in: EnvironmentValues())
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return TerminalColor(byte(r.red), byte(r.green), byte(r.blue))
    }

    /// Draws at once after a pause (typing), else at most every `frameInterval`.
    private func changed() {
        guard !drawPending, connection != nil else { return }
        let wait = TerminalSession.frameInterval - Date().timeIntervalSince(lastDraw)
        if wait <= 0 { display(); return }
        drawPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            self?.drawPending = false
            self?.display()
        }
    }

    private func display() {
        lastDraw = Date()
        connection?.setNeedsDisplay()
    }

    // MARK: Drawing

    func draw(_ ctx: inout GraphicsContext, size: CGSize, colors c: ShellColors) {
        guard let session else { return }
        measure(ctx)
        let columns = Int((size.width - 2 * Self.inset) / cell.width), rows = Int((size.height - Self.inset) / cell.height)
        guard columns >= 2, rows >= 1 else { return }
        if grid.columns != columns || grid.rows != rows || !session.isStarted {
            grid = (columns, rows, Double(size.width), Double(size.height))
            // Not while drawing: both ask for a new picture.
            Task { @MainActor [grid] in
                session.resize(columns: grid.columns, rows: grid.rows, width: grid.width, height: grid.height)
                if !session.isStarted { session.start() }
            }
        }
        let f = session.frame()
        ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
        for (y, runs) in f.rows.enumerated() {
            for r in runs {
                if let b = r.style.background { ctx.fill(Path(rect(r.column, y, r.width)), with: .color(Self.color(b))) }
            }
        }
        for s in f.selection {
            ctx.fill(Path(rect(s.columns.lowerBound, s.row, s.columns.count)), with: .color(c.accent.opacity(0.35)))
        }
        for (y, runs) in f.rows.enumerated() {
            for r in runs where r.text != " " || r.style.underline || r.style.strikethrough { draw(r, row: y, &ctx) }
        }
        if let k = f.cursor {
            cursor = (k.column, k.row)
            drawCursor(k, f, &ctx, c)
        }
        if !marked.isEmpty {
            let t = ctx.resolve(Text(verbatim: marked).font(font()).tracking(tracking).underline().foregroundStyle(c.label))
            let o = rect(cursor.column, cursor.row, 1).origin
            ctx.fill(Path(CGRect(origin: o, size: CGSize(width: t.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width, height: cell.height))), with: .color(c.debugPane))
            ctx.draw(t, at: o, anchor: .topLeading)
        }
    }

    private func drawCursor(_ k: (column: Int, row: Int, shape: TerminalFrame.CursorShape), _ f: TerminalFrame, _ ctx: inout GraphicsContext, _ c: ShellColors) {
        let under = f.rows[k.row].first { $0.column <= k.column && k.column < $0.column + $0.width }
        var r = rect(k.column, k.row, under.map { $0.text.count == 1 ? $0.width : 1 } ?? 1)
        guard isFocused else {
            ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(c.label.opacity(0.6)), lineWidth: 1)
            return
        }
        switch k.shape {
        case .bar: r.size.width = 2
        case .underline: r.origin.y += r.height - 2; r.size.height = 2
        case .block: break
        }
        ctx.fill(Path(r), with: .color(c.label))
        guard k.shape == .block, let under else { return }
        let character = under.text.count == 1 ? under.text : String(Array(under.text)[k.column - under.column])
        guard character != " " else { return }
        let t = ctx.resolve(Text(verbatim: character).font(font(bold: under.style.bold)).foregroundStyle(c.debugPane))
        ctx.draw(t, at: r.origin, anchor: .topLeading)
    }

    private func draw(_ run: TerminalRun, row: Int, _ ctx: inout GraphicsContext) {
        if Self.drawShape(run.text, in: rect(run.column, row, run.width), .color(Self.color(run.style.foreground)), &ctx) { return }
        var key = run
        key.column = 0
        key.style.background = nil
        let text: GraphicsContext.ResolvedText
        if let t = texts[key] { text = t } else {
            var t = Text(verbatim: run.text).font(font(bold: run.style.bold)).tracking(tracking)
            if run.style.italic { t = t.italic() }
            text = ctx.resolve(t.foregroundStyle(Self.color(run.style.foreground)))
            if texts.count > 4000 { texts.removeAll(keepingCapacity: true) }
            texts[key] = text
        }
        let r = rect(run.column, row, run.width)
        ctx.draw(text, at: r.origin, anchor: .topLeading)
        for (isOn, y) in [(run.style.underline, r.maxY - 2), (run.style.strikethrough, r.midY)] where isOn {
            ctx.fill(Path(CGRect(x: r.minX, y: y, width: r.width, height: 1)), with: .color(Self.color(run.style.foreground)))
        }
    }

    /// A cell of whole pixels, so neighbouring backgrounds and lines meet.
    private func measure(_ ctx: GraphicsContext) {
        let s = max(1, ctx.environment.displayScale)
        guard s != scale else { return }
        scale = s
        texts.removeAll()
        let m = ctx.resolve(Text(verbatim: String(repeating: "M", count: 40)).font(font())).measure(in: CGSize(width: CGFloat.infinity, height: .infinity))
        let own = m.width / 40
        cell = CGSize(width: (own * s).rounded() / s, height: (m.height * s).rounded() / s)
        tracking = cell.width - own
    }

    private func font(bold: Bool = false) -> Font { .system(size: Self.fontSize, weight: bold ? .bold : .regular, design: .monospaced) }
    private func rect(_ column: Int, _ row: Int, _ width: Int) -> CGRect {
        CGRect(x: Self.inset + CGFloat(column) * cell.width, y: Self.inset + CGFloat(row) * cell.height, width: CGFloat(width) * cell.width, height: cell.height)
    }
    private static func color(_ c: TerminalColor) -> Color { Color(.sRGB, red: Double(c.red) / 255, green: Double(c.green) / 255, blue: Double(c.blue) / 255) }

    /// Box lines and blocks fill their cells to the edge, which a font's do not.
    private static func drawShape(_ text: String, in r: CGRect, _ shading: GraphicsContext.Shading, _ ctx: inout GraphicsContext) -> Bool {
        guard let s = text.unicodeScalars.first?.value, 0x2500...0x259F ~= s else { return false }
        var p = Path()
        func part(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            p.addRect(CGRect(x: r.minX + x * r.width, y: r.minY + y * r.height, width: w * r.width, height: h * r.height))
        }
        switch s {
        case 0x2580: part(0, 0, 1, 0.5)
        case 0x2581...0x2588: let h = CGFloat(s - 0x2580) / 8; part(0, 1 - h, 1, h)
        case 0x2589...0x258F: part(0, 0, CGFloat(0x2590 - s) / 8, 1)
        case 0x2590: part(0.5, 0, 0.5, 1)
        case 0x2594: part(0, 0, 1, 0.125)
        case 0x2595: part(0.875, 0, 0.125, 1)
        case 0x2596...0x259F:
            // Quarters: 1 top left, 2 top right, 4 bottom left, 8 bottom right.
            let quarters = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14][Int(s - 0x2596)]
            for i in 0..<4 where quarters & (1 << i) != 0 { part(CGFloat(i % 2) / 2, CGFloat(i / 2) / 2, 0.5, 0.5) }
        default:
            // Arms: 1 left, 2 right, 4 up, 8 down.
            let arms: [UInt32: Int] = [0x2500: 3, 0x2502: 12, 0x250C: 10, 0x2510: 9, 0x2514: 6, 0x2518: 5, 0x251C: 14, 0x2524: 13,
                                       0x252C: 11, 0x2534: 7, 0x253C: 15, 0x256D: 10, 0x256E: 9, 0x256F: 5, 0x2570: 6]
            guard let a = arms[s] else { return false }
            let x = r.midX.rounded(.down), y = r.midY.rounded(.down)
            if 0x256D...0x2570 ~= s {
                let from = CGPoint(x: a & 1 != 0 ? r.minX : r.maxX, y: y + 0.5), to = CGPoint(x: x + 0.5, y: a & 4 != 0 ? r.minY : r.maxY)
                p.move(to: from)
                p.addQuadCurve(to: to, control: CGPoint(x: x + 0.5, y: y + 0.5))
                ctx.stroke(p, with: shading, lineWidth: 1)
                return true
            }
            if a & 3 != 0 {
                let left = a & 1 != 0 ? r.minX : x, right = a & 2 != 0 ? r.maxX : x + 1
                p.addRect(CGRect(x: left, y: y, width: right - left, height: 1))
            }
            if a & 12 != 0 {
                let top = a & 4 != 0 ? r.minY : y, bottom = a & 8 != 0 ? r.maxY : y + 1
                p.addRect(CGRect(x: x, y: top, width: 1, height: bottom - top))
            }
        }
        ctx.fill(p, with: shading)
        return true
    }

    // MARK: Pointer

    private func place(_ p: CGPoint) -> (column: Int, row: Int) {
        (Int(((p.x - Self.inset) / cell.width).rounded(.down)), Int(((p.y - Self.inset) / cell.height).rounded(.down)))
    }

    func pointer(_ e: TextSurfacePointerEvent) {
        let m = Self.modifiers(connection?.pointerModifiers ?? [])
        switch e {
        case .down(let p, let t):
            let at = place(p)
            click = (at == (click.column, click.row) && t - click.time < 0.4 ? click.count % 3 + 1 : 1, t, at.column, at.row)
            session?.pointer(.press, column: at.column, row: at.row, clicks: click.count, modifiers: m)
        case .moved(let p, _):
            let at = place(p)
            session?.pointer(.drag, column: at.column, row: at.row, modifiers: m)
        case .up(let p, _):
            let at = place(p)
            session?.pointer(.release, column: at.column, row: at.row, modifiers: m)
        case .cancelled: break
        }
    }

    func scroll(_ d: CGSize, at p: CGPoint) -> Bool {
        let at = place(p)
        session?.scroll(lines: Double(d.height / cell.height), column: at.column, row: at.row)
        return true
    }

    // MARK: Keyboard

    private static func modifiers(_ m: KeyModifiers) -> TerminalModifiers {
        var r: TerminalModifiers = []
        if m.contains(.shift) { r.insert(.shift) }
        if m.contains(.option) { r.insert(.option) }
        if m.contains(.control) { r.insert(.control) }
        return r
    }

    func surfaceConnected(_ c: TextSurfaceConnection?) { connection = c }

    func surfaceInsertText(_ text: String) {
        marked = ""
        // Alt with a letter was sent as a key; the desktop may send its text too.
        if let a = altCharacter, a.text == text, Date().timeIntervalSince(a.time) < 0.05 { return }
        session?.type(text)
    }

    func surfaceSetMarkedText(_ text: String, cursor: Int) {
        marked = text
        connection?.setNeedsDisplay()
    }

    func surfaceHandleKey(_ e: KeyEvent) -> Bool {
        guard e.isDown, let session else { return false }
        if e.modifiers.contains(.command) { return false }   // the desktop's and the app's
        if !marked.isEmpty { return true }   // the input method's
        let m = Self.modifiers(e.modifiers)
        let named: String
        switch e.key {
        case .character(let ch):
            // Ctrl belongs to the program in the terminal, Ctrl-Shift to the app.
            if m.isSuperset(of: [.control, .shift]) {
                switch ch.lowercased() {
                case "c": surfacePerform(.copy); return true
                case "v": surfacePerform(.paste); return true
                default: return false
                }
            }
            if m.contains(.option) { altCharacter = (String(ch), Date()) }
            return session.press(.character(ch), modifiers: m)
        case .space: return session.press(.character(" "), modifiers: m)
        case .return: named = "Enter"
        case .escape: named = "Escape"
        case .backspace: named = "Backspace"
        case .tab:
            if m.contains(.control) { return false }
            named = "Tab"
        case .deleteForward: named = "Delete"
        case .leftArrow: named = "ArrowLeft"
        case .rightArrow: named = "ArrowRight"
        case .upArrow: named = "ArrowUp"
        case .downArrow: named = "ArrowDown"
        case .home: named = "Home"
        case .end: named = "End"
        case .pageUp, .pageDown:
            if m == .shift {
                session.scrollPages(e.key == .pageUp ? 1 : -1)
                return true
            }
            named = e.key == .pageUp ? "PageUp" : "PageDown"
        case .function(let n): named = "F\(n)"
        case .clear, .other: return false
        }
        return session.press(.named(named), modifiers: m)
    }

    var surfaceCaretRect: CGRect { rect(cursor.column, cursor.row, 1).offsetBy(dx: windowOrigin.x, dy: windowOrigin.y) }

    func surfaceFocusChanged(_ focused: Bool) {
        isFocused = focused
        if !focused { marked = "" }
        connection?.setNeedsDisplay()
    }

    func surfaceCanPerform(_ command: TextSurfaceCommand) -> Bool {
        switch command {
        case .copy: session?.hasSelection ?? false
        case .paste: connection?.hasClipboardText ?? false
        case .selectAll: session != nil
        case .undo, .redo, .cut, .delete: false
        }
    }

    func surfacePerform(_ command: TextSurfaceCommand) {
        switch command {
        case .copy: if let t = session?.selectedText, !t.isEmpty { connection?.clipboardText = t }
        case .paste: if let t = connection?.clipboardText { session?.paste(t) }
        case .selectAll: session?.selectAll()
        case .undo, .redo, .cut, .delete: break
        }
    }
}
#endif

/// Switches the debug area's right half between the console and the terminal.
struct ConsoleTerminalTabs: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        #if !os(macOS)
        HStack(spacing: 2) {
            tab("Console", shows: false)
            tab("Terminal", shows: true)
        }
        #endif
    }

    private func tab(_ title: String, shows: Bool) -> some View {
        let c = ShellColors(scheme), on = model.terminal.isShown == shows
        return Button { model.showTerminal(shows) } label: {
            Text(verbatim: tr(title)).font(ShellFonts.small).foregroundStyle(on ? c.label : c.secondaryLabel).lineLimit(1).fixedSize()
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background { if on { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.popUpFill) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .shellTarget("tab \(title.lowercased())")
    }
}
