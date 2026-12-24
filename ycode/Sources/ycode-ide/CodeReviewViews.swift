import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// Code Review's controls in the debug bar (P-067, P-135; the AppKit
/// `CodeReviewBar`): "‹ n changes ›", then the left source, the swap
/// glyph and the right source. Shown only while Code Review is on.
struct CodeReviewBarView: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let r = model.codeReview
        if r.isOn {
            let c = ShellColors(scheme)
            HStack(spacing: 6) {
                Button { model.stepReviewChange(forward: false) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)).foregroundStyle(c.barIcon)
                }
                .buttonStyle(.plain).help("Previous Change").disabled(r.changes.isEmpty)
                .shellTarget("review previous")
                Text(verbatim: tr(r.stepperTitle)).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1).fixedSize()
                    .shellTarget("review count")
                Button { model.stepReviewChange(forward: true) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(c.barIcon)
                }
                .buttonStyle(.plain).help("Next Change").disabled(r.changes.isEmpty)
                .shellTarget("review next")
                Rectangle().fill(c.separator).frame(width: 1, height: 14)
                Text(verbatim: { if case .commit = r.leftSource { r.leftSource.title } else if case .branch = r.leftSource { r.leftSource.title } else { tr(r.leftSource.title) } }()).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1).fixedSize()
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 10)).foregroundStyle(c.barIcon)
                Text(verbatim: { if case .commit = r.rightSource { r.rightSource.title } else if case .branch = r.rightSource { r.rightSource.title } else { tr(r.rightSource.title) } }()).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1).fixedSize()
                    .shellTarget("review right source")
            }
            .shellTarget("review bar")
        }
    }
}

/// The assistant pane's mode pop-up at the start of its jump bar (P-067;
/// the AppKit assistant's): every mode in the reference's groups, the
/// unavailable ones disabled, the current one checked.
struct AssistantModeMenu: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let off = model.disabledAssistantModeTitles
        let current = model.assistantModeTitle
        Menu {
            ForEach(Array(AssistantModeCatalog.groups.enumerated()), id: \.offset) { i, group in
                if i > 0 { Divider() }
                ForEach(group, id: \.self) { title in
                    Toggle(isOn: Binding(get: { title == current }, set: { _ in model.setAssistantMode(title: title) })) {
                        Label(tr(title), systemImage: AssistantModeCatalog.glyph(title))
                    }
                    .disabled(off.contains(title))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: AssistantModeCatalog.glyph(current)).font(.system(size: 11))
                Text(verbatim: tr(current)).font(ShellFonts.small).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .semibold))
            }
            .foregroundStyle(c.label)
            .fixedSize()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Assistant mode")
        .shellTarget("assistant mode")
    }
}

/// The change bar's commands (P-135) in a popover anchored to the bar, the
/// changed range outlined while it is open (B7-F14, `ChangeBarPopover`).
struct ChangeBarMenuLayer: View {
    var model: WorkspaceShellModel
    let controller: SourceEditorController

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let region = model.changeBarPopoverRegion {
                ChangeBarPopoverLayer(model: model, controller: controller, region: region)
            }
            AuthorsDetailsAnchor(model: model, controller: controller)   // P-073 (CommitDetailsPopoverView.swift)
        }
    }
}

/// The open change bar popover: a click outside closes it, the outline
/// sits around the range's lines, the body to the right of the bar with
/// its arrow pointing at it.
struct ChangeBarPopoverLayer: View {
    var model: WorkspaceShellModel
    let controller: SourceEditorController
    let region: SourceChangeRegion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = controller
        let P = ChangeBarPopover.self
        let lines = P.lines(of: region)
        let firstTop = c.lineTop(lines.lowerBound - 1) - c.top
        let lastBottom = c.lineTop(lines.upperBound) - c.top
        let textLeft = CGFloat(EditorAnnotationLook.changeBarX + EditorAnnotationLook.changeBarWidth) + 3
        let o = P.outline(region: region, firstTop: Double(firstTop), lastBottom: Double(lastBottom),
                          textWidth: Double(c.viewport.width - textLeft))
        let barTop = region.kind == .deleted ? firstTop - 3 : firstTop
        let barHeight = region.kind == .deleted ? 6 : max(6, lastBottom - firstTop)
        let items = model.changeBarItems(line: region.firstLine)
        let size = P.bodySize(count: items.count)
        let ah = CGFloat(PopoverMetrics.arrowHeight)
        let midY = barTop + barHeight / 2
        let x = CGFloat(EditorAnnotationLook.changeBarX + EditorAnnotationLook.changeBarWidth)
        let y = max(0, min(midY - CGFloat(size.height) / 2, c.viewport.height - CGFloat(size.height)))
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { model.closeChangeBarPopover() }
                .shellTarget("change bar outside")
            RoundedRectangle(cornerRadius: CGFloat(P.outlineCorner))
                .stroke(Color(popoverHex: P.outlineColor), lineWidth: CGFloat(P.outlineWidth))
                .frame(width: CGFloat(o.width), height: CGFloat(o.height))
                .offset(x: textLeft + CGFloat(o.x), y: CGFloat(o.y))
                .allowsHitTesting(false)
                .shellTarget("change range outline")
            ChangeBarPopoverBody(model: model, items: items, line: region.firstLine, arrowY: midY - y, dark: scheme == .dark)
                .frame(width: CGFloat(size.width) + ah, height: CGFloat(size.height))
                .offset(x: x, y: y)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeyPress(.escape) { model.closeChangeBarPopover(); return .handled }
    }
}

/// The popover's body: the arrow on its left pointing at the bar, one row
/// per command, the row under the pointer highlighted.
struct ChangeBarPopoverBody: View {
    var model: WorkspaceShellModel
    var items: [ChangeBarMenu.Item]
    var line: Int
    var arrowY: CGFloat
    var dark: Bool
    @State private var hovered: Int?

    var body: some View {
        let P = ChangeBarPopover.self
        let ah = CGFloat(PopoverMetrics.arrowHeight)
        let shape = LeadingArrowPopoverShape(arrowTipY: arrowY)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { pair in
                let (i, item) = pair
                Text(tr(item.title))
                    .font(.system(size: CGFloat(P.fontSize)))
                    .foregroundStyle(item.isEnabled ? (hovered == i ? Color.white : Color.primary) : Color.secondary)
                    .padding(.leading, CGFloat(P.titleInset))
                    .frame(width: CGFloat(P.width) - 10, height: CGFloat(P.rowHeight), alignment: .leading)
                    .background {
                        if hovered == i, item.isEnabled {
                            RoundedRectangle(cornerRadius: 4).fill(Color(popoverHex: PopoverMaterial.highlight(dark: dark)))
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { hovered = $0 ? i : (hovered == i ? nil : hovered) }
                    .onTapGesture { if item.isEnabled { model.performChangeBarAction(item.action, line: line) } }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(tr(item.title))
                    .shellTarget("change bar popover " + item.title)
            }
        }
        .padding(.vertical, CGFloat(P.verticalPadding))
        .padding(.horizontal, 5)
        .padding(.leading, ah)
        .background {
            shape.fill(Color(popoverHex: PopoverMaterial.chooserBody(dark: dark)))
                .shadow(color: Color.black.opacity(dark ? 0.45 : 0.18), radius: 14, y: 5)
                .overlay { shape.stroke(Color(popoverHex: PopoverMaterial.popoverEdge(dark: dark)), lineWidth: 1) }
        }
    }
}

/// A popover body with its arrow on the left edge, pointing left at
/// `arrowTipY` (the HIG's arrow towards the control that opened it).
struct LeadingArrowPopoverShape: Shape {
    var arrowTipY: CGFloat

    func path(in r: CGRect) -> Path {
        let m = PopoverMetrics.self
        let aw = CGFloat(m.arrowWidth), ah = CGFloat(m.arrowHeight)
        guard r.width.isFinite, r.height.isFinite, r.width > ah + 8, r.height >= aw + 4 else { return Path() }
        let body = CGRect(x: r.minX + ah, y: r.minY, width: r.width - ah, height: r.height)
        let k = min(CGFloat(m.cornerRadius), body.width / 2, (body.height - aw) / 2)
        let tip = min(max(r.minY + arrowTipY, body.minY + k + aw / 2), body.maxY - k - aw / 2)
        var p = Path()
        p.move(to: CGPoint(x: body.minX + k, y: body.minY))
        p.addLine(to: CGPoint(x: body.maxX - k, y: body.minY))
        p.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.minY + k), radius: k)
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - k))
        p.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.maxX - k, y: body.maxY), radius: k)
        p.addLine(to: CGPoint(x: body.minX + k, y: body.maxY))
        p.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.maxY - k), radius: k)
        p.addLine(to: CGPoint(x: body.minX, y: tip + aw / 2))
        p.addLine(to: CGPoint(x: r.minX, y: tip))
        p.addLine(to: CGPoint(x: body.minX, y: tip - aw / 2))
        p.addLine(to: CGPoint(x: body.minX, y: body.minY + k))
        p.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.minX + k, y: body.minY), radius: k)
        p.closeSubpath()
        return p
    }
}

/// The source editor's change-bar column and Authors column: a press on
/// a change bar opens its menu instead of moving the caret (P-135); a
/// press on an Authors block opens its commit's details popover (P-073).
@MainActor
enum EditorColumnsClick {
    static func handle(_ p: CGPoint, controller c: SourceEditorController, model: WorkspaceShellModel) -> Bool {
        guard c.document.path == model.document?.path, let line = c.lineNumber(at: p) else { return false }
        if model.authors.isShown, p.x >= c.viewport.width - CGFloat(AuthorsColumn.width), let e = model.authors.entry(atLine: line) {
            model.authors.select(e)
            Task { await model.openAuthorDetails(line: line) }   // the commit details popover
            return true
        }
        let right = CGFloat(EditorAnnotationLook.changeBarX + EditorAnnotationLook.changeBarWidth) + 3
        guard p.x >= 0, p.x <= right else { return false }
        return model.openChangeBarMenu(line: line)
    }

    /// The Authors block under the pointer (its hover fill).
    static func hover(_ phase: HoverPhase, controller c: SourceEditorController, model: WorkspaceShellModel) {
        guard model.authors.isShown else { return }
        var line: Int?
        if case .active(let p) = phase, p.x >= c.viewport.width - CGFloat(AuthorsColumn.width),
           let n = c.lineNumber(at: p), let e = model.authors.entry(atLine: n) {
            line = e.firstLine
        }
        if model.authors.hoveredLine != line { model.authors.hoveredLine = line }
    }
}
