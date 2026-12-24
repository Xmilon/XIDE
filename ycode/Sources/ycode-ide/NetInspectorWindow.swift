#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeSimFeatures

/// The Network inspector's window on Linux (docs/beta7/b7-netinspect.md),
/// one to one with the macOS `NetInspectorWindowController`: the toolbar
/// (Pause/Resume, Clear, Requests | Mocks, the app menu, Other Traffic,
/// Export HAR…, the filter); the request table over the detail (Headers,
/// Request, Response, Timing) and a status bar; or the Mocks pane with the
/// rule list and the form. Ycode-only UI: HIG, glass bars. Sizes and texts
/// come from `NetInspectorLayout` / `NetInspectorTexts` (YcodeSimFeatures).
struct NetInspectorWindowView: View {
    var model: ShellNetInspectorModel
    @Environment(\.colorScheme) private var scheme

    static var windowSize: CGSize { CGSize(width: NetInspectorLayout.windowWidth, height: NetInspectorLayout.windowHeight) }

    var body: some View {
        let c = ShellColors(scheme)
        let _ = model.revision
        VStack(spacing: 0) {
            NetToolbar(model: model)
            Hairline(color: c.separator)
            if let core = model.core {
                if core.pane == .requests {
                    NetRequestsView(model: model, core: core)
                } else {
                    NetMocksView(model: model, core: core)
                }
                Hairline(color: c.separator)
                NetStatusBar(model: model, core: core)
            } else {
                NetEmptyState(title: NetInspectorTexts.windowTitle, detail: model.placeholder ?? NetInspectorTexts.notYcode)
                    .shellTarget("net placeholder")
            }
        }
        .frame(minWidth: CGFloat(NetInspectorLayout.minWidth), minHeight: CGFloat(NetInspectorLayout.minHeight))
        .background(c.content)
        .onDisappear { model.windowClosed() }
        .shellTarget("net inspector")
    }
}

/// Colours shared with the macOS window (NetInspectorColors there).
enum NetColors {
    static func status(_ s: NetRecord.StatusClass, _ c: ShellColors) -> Color {
        switch s {
        case .success: return c.success
        case .redirect: return Color(.sRGB, red: 48 / 255, green: 176 / 255, blue: 199 / 255)
        case .clientError: return Color(.sRGB, red: 1, green: 149 / 255, blue: 0)
        case .serverError, .failed: return c.error
        case .pending: return c.secondaryLabel
        case .neutral: return c.label
        }
    }

    static func phase(_ title: String) -> Color {
        switch title {
        case "Queued": return Color(.sRGB, red: 142 / 255, green: 142 / 255, blue: 147 / 255)
        case "DNS Lookup": return Color(.sRGB, red: 48 / 255, green: 176 / 255, blue: 199 / 255)
        case "Connecting": return Color(.sRGB, red: 1, green: 149 / 255, blue: 0)
        case "TLS Handshake": return Color(.sRGB, red: 175 / 255, green: 82 / 255, blue: 222 / 255)
        case "Sending": return Color(.sRGB, red: 52 / 255, green: 199 / 255, blue: 89 / 255)
        case "Waiting": return Color(.sRGB, red: 0, green: 122 / 255, blue: 1)
        default: return Color(.sRGB, red: 88 / 255, green: 86 / 255, blue: 214 / 255)
        }
    }
}

// MARK: - Toolbar

struct NetToolbar: View {
    var model: ShellNetInspectorModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        let c = ShellColors(scheme)
        let core = model.core
        let paused = core?.paused ?? false
        HStack(spacing: 10) {
            GlassSegments(segments: [
                .init(symbol: paused ? NetInspectorTexts.resumeSymbol : NetInspectorTexts.pauseSymbol, help: paused ? NetInspectorTexts.resume : NetInspectorTexts.pause,
                      isEnabled: core != nil, target: "net pause") { model.togglePause() },
                .init(symbol: NetInspectorTexts.clearSymbol, help: NetInspectorTexts.clear, isEnabled: core != nil, target: "net clear") { model.clear() },
            ])
            Picker("", selection: Binding(get: { core?.pane ?? .requests }, set: { model.setPane($0) })) {
                Text(verbatim: tr(NetInspectorTexts.requests)).tag(NetInspectorCore.Pane.requests)
                Text(verbatim: tr(NetInspectorTexts.mocks)).tag(NetInspectorCore.Pane.mocks)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(core == nil)
            .shellTarget("net pane")
            Spacer(minLength: 8)
            Menu {
                Button(tr(NetInspectorTexts.allApps)) { model.setApp(nil) }
                ForEach(core?.apps ?? [], id: \.self) { a in Button(a) { model.setApp(a) } }
            } label: {
                PopUpLook(title: core?.app ?? NetInspectorTexts.allApps)
            }
            .menuStyle(.borderlessButton)
            .frame(width: CGFloat(NetInspectorLayout.appMenuWidth))
            .shellTarget("net app menu")
            // Other Traffic: a text toggle in a capsule, as on macOS.
            Button { model.setShowSockets(!(core?.showSockets ?? false)) } label: {
                Text(verbatim: tr(NetInspectorTexts.showSockets)).font(ShellFonts.toolbarItem)
                    .foregroundStyle(core?.showSockets == true ? c.label : c.secondaryLabel)
                    .padding(.horizontal, 12)
                    .frame(height: CGFloat(WorkspaceChrome.toolbarItemHeight))
                    .background { GlassCapsule(fill: core?.showSockets == true ? c.segmentPill : c.capsuleFill) }
            }
            .buttonStyle(.plain)
            .disabled(core == nil)
            .help(tr(NetInspectorTexts.showSocketsHelp))
            .shellTarget("net sockets")
            GlassSegments(segments: [
                .init(symbol: NetInspectorTexts.exportSymbol, help: NetInspectorTexts.exportHAR, isEnabled: core != nil, target: "net export") {
                    _ = model.exportHAR(to: NSHomeDirectory() + "/Network.har")
                },
            ])
            HStack(spacing: 4) {
                Image(systemName: NetInspectorTexts.filterSymbol).font(.system(size: 11)).foregroundStyle(c.barIcon)
                TextField(tr(NetInspectorTexts.filterPlaceholder), text: Binding(get: { model.filter }, set: { model.filter = $0 }))
                    .textFieldStyle(.plain).font(ShellFonts.small)
            }
            .padding(.horizontal, 8)
            .frame(width: CGFloat(NetInspectorLayout.filterWidth), height: 24)
            .background { GlassCapsule(height: 24, fill: c.fieldFill) }
            .shellTarget("net filter")
        }
        .padding(.horizontal, 12)
        .frame(height: CGFloat(NetInspectorLayout.toolbarHeight))
        .background(c.sidebar)
    }
}

struct NetStatusBar: View {
    var model: ShellNetInspectorModel
    var core: NetInspectorCore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        let c = ShellColors(scheme)
        HStack(spacing: 6) {
            if let e = core.error {
                Text(verbatim: tr(NetInspectorTexts.unreachable) + ": " + e).font(ShellFonts.small).foregroundStyle(c.error).lineLimit(1)
            } else {
                Circle().fill(core.paused ? c.secondaryLabel : c.success).frame(width: 7, height: 7)
                Text(verbatim: tr(core.statusText)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: CGFloat(NetInspectorLayout.statusBarHeight))
        .shellTarget("net status")
    }
}

struct NetEmptyState: View {
    var title: String
    var detail: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        VStack(spacing: 6) {
            Text(verbatim: tr(title)).font(.system(size: 17, weight: .semibold)).foregroundStyle(c.secondaryLabel)
            Text(verbatim: tr(detail)).font(.system(size: 12)).foregroundStyle(c.secondaryLabel)
                .multilineTextAlignment(.center).frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Requests

struct NetRequestsView: View {
    var model: ShellNetInspectorModel
    var core: NetInspectorCore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        VStack(spacing: 0) {
            NetRequestTable(model: model, core: core)
                .frame(height: CGFloat((NetInspectorLayout.windowHeight - NetInspectorLayout.toolbarHeight - NetInspectorLayout.statusBarHeight)
                                       * NetInspectorLayout.tableFraction))
            Hairline(color: ShellColors(scheme).separator)
            NetDetailView(model: model, core: core)
        }
    }
}

struct NetRequestTable: View {
    var model: ShellNetInspectorModel
    var core: NetInspectorCore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        let c = ShellColors(scheme)
        let rows = core.rows
        let h = CGFloat(NetInspectorLayout.rowHeight)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(NetColumn.allCases, id: \.self) { col in
                    HStack(spacing: 3) {
                        Text(verbatim: tr(col.title)).font(.system(size: 11, weight: .medium)).foregroundStyle(c.secondaryLabel).lineLimit(1)
                        if core.sortColumn == col {
                            Image(systemName: core.ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(c.secondaryLabel)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(width: CGFloat(col.width), height: CGFloat(NetInspectorLayout.headerHeight))
                    .contentShape(Rectangle())
                    .onTapGesture { model.sort(by: col) }
                    .shellTarget("net column \(col.rawValue)")
                }
                Spacer(minLength: 0)
            }
            Hairline(color: c.separator)
            if rows.isEmpty {
                NetEmptyState(title: NetInspectorTexts.noRequests, detail: NetInspectorTexts.noRequestsDetail).shellTarget("net no requests")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { pair in
                            let r = pair.element
                            let on = r.id == core.selectedID
                            HStack(spacing: 0) {
                                ForEach(NetColumn.allCases, id: \.self) { col in
                                    Text(verbatim: NetPresentation.cell(r, col))
                                        .font(.system(size: 12))   // proportional, as the macOS table
                                        .foregroundStyle(on ? Color.white : (col == .status ? NetColors.status(r.statusClass, c) : c.label))
                                        .lineLimit(1)
                                        .frame(width: CGFloat(col.width) - 12, alignment: col == .size || col == .duration ? .trailing : .leading)
                                        .padding(.horizontal, 6)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(height: h)
                            .background(on ? c.accent : (pair.offset % 2 == 1 ? c.rowSelection.opacity(0.35) : Color.clear))
                            .contentShape(Rectangle())
                            .onTapGesture { model.select(r.id) }
                            .contextMenu {
                                if r.kind == .http { Button(tr(NetInspectorTexts.mockThis)) { model.mockThis(r.id) } }
                                Button(tr(NetInspectorTexts.copyURL)) { ShellClipboard.copy(r.url) }
                                if r.kind == .http { Button(tr(NetInspectorTexts.copyCurl)) { ShellClipboard.copy(NetInspectorCore.curl(r)) } }
                            }
                            .shellTarget("net row \(pair.offset)")
                        }
                    }
                }
                .shellTarget("net table")
            }
        }
    }
}

struct NetDetailView: View {
    var model: ShellNetInspectorModel
    var core: NetInspectorCore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        let c = ShellColors(scheme)
        if let r = core.selected {
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: Binding(get: { core.tab }, set: { model.setTab($0) })) {
                        ForEach(NetInspectorCore.DetailTab.allCases, id: \.self) { t in
                            Text(verbatim: tr(NetInspectorTexts.tabs[t.rawValue])).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .shellTarget("net tabs")
                }
                .frame(maxWidth: .infinity)
                .frame(height: CGFloat(NetInspectorLayout.tabBarHeight))
                Hairline(color: c.separator)
                switch core.tab {
                case .headers: NetHeadersView(sections: core.headerSections(r))
                case .request: NetBodyView(text: core.requestBodyText(r), image: nil)
                case .response: NetBodyView(text: core.responseBodyText(r), image: model.imageFile(for: r), caption: imageCaption(r))
                case .timing: NetTimingView(record: r)
                }
            }
            .shellTarget("net detail")
        } else {
            NetEmptyState(title: NetInspectorTexts.noSelection, detail: NetInspectorTexts.noSelectionDetail).shellTarget("net no selection")
        }
    }

    func imageCaption(_ r: NetRecord) -> String {
        "\(r.typeLabel), \(NetPresentation.bytes(r.responseBodySize))"
    }
}

struct NetHeadersView: View {
    var sections: [(String, [(String, String)])]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(sections.enumerated()), id: \.offset) { s in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: tr(s.element.0)).font(.system(size: 12, weight: .semibold)).foregroundStyle(c.label)
                        ForEach(Array(s.element.1.enumerated()), id: \.offset) { kv in
                            HStack(alignment: .top, spacing: 8) {
                                Text(verbatim: kv.element.0).font(.system(size: 12)).foregroundStyle(c.secondaryLabel)
                                    .frame(width: CGFloat(NetInspectorLayout.keyColumnWidth), alignment: .trailing)
                                Text(verbatim: kv.element.1).font(.system(size: 12)).foregroundStyle(c.label)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
        .shellTarget("net headers")
    }
}

struct NetBodyView: View {
    var text: String?
    var image: URL?
    var caption = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        if let image {
            VStack(spacing: 8) {
                FileImage(url: image)
                    .frame(maxWidth: CGFloat(NetInspectorLayout.imagePreviewMax), maxHeight: CGFloat(NetInspectorLayout.imagePreviewMax))
                    .shellTarget("net image")
                Text(verbatim: tr(caption)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let text {
            ScrollView {
                Text(verbatim: text).font(.system(size: 12, design: .monospaced)).foregroundStyle(c.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .shellTarget("net body")
        } else {
            NetEmptyState(title: NetInspectorTexts.noBody, detail: "").shellTarget("net no body")
        }
    }
}

struct NetTimingView: View {
    var record: NetRecord
    @Environment(\.colorScheme) private var scheme
    static let barWidth = 520.0

    var body: some View {
        let c = ShellColors(scheme)
        let rows = NetPresentation.timingRows(record)
        if rows.isEmpty {
            NetEmptyState(title: NetInspectorTexts.tabs[3], detail: NetInspectorTexts.noTiming)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                    let r = pair.element
                    HStack(spacing: 10) {
                        Text(verbatim: tr(r.title)).font(.system(size: 12)).foregroundStyle(c.label)
                            .frame(width: CGFloat(NetInspectorLayout.timingTitleWidth), alignment: .leading)
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous).fill(c.rowSelection.opacity(0.5)).frame(width: CGFloat(Self.barWidth), height: CGFloat(NetInspectorLayout.timingBarHeight))
                            Capsule(style: .continuous).fill(NetColors.phase(r.title))
                                .frame(width: max(2, CGFloat(Self.barWidth * r.length)), height: CGFloat(NetInspectorLayout.timingBarHeight))
                                .padding(.leading, CGFloat(Self.barWidth * r.start))
                        }
                        .frame(width: CGFloat(Self.barWidth), alignment: .leading)
                        Text(verbatim: NetPresentation.milliseconds(r.ms)).font(.system(size: 12, design: .monospaced)).foregroundStyle(c.secondaryLabel)
                            .frame(width: 76, alignment: .trailing)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 24)
                }
                Hairline(color: c.separator).padding(.vertical, 4)
                HStack(spacing: 10) {
                    Text(verbatim: tr("Total")).font(.system(size: 12, weight: .semibold)).foregroundStyle(c.label)
                        .frame(width: CGFloat(NetInspectorLayout.timingTitleWidth), alignment: .leading)
                    Spacer().frame(width: CGFloat(Self.barWidth))
                    Text(verbatim: NetPresentation.milliseconds(record.duration() * 1000)).font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(c.label).frame(width: 76, alignment: .trailing)
                    Spacer(minLength: 0)
                }
                .frame(height: 24)
                Spacer(minLength: 0)
            }
            .padding(16)
            .shellTarget("net timing")
        }
    }
}

// MARK: - Mocks

struct NetMocksView: View {
    var model: ShellNetInspectorModel
    var core: NetInspectorCore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        let c = ShellColors(scheme)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if core.mocks.rules.isEmpty && core.draft?.isNew != true {
                    NetEmptyState(title: NetInspectorTexts.noRules, detail: NetInspectorTexts.noRulesDetail).shellTarget("net no rules")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(core.mocks.rules.enumerated()), id: \.element.id) { pair in
                                ruleRow(pair.element, index: pair.offset, c: c)
                            }
                            if let d = core.draft, d.isNew {
                                ruleRow(d.rule, index: core.mocks.rules.count, c: c, unsaved: true)
                            }
                        }
                    }
                }
                Hairline(color: c.separator)
                HStack(spacing: 4) {
                    Button { model.addRule() } label: { BarIcon("plus", size: 12) }.buttonStyle(.plain).help(tr(NetInspectorTexts.addRule)).shellTarget("net add rule")
                    Button {
                        if let id = core.selectedRuleID {
                            if core.draft?.isNew == true { model.selectRule(nil) } else { model.removeRule(id) }
                        }
                    } label: { BarIcon("minus", size: 12, isEnabled: core.selectedRuleID != nil) }
                    .buttonStyle(.plain).disabled(core.selectedRuleID == nil).help(tr(NetInspectorTexts.removeRule)).shellTarget("net remove rule")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(height: 28)
            }
            .frame(width: CGFloat(NetInspectorLayout.ruleListWidth))
            .background(c.sidebar)
            Hairline(color: c.separator, vertical: true)
            if core.draft != nil {
                NetRuleForm(model: model, core: core)
            } else {
                NetEmptyState(title: NetInspectorTexts.noSelection, detail: NetInspectorTexts.noRulesDetail)
            }
        }
        .shellTarget("net mocks")
    }

    func ruleRow(_ r: NetMockRule, index: Int, c: ShellColors, unsaved: Bool = false) -> some View {
        let on = r.id == core.selectedRuleID
        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(get: { r.enabled }, set: { model.setRule(r.id, enabled: $0) }))
                .toggleStyle(.checkbox).labelsHidden().disabled(unsaved)
            Text(verbatim: unsaved && r.url.isEmpty ? tr("New Rule") : r.summary).font(.system(size: 12))
                .foregroundStyle(on ? Color.white : (r.enabled ? c.label : c.secondaryLabel)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(on ? c.accent : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.selectRule(r.id) }
        .shellTarget("net rule \(index)")
    }
}

struct NetRuleForm: View {
    var model: ShellNetInspectorModel
    var core: NetInspectorCore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = model.revision   // the core is not observable: redraw on its changes
        let c = ShellColors(scheme)
        let d = core.draft ?? NetRuleDraft(NetMockRule(url: ""))
        let w = CGFloat(NetInspectorLayout.editorLabelWidth)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                field(NetInspectorTexts.enabled, w, c) {
                    Toggle("", isOn: Binding(get: { d.rule.enabled }, set: { v in model.editDraft { $0.rule.enabled = v } })).toggleStyle(.checkbox).labelsHidden()
                }
                field(NetInspectorTexts.app, w, c) {
                    TextField(tr(NetInspectorTexts.appPlaceholder), text: Binding(get: { d.rule.app ?? "" }, set: { v in model.editDraft { $0.rule.app = v } }))
                        .textFieldStyle(.roundedBorder).shellTarget("net form app")
                }
                field(NetInspectorTexts.method, w, c) {
                    Menu {
                        ForEach(NetInspectorTexts.methods, id: \.self) { m in
                            Button(tr(NetInspectorTexts.methodTitle(m))) { model.editDraft { $0.rule.method = m } }
                        }
                    } label: { PopUpLook(title: NetInspectorTexts.methodTitle(d.rule.method)) }
                    .menuStyle(.borderlessButton).frame(width: 120).shellTarget("net form method")
                }
                VStack(alignment: .leading, spacing: 3) {
                    field(NetInspectorTexts.urlPattern, w, c) {
                        TextField(tr(NetInspectorTexts.urlPatternPlaceholder), text: Binding(get: { d.rule.url }, set: { v in model.editDraft { $0.rule.url = v } }))
                            .textFieldStyle(.roundedBorder).shellTarget("net form url")
                    }
                    Text(verbatim: tr(NetInspectorTexts.urlPatternHelp)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).padding(.leading, w + 8)
                }
                field(NetInspectorTexts.response, w, c) {
                    Picker("", selection: Binding(get: { d.fails ? 1 : 0 }, set: { v in model.editDraft { $0.fails = v == 1 } })) {
                        Text(verbatim: tr(NetInspectorTexts.respondKinds[0])).tag(0)
                        Text(verbatim: tr(NetInspectorTexts.respondKinds[1])).tag(1)
                    }
                    .pickerStyle(.segmented).fixedSize().shellTarget("net form kind")
                }
                if d.fails {
                    field(NetInspectorTexts.error, w, c) {
                        Menu {
                            ForEach(NetMockRule.errorNames, id: \.name) { e in
                                Button(tr(e.title)) { model.editDraft { $0.rule.fail = e.name } }
                            }
                        } label: {
                            PopUpLook(title: NetMockRule.errorNames.first { $0.name == (d.rule.fail ?? NetMockRule.errorNames[0].name) }?.title ?? (d.rule.fail ?? ""))
                        }
                        .menuStyle(.borderlessButton).frame(width: 200).shellTarget("net form error")
                    }
                } else {
                    field(NetInspectorTexts.status, w, c) {
                        TextField("200", text: Binding(get: { d.statusText }, set: { v in model.editDraft { $0.statusText = v } }))
                            .textFieldStyle(.roundedBorder).frame(width: 80).shellTarget("net form status")
                    }
                    field(NetInspectorTexts.headers, w, c) {
                        TextEditor(text: Binding(get: { d.headersText }, set: { v in model.editDraft { $0.headersText = v } }))
                            .font(.system(size: 12, design: .monospaced)).frame(height: 76)
                            .overlay { RoundedRectangle(cornerRadius: 5).stroke(c.fieldStroke, lineWidth: 1) }
                            .shellTarget("net form headers")
                    }
                    field(NetInspectorTexts.body, w, c) {
                        if d.bodyIsFile {
                            Text(verbatim: d.rule.bodyFile ?? "").font(.system(size: 12, design: .monospaced)).foregroundStyle(c.secondaryLabel)
                        } else {
                            TextEditor(text: Binding(get: { d.bodyText }, set: { v in model.editDraft { $0.bodyText = v } }))
                                .font(.system(size: 12, design: .monospaced)).frame(height: 150)
                                .overlay { RoundedRectangle(cornerRadius: 5).stroke(c.fieldStroke, lineWidth: 1) }
                                .shellTarget("net form body")
                        }
                    }
                }
                field(NetInspectorTexts.delay, w, c) {
                    HStack(spacing: 6) {
                        TextField("0", text: Binding(get: { d.delayText }, set: { v in model.editDraft { $0.delayText = v } }))
                            .textFieldStyle(.roundedBorder).frame(width: 80).shellTarget("net form delay")
                        Text(verbatim: tr(NetInspectorTexts.delayUnit)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                    }
                }
                HStack(spacing: 8) {
                    if let m = model.formMessage {
                        Text(verbatim: tr(m)).font(ShellFonts.small).foregroundStyle(c.error).lineLimit(2).shellTarget("net form message")
                    }
                    Spacer(minLength: 0)
                    Button(tr(NetInspectorTexts.revertRule)) { model.revertDraft() }.shellTarget("net revert")
                    Button(tr(NetInspectorTexts.applyRule)) { model.applyDraft() }.buttonStyle(.borderedProminent).shellTarget("net apply")
                }
                .padding(.top, 6)
            }
            .padding(20)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .shellTarget("net form")
    }

    func field<V: View>(_ title: String, _ w: CGFloat, _ c: ShellColors, @ViewBuilder _ content: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: tr(title)).font(.system(size: 12)).foregroundStyle(c.secondaryLabel).frame(width: w, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }
}
#endif
