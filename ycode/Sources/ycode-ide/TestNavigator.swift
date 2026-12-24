import Foundation
import SwiftUI
import YcodeBuild
import YcodeIDECore
import YcodeIDEShell

/// The Test navigator (⌘6; `specs/ide/testing.md`, `reference-ui-6.md`
/// §5.4): the package or project, its test targets, suites and tests, each
/// with its result diamond. Selecting a test opens its line; the run
/// button that appears on the selected row (and its context menu) runs
/// that test, suite, target or everything.
struct TestNavigator: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let t = model.testing
        let c = ShellColors(scheme)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Test Plan").font(ShellFonts.mini.weight(.semibold)).foregroundStyle(c.secondaryLabel)
                Text(verbatim: model.scheme ?? model.workspaceName).font(ShellFonts.mini.weight(.semibold)).foregroundStyle(c.label)
                Spacer()
                if t.running != nil {
                    ProgressView().controlSize(.small)
                }
                Button { model.perform(.test) } label: {
                    Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(model.isEnabled(.test) ? c.secondaryLabel : c.tertiaryLabel)
                }
                .buttonStyle(.plain)
                .disabled(!model.isEnabled(.test))
                .help("Run all tests (Product ▸ Test)")
                .shellTarget("tests run all")
            }
            .padding(.horizontal, 12)
            .frame(height: 22)
            .padding(.top, 4)
            if !t.hasDiscovered {
                EmptyNavigator(lines: ["Tests", "Looking for tests…"])
            } else if t.tests.isEmpty {
                EmptyNavigator(lines: NavigatorBars.specs[5].emptyState)
                    .shellTarget("tests empty")
            } else {
                TestOutline(model: model)
            }
        }
        .task { t.discover() }
        .sheet(isPresented: Binding(get: { t.repetitionRequest != nil }, set: { if !$0 { t.repetitionRequest = nil } })) {
            RunRepeatedlySheet(model: model)
        }
        .shellTarget("test navigator")
    }
}

/// The Test navigator's outline: rows with diamonds; the selected row
/// shows a run button before its diamond.
struct TestOutline: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let t = model.testing
        let c = ShellColors(scheme)
        let rows = model.filtered(t.rows, navigator: ShellNavigator.tests.selectorIndex)   // P-037
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { r in
                    OutlineRowView(row: r, isSelected: r.id == t.selection, colors: c, toggle: { t.setExpanded($0, $1) })
                        .overlay(alignment: .trailing) {
                            if r.id == t.selection || t.isRunning(r.id) {
                                runButton(r, c)
                                    .padding(.trailing, 32)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { select(r) }
                        .contextMenu {
                            // P-117: the macOS row menu (`TestRowMenu`).
                            ForEach(Array(model.testRowMenu(r.id).enumerated()), id: \.offset) { pair in
                                let item = pair.element
                                if let cmd = item.command {
                                    Button(tr(item.title)) { model.performTestRowCommand(cmd, row: r.id) }
                                        .disabled(!item.isEnabled)
                                        .shellTarget("test row menu \(cmd.rawValue)")
                                } else {
                                    Divider()
                                }
                            }
                        }
                        .shellTarget("test row \(r.title)")
                }
            }
            .padding(.top, CGFloat(WorkspaceChrome.firstRowGap))
            .padding(.bottom, 8)
        }
        .navigatorKeyboard(rows: rows, selection: t.selection, select: { id in if let r = rows.first(where: { $0.id == id }) { select(r) } },
                           toggle: { t.setExpanded($0, $1) })   // P-051, NavigatorKeyboard.swift
        .shellTarget("test outline")
    }

    func select(_ r: OutlineRow) {
        let t = model.testing
        t.select(r.id)
        if let loc = t.location(ofRow: r.id) { model.open(loc.file, line: loc.line) }
    }

    @ViewBuilder
    func runButton(_ r: OutlineRow, _ c: ShellColors) -> some View {
        if model.testing.isRunning(r.id) {
            ProgressView().controlSize(.mini)
        } else {
            Button { model.runTests(forRow: r.id) } label: {
                Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(c.label)
                    .frame(width: 18, height: 18)
                    .background { Circle().fill(c.popUpFill) }
            }
            .buttonStyle(.plain)
            .disabled(model.isBusy)
            .help("Run \(r.title)")
            .shellTarget("test run \(r.title)")
        }
    }
}

/// Run ‘x’ Repeatedly (P-117; `RepeatTestsSheet`, 482 × 265), as macOS:
/// Stop After, Maximum Repetitions with a stepper and Options, then Cancel
/// and Run. Labels are right-aligned, the controls 6 pt to their right.
struct RunRepeatedlySheet: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var colorScheme

    static let labelWidth: CGFloat = 150

    var body: some View {
        let c = ShellColors(colorScheme)
        let t = model.testing
        let r = t.repetitionRequest
        let choice = r?.choice ?? RepeatTestsSheet.Choice()
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: tr(r?.sheetTitle ?? "")).font(.system(size: 13, weight: .bold))
                .padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 12) {
                row(RepeatTestsSheet.stopAfterLabel) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(RepeatTestsSheet.StopAfter.allCases, id: \.self) { s in
                            Button { t.repetitionRequest?.choice.stopAfter = s } label: {
                                HStack(spacing: 5) {
                                    RadioMark(on: choice.stopAfter == s, colors: c)
                                    Text(tr(s.rawValue)).foregroundStyle(c.label)
                                }
                            }
                            .buttonStyle(.plain)
                            .shellTarget("repetition stop after \(s.rawValue)")
                        }
                    }
                }
                row(RepeatTestsSheet.maximumLabel) {
                    HStack(spacing: 2) {
                        TextField("", text: Binding(get: { "\(choice.maximum)" },
                                                    set: { if let n = Int($0), n >= 1 { t.repetitionRequest?.maximum = min(n, 10_000) } }))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 73)
                            .shellTarget("repetition maximum")
                        Stepper("", value: Binding(get: { choice.maximum }, set: { t.repetitionRequest?.maximum = $0 }), in: 1...10_000)
                            .labelsHidden()
                            .shellTarget("repetition stepper")
                    }
                }
                row(RepeatTestsSheet.optionsLabel) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(tr(RepeatTestsSheet.pauseOnFailureTitle), isOn: Binding(get: { choice.pausesOnFailure },
                                                                                  set: { t.repetitionRequest?.choice.pausesOnFailure = $0 }))
                            .toggleStyle(.checkbox)
                            .shellTarget("repetition pause on failure")
                        Toggle(tr(RepeatTestsSheet.relaunchTitle), isOn: Binding(get: { choice.relaunchesEachRepetition },
                                                                            set: { t.repetitionRequest?.choice.relaunchesEachRepetition = $0 }))
                            .toggleStyle(.checkbox)
                            .shellTarget("repetition relaunch")
                    }
                }
            }
            .font(.system(size: 11))
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            Rectangle().fill(c.separator).frame(height: 1).padding(.horizontal, -20)
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { t.repetitionRequest = nil }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.bordered)
                    .frame(width: 100)
                    .shellTarget("repetition cancel")
                Button("Run") { if let r { Task { await model.runRepeatedly(r) } } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .frame(width: 100)
                    .shellTarget("repetition run")
            }
            .padding(.top, 12)
        }
        .padding(EdgeInsets(top: 20, leading: 20, bottom: 12, trailing: 20))
        .frame(width: CGFloat(RepeatTestsSheet.size.width), height: CGFloat(RepeatTestsSheet.size.height))
        .shellTarget("repetition sheet")
    }

    func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(tr(label)).frame(width: Self.labelWidth, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Reports

/// The Report navigator (⌘9): the scheme's builds and test runs, newest
/// first, a test run's Tests and Log pages under it.
struct ReportNavigator: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let t = model.testing
        let c = ShellColors(scheme)
        let rows = model.filtered(t.reportRows, navigator: ShellNavigator.reports.selectorIndex)   // P-037
        if rows.isEmpty {
            EmptyNavigator(lines: NavigatorBars.specs[8].emptyState)
                .shellTarget("reports empty")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { r in
                        OutlineRowView(row: r, isSelected: r.id == t.reportSelection, colors: c, toggle: { t.setReportExpanded($0, $1) })
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if r.id.hasPrefix("group:") { t.setReportExpanded(r.id, !r.isExpanded) } else { t.selectReport(r.id) }
                            }
                            .shellTarget("report row \(r.title)")
                    }
                }
                .padding(.top, CGFloat(WorkspaceChrome.firstRowGap))
                .padding(.bottom, 8)
            }
            .navigatorKeyboard(rows: rows, selection: t.reportSelection, select: { t.selectReport($0) },
                               toggle: { t.setReportExpanded($0, $1) })   // P-051, NavigatorKeyboard.swift
            .shellTarget("report navigator")
        }
    }
}

/// A report over the editor area: a test run's Tests page (each test with
/// its result, time and failures) or a run's log.
struct ReportPaneView: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let t = model.testing
        VStack(spacing: 0) {
            if let r = t.report, let shown = t.shownReport {
                HStack(spacing: 4) {
                    if r.kind != .test, shown.page == "Log" {
                        BuildLogJumpBar(report: r, colors: c)   // BuildLogView.swift (P-122)
                    } else {
                    Image(systemName: r.kind == .test ? "checkmark.diamond" : "hammer").font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                    Text(verbatim: r.schemeName).font(ShellFonts.small.weight(.medium)).foregroundStyle(c.label)
                    Image(systemName: "chevron.right").font(.system(size: 7, weight: .semibold)).foregroundStyle(c.tertiaryLabel)
                    Text(verbatim: trMixed(r.title)).font(ShellFonts.small.weight(.medium)).foregroundStyle(c.label)
                    Image(systemName: "chevron.right").font(.system(size: 7, weight: .semibold)).foregroundStyle(c.tertiaryLabel)
                    Text(verbatim: tr(shown.page)).font(ShellFonts.small.weight(.medium)).foregroundStyle(c.label)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: CGFloat(WorkspaceChrome.jumpBarBandHeight))
                .overlay(alignment: .top) { Hairline(color: c.separator) }
                Hairline(color: c.separator)
                Group {
                    if shown.page == "Tests" {
                        TestReportView(report: r, model: model, colors: c)
                    } else if shown.page == "Insights" {
                        TestInsightsView(report: r, colors: c)   // B7-F14
                    } else {
                        BuildLogView(report: r, colors: c).id("\(shown.index) \(r.date.timeIntervalSince1970)")   // P-122, BuildLogView.swift
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(c.content)
            } else {
                Text("No Report").font(Font.system(size: 15)).foregroundStyle(c.secondaryLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            DebugBar(model: model)
        }
        .shellTarget("editor")
    }
}

/// A test run's Tests page, one to one with the macOS page (P-119): the
/// plan, "1 failed and 1 passed · …", the filter pop-ups (Failed Tests on
/// when a test failed, so only the failing tests list), the text filter,
/// then the rows from target to test with their failures.
struct TestReportView: View {
    var report: BuildReport
    var model: WorkspaceShellModel
    var colors: ShellColors
    /// nil: the default (on when a test failed).
    @State private var failedOnlyChoice: Bool?
    @State private var filters = TestReportFilters()
    @State private var text = ""

    var failedOnly: Bool { failedOnlyChoice ?? report.context.tests.contains { $0.status == .failed } }

    func selectedItem(_ i: Int) -> Int {
        switch i {
        case 0: failedOnly ? 1 : 0
        case 1: filters.failedRunsOnly ? 1 : 0
        case 2: filters.device == nil ? 0 : 1
        case 3: filters.configuration == nil ? 0 : 1
        default: filters.tag == nil ? 0 : 1
        }
    }

    func pick(menu: Int, item: Int, _ menus: [(title: String, items: [String])]) {
        let on = item == 1
        switch menu {
        case 0: failedOnlyChoice = on
        case 1: filters.failedRunsOnly = on
        case 2: filters.device = on ? menus[menu].items[1] : nil
        case 3: filters.configuration = on ? menus[menu].items[1] : nil
        default: filters.tag = on ? menus[menu].items[1] : nil
        }
    }

    var body: some View {
        let c = colors
        let menus = TestReportFilters.menus(report)
        let rows = filters.rows(report, failedOnly: failedOnly, text: text)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: tr(TestReportModel.testsTitle(report))).font(Font.system(size: CGFloat(TestReportModel.testsTitleSize), weight: .bold)).foregroundStyle(c.label)
                Text(verbatim: tr(TestReportModel.testsHeader(report))).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                HStack(spacing: 6) {
                    ForEach(Array(menus.enumerated()), id: \.offset) { m in
                        Menu {
                            ForEach(Array(m.element.items.enumerated()), id: \.offset) { it in
                                Button { pick(menu: m.offset, item: it.offset, menus) } label: {
                                    if selectedItem(m.offset) == it.offset { Label(tr(it.element), systemImage: "checkmark") } else { Text(verbatim: tr(it.element)) }
                                }
                            }
                        } label: {
                            Text(verbatim: tr(m.element.title)).font(ShellFonts.small)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .shellTarget("test report filter \(m.offset)")
                    }
                    SchemeTextField(value: text, placeholder: "Filter", live: true) { text = $0 }
                        .frame(width: 180)
                        .shellTarget("test report text filter")
                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
            }
            .padding(16)
            Hairline(color: c.separator)
            HStack(spacing: 0) {
                Text("Test").frame(maxWidth: .infinity, alignment: .leading)
                Text("Duration").frame(width: 90, alignment: .trailing)
            }
            .font(ShellFonts.small.weight(.semibold)).foregroundStyle(c.secondaryLabel)
            .padding(.horizontal, 16).frame(height: 24)
            Hairline(color: c.separator)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                        row(pair.element, c)
                    }
                }
            }
            .shellTarget("test report")
        }
    }

    func row(_ r: TestReportModel.TestRow, _ c: ShellColors) -> some View {
        HStack(spacing: 6) {
            if let st = r.status, r.kind == .test {
                let d = TestShellModel.diamond(st)
                Image(systemName: d.symbol).font(.system(size: 11)).foregroundStyle(c.tint(d.tint))
            } else if r.kind == .failure {
                Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(c.error)
            }
            Text(verbatim: r.title)
                .font(r.kind == .expansion ? ShellFonts.small.monospaced() : (r.kind == .target ? ShellFonts.row.weight(.semibold) : ShellFonts.row))
                .foregroundStyle(r.kind == .expansion ? c.secondaryLabel : c.label)
                .lineLimit(r.kind == .failure ? 3 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: r.duration ?? "").font(ShellFonts.small.monospacedDigit()).foregroundStyle(c.secondaryLabel)
                .frame(width: 90, alignment: .trailing)
        }
        .padding(.leading, 16 + CGFloat(r.depth) * 16)
        .padding(.trailing, 16)
        .frame(minHeight: 22)
        .shellTarget("test report row \(r.title)")
    }
}
