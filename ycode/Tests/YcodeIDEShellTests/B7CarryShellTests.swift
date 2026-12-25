import Foundation
import Testing
@testable import YcodeEditorKit
@testable import YcodeIDECore
@testable import YcodeIDEShell

/// B7-CARRY (1.0.0-beta.7) on the Linux IDE's model: the test-process rule,
/// the menu items whose features merged in beta 6 (each enabled, checked
/// and performed as the macOS IDE does), View ▸ Show / Hide Toolbar and the
/// ⌃6 filter field's rule.
@MainActor
@Suite(.serialized) struct B7CarryShellTests {
    static func app(_ url: URL) throws -> ShellAppModel {
        let app = ShellAppModel(recentProjects: RecentProjects(defaults: UserDefaults(suiteName: "b7-carry-\(UUID().uuidString)")!),
                                engine: { ScriptedEngine(lines: [], issues: []) })
        #expect(app.open(path: url.path))
        return app
    }

    static func item(_ action: String) throws -> MenuCommand {
        let all = CommandTable.menus.flatMap { Self.commands($0.1) } + EditorMenu.items(for: .source).flatMap { Self.commands([$0]) }
        return try #require(all.first { $0.action == action && !$0.isAlternate })
    }

    static func commands(_ items: [MenuItemSpec]) -> [MenuCommand] {
        items.flatMap { i -> [MenuCommand] in
            switch i {
            case .command(let c): return [c]
            case .submenu(_, let sub): return commands(sub)
            default: return []
            }
        }
    }

    static func row(_ app: ShellAppModel, _ action: String) -> ShellMenuRow? {
        ShellMenuModel.rows(app).first { $0.action == action }
    }

    // MARK: 1. Test processes

    /// SwiftPM's Linux test runners are test processes, so they keep their
    /// state out of the user's data; Open Quickly's SDK search follows the
    /// same rule (it had its own, without the runners).
    @Test func linuxTestRunnersAreTestProcessesEverywhere() {
        #expect(IDEProcess.isTestProcess(named: "YcodeIDECoreTests-test-runner", environment: [:]))
        #expect(IDEProcess.isTestProcess(named: "YcodeIDECoreTests-test-runner.exe", environment: [:]))
        #expect(IDEProcess.isTestProcess(named: "ycodePackageTests.xctest", environment: [:]))
        #expect(!IDEProcess.isTestProcess(named: "ycode-ide", environment: [:]))
        #expect(IDEProcess.isTestProcess, "this runner: \(ProcessInfo.processInfo.processName)")
        #expect(OpenQuicklySDK.isEnabledByDefault == false)
        #expect(RecentProjects.shared.defaults !== UserDefaults.standard)
    }

    // MARK: 2. Editor ▸ Minimap, Show All Issues

    @Test func minimapAndShowAllIssues() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let app = try Self.app(pkg.url)
        let m = try #require(app.workspace)
        let saved = Preferences.shared.showMinimap
        defer { Preferences.shared.showMinimap = saved }
        Preferences.shared.showMinimap = true
        // No file: both disabled (macOS: `hasSourceFile`).
        // (With no file the Editor menu may not list them at all.)
        #expect(!ShellMenuModel.isEnabled(try Self.item("toggleMinimap:"), app: app))
        #expect(!ShellMenuModel.isEnabled(try Self.item("toggleInlineIssues:"), app: app))
        m.open(pkg.path("Sources/DemoCore/Greeting.swift"))
        let minimap = try #require(Self.row(app, "toggleMinimap:"))
        #expect(minimap.isEnabled && minimap.isChecked && minimap.shortcut == "⌃⇧⌘M")
        ShellMenuModel.perform(try Self.item("toggleMinimap:"), app: app)
        #expect(Preferences.shared.showMinimap == false)
        #expect(Self.row(app, "toggleMinimap:")?.isChecked == false)
        ShellMenuModel.perform(try Self.item("toggleMinimap:"), app: app)
        #expect(Preferences.shared.showMinimap)
        // Show All Issues: enabled, its title kept (P-007); the editor's
        // issues go and come back.
        let issues = try #require(Self.row(app, "toggleInlineIssues:"))
        #expect(issues.isEnabled && issues.title == "Show All Issues" && issues.shortcut == "⌃⌘L")
        #expect(m.showsInlineIssues)
        ShellMenuModel.perform(try Self.item("toggleInlineIssues:"), app: app)
        #expect(!m.showsInlineIssues && m.shownEditorIssues.isEmpty)
        #expect(Self.row(app, "toggleInlineIssues:")?.title == "Show All Issues")
        ShellMenuModel.perform(try Self.item("toggleInlineIssues:"), app: app)
        #expect(m.showsInlineIssues && m.shownEditorIssues == m.editorIssues)
        app.closeWorkspace()
    }

    // MARK: 2. Navigate ▸ Jump to Next / Previous Change

    @Test func jumpsBetweenChanges() async throws {
        let g = try GitPackage()
        defer { g.remove() }
        let app = try Self.app(g.url)
        let m = try #require(app.workspace)
        await m.sourceControl.idle()
        m.open(g.workspacePath("Sources/DemoCore/Greeting.swift"))
        await m.sourceControl.idle()
        let b = try #require(m.editor?.buffer)
        // Two changes: a line added at the top, one at the end.
        b.setCaret(0)
        b.insertText("// first\n")
        b.setCaret((b.text as NSString).length)
        b.insertText("// last\n")
        for _ in 0..<40 where m.sourceControl.changeRegions.count < 2 {
            try await Task.sleep(nanoseconds: 100_000_000)
            await m.sourceControl.idle()
        }
        let regions = m.sourceControl.changeRegions
        #expect(regions.count == 2)
        let next = try #require(Self.row(app, "jumpToNextChange:"))
        #expect(next.isEnabled && next.shortcut == "⌃\\")
        #expect(Self.row(app, "jumpToPreviousChange:")?.shortcut == "⌃⇧\\")   // ⌃| in ShellShortcut's notation
        b.setCaret(b.document.lineStart(2))
        ShellMenuModel.perform(try Self.item("jumpToNextChange:"), app: app)
        #expect(b.caretLine + 1 == regions[1].firstLine && b.selection.isEmpty)
        // Wrapping: past the last change, back to the first.
        ShellMenuModel.perform(try Self.item("jumpToNextChange:"), app: app)
        #expect(b.caretLine + 1 == regions[0].firstLine)
        ShellMenuModel.perform(try Self.item("jumpToPreviousChange:"), app: app)
        #expect(b.caretLine + 1 == regions[1].firstLine)
        app.closeWorkspace()
    }

    // MARK: 2. Placeholders, Find and Select, several selections

    @Test func placeholdersFindAndSelectAndSelections() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        try "let a = f(<#first#>, <#second#>)\nlet name = name + name\n"
            .write(toFile: pkg.path("Sources/DemoCore/Place.swift"), atomically: true, encoding: .utf8)
        let app = try Self.app(pkg.url)
        let m = try #require(app.workspace)
        m.open(pkg.path("Sources/DemoCore/Place.swift"))
        let b = try #require(m.editor?.buffer)
        let ns = b.text as NSString
        b.setCaret(0)
        #expect(Self.row(app, "jumpToNextPlaceholder:")?.isEnabled == true)
        #expect(Self.row(app, "jumpToNextPlaceholder:")?.shortcut == "⌃/")
        ShellMenuModel.perform(try Self.item("jumpToNextPlaceholder:"), app: app)
        #expect(b.selection.nsRange == ns.range(of: "<#first#>"))
        ShellMenuModel.perform(try Self.item("jumpToNextPlaceholder:"), app: app)
        #expect(b.selection.nsRange == ns.range(of: "<#second#>"))
        ShellMenuModel.perform(try Self.item("jumpToPreviousPlaceholder:"), app: app)
        #expect(b.selection.nsRange == ns.range(of: "<#first#>"))
        // Find and Select Next adds the next find match to the selections.
        m.findBar.query = "name"
        b.setCaret(ns.range(of: "let name").location)
        let find = try #require(Self.row(app, "findAndSelectNext:"))
        #expect(find.isEnabled && find.shortcut == "⌥⌘G")
        ShellMenuModel.perform(try Self.item("findAndSelectNext:"), app: app)
        ShellMenuModel.perform(try Self.item("findAndSelectNext:"), app: app)
        #expect(b.selectionRanges.filter { $0.length > 0 }.count == 2)
        #expect(b.selectionRanges.allSatisfy { $0.length == 0 || ns.substring(with: $0) == "name" })
        ShellMenuModel.perform(try Self.item("findAndSelectPrevious:"), app: app)
        #expect(b.selectionRanges.filter { $0.length > 0 }.count == 3)
        // The several-selection items: enabled with a source file, as macOS.
        b.setCaret(ns.range(of: "name").location + 1)
        for a in ["editAllInScope:", "selectAllSymbols:", "selectColumnUp:", "selectColumnDown:", "selectNextOccurrence:",
                  "selectPreviousOccurrence:"] {
            #expect(Self.row(app, a)?.isEnabled == true, "\(a)")
        }
        ShellMenuModel.perform(try Self.item("editAllInScope:"), app: app)
        #expect(b.selectionRanges.count == 3)
        // Split Selection By Lines needs a selection (macOS too).
        b.setCaret(0)
        #expect(Self.row(app, "splitSelectionByLines:")?.isEnabled == false)
        b.setSelection(EditorSelection(anchor: 0, head: ns.length))
        #expect(Self.row(app, "splitSelectionByLines:")?.isEnabled == true)
        // Show Predictive Completion stays disabled: the Linux editor has no
        // prediction yet (L-142).
        #expect(Self.row(app, "showPredictiveCompletion:")?.isEnabled == false)
        app.closeWorkspace()
    }

    /// The candidate after (or before) the selections, wrapping, never one
    /// already selected (the macOS editor's `addToSelection`).
    @Test func nextRangeWrapsAndSkipsSelected() {
        let c = [NSRange(location: 0, length: 2), NSRange(location: 10, length: 2), NSRange(location: 20, length: 2)]
        #expect(WorkspaceShellModel.nextRange(c, after: [NSRange(location: 10, length: 2)], forward: true) == c[2])
        #expect(WorkspaceShellModel.nextRange(c, after: [NSRange(location: 20, length: 2)], forward: true) == c[0])
        #expect(WorkspaceShellModel.nextRange(c, after: [NSRange(location: 10, length: 2)], forward: false) == c[0])
        #expect(WorkspaceShellModel.nextRange(c, after: c, forward: true) == nil)
    }

    // MARK: 2. Tabs and the jump-bar menus

    @Test func tabAndJumpBarItems() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let app = try Self.app(pkg.url)
        let m = try #require(app.workspace)
        // With no file, View ▸ Editor's Related Items, Group Files and
        // Document Items are enabled (macOS `validateMenuParityItem`), and
        // so is Duplicate Editor Tab (P-008).
        for a in ["showRelatedItemsMenu:", "showGroupFilesMenu:", "showDocumentItemsMenu:", "openUsingTab:", "newTab:", "duplicateEditorTab:"] {
            #expect(Self.row(app, a)?.isEnabled == true, "\(a)")
        }
        #expect(Self.row(app, "showDocumentItemsMenu:")?.shortcut == "⌃6")
        #expect(Self.row(app, "openUsingTab:")?.shortcut == "⌥⌘,")
        m.open(pkg.path("Sources/DemoCore/Greeting.swift"))
        let tabs = m.editorTabs.tabs.count
        ShellMenuModel.perform(try Self.item("openUsingTab:"), app: app)
        #expect(m.editorTabs.tabs.count == tabs + 1)
        for a in ["duplicateEditorTab:", "openInNewTab:", "toggleEditorTabBar:", "togglePinEditorTab:", "showTopLevelItemsMenu:"] {
            #expect(Self.row(app, a)?.isEnabled == true, "\(a)")
        }
        let before = m.jumpBarMenuRequests.last?.serial ?? 0
        ShellMenuModel.perform(try Self.item("showDocumentItemsMenu:"), app: app)
        #expect(m.jumpBarMenuRequests.last?.kind == .documentItems && m.jumpBarMenuRequests.last?.serial == before + 1)
        app.closeWorkspace()
    }

    // MARK: Relayed: Product ▸ Scheme (B7-SCHEMES)

    /// Edit Scheme… and Manage Schemes… are enabled with a workspace and
    /// open B7-SCHEMES' sheets (an app project, as `SchemesB7ShellTests`).
    @Test func editAndManageSchemes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-b7carry-schemes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var o = ProjectOptions()
        o.productName = "Parity"
        o.organizationIdentifier = "org.ycode.tests"
        o.setStorage(.none)
        let app = try Self.app(try ProjectTemplate.app.create(platform: "iOS", options: o, in: dir))
        let m = try #require(app.workspace)
        #expect(Self.row(app, "editScheme:")?.isEnabled == true)
        #expect(Self.row(app, "manageSchemes:")?.isEnabled == true)
        ShellMenuModel.perform(try Self.item("editScheme:"), app: app)
        #expect(m.schemeSheets.editor != nil)
        ShellMenuModel.perform(try Self.item("manageSchemes:"), app: app)
        #expect(m.schemeSheets.manage != nil)
        app.closeWorkspace()
        #expect(!ShellMenuModel.isEnabled(try Self.item("editScheme:"), app: app))
    }

    // MARK: 3. View ▸ Show / Hide Toolbar

    @Test func toolbarHidesAndShows() throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let app = try Self.app(pkg.url)
        let m = try #require(app.workspace)
        let row = try #require(Self.row(app, "toggleToolbarShown:"))
        #expect(row.isEnabled && row.title == "Hide Toolbar" && row.shortcut == "⌥⌘T")
        #expect(m.isToolbarShown)
        ShellMenuModel.perform(try Self.item("toggleToolbarShown:"), app: app)
        #expect(!m.isToolbarShown && Self.row(app, "toggleToolbarShown:")?.title == "Show Toolbar")
        #expect(WorkspaceChrome.topBandHeight(toolbarShown: false) == WorkspaceChrome.titleBarHeightWithoutToolbar)
        #expect(WorkspaceChrome.topBandHeight(toolbarShown: true) == WorkspaceChrome.toolbarHeight)
        ShellMenuModel.perform(try Self.item("toggleToolbarShown:"), app: app)
        #expect(m.isToolbarShown && Self.row(app, "toggleToolbarShown:")?.title == "Hide Toolbar")
        app.closeWorkspace()
        // Welcome only: no toolbar to toggle; the generic title.
        let row2 = try #require(Self.row(app, "toggleToolbarShown:"))
        #expect(!row2.isEnabled && row2.title == "Show Toolbar")
    }

    // MARK: 4. ⌃6's filter field

    @Test func filterFieldShowsOnceSomethingIsTyped() {
        #expect(!JumpBarSegmentMenus.showsFilterField(query: ""))
        #expect(JumpBarSegmentMenus.showsFilterField(query: "l"))
    }
}
