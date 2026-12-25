import Foundation
import Testing
@testable import YcodeIDECore
@testable import YcodeIDEShell

/// B7-FIX-WIRING (1.0.0-beta.7) on the Linux IDE's model: menu items
/// performed one to one with the macOS IDE (`ShellMenuWiring.swift`) and
/// the Debug menu while paused (`workflows-observed.md` §8,
/// `MenuStateRules`).
@MainActor
@Suite(.serialized) struct B7FixWiringShellTests {
    typealias C = B7CarryShellTests

    static func app() -> ShellAppModel {
        ShellAppModel(recentProjects: RecentProjects(defaults: UserDefaults(suiteName: "b7-fix-wiring-\(UUID().uuidString)")!),
                      engine: { ScriptedEngine(lines: [], issues: []) })
    }

    // MARK: Editor ▸ Assistant, Code Review, Authors

    /// Enabled and checked as macOS validates them: Assistant always,
    /// Code Review for a file in a repository, Authors for a source file in
    /// a repository; each toggles.
    @Test func editorTogglesFollowTheMacValidation() async throws {
        let g = try GitPackage()
        defer { g.remove() }
        let app = Self.app()
        #expect(app.open(path: g.url.path))
        let w = try #require(app.workspace)
        await w.sourceControl.idle()
        let assistant = try C.item("toggleAssistant:"), review = try C.item("toggleComparison:"), authors = try C.item("toggleAuthors:")
        // No file: Assistant only.
        #expect(ShellMenuModel.isEnabled(assistant, app: app) && ShellMenuModel.checked(assistant, app: app) == false)
        #expect(!ShellMenuModel.isEnabled(review, app: app) && !ShellMenuModel.isEnabled(authors, app: app))
        w.open(g.pkg.path("Sources/DemoCore/Greeting.swift"))
        #expect(ShellMenuModel.isEnabled(review, app: app) && ShellMenuModel.isEnabled(authors, app: app))
        // Authors.
        ShellMenuModel.perform(authors, app: app)
        #expect(w.authors.isShown && ShellMenuModel.checked(authors, app: app) == true)
        ShellMenuModel.perform(authors, app: app)
        #expect(!w.authors.isShown && ShellMenuModel.checked(authors, app: app) == false)
        // Assistant.
        ShellMenuModel.perform(assistant, app: app)
        #expect(w.isAssistantShown && ShellMenuModel.checked(assistant, app: app) == true)
        ShellMenuModel.perform(assistant, app: app)
        #expect(!w.isAssistantShown)
        // Code Review: checked while on, and on stays enabled.
        ShellMenuModel.perform(review, app: app)
        #expect(w.codeReview.isOn && ShellMenuModel.checked(review, app: app) == true && ShellMenuModel.isEnabled(review, app: app))
        ShellMenuModel.perform(review, app: app)
        #expect(!w.codeReview.isOn && ShellMenuModel.checked(review, app: app) == false)
    }

    /// Outside a repository Code Review and Authors stay disabled.
    @Test func editorTogglesNeedARepository() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let app = Self.app()
        #expect(app.open(path: pkg.url.path))
        let w = try #require(app.workspace)
        w.open(pkg.path("Sources/DemoCore/Greeting.swift"))
        #expect(!ShellMenuModel.isEnabled(try C.item("toggleComparison:"), app: app))
        #expect(!ShellMenuModel.isEnabled(try C.item("toggleAuthors:"), app: app))
        #expect(ShellMenuModel.isEnabled(try C.item("toggleAssistant:"), app: app))
    }

    // MARK: File ▸ Add Package Dependencies…

    /// The first project in the project editor with its Add Package sheet.
    @Test func addPackageDependenciesOpensTheSheet() throws {
        let s = try ProjectEditorSample()
        defer { s.remove() }
        let app = Self.app()
        #expect(app.open(path: s.xcodeproj.path))
        let w = try #require(app.workspace)
        let item = try C.item("addPackageDependencies:")
        #expect(ShellMenuModel.isEnabled(item, app: app))
        ShellMenuModel.perform(item, app: app)
        let path = try #require(w.session.model.projects.keys.sorted().first)
        let editor = try #require(w.projectEditor(for: path))
        #expect(editor.addPackage != nil)
        #expect(w.shownProjectEditor === editor)
    }

    /// A package has no project to add to: enabled (as macOS), nothing opens.
    @Test func addPackageDependenciesInAPackageDoesNothing() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let app = Self.app()
        #expect(app.open(path: pkg.url.path))
        let w = try #require(app.workspace)
        #expect(!w.addPackageDependencies())
        #expect(w.shownProjectEditor == nil)
    }

    // MARK: Ycode ▸ Open Developer Tool ▸ Gauge

    @Test func gaugeIsADeveloperTool() throws {
        let tools = CommandTable.menus[0].1.compactMap { item -> [MenuItemSpec]? in
            if case .submenu("Open Developer Tool", let items) = item { return items } else { return nil }
        }.first ?? []
        #if os(Windows)   // no simulator there
        #expect(C.commands(tools).map(\.title) == ["Gauge", "Compare Files…", "More Developer Tools…"])
        #else
        #expect(C.commands(tools).map(\.title) == ["Gauge", "Device Hub", "Accessibility Inspector", "Compare Files…", "More Developer Tools…"])
        #endif
        let app = Self.app()
        var opened: [String] = []
        app.openWindow = { opened.append($0) }
        let item = try C.item("showGauge:")
        #expect(ShellMenuModel.isEnabled(item, app: app))
        ShellMenuModel.perform(item, app: app)
        #expect(opened == [ShellAppModel.gaugeWindowID] && app.gauge.wantsWindow)
    }

    // MARK: The Debug menu while paused (§8)

    @Test func debugMenuRowsMatchSection8() throws {
        let debug = try #require(CommandTable.menus.first { $0.0 == "Debug" }?.1)
        let titles = C.commands(debug).map(\.title)
        #expect(!titles.contains("Load Symbols…"))
        #expect(titles.contains("Induce Device Conditions"))
        #expect(!debug.contains { if case .submenu("Induce Device Conditions", _) = $0 { return true }; return false })
        #expect(titles.contains("Manage Transactions...") && titles.contains("Manage Game Progress..."))
        #expect(!titles.contains { $0.contains("Memory Graph") })
        let storeKit = debug.compactMap { item -> [MenuItemSpec]? in
            if case .submenu("StoreKit", let items) = item { return items } else { return nil }
        }.first ?? []
        #expect(storeKit.filter { $0 == .separator }.count == 1 && storeKit.count == 9)
        #expect(try C.item("captureViewHierarchy:").title == "Capture View Hierarchy")
    }

    @Test func pausedRulesAndTitles() {
        var ctx = MenuContext()
        // Not debugging: Capture View Hierarchy off; the console rows to their own validation.
        #expect(MenuStateRules.isForcedOff("captureViewHierarchy:", in: ctx))
        #expect(MenuStateRules.isForcedOff("captureViewHierarchy:", in: nil))
        #expect(!MenuStateRules.isForcedOff("copyConsoleRowWithoutMetadata:", in: ctx))
        #expect(!MenuStateRules.isForcedOff("clearConsole:", in: ctx))
        // Paused with a breakpoint on the caret's line (§8 items 4, 5, 7, 9).
        ctx.isDebugging = true
        ctx.isPaused = true
        ctx.caretLineBreakpointsEnabled = true
        ctx.debuggedProcessName = "Hello"
        for a in ["copyConsoleRowWithVisibleMetadata:", "copyConsoleRowWithAllMetadata:", "copyConsoleRowWithoutMetadata:",
                  "jumpToConsoleSource:", "selectLastConsoleOutput:", "createColumnBreakpoint:"] {
            #expect(MenuStateRules.isForcedOff(a, in: ctx), "\(a)")
        }
        for a in ["clearConsole:", "reloadConsole:", "captureViewHierarchy:", "toggleBreakpointAtCurrentLine:"] {
            #expect(!MenuStateRules.isForcedOff(a, in: ctx), "\(a)")
        }
        #expect(MenuTitles.title(generic: "Pause", in: ctx) == "Continue")
        #expect(MenuTitles.title(generic: "Create Breakpoint at Current Line", in: ctx) == "Delete Breakpoint at Current Line")
        #expect(MenuTitles.title(generic: "Enable Breakpoints at Current Line", in: ctx) == "Disable Breakpoints at Current Line")
        #expect(MenuTitles.title(generic: "Detach", in: ctx) == "Detach from Hello")
        // No breakpoint, no session: the generic titles.
        ctx = MenuContext()
        #expect(MenuTitles.title(generic: "Create Breakpoint at Current Line", in: ctx) == "Create Breakpoint at Current Line")
        #expect(MenuTitles.title(generic: "Detach", in: ctx) == "Detach")
    }

    /// The Linux menu model applies the rules: with no debug session,
    /// Capture View Hierarchy is disabled and does nothing.
    @Test func linuxMenuAppliesTheRules() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let app = Self.app()
        let item = try C.item("captureViewHierarchy:")
        #expect(!ShellMenuModel.isEnabled(item, app: app))
        #expect(app.open(path: pkg.url.path))
        let w = try #require(app.workspace)
        #expect(!ShellMenuModel.isEnabled(item, app: app))
        ShellMenuModel.perform(item, app: app)
        #expect(w.debug.barNote == nil)
        let row = try #require(C.row(app, "captureViewHierarchy:"))
        #expect(!row.isEnabled)
    }

    // MARK: Build in Active Scheme (P-103)

    /// The target menu's Build in Active Scheme reads and changes the
    /// active scheme's Build targets, as on macOS.
    @Test func buildInActiveSchemeWritesTheScheme() throws {
        let s = try ProjectEditorSample()
        defer { s.remove() }
        let app = Self.app()
        #expect(app.open(path: s.xcodeproj.path))
        let w = try #require(app.workspace)
        let scheme = try #require(w.session.scheme)
        let path = try #require(w.session.model.projects.keys.sorted().first)
        let e = try #require(w.projectEditor(for: path))
        let item = try #require(e.targetMenu("Hello").last)
        #expect(item.action == .buildInActiveScheme && item.enabled && item.checked)
        e.performTargetMenu(.buildInActiveScheme, target: "Hello")
        #expect(w.session.model.schemeBuilds(scheme, target: "Hello") == false)
        #expect(e.targetMenu("Hello").last?.checked == false)
        let file = try #require(w.session.model.schemeForEditing(named: scheme)?.url)
        #expect(FileManager.default.fileExists(atPath: file.path))
        e.performTargetMenu(.buildInActiveScheme, target: "Hello")
        #expect(w.session.model.schemeBuilds(scheme, target: "Hello") == true)
        // A standalone editor (no window wiring): disabled.
        #expect(s.editor.targetMenu("Hello").last?.enabled == false)
    }

    // MARK: The driver's switches

    /// Every `env[...]` switch the Linux driver acts on is listed in its
    /// `switches`; without it a run with only that variable set returns
    /// before the switch is read.
    @Test func everyDriverSwitchIsListed() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ycode-ide/ShellDriver.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let list = try #require(text.range(of: "let switches = [").flatMap { r in text[r.upperBound...].range(of: "]").map { text[r.upperBound..<$0.lowerBound] } })
        let listed = Set(Self.quoted(String(list)))
        // The switches `start` acts on: its body's top-level `if … env["…"]` lines.
        let body = try #require(text.range(of: "static func start(_ app: ShellAppModel) async {\n").map { text[$0.upperBound...] })
        var read: Set<String> = []
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == "    }" { break }
            guard line.hasPrefix("        if "), !line.hasPrefix("         ") else { continue }
            for name in Self.quoted(String(line)) where name.hasPrefix("YCODE_IDE_") && line.contains("env[\"\(name)\"]") { read.insert(name) }
        }
        #expect(read.count > 50)
        #expect(read.subtracting(listed).isEmpty, "not listed: \(read.subtracting(listed).sorted())")
        #expect(listed.contains("YCODE_IDE_TEXTUNDO"))
        #expect(text.contains("await b7DebugTipsWalk(app, prefix: prefix); OpenViewsAutomation.terminate()"))
    }

    static func quoted(_ s: String) -> [String] {
        s.split(separator: "\"", omittingEmptySubsequences: false).enumerated().compactMap { $0.offset % 2 == 1 ? String($0.element) : nil }
    }
}
