import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

// Data tips in the Linux IDE (P-124): while the debugger is paused, the
// pointer resting on a variable in the source editor shows its value in an
// opaque tip anchored at the word, just below it (B7-F14,
// `DataTipLayout.tipFrame`), the word in a grey dashed outline, fading in
// from +540 to +752 ms on an "ease" curve (`specs/ide/workflows-observed.md`
// §8). The model is `ShellDataTips` (YcodeIDEShell) over `DataTipController`
// (YcodeIDECore), the same one the macOS IDE draws
// (`YcodeUI/Debug/DataTipPopover.swift`); the rows are the variables
// view's (`VariableRowView`).

/// The editor's pointer for data tips (`SourceEditorView`'s hover) and the
/// frame timer.
@MainActor
enum DataTipHover {
    /// The pointer over the editor (viewport points).
    static func hover(_ phase: HoverPhase, controller c: SourceEditorController, model: WorkspaceShellModel) {
        let tips = model.debug.dataTips
        let path = c.document.path
        var point: CGPoint?
        var hit: (DataTipExpression, CGRect)?
        if case .active(let p) = phase {
            point = p
            if p.x >= c.gutterWidth { hit = expression(at: p, in: c) }
        }
        let buffer = c.buffer
        tips.pointer(over: hit?.0, wordRect: hit?.1 ?? .zero, file: path, point: point, text: { buffer.text }, language: buffer.language,
                     origin: CGPoint(x: c.left, y: c.top), revision: buffer.textRevision, source: AnyHashable(ObjectIdentifier(c)))
        // The frames run against the hover's own editor (its scroll origin
        // and text revision).
        if tips.belongs(to: AnyHashable(ObjectIdentifier(c))) { schedule(c, tips) }
    }

    /// The expression whose word is under `p`, and the word's rectangle
    /// (viewport points). Reads the pointer's line only.
    static func expression(at p: CGPoint, in c: SourceEditorController) -> (DataTipExpression, CGRect)? {
        let doc = c.buffer.document
        let o = c.offset(at: p)
        guard c.buffer.length > 0 else { return nil }
        let n = doc.line(containing: min(o, c.buffer.length - 1))
        let lr = doc.lineRange(n)
        let line = String(decoding: doc.units[lr], as: UTF16.self)
        for k in [o, o - 1] where k >= lr.lowerBound && k < lr.upperBound {
            guard var e = DataTipExpression.candidate(at: k - lr.lowerBound, in: line) else { continue }
            e.word.location += lr.lowerBound
            e.range.location += lr.lowerBound
            let a = c.symbolAnchor(e.word.location), b = c.symbolAnchor(e.word.location + e.word.length)
            guard abs(a.y - b.y) < 0.5 else { continue }   // a word wrapped over two rows
            let r = CGRect(x: a.x, y: a.y, width: max(1, b.x - a.x), height: c.lineHeight)
            guard r.insetBy(dx: -0.5, dy: 0).contains(p) else { continue }
            return (e, r)
        }
        return nil
    }

    /// Runs `frame` while the tip needs it: every frame during the hover
    /// and the fade, every 0.1 s while shown (a scroll or an edit closes it).
    static func schedule(_ c: SourceEditorController, _ tips: ShellDataTips) {
        guard tips.needsFrames else { return }
        let fire: @MainActor () -> Void = { [weak c, weak tips] in
            guard let c, let tips else { return }
            if tips.frame(origin: CGPoint(x: c.left, y: c.top), revision: c.buffer.textRevision) { schedule(c, tips) }
        }
        #if !os(macOS)
        c.connection?.setTimer(tips, after: tips.frameInterval, fire: fire)
        #else
        DispatchQueue.main.asyncAfter(deadline: .now() + tips.frameInterval) { MainActor.assumeIsolated { fire() } }
        #endif
    }
}

/// The tip over the editor: the rows in the anchored popover, above the
/// word (below when the editor has no room above), at the fade's opacity.
struct DataTipLayer: View {
    var model: WorkspaceShellModel
    let controller: SourceEditorController
    /// The body's size as laid out (without the arrow).
    @State private var bodySize = CGSize(width: DataTipLayout.minWidth, height: 30)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tips = model.debug.dataTips
        let dark = scheme == .dark
        let c = ShellColors(scheme)
        GeometryReader { geo in
            // Over the editor the pointer is in, focused pane or not (B7-FIX-DEBUG).
            if tips.isPresented, tips.file == controller.document.path, tips.belongs(to: AnyHashable(ObjectIdentifier(controller))), !tips.rows.isEmpty {
                let cap = CGFloat(Double(DataTipLayout.maxVisibleRows) * DataTipLayout.rowHeight + 2 * DataTipLayout.verticalPadding)
                let fit = Self.fit(symbol: tips.wordRect, body: CGSize(width: bodySize.width, height: min(bodySize.height, cap)),
                                   rows: tips.rows, editor: geo.size)
                let outline = DataTipLayout.wordOutline(tips.wordRect)
                let shape = RoundedRectangle(cornerRadius: CGFloat(DataTipLayout.cornerRadius))
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .stroke(Color(popoverHex: DataTipLayout.wordOutlineColor),
                                style: StrokeStyle(lineWidth: CGFloat(DataTipLayout.wordOutlineWidth), dash: DataTipLayout.wordOutlineDash.map { CGFloat($0) }))
                        .frame(width: outline.width, height: outline.height)
                        .shellTarget("datatip word outline")
                        .offset(x: outline.minX, y: outline.minY)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                        .allowsHitTesting(false)
                    let rows = DataTipRowsView(rows: tips.rows, colors: c, toggle: { id, on in tips.setExpanded(id, on) },
                                               quickLook: { tips.controller.quickLookText }, printDescription: { tips.printDescription() })
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { s in
                            if s.width.isFinite, s.height.isFinite, abs(s.width - bodySize.width) > 0.5 || abs(s.height - bodySize.height) > 0.5 { bodySize = s }
                        }
                    Group {
                        // Past `maxVisibleRows` the rows scroll inside the
                        // body (popovers.md §4.2's overlay scroller); they
                        // were cut (B7-FIX-DEBUG).
                        if DataTipLayout.scrolls(rowCount: tips.rows.count) {
                            ScrollView(.vertical) { rows }
                                .frame(width: bodySize.width, height: max(1, fit.frame.height))
                                .shellTarget("datatip scroll")
                        } else {
                            rows
                        }
                    }
                        .frame(height: max(1, fit.frame.height), alignment: .top)
                        .clipShape(shape)
                        .background {
                            // B7-F14: opaque, no arrow.
                            shape.fill(Color(popoverHex: DataTipLayout.bodyFill(dark: dark)))
                                .shadow(color: Color.black.opacity(dark ? 0.45 : 0.18), radius: 6, y: 2)
                                .overlay { shape.stroke(Color(popoverHex: DataTipLayout.bodyEdge(dark: dark)), lineWidth: 1) }
                        }
                        .onContinuousHover { phase in
                            if case .active = phase { tips.pointerOverTip(true) } else { tips.pointerOverTip(false) }
                            DataTipHover.schedule(controller, tips)
                        }
                        .opacity(tips.opacity)
                        .shellTarget("datatip popover")
                        .frame(width: fit.frame.width, height: fit.frame.height, alignment: .topLeading)
                        .offset(x: fit.frame.minX, y: fit.frame.minY)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
        }
        .allowsHitTesting(tips.isPresented)
    }

    /// The tip's frame for the word's rectangle in the editor (B7-F14,
    /// `DataTipLayout.tipFrame`): just below the word, its first row's text
    /// under the word; above when there is no room below; inside the editor.
    static func fit(symbol: CGRect, body: CGSize, rows: [DataTipRow], editor: CGSize) -> (edge: PopoverEdge, frame: CGRect) {
        let visible = CGRect(origin: .zero, size: editor)
        let t = DataTipLayout.tipFrame(word: symbol, body: body, rows: rows, visible: visible)
        // Never taller than the room on its side.
        let room = t.edge == .below ? visible.maxY - t.frame.minY : symbol.minY - CGFloat(DataTipLayout.wordGap)
        var f = t.frame
        if f.height > room {
            if t.edge == .above { f.origin.y += f.height - max(1, room) }
            f.size.height = max(1, room)
        }
        return (t.edge, f)
    }
}

/// The rows: the variables view's look (`DataTipLayout`): a triangle for an
/// aggregate, the name, ": Type" and " = " in the secondary colour, the value.
struct DataTipRowsView: View {
    var rows: [DataTipRow]
    var colors: ShellColors
    var toggle: (String, Bool) -> Void
    var quickLook: () -> String?
    var printDescription: () -> Void

    var body: some View {
        let m = DataTipLayout.self
        let c = colors
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: m.disclosureColumn(rows) > 0 ? CGFloat(m.disclosureGap) : 0) {
                    Group {
                        if m.disclosureColumn(rows) == 0 {
                            EmptyView()
                        } else if row.isExpandable {
                            Button { toggle(row.id, !row.isExpanded) } label: {
                                Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8, weight: .semibold)).foregroundStyle(c.chevron)
                                    .frame(width: CGFloat(m.disclosureWidth), height: CGFloat(m.rowHeight))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tr(row.isExpanded ? "Collapse" : "Expand"))
                            .shellTarget("datatip disclosure \(row.id)")
                        } else {
                            Color.clear.frame(width: CGFloat(m.disclosureWidth), height: CGFloat(m.rowHeight))
                        }
                    }
                    .padding(.leading, CGFloat(Double(row.level) * m.indent))
                    (Text(verbatim: row.name).foregroundStyle(c.label)
                        + Text(verbatim: row.typePart).foregroundStyle(c.secondaryLabel)
                        + Text(verbatim: row.valueText == nil ? "" : " = ").foregroundStyle(c.secondaryLabel)
                        + Text(verbatim: row.valueText ?? "").foregroundStyle(c.label))   // B7-F15: an aggregate's summary too
                        .font(.system(size: CGFloat(m.fontSize)))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if m.showsValueButtons(row) {
                        // Quick Look (eye) and Print Description ("i"), as the
                        // variables bar's (`QuickLookButton`, `BarIcon`).
                        HStack(spacing: CGFloat(m.buttonGap)) {
                            QuickLookButton(text: quickLook, target: "datatip quick look")
                                .frame(width: CGFloat(m.buttonSize), height: CGFloat(m.buttonSize))
                            Button { printDescription() } label: { BarIcon("info.circle", size: 13) }
                                .buttonStyle(.plain)
                                .frame(width: CGFloat(m.buttonSize), height: CGFloat(m.buttonSize))
                                .help("Print Description")
                                .accessibilityLabel("Print Description")
                                .shellTarget("datatip print description")
                        }
                        .padding(.leading, CGFloat(m.buttonGap))
                    }
                }
                .frame(height: CGFloat(m.rowHeight))
                .contentShape(Rectangle())
                .onTapGesture { if row.isExpandable { toggle(row.id, !row.isExpanded) } }
                .shellTarget("datatip row \(row.id)")
            }
        }
        .padding(.horizontal, CGFloat(m.horizontalPadding))
        .padding(.vertical, CGFloat(m.verticalPadding))
        .frame(minWidth: CGFloat(m.minWidth), maxWidth: CGFloat(m.maxWidth), alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        // `.contain`: the rows and triangles stay elements of their own
        // (and automation targets).
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Data Tip")
    }
}
