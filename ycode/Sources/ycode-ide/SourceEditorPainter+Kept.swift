import Foundation
import SwiftUI
import YcodeEditorKit
import YcodeIDEShell
import YcodeSyntax

/// What the editor and its minimap drew before, kept so that scrolling only moves it.
@MainActor
final class EditorKeptDrawings {
    enum Part: Hashable {
        case runs([EditorRun])
        case number(Int, NumberInk)
    }
    enum NumberInk { case plain, current, onBreakpoint }

    /// What every line's drawing depends on besides its text.
    struct LineStyle: Equatable {
        let palette: SourcePalette
        let colors: ShellColors
        let preferences: Int
        let fontSize: Double
        let metrics: [CGFloat]
    }
    /// The same for the minimap; `rows` say which line a row shows.
    struct BarStyle: Equatable {
        let palette: SourcePalette
        let rows: [Int]
        let hidden: Set<Int>
        let metrics: [CGFloat]
    }

    let parts = KeptDrawings<Part>(limit: 4096)
    let bars = KeptDrawings<Int>(limit: 256)
    private var lineStyle: LineStyle?
    private var barStyle: BarStyle?

    func use(_ s: LineStyle) {
        guard s != lineStyle else { return }
        lineStyle = s
        parts.removeAll()
    }

    /// Rows in one part of the minimap.
    static let block = 32
    private var barLines: [Int] = []
    private var barsMade: TimeInterval = 0
    private var barsRefresh: Task<Void, Never>?

    /// While typing, only the part with the caret is drawn anew with each key; the rest (colours that change below) three times a
    /// second.
    func use(_ s: BarStyle, _ c: SourceEditorController) {
        let lines = c.linesKey, now = ProcessInfo.processInfo.systemUptime
        if s == barStyle, lines == barLines { return }
        if s == barStyle, now - barsMade < 0.3 {
            bars.remove(c.firstRow(of: c.buffer.caretLine) / Self.block)
            if barsRefresh == nil {
                barsRefresh = Task { [weak self, weak c] in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self?.barsRefresh = nil
                    c?.invalidate()
                }
            }
            return
        }
        barStyle = s
        barLines = lines
        barsMade = now
        bars.removeAll()
    }
}

extension SourceEditorPainter {
    func prepareKept() {
        let c = controller
        c.kept.use(.init(palette: palette, colors: colors, preferences: ShellPreferences.shared.revision, fontSize: Double(c.fontSize),
                         metrics: [c.layout.advance, c.cellTracking, c.lineHeight, c.textDrop, c.docCommentBaselineShift ?? -1]))
    }

    /// `drawRuns`, once for each text.
    func drawKeptRuns(_ ctx: inout GraphicsContext, _ runs: [EditorRun], at x: CGFloat, y: CGFloat, font f: Font) {
        controller.kept.parts.draw(.runs(runs), in: ctx, at: CGPoint(x: x, y: y)) { part in
            drawRuns(&part, runs, at: 0, y: 0, font: f)
        }
    }
}
