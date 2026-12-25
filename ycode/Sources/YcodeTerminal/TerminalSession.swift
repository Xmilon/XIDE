// XIDE: a terminal in the debug area. SwiftTerm (MIT) parses the output, keeps
// the screen and the scrollback and owns the pty; this file runs the user's
// shell in it and turns the screen into runs of equally styled text, which the
// view draws (ycode-ide/TerminalPane.swift).
import Foundation
import SwiftTerm
import YcodeSubprocess

public struct TerminalColor: Hashable, Sendable {
    public var red, green, blue: UInt8
    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) { (self.red, self.green, self.blue) = (red, green, blue) }

    init(_ c: SwiftTerm.Color) { self.init(UInt8(c.red >> 8), UInt8(c.green >> 8), UInt8(c.blue >> 8)) }
    var term: SwiftTerm.Color { SwiftTerm.Color(red: UInt16(red) * 257, green: UInt16(green) * 257, blue: UInt16(blue) * 257) }
    func mixed(with o: TerminalColor) -> TerminalColor {
        func m(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Int(a) * 3 + Int(b) * 2) / 5) }
        return TerminalColor(m(red, o.red), m(green, o.green), m(blue, o.blue))
    }
}

public struct TerminalStyle: Hashable, Sendable {
    public var foreground: TerminalColor
    /// nil: the terminal's own background.
    public var background: TerminalColor?
    public var bold = false, italic = false, underline = false, strikethrough = false
}

/// Neighbouring cells drawn at once.
public struct TerminalRun: Hashable, Sendable {
    public var column: Int
    public var width: Int
    public var text: String
    public var style: TerminalStyle
}

public struct TerminalFrame: Sendable {
    public enum CursorShape: Sendable { case block, underline, bar }
    public var columns = 0
    public var rows: [[TerminalRun]] = []
    public var cursor: (column: Int, row: Int, shape: CursorShape)?
    /// The selected columns of visible rows.
    public var selection: [(row: Int, columns: Range<Int>)] = []

    /// Plain text, for tests and drivers.
    public var text: String {
        rows.map { runs in
            var line = "", column = 0
            for r in runs {
                line += String(repeating: " ", count: max(0, r.column - column)) + r.text
                column = r.column + r.width
            }
            return line
        }.joined(separator: "\n")
    }
}

public enum TerminalKey: Sendable, Equatable {
    /// A key named as in the W3C's list ("ArrowUp", "Enter", "F5").
    case named(String)
    case character(Character)
}

public struct TerminalModifiers: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let shift = Self(rawValue: 1), option = Self(rawValue: 2), control = Self(rawValue: 4)
}

public enum TerminalPointerAction: Sendable { case press, drag, release }

@MainActor
public final class TerminalSession {
    /// Drawing at most this often keeps heavy output cheap.
    public static let frameInterval = 1.0 / 30
    static let exitNote = "[Process ended. Press Return to start again.]"

    /// Called on the main actor when there is something new to draw.
    public var onChange: () -> Void = {}
    /// Text a program puts on the clipboard (OSC 52). Reading it is refused.
    public var onCopy: (String) -> Void = { _ in }
    public private(set) var isRunning = false
    /// Started once; an ended program waits for Return.
    public private(set) var isStarted = false
    /// The words after the ended program's screen, in the interface's language.
    public var exitText = TerminalSession.exitNote

    private let terminal: Terminal
    private let selection: SelectionService
    private let host: TerminalHost
    private var process: LocalProcess?
    private let directory: String
    private let command: [String]?
    private var held: TerminalFrame?
    private var reportsDrag = false
    private var wheel = 0.0

    /// `command` replaces the user's shell (tests).
    public init(directory: String, command: [String]? = nil) {
        self.directory = directory
        self.command = command
        let host = TerminalHost()
        self.host = host
        var options = TerminalOptions.default
        options.scrollback = 10_000
        options.enableRectangularAreaChecksum = false   // programs must not read the screen back
        options.enableSixelReported = false   // pictures are not drawn
        terminal = Terminal(delegate: host, options: options)
        selection = SelectionService(terminal: terminal, exclusiveEnd: true)
        host.session = self
    }

    // MARK: Process

    public func start() {
        guard process == nil else { return }
        #if os(Windows)
        let environment = WindowsEnvironment.forOtherPrograms(ProcessInfo.processInfo.environment)
        let shell = command?.first ?? SearchPath.find("pwsh") ?? SearchPath.find("powershell") ?? "cmd.exe"
        #else
        let environment = ProcessInfo.processInfo.environment
        let shell = command?.first ?? environment["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/bash"
        #endif
        let p = LocalProcess(delegate: host)
        host.connect(p, terminal: terminal, selection: selection)
        process = p
        isRunning = true
        isStarted = true
        let own = environment.merging(["TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "XIDE"]) { $1 }
        p.startProcess(executable: shell, args: Array(command?.dropFirst() ?? []), environment: own.map { "\($0)=\($1)" }, currentDirectory: directory)
    }

    public func stop() { process?.terminate() }

    fileprivate func ended(_ p: LocalProcess) {
        guard p === process else { return }
        process = nil
        isRunning = false
        // A program that was killed leaves its screen and modes behind.
        terminal.terminalLock.withLock { terminal.feed(text: "\u{1b}[?1049l\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?2004l\u{1b}[?25h\u{1b}[<u\u{1b}[0m\r\n\(exitText)\r\n") }
        onChange()
    }

    /// The view's size in cells and points.
    public func resize(columns: Int, rows: Int, width: Double, height: Double) {
        let columns = max(2, min(columns, 1000)), rows = max(1, min(rows, 1000))
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(columns),
                           ws_xpixel: UInt16(clamping: Int(width)), ws_ypixel: UInt16(clamping: Int(height)))
        host.setSize(size)
        terminal.terminalLock.withLock {
            if terminal.cols != columns || terminal.rows != rows { terminal.resize(cols: columns, rows: rows) }
        }
        _ = process?.updateWindowSize(&size)
        onChange()
    }

    /// The 16 base colours that read well on a light and on a dark background.
    private static let palettes: (light: [UInt32], dark: [UInt32]) = (
        [0x1F2328, 0xC0262D, 0x1F7A33, 0x8A6100, 0x1F5FC4, 0x8B3FB0, 0x0F7580, 0x6A7078,
         0x4B5158, 0xD9363E, 0x2A9142, 0xA87400, 0x2F74E0, 0xA455C9, 0x158C99, 0x8A9097],
        [0x3A3F46, 0xF0616D, 0x6CC67A, 0xE0B152, 0x6CA8F5, 0xCB8BE6, 0x57C2CE, 0xD0D4D9,
         0x7C838C, 0xFF8088, 0x8ADB95, 0xF2C96F, 0x8DBEFF, 0xDDA6F2, 0x7ADAE4, 0xF5F7F9])

    public func setColors(foreground: TerminalColor, background: TerminalColor) {
        let isDark = Int(background.red) + Int(background.green) + Int(background.blue) < 384
        let palette = (isDark ? Self.palettes.dark : Self.palettes.light).map { TerminalColor(UInt8($0 >> 16 & 255), UInt8($0 >> 8 & 255), UInt8($0 & 255)).term }
        terminal.terminalLock.withLock {
            terminal.installPalette(colors: palette)
            terminal.foregroundColor = foreground.term
            terminal.backgroundColor = background.term
        }
        onChange()
    }

    // MARK: Input

    public func type(_ text: String) {
        input { terminal.sendHostText(text) }
    }

    /// False when the key types text that arrives through `type`.
    public func press(_ key: TerminalKey, modifiers: TerminalModifiers) -> Bool {
        if !isRunning {
            if key == .named("Enter") { start(); return true }
            return false
        }
        let name: String, code: String
        switch key {
        case .named(let n): (name, code) = (n, n)
        case .character(let c):
            guard !modifiers.isDisjoint(with: [.control, .option]) else { return false }
            (name, code) = (c.lowercased(), "")
        }
        var used = false
        input { used = terminal.sendHostKey(key: name, code: code, modifiers: modifiers.rawValue, eventType: 1, text: nil) != 0 }
        return used
    }

    /// Types a line and presses Return.
    public func run(_ line: String) {
        start()   // a terminal that was never on the screen does not run yet, and would lose the line
        type(line)
        _ = press(.named("Enter"), modifiers: [])
    }

    public func paste(_ text: String) {
        // allowUnsafe: the user asked for this paste. Control characters are still taken out.
        input { terminal.sendHostTextPaste(text, allowUnsafe: true) }
    }

    private func input(_ send: () -> Void) {
        guard isRunning else { return }
        terminal.terminalLock.withLock {
            selection.selectNone()
            send()
        }
        terminal.scrollViewport(Int.max)
        onChange()
    }

    // MARK: Pointer

    /// `clicks`: 2 selects words, 3 lines. Shift selects also while a program follows the mouse.
    public func pointer(_ action: TerminalPointerAction, column: Int, row: Int, clicks: Int = 1, modifiers: TerminalModifiers = []) {
        let (columns, rows) = terminal.terminalLock.withLock { (terminal.cols, terminal.rows) }
        let column = max(0, min(column, columns - 1)), row = max(0, min(row, rows - 1))
        if action == .press { reportsDrag = isRunning && !modifiers.contains(.shift) && terminal.terminalLock.withLock { terminal.hostPointerModes & 7 != 0 } }
        if reportsDrag {
            let kind: TerminalMouseAction = action == .press ? .press : action == .drag ? .move : .release
            terminal.terminalLock.withLock { _ = terminal.sendHostMouse(action: kind, button: .left, modifiers: modifiers.rawValue, col: column, row: row, pixelX: 0, pixelY: 0) }
            return
        }
        switch action {
        case .press:
            if clicks == 1, !modifiers.contains(.shift) { terminal.updateSelection(selection, action: 2) }
            terminal.updateSelection(selection, action: 0, column: column, row: row, mode: modifiers.contains(.shift) ? 3 : UInt32(min(clicks, 3) - 1))
        case .drag: terminal.updateSelection(selection, action: 1, column: column, row: row)
        case .release: break
        }
        onChange()
    }

    /// `lines`: positive scrolls towards older output; parts of a line add up.
    public func scroll(lines: Double, column: Int, row: Int) {
        wheel += lines
        let whole = Int(wheel)
        guard whole != 0 else { return }
        wheel -= Double(whole)
        let modes = terminal.terminalLock.withLock { terminal.hostPointerModes }
        let steps = min(abs(whole), 20)
        if isRunning, modes & 7 != 0 {
            terminal.terminalLock.withLock {
                for _ in 0..<steps {
                    _ = terminal.sendHostMouse(action: .wheel, button: whole > 0 ? .wheelUp : .wheelDown, modifiers: 0,
                                               col: max(0, min(column, terminal.cols - 1)), row: max(0, min(row, terminal.rows - 1)), pixelX: 0, pixelY: 0)
                }
            }
        } else if isRunning, modes & 0x100 != 0 {   // full screen programs without mouse support: arrow keys
            let key = whole > 0 ? "ArrowUp" : "ArrowDown"
            terminal.terminalLock.withLock { for _ in 0..<steps { terminal.sendHostKey(key: key, code: key, modifiers: 0, eventType: 1, text: nil) } }
        } else {
            terminal.scrollViewport(-whole)
            onChange()
        }
    }

    public func scrollPages(_ pages: Int) {
        terminal.scrollViewport(-pages * max(1, terminal.terminalLock.withLock { terminal.rows } - 1))
        onChange()
    }

    // MARK: Selection

    public var selectedText: String { terminal.selectionText(selection) }
    public var hasSelection: Bool { terminal.selectionState(selection).active }
    public func selectAll() { terminal.updateSelection(selection, action: 3); onChange() }

    public func clear() {
        terminal.terminalLock.withLock { terminal.feed(text: "\u{1b}[3J") }
        if isRunning { _ = press(.character("l"), modifiers: .control) } else { onChange() }
    }

    // MARK: Drawing

    /// The visible screen. While a program is in the middle of a frame
    /// (synchronized output) this is the last whole one.
    public func frame() -> TerminalFrame {
        let s = terminal.makeRenderSnapshot(scope: .full)
        terminal.terminalLock.withLock { terminal.clearUpdateRange() }
        if s.synchronizedOutputActive, let held { return held }
        var f = TerminalFrame(columns: s.cols)
        let colors = Palette(s)
        f.rows = s.lines.map { Self.runs($0.cells, colors) }
        if !s.cursor.hidden {
            let shape: TerminalFrame.CursorShape
            switch s.cursor.style {
            case .blinkBlock, .steadyBlock: shape = .block
            case .blinkUnderline, .steadyUnderline: shape = .underline
            case .blinkBar, .steadyBar: shape = .bar
            }
            f.cursor = (min(s.cursor.x, s.cols - 1), s.cursor.y, shape)
        }
        let selected = terminal.selectionState(selection)
        if selected.active { f.selection = selected.spans.map { ($0.row, $0.startColumn..<$0.endColumn) } }
        held = f
        return f
    }

    struct Palette {
        let colors: [TerminalColor], foreground: TerminalColor, background: TerminalColor, reversed: Bool
        init(_ s: TerminalRenderSnapshot) {
            colors = s.palette.map(TerminalColor.init)
            foreground = TerminalColor(s.foregroundColor)
            background = TerminalColor(s.backgroundColor)
            reversed = s.reverseVideo
        }

        func style(_ a: Attribute) -> TerminalStyle {
            func rgb(_ c: Attribute.Color, isForeground: Bool) -> TerminalColor? {
                switch c {
                case .ansi256(let i):
                    // Bold text in one of the eight base colours is the bright one, as in xterm.
                    let i = isForeground && a.style.contains(.bold) && i < 8 ? Int(i) + 8 : Int(i)
                    return colors.indices.contains(i) ? colors[i] : nil
                case .trueColor(let r, let g, let b): return TerminalColor(r, g, b)
                case .defaultColor: return isForeground ? foreground : nil
                case .defaultInvertedColor: return isForeground ? background : nil
                }
            }
            var fg = rgb(a.fg, isForeground: true) ?? foreground
            var bg = rgb(a.bg, isForeground: false)
            if a.style.contains(.inverse) != reversed { (fg, bg) = (bg ?? background, fg) }
            if a.style.contains(.dim) { fg = fg.mixed(with: bg ?? background) }
            if a.style.contains(.invisible) { fg = bg ?? background }
            return TerminalStyle(foreground: fg, background: bg, bold: a.style.contains(.bold), italic: a.style.contains(.italic),
                                 underline: a.style.contains(.underline) || a.underlineStyle != .none, strikethrough: a.style.contains(.crossedOut))
        }
    }

    /// Joins cells of one style. Nearly only ASCII is joined: other characters may
    /// come from another font with another width, so each gets its own place.
    static func runs(_ cells: [RenderSnapshotCell], _ palette: Palette) -> [TerminalRun] {
        var out: [TerminalRun] = []
        var last: (attribute: Attribute, style: TerminalStyle)?
        var open = false
        for (column, cell) in cells.enumerated() where cell.width > 0 {
            let style: TerminalStyle
            if let last, last.attribute == cell.attribute { style = last.style } else {
                style = palette.style(cell.attribute)
                last = (cell.attribute, style)
            }
            let blank = cell.text.isEmpty || cell.text == " "
            if blank, style.background == nil, !style.underline, !style.strikethrough { open = false; continue }
            // Long lines and bars of one character are drawn as one piece.
            let ascii = blank || cell.text.utf8.count == 1, bar = cell.text == "─" || cell.text == "█"
            if open && ascii || bar && out.last?.text.last.map(String.init) == cell.text, let r = out.last, r.style == style, r.column + r.width == column {
                out[out.count - 1].text += blank ? " " : cell.text
                out[out.count - 1].width += 1
            } else {
                out.append(TerminalRun(column: column, width: Int(cell.width), text: blank ? " " : cell.text, style: style))
            }
            open = ascii
        }
        return out
    }
}

/// SwiftTerm's callbacks. They come from the pty's queue, some while the
/// terminal's lock is held, so they only pass things on.
final class TerminalHost: TerminalDelegate, LocalProcessDelegate, @unchecked Sendable {
    @MainActor weak var session: TerminalSession?
    private let lock = NSLock()
    private var size = winsize(ws_row: 25, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    private var process: LocalProcess?
    private var terminal: Terminal?
    private var selection: SelectionService?
    private var isAnnounced = false

    func connect(_ p: LocalProcess, terminal: Terminal, selection: SelectionService) {
        lock.withLock { (process, self.terminal, self.selection) = (p, terminal, selection) }
    }

    func setSize(_ s: winsize) { lock.withLock { size = s } }

    /// One message to the main actor for any amount of output.
    private func changed() {
        guard lock.withLock({ if isAnnounced { return false }; isAnnounced = true; return true }) else { return }
        Task { @MainActor in
            self.lock.withLock { self.isAnnounced = false }
            self.session?.onChange()
        }
    }

    // MARK: LocalProcessDelegate

    func dataReceived(slice: ArraySlice<UInt8>) {
        let (t, s) = lock.withLock { (terminal, selection) }
        guard let t, let s else { return }
        t.feedPreservingSelection(slice, selection: s)
        changed()
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) { finish(source) }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        dataReceived(slice: Array("\(error)".utf8)[...])
        finish(source)
    }

    private func finish(_ source: LocalProcess) {
        lock.withLock { if process === source { (process, terminal, selection) = (nil, nil, nil) } }
        nonisolated(unsafe) let source = source
        Task { @MainActor in self.session?.ended(source) }
    }

    func getWindowSize() -> winsize { lock.withLock { size } }

    // MARK: TerminalDelegate

    func send(source: Terminal, data: ArraySlice<UInt8>) { lock.withLock { process }?.send(data: data) }
    func synchronizedOutputChanged(source: Terminal, active: Bool) { if !active { changed() } }
    func terminalControlBytesForPaste(source: Terminal) -> Set<UInt8> {
        lock.withLock { process }?.terminalControlBytesForPaste() ?? TerminalPasteControls.approximateTerminalControlBytes
    }
    func clipboardCopy(source: Terminal, content: TerminalData) {
        let text = String(decoding: content, as: UTF8.self)
        Task { @MainActor in self.session?.onCopy(text) }
    }
}
