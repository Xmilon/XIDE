#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeSimFeatures

/// Ycode ▸ Open Developer Tool ▸ Accessibility Inspector on Linux
/// (`specs/ide/accessibility-inspector.md`), one to one with the macOS
/// `AccessibilityInspectorWindowController`: the bar (target and process
/// menus, Target an element, refresh, the contrast calculator, the
/// Inspection / Audit / Settings switcher), the target's screen at the left
/// with the highlights, the section at the right. Sizes, symbols and texts come from
/// `AXInspectorLayout` / `AXInspectorConstants` (YcodeIDECore).
struct AccessibilityInspectorWindowView: View {
    var model: ShellAXInspectorModel
    @Environment(\.colorScheme) private var scheme

    static var windowSize: CGSize { CGSize(width: AXInspectorLayout.windowWidth, height: AXInspectorLayout.windowHeight) }

    var body: some View {
        let c = ShellColors(scheme)
        let _ = model.revision
        VStack(spacing: 0) {
            AXInspectorBar(model: model)
            Hairline(color: c.separator)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    AXInspectorScreen(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(verbatim: tr(model.core.status)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, CGFloat(AXInspectorLayout.screenPadding))
                        .frame(height: CGFloat(AXInspectorLayout.statusHeight))
                        .shellTarget("axinspect status")
                }
                .frame(width: CGFloat(AXInspectorLayout.screenColumnWidth))
                .background(c.sidebar)
                Hairline(color: c.separator, vertical: true)
                ZStack(alignment: .top) {
                    ScrollView(.vertical) {
                        AXInspectorPanes(model: model).padding(.top, 8).padding(.bottom, 16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shellTarget("axinspect pane")
                    if let note = model.core.note {
                        Text(verbatim: tr(note)).font(.system(size: CGFloat(AXInspectorLayout.captionFontSize), weight: .medium))
                            .foregroundStyle(c.secondaryLabel)
                            .frame(maxWidth: .infinity, minHeight: CGFloat(AXInspectorLayout.statusHeight))
                            .background(c.content)
                            .shellTarget("axinspect note")
                    }
                }
            }
        }
        .frame(minWidth: CGFloat(AXInspectorLayout.minWidth), minHeight: CGFloat(AXInspectorLayout.minHeight))
        .background(c.content)
        .onKeyPress(.space, phases: .down) { press in
            // ⌥Space toggles inspection mode (docs).
            guard press.modifiers == .option else { return .ignored }
            model.core.isInspecting.toggle()
            return .handled
        }
        .onKeyPress("c", phases: .down) { press in
            // ⌥⌘C: the contrast calculator (§6).
            guard press.modifiers == [.option, .command] else { return .ignored }
            model.core.isCalculatorShown.toggle()
            return .handled
        }
        .onKeyPress(.leftArrow, phases: .down) { press in
            guard press.modifiers == [.control, .command] else { return .ignored }
            model.core.selectPrevious()
            return .handled
        }
        .onKeyPress(.rightArrow, phases: .down) { press in
            guard press.modifiers == [.control, .command] else { return .ignored }
            model.core.selectNext()
            return .handled
        }
        .shellTarget("axinspect")
    }
}

// MARK: - Bar

/// The target and process menus, Target an element and refresh at the
/// left; the calculator and the section switcher at the right, as the
/// macOS window's unified toolbar.
struct AXInspectorBar: View {
    var model: ShellAXInspectorModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let core = model.core
        let _ = model.revision
        HStack(spacing: 8) {
            Menu {
                ForEach(core.targets) { t in
                    Button(tr(t.title)) { model.choose(t) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: core.targets.isEmpty ? tr(core.targetTitle) : core.targetTitle).font(ShellFonts.row).foregroundStyle(core.targets.isEmpty ? c.secondaryLabel : c.label).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(c.chevron)
                }
                .padding(.horizontal, 8)
                .frame(width: CGFloat(AXInspectorLayout.targetMenuWidth), height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(c.popUpFill))
            }
            .menuStyle(.borderlessButton)
            .disabled(core.targets.isEmpty)
            .shellTarget("axinspect target")
            Menu {
                ForEach(core.processes, id: \.self) { p in
                    Button(p) { core.process = p }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: core.process).font(ShellFonts.row).foregroundStyle(core.target == nil ? c.secondaryLabel : c.label).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(c.chevron)
                }
                .padding(.horizontal, 8)
                .frame(width: CGFloat(AXInspectorLayout.processMenuWidth), height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(c.popUpFill))
            }
            .menuStyle(.borderlessButton)
            .disabled(core.target == nil)
            .shellTarget("axinspect process")
            barButton(AXInspectorLayout.pointerSymbol, AXInspectorConstants.pointerHelp, on: core.isInspecting, enabled: core.snapshot != nil,
                      target: "axinspect pointer") { core.isInspecting.toggle() }
            barButton(AXInspectorLayout.refreshSymbol, AXInspectorConstants.refreshHelp, target: "axinspect refresh") { model.refresh() }
            Spacer(minLength: 12)
            barButton(AXInspectorLayout.calculatorSymbol, "\(AXInspectorConstants.calculatorMenu) (\(AXInspectorConstants.calculatorKey))",
                      on: core.isCalculatorShown, target: "axinspect calculator button") { core.isCalculatorShown.toggle() }
            HStack(spacing: 0) {
                ForEach(AXInspectorModel.Pane.allCases, id: \.rawValue) { p in
                    barButton(p.symbol, p.title, on: core.pane == p, target: "axinspect pane \(p.title)") { core.pane = p }
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(c.popUpFill))
            .shellTarget("axinspect panes")
        }
        .padding(.horizontal, 14)
        .frame(height: CGFloat(AXInspectorLayout.toolbarHeight))
        .shellTarget("axinspect bar")
    }

    func barButton(_ symbol: String, _ help: String, on: Bool = false, enabled: Bool = true, target: String, _ action: @escaping () -> Void) -> some View {
        let c = ShellColors(scheme)
        return Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? c.accent : (enabled ? c.toolbarIcon : c.tertiaryLabel))
                .frame(width: 30, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? c.accent.opacity(0.15) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(tr(help))
        .accessibilityLabel(tr(help))
        .shellTarget(target)
    }
}

// MARK: - Screen

/// The target's screen fitted to the column, with the highlights; while
/// inspecting the pointer highlights the element under it and a click
/// selects it.
struct AXInspectorScreen: View {
    var model: ShellAXInspectorModel
    @Environment(\.colorScheme) private var scheme

    static func screenRect(_ info: AXInspectorScreenInfo?, in size: CGSize) -> CGRect {
        guard let info else { return .zero }
        let pad = AXInspectorLayout.screenPadding
        let fit = AXInspectorLayout.screenFit(width: info.screenWidth, height: info.screenHeight,
                                              in: (Double(size.width) - 2 * pad, Double(size.height) - 2 * pad))
        return CGRect(x: (Double(size.width) - fit.width) / 2, y: (Double(size.height) - fit.height) / 2, width: fit.width, height: fit.height)
    }

    static func color(_ k: AXInspectorModel.HighlightKind) -> Color {
        let c = k == .issue ? AXInspectorConstants.issueHighlight : AXInspectorConstants.selectionHighlight
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b).opacity(k == .hover ? 0.7 : 1)
    }

    var body: some View {
        let c = ShellColors(scheme)
        let core = model.core
        let _ = model.revision
        GeometryReader { geo in
            let r = Self.screenRect(core.snapshot?.info, in: geo.size)
            let info = core.snapshot?.info
            let scale = info.map { Double(r.width) / max(1, $0.screenWidth) } ?? 1
            let image = core.pixels.flatMap { Image(rgbaPixels: $0.rgba, width: $0.width, height: $0.height, scale: CGFloat($0.scale)) }
            ZStack {
                if info == nil {
                    Text(verbatim: tr(core.target == nil ? AXInspectorConstants.noTargets : "")).font(ShellFonts.row).foregroundStyle(c.secondaryLabel)
                } else {
                    Canvas { ctx, _ in
                        let corner = CGFloat(AXInspectorLayout.screenCornerRadius * Double(r.width) / 300)
                        let shape = Path(roundedRect: r, cornerRadius: corner)
                        var inner = ctx
                        inner.clip(to: shape)
                        inner.fill(Path(r), with: .color(.white))
                        if let image { inner.draw(image, in: r) }
                        for h in core.highlights {
                            let f = h.frame
                            let v = CGRect(x: r.minX + f.x * scale - 1, y: r.minY + f.y * scale - 1, width: f.width * scale + 2, height: f.height * scale + 2)
                            let p = Path(roundedRect: v, cornerRadius: 3)
                            inner.fill(p, with: .color(Self.color(h.kind).opacity(AXInspectorLayout.highlightFillOpacity)))
                            inner.stroke(p, with: .color(Self.color(h.kind)), lineWidth: CGFloat(AXInspectorLayout.highlightStroke))
                        }
                        ctx.stroke(shape, with: .color(c.separator), lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let p) = phase, r.contains(p) else { core.endHover(); return }
                        core.hover(x: Double(p.x - r.minX) / scale, y: Double(p.y - r.minY) / scale)
                    }
                    .onTapGesture(coordinateSpace: .local) { p in
                        guard r.contains(p) else { return }
                        core.click(x: Double(p.x - r.minX) / scale, y: Double(p.y - r.minY) / scale)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityLabel("Screen")
        .shellTarget("axinspect screen")
    }
}
#endif
