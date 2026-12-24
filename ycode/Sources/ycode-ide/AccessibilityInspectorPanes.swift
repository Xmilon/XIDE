#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeSimFeatures

/// The Accessibility Inspector's sections on Linux
/// (`specs/ide/accessibility-inspector.md` §3–§6), the rows the macOS
/// `AXInspectorPaneViews` builds: the contrast calculator when shown, then
/// Inspection (preview, navigation, Basic, Actions, Element, Hierarchy,
/// Notifications), Audit (Run Audit, Options, save, clear, the results and
/// their issues) or Settings (ten switches and Dynamic Type).
struct AXInspectorPanes: View {
    var model: ShellAXInspectorModel
    @Environment(\.colorScheme) private var scheme
    @State private var exporting = false
    typealias L = AXInspectorLayout
    typealias K = AXInspectorConstants

    var body: some View {
        let _ = model.revision
        VStack(alignment: .leading, spacing: 0) {
            if model.core.isCalculatorShown { AXContrastCalculatorView(model: model) }
            switch model.core.pane {
            case .inspection: inspection
            case .audit: audit
            case .settings: settings
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fileExporter(isPresented: $exporting, document: exporting ? AXReportFile(text: model.core.reportHTML()) : nil, contentType: .item,
                      defaultFilename: "Accessibility Audit.html") { result in
            guard case .success(let url) = result else { return }
            try? model.core.saveReport(to: url)
        }
    }

    var c: ShellColors { ShellColors(scheme) }

    func placeholder(_ s: String) -> some View {
        Text(verbatim: tr(s)).font(ShellFonts.row).foregroundStyle(c.secondaryLabel).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.top, 20).padding(.horizontal, CGFloat(L.contentPadding))
    }

    func iconButton(_ symbol: String, _ help: String, enabled: Bool = true, on: Bool = false, target: String? = nil,
                    _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13))
                .foregroundStyle(on ? c.accent : (enabled ? c.toolbarIcon : c.tertiaryLabel))
                .frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(tr(help))
        .accessibilityLabel(tr(help))
        .shellTarget(target ?? "axinspect button \(help)")
    }

    // MARK: Inspection (§3)

    @ViewBuilder var inspection: some View {
        let core = model.core
        if let why = core.unavailable {
            placeholder(core.target == nil ? K.noTargets : why)
        } else if let e = core.selected {
            let t = K.sectionTitles
            if core.isPreviewShown { preview(e) }
            navigationBar
            sectionHeader(t[0])
            if core.isOpen(t[0]) { ForEach(core.basicRows, id: \.title) { valueRow($0.title, $0.value) } }
            sectionHeader(t[1])
            if core.isOpen(t[1]) {
                ForEach(core.actions, id: \.name) { a in
                    HStack(spacing: 8) {
                        Text(verbatim: tr(a.title)).font(ShellFonts.row).foregroundStyle(c.secondaryLabel)
                            .frame(width: CGFloat(L.labelColumnWidth), alignment: .trailing)
                        Button(tr(K.perform)) { model.perform(a) }.buttonStyle(.bordered).controlSize(.small).accessibilityLabel("\(K.perform) \(a.title)")
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, CGFloat(L.contentPadding))
                    .frame(minHeight: 26)
                    .shellTarget("axinspect action \(a.name)")
                }
            }
            sectionHeader(t[2])
            if core.isOpen(t[2]) { ForEach(core.elementRows, id: \.title) { valueRow($0.title, $0.value) } }
            sectionHeader(t[3])
            if core.isOpen(t[3]) {
                HStack(spacing: 3) {
                    ForEach(Array(core.breadcrumb.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { Text(verbatim: "\u{203A}").font(ShellFonts.small).foregroundStyle(c.tertiaryLabel) }
                        Button { core.select(p.id) } label: {
                            Text(verbatim: p.role).font(.system(size: CGFloat(L.captionFontSize), weight: p.id == e.id ? .semibold : .regular))
                                .foregroundStyle(p.id == e.id ? c.label : c.secondaryLabel)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, CGFloat(L.contentPadding))
                .frame(minHeight: CGFloat(L.rowHeight))
                .shellTarget("axinspect breadcrumb")
                Spacer().frame(height: 4)
                ForEach(core.treeRows) { row in treeRow(row, selected: row.id == e.id) }
            }
            sectionHeader(t[4])
            if core.isOpen(t[4]) { notifications }
        } else {
            placeholder(core.target == nil ? K.noTargets : "No element selected")
        }
    }

    /// The element preview (§3.1): its part of the screen and what VoiceOver says.
    func preview(_ e: AXInspectorElement) -> some View {
        let core = model.core
        return VStack(spacing: 6) {
            if let p = core.previewPixels, let img = Image(rgbaPixels: p.rgba, width: p.width, height: p.height, scale: CGFloat(p.scale)) {
                let pw = Double(p.width) / p.scale, ph = Double(p.height) / p.scale
                let s = min(1, (L.previewHeight - 36) / max(1, ph), (L.inspectorWidth - 2 * L.contentPadding) / max(1, pw))
                img.resizable().frame(width: CGFloat(pw * s), height: CGFloat(ph * s))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(c.separator, lineWidth: 1))
            }
            Text(verbatim: e.spokenDescription).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .frame(maxWidth: .infinity, minHeight: 40)
        .shellTarget("axinspect preview")
    }

    /// First, Previous, Auto-navigate, Next, Last, Speak; Auto-Interact (§3.3).
    var navigationBar: some View {
        let core = model.core
        return HStack(spacing: 4) {
            iconButton(L.firstSymbol, K.firstHelp, enabled: core.canSelectPrevious, target: "axinspect first") { core.selectFirst() }
            iconButton(L.previousSymbol, K.previousHelp, enabled: core.canSelectPrevious, target: "axinspect previous") { core.selectPrevious() }
            iconButton(core.isAutoNavigating ? L.stopSymbol : L.playSymbol, K.autoNavigateHelp, on: core.isAutoNavigating,
                       target: "axinspect auto-navigate") { core.toggleAutoNavigate() }
            iconButton(L.nextSymbol, K.nextHelp, enabled: core.canSelectNext, target: "axinspect next") { core.selectNext() }
            iconButton(L.lastSymbol, K.lastHelp, enabled: core.canSelectNext, target: "axinspect last") { core.selectLast() }
            iconButton(L.speakSymbol, K.speakHelp, target: "axinspect speak") { core.speak() }
            Spacer(minLength: 0)
            iconButton("arrow.turn.down.right", core.autoInteract ? K.disableAutoInteract : K.enableAutoInteract, on: core.autoInteract,
                       target: "axinspect auto-interact") { core.autoInteract.toggle() }
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .frame(height: CGFloat(L.navigationBarHeight))
        .shellTarget("axinspect navigation")
    }

    @ViewBuilder var notifications: some View {
        let core = model.core
        if core.notificationsNeedApp {
            valueLine(K.targetAppRequired)
        } else if core.notifications.isEmpty {
            valueLine(K.noNotifications)
        }
        ForEach(Array(core.notifications.prefix(50).enumerated()), id: \.offset) { _, n in
            HStack(spacing: 8) {
                Text(verbatim: Self.time(n.time)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                Text(verbatim: n.name).font(.system(size: CGFloat(L.bodyFontSize), weight: .medium)).foregroundStyle(c.label)
                Text(verbatim: n.text ?? "").font(ShellFonts.row).foregroundStyle(c.secondaryLabel).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, CGFloat(L.contentPadding))
            .frame(minHeight: CGFloat(L.rowHeight))
            .shellTarget("axinspect notification")
        }
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }

    func valueLine(_ s: String) -> some View {
        HStack {
            Text(verbatim: tr(s)).font(ShellFonts.row).foregroundStyle(c.secondaryLabel)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .frame(minHeight: CGFloat(L.rowHeight))
    }

    func sectionHeader(_ title: String) -> some View {
        let open = model.core.isOpen(title)
        return Button { model.core.toggleSection(title) } label: {
            HStack(spacing: 4) {
                Image(systemName: open ? L.disclosureOpen : L.disclosureClosed).font(.system(size: 10, weight: .semibold)).foregroundStyle(c.chevron)
                    .frame(width: 16)
                Text(verbatim: tr(title)).font(.system(size: CGFloat(L.headerFontSize), weight: .semibold)).foregroundStyle(c.label)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(L.contentPadding - 6))
            .frame(height: CGFloat(L.sectionHeaderHeight))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tr(open ? "Hide \(title)" : "Show \(title)"))
        .shellTarget("axinspect section \(title)")
    }

    func valueRow(_ title: String, _ value: String) -> some View {
        let placeholder = [K.emptyString, K.emptyArray, K.emptyDescription].contains(value)
        return HStack(spacing: 8) {
            Text(verbatim: tr(title)).font(ShellFonts.row).foregroundStyle(c.secondaryLabel)
                .frame(width: CGFloat(L.labelColumnWidth), alignment: .trailing)
            Text(verbatim: tr(value)).font(ShellFonts.row).foregroundStyle(placeholder ? c.tertiaryLabel : c.label)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .frame(minHeight: CGFloat(L.rowHeight))
        .shellTarget("axinspect row \(title)")
    }

    func treeRow(_ row: AXInspectorModel.TreeRow, selected: Bool) -> some View {
        let e = row.element
        return Button { model.core.select(e.id) } label: {
            HStack(spacing: 0) {
                Text(verbatim: e.displayName).font(selected ? ShellFonts.rowBold : ShellFonts.row)
                    .foregroundStyle(selected ? Color.white : (e.isAccessibilityElement ? c.label : c.secondaryLabel)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(L.contentPadding + Double(row.depth) * L.treeIndent))
            .frame(height: CGFloat(L.rowHeight))
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? c.accent : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .shellTarget("axinspect tree \(e.id)")
    }

    // MARK: Audit (§4)

    @ViewBuilder var audit: some View {
        let core = model.core
        if core.target == nil || core.unavailable != nil {
            placeholder(core.unavailable ?? K.noTarget)
        } else {
            HStack(spacing: 8) {
                Button(tr(core.isAuditing ? K.auditing : K.runAudit)) { model.runAudit() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.defaultAction)
                    .disabled(core.snapshot == nil || core.isAuditing)
                    .shellTarget("axinspect run audit")
                Menu {
                    ForEach(AXAuditKind.allCases, id: \.rawValue) { k in
                        Toggle(tr(k.title), isOn: Binding(get: { core.auditKinds.contains(k) }, set: { _ in core.toggleAuditKind(k) }))
                    }
                    Divider()
                    Toggle(tr(K.groupByAudit), isOn: Binding(get: { core.grouping == .audit }, set: { _ in core.grouping = .audit }))
                    Toggle(tr(K.groupByScreen), isOn: Binding(get: { core.grouping == .screen }, set: { _ in core.grouping = .screen }))
                    Divider()
                    Button(tr(core.showsIgnored ? K.hideIgnored : K.showIgnored)) { core.showsIgnored.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(tr(K.auditOptions)).font(ShellFonts.row).foregroundStyle(c.label)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(c.chevron)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(c.popUpFill))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .shellTarget("axinspect options")
                Spacer(minLength: 0)
                iconButton(L.saveSymbol, K.saveReport, enabled: !core.runs.isEmpty, target: "axinspect save report") { exporting = true }
                iconButton(L.clearSymbol, K.clear, enabled: !core.runs.isEmpty, target: "axinspect clear") { core.requestClear() }
            }
            .padding(.horizontal, CGFloat(L.contentPadding))
            .frame(height: 40)
            if core.isConfirmingClear {
                HStack(spacing: 8) {
                    Text(verbatim: tr(K.clearResults)).font(.system(size: CGFloat(L.bodyFontSize), weight: .medium)).foregroundStyle(c.label)
                    Spacer(minLength: 0)
                    Button(tr(K.cancel)) { core.isConfirmingClear = false }.buttonStyle(.bordered)
                    Button(tr(K.clear)) { core.clearAudits() }.buttonStyle(.bordered)
                }
                .padding(.horizontal, CGFloat(L.contentPadding))
                .frame(height: 34)
                .shellTarget("axinspect confirm clear")
            }
            if core.runs.isEmpty { placeholder("Run an audit to check the current screen.") }
            ForEach(core.resultGroups) { g in
                HStack(spacing: 8) {
                    Text(verbatim: tr(g.title)).font(.system(size: CGFloat(L.headerFontSize), weight: .semibold)).foregroundStyle(c.label)
                    Text(verbatim: tr(g.summary)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, CGFloat(L.contentPadding))
                .frame(height: CGFloat(L.sectionHeaderHeight))
                .shellTarget("axinspect group \(g.title)")
                if g.issues.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: L.passedSymbol).foregroundStyle(c.success)
                        Text(verbatim: tr(K.noIssues)).font(ShellFonts.row).foregroundStyle(c.secondaryLabel)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, CGFloat(L.contentPadding))
                    .frame(height: CGFloat(L.rowHeight))
                }
                ForEach(g.issues) { issue in issueRows(issue) }
            }
        }
    }

    @ViewBuilder func issueRows(_ issue: AXAuditIssue) -> some View {
        let core = model.core
        let open = core.expandedIssues.contains(issue.id)
        HStack(spacing: 6) {
            Button { core.toggleExplanation(issue) } label: {
                Image(systemName: open ? L.disclosureOpen : L.disclosureClosed).font(.system(size: 10, weight: .semibold)).foregroundStyle(c.chevron)
                    .frame(width: 16, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Details")
            Image(systemName: L.issueSymbol).font(.system(size: 13)).foregroundStyle(c.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: tr(issue.title)).font(.system(size: CGFloat(L.bodyFontSize), weight: .medium)).foregroundStyle(c.label).lineLimit(1)
                Text(verbatim: "\(tr(issue.kind.title)) \u{00B7} \(issue.elementName)").font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1)
            }
            Spacer(minLength: 0)
            iconButton(L.captureSymbol, K.capture, on: core.captureShownIssues.contains(issue.id), target: "axinspect capture \(issue.id)") {
                core.toggleCapture(issue)
            }
            iconButton(L.fixSymbol, K.fixSuggestions, on: core.fixShownIssues.contains(issue.id), target: "axinspect fix \(issue.id)") { core.toggleFix(issue) }
            iconButton(L.showElementSymbol, K.showElement, target: "axinspect show \(issue.id)") { core.showElement(issue) }
        }
        .padding(.leading, CGFloat(L.contentPadding - 6))
        .padding(.trailing, CGFloat(L.contentPadding))
        .frame(height: CGFloat(L.issueRowHeight))
        .background(RoundedRectangle(cornerRadius: 6).fill(core.selectedIssueID == issue.id ? c.accent.opacity(0.25) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { core.showElement(issue) }
        .onTapGesture { core.highlight(issue) }
        .shellTarget("axinspect issue \(issue.id)")
        if open { note(issue.detail, color: c.secondaryLabel, title: nil) }
        if core.fixShownIssues.contains(issue.id) { note(issue.fix, color: c.label, title: K.fixSuggestions) }
        if core.captureShownIssues.contains(issue.id), let p = core.capture(issue),
           let img = Image(rgbaPixels: p.rgba, width: p.width, height: p.height, scale: CGFloat(p.scale)) {
            let pw = Double(p.width) / p.scale, ph = Double(p.height) / p.scale
            let s = min(1, 220 / max(1, ph), 200 / max(1, pw))
            HStack {
                img.resizable().frame(width: CGFloat(pw * s), height: CGFloat(ph * s))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(c.separator, lineWidth: 1))
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(L.contentPadding + 38))
            .padding(.bottom, 6)
            .shellTarget("axinspect capture")
        }
    }

    func note(_ s: String, color: Color, title: String?) -> some View {
        let boxed = title != nil
        return VStack(alignment: .leading, spacing: 3) {
            if let title { Text(verbatim: tr(title)).font(.system(size: CGFloat(L.captionFontSize), weight: .semibold)).foregroundStyle(c.label) }
            Text(verbatim: tr(s)).font(ShellFonts.small).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
        }
        .padding(boxed ? 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(boxed ? c.capsuleFill : Color.clear))
        .padding(.leading, CGFloat(L.contentPadding + 38))
        .padding(.trailing, CGFloat(L.contentPadding))
        .padding(.top, 2)
        .padding(.bottom, boxed ? 4 : 6)
    }

    // MARK: Settings (§5)

    @ViewBuilder var settings: some View {
        let core = model.core
        if core.target == nil {
            placeholder(K.noTarget)
        } else {
            Spacer().frame(height: 6)
            ForEach(AXInspectorSetting.allCases, id: \.rawValue) { s in settingRow(s) }
            dynamicTypeRow
        }
    }

    func settingRow(_ s: AXInspectorSetting) -> some View {
        let core = model.core
        let available = core.isAvailable(s)
        let help = core.unavailableHelp(s)
        return HStack(spacing: 8) {
            Text(verbatim: tr(s.title)).font(ShellFonts.row).foregroundStyle(available ? c.label : c.secondaryLabel)
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { core.settings.isOn(s) }, set: { model.set(s, on: $0) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(!available)
                .accessibilityLabel(tr(s.title))
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .frame(minHeight: CGFloat(L.settingRowHeight))
        .contentShape(Rectangle())
        .help(tr(help ?? s.title))
        .shellTarget("axinspect setting \(s.rawValue)")
    }

    var dynamicTypeRow: some View {
        let core = model.core
        let sizes = ContentSize.allCases
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: tr(L.dynamicTypeTitle)).font(ShellFonts.row).foregroundStyle(c.label)
                Text(verbatim: tr(core.settings.contentSize.title)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
            }
            HStack(spacing: 8) {
                Text(verbatim: "A").font(.system(size: 10)).foregroundStyle(c.secondaryLabel)
                Slider(value: Binding(get: { Double(core.settings.contentSize.index) }, set: { v in
                    let size = sizes[max(0, min(sizes.count - 1, Int(v.rounded())))]
                    if size != core.settings.contentSize { model.setContentSize(size) }
                }), in: 0...Double(sizes.count - 1), step: 1)
                .frame(width: CGFloat(L.inspectorWidth - 2 * L.contentPadding - 44))
                .accessibilityLabel(tr(L.dynamicTypeTitle))
                Text(verbatim: "A").font(.system(size: 17)).foregroundStyle(c.secondaryLabel)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .frame(minHeight: 60)
        .shellTarget("axinspect setting dynamic-type")
    }
}

/// The Color Contrast Calculator card (§6), as the macOS window's.
struct AXContrastCalculatorView: View {
    var model: ShellAXInspectorModel
    @Environment(\.colorScheme) private var scheme
    @State private var textHex = ""
    @State private var backgroundHex = ""
    typealias L = AXInspectorLayout
    typealias K = AXInspectorConstants

    static func color(_ x: AXColor) -> Color { Color(.sRGB, red: Double(x.r) / 255, green: Double(x.g) / 255, blue: Double(x.b) / 255) }

    var body: some View {
        let c = ShellColors(scheme)
        let core = model.core
        let calc = core.calculator
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(verbatim: tr(K.calculatorTitle)).font(.system(size: CGFloat(L.headerFontSize), weight: .semibold)).foregroundStyle(c.label)
                Spacer(minLength: 0)
                Button { core.calculator.swap() } label: { Image(systemName: "arrow.left.arrow.right").frame(width: 24, height: 22) }
                    .buttonStyle(.plain).help("Swap colors").shellTarget("axinspect calculator swap")
                Button { core.isCalculatorShown = false } label: { Image(systemName: "xmark").frame(width: 24, height: 22) }
                    .buttonStyle(.plain).help("Close")
            }
            .frame(height: CGFloat(L.sectionHeaderHeight))
            .shellTarget("axinspect calculator")
            colorRow("Text", calc.foreground, text: $textHex, id: "text") { core.calculator.foreground = $0 }
            colorRow("Background", calc.background, text: $backgroundHex, id: "background") { core.calculator.background = $0 }
            HStack(spacing: 8) {
                Text(verbatim: tr("Font size")).font(ShellFonts.row).foregroundStyle(c.secondaryLabel).frame(width: 84, alignment: .trailing)
                Text(verbatim: "\(AXRect.num(calc.fontSize)) pt").font(ShellFonts.row).foregroundStyle(c.label)
                Stepper(value: Binding(get: { calc.fontSize }, set: { core.calculator.fontSize = $0 }), in: 6...96, step: 1) {
                    Text(verbatim: tr("Font size"))
                }
                .labelsHidden()
                Toggle("Bold", isOn: Binding(get: { calc.isBold }, set: { core.calculator.isBold = $0 })).toggleStyle(.checkbox)
                Spacer(minLength: 0)
            }
            .frame(height: 30)
            Text(verbatim: tr("Aa  The quick brown fox")).font(.system(size: CGFloat(min(28, calc.fontSize)), weight: calc.isBold ? .bold : .regular))
                .foregroundStyle(Self.color(calc.foreground)).padding(.horizontal, 4).background(Self.color(calc.background))
                .frame(height: 40)
            HStack(spacing: 8) {
                Text(verbatim: tr(calc.ratioText)).font(.system(size: 22, weight: .semibold)).foregroundStyle(c.label).shellTarget("axinspect calculator ratio")
                Image(systemName: calc.passes ? L.passedSymbol : L.issueSymbol).foregroundStyle(calc.passes ? c.success : c.warning)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: tr(calc.resultLine)).font(.system(size: CGFloat(L.bodyFontSize), weight: .medium)).foregroundStyle(c.label)
                    Text(verbatim: tr(calc.passLine)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                }
                .shellTarget("axinspect calculator result")
                Spacer(minLength: 0)
            }
            .frame(height: 44)
            Hairline(color: c.separator)
        }
        .padding(.horizontal, CGFloat(L.contentPadding))
        .padding(.top, 6)
        .onAppear {
            textHex = calc.foreground.hex
            backgroundHex = calc.background.hex
        }
    }

    func colorRow(_ title: String, _ value: AXColor, text: Binding<String>, id: String, set: @escaping (AXColor) -> Void) -> some View {
        let c = ShellColors(scheme)
        return HStack(spacing: 8) {
            Text(verbatim: tr(title)).font(ShellFonts.row).foregroundStyle(c.secondaryLabel).frame(width: 84, alignment: .trailing)
            RoundedRectangle(cornerRadius: 4).fill(Self.color(value)).frame(width: 22, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(c.separator, lineWidth: 1))
            TextField(tr(title), text: text).font(.system(size: CGFloat(L.bodyFontSize), design: .monospaced)).frame(width: 90)
                .onSubmit { if let x = AXColor(hex: text.wrappedValue) { set(x) } }
                .accessibilityLabel(tr(title))
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .onChange(of: value) { _, v in text.wrappedValue = v.hex }
        .shellTarget("axinspect calculator \(id)")
    }
}

/// The audit report for the save dialog.
struct AXReportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.item] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
#endif
