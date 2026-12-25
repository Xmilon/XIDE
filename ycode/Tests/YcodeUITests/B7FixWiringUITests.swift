import AppKit
import Foundation
import Testing
@testable import YcodeIDECore
@testable import YcodeUI

/// B7-FIX-WIRING (1.0.0-beta.7) on the macOS IDE: Open Developer Tool ▸
/// Gauge, Debug ▸ View Debugging ▸ Capture View Hierarchy and the Debug
/// menu's rules while paused (`workflows-observed.md` §8, `MenuStateRules`),
/// as the Linux IDE's (`B7FixWiringShellTests`).
@MainActor
@Suite(.serialized) struct B7FixWiringUITests {
    func submenu(_ bar: NSMenu, _ path: [String]) throws -> NSMenu {
        var m = bar
        for t in path { m = try #require(m.item(withTitle: t)?.submenu, "\(t)") }
        return m
    }

    @Test func gaugeIsPerformedByAppCommands() throws {
        _ = NSApplication.shared
        #expect(AppCommands.handles("showGauge:") && AppCommands.shared.responds(to: NSSelectorFromString("showGauge:")))
        let tools = try submenu(MainMenu.make(), ["XIDE", "Open Developer Tool"])
        let gauge = try #require(tools.item(withTitle: "Gauge"))
        #expect(gauge.target === AppCommands.shared && gauge.action == NSSelectorFromString("showGauge:"))
    }

    /// With no workspace window Capture View Hierarchy is disabled; with a
    /// window and no debug session too. The console rows go to their own
    /// validation while not paused.
    @Test func captureViewHierarchyFollowsTheDebugSession() throws {
        _ = NSApplication.shared
        let bar = MainMenu.make()
        let viewDebugging = try submenu(bar, ["Debug", "View Debugging"])
        MenuBarDelegate.shared.update(viewDebugging, controller: nil)
        let capture = try #require(viewDebugging.item(withTitle: "Capture View Hierarchy"))
        #expect(capture.action == NSSelectorFromString("captureViewHierarchy:"))
        #expect(capture.target === MenuBarDelegate.disabledTarget)
        let console = try submenu(bar, ["Debug", "Console"])
        let pkg = try WindowSnapshotTests().samplePackage()
        let wc = WorkspaceWindowController(session: WorkspaceSession(model: try WorkspaceModel(url: pkg)), loadDestinations: false,
                                           startLanguageService: false, openFirstFile: false)
        MenuBarDelegate.shared.update(viewDebugging, controller: wc)
        MenuBarDelegate.shared.update(console, controller: wc)
        #expect(capture.target === MenuBarDelegate.disabledTarget)
        #expect(console.item(withTitle: "Copy Row without Metadata")?.target == nil)
        #expect(wc.responds(to: NSSelectorFromString("captureViewHierarchy:")))
        // The Debug menu's other rows (§8 items 6, 8, 10).
        let debug = try submenu(bar, ["Debug"])
        #expect(debug.item(withTitle: "Induce Device Conditions")?.submenu == nil)
        #expect(try submenu(bar, ["Debug", "Debug Workflow"]).item(withTitle: "Load Symbols…") == nil)
        #expect(try submenu(bar, ["Debug", "StoreKit"]).items.filter(\.isSeparatorItem).count == 1)
        #expect(try submenu(bar, ["Debug", "GameKit"]).item(withTitle: "Manage Game Progress...") != nil)
    }

    /// The menu's Capture View Hierarchy shows what the bar's button does.
    @Test func captureViewHierarchyShowsTheBarNote() throws {
        _ = NSApplication.shared
        let debug = DebugAreaController()
        debug.showCaptureNote(fromBarButton: "debugViewHierarchy:")
        #expect(debug.lastCaptureNote == DebugBarExtrasTable.captureNote("debugViewHierarchy:", simulatorRun: false))
        #expect(debug.lastCaptureNote != nil)
    }

    // MARK: Build in Active Scheme (P-103) and the status bar (P-102)

    /// The Hello fixture in a project window.
    func helloWindow() throws -> (WorkspaceWindowController, URL, URL) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-b7fw-\(UUID().uuidString)")
        let proj = dir.appendingPathComponent("Hello.xcodeproj")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        let ycode = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.copyItem(at: ycode.appendingPathComponent("Tests/YcodeProjectTests/Fixtures/Hello.xcodeproj/project.pbxproj"),
                                         to: proj.appendingPathComponent("project.pbxproj"))
        let wc = WorkspaceWindowController(session: WorkspaceSession(model: try WorkspaceModel(url: proj)), loadDestinations: false,
                                           startLanguageService: false, openFirstFile: false)
        wc.applyDefaultLayout()
        return (wc, proj, dir)
    }

    /// The target menu's Build in Active Scheme adds and removes the target
    /// in the active scheme's Build targets, written to the scheme file.
    @Test func buildInActiveSchemeWritesTheScheme() throws {
        let (wc, proj, dir) = try helloWindow()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scheme = try #require(wc.session.scheme)
        let pe = try #require(wc.openProjectEditor(proj.path))
        let item = try #require(pe.targetMenuItems(for: "Hello").last)
        #expect(item.title == "Build in Active Scheme" && item.isEnabled && item.state == .on)
        _ = (item.target as? NSObject)?.perform(item.action, with: item)
        #expect(wc.session.model.schemeBuilds(scheme, target: "Hello") == false)
        let file = try #require(wc.session.model.schemeForEditing(named: scheme)?.url)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let again = try #require(pe.targetMenuItems(for: "Hello").last)
        #expect(again.state == .off && again.isEnabled)
        _ = (again.target as? NSObject)?.perform(again.action, with: again)
        #expect(wc.session.model.schemeBuilds(scheme, target: "Hello") == true)
        #expect(wc.session.model.schemeBuilds("No Such Scheme", target: "Hello") == nil)
    }

    /// Over the project editor the status bar shows the branch alone.
    @Test func projectEditorStatusBarHasNoPosition() throws {
        let (wc, proj, dir) = try helloWindow()
        defer { try? FileManager.default.removeItem(at: dir) }
        wc.debugArea.setPosition(line: 3, column: 4)
        #expect(wc.debugArea.positionLabel.stringValue == "Line: 3  Col: 4")
        _ = try #require(wc.openProjectEditor(proj.path))
        #expect(!ProjectEditorChrome.statusBarShowsPosition)
        #expect(wc.debugArea.positionLabel.stringValue.isEmpty)
        wc.showFocusedCaretPosition()
        #expect(wc.debugArea.positionLabel.stringValue.isEmpty)
    }

    // MARK: P-209: no project work in a key-equivalent search

    @Test func keyEquivalentSearchIsRecognised() {
        #expect(MenuBarDelegate.isKeyEquivalentSearch(eventType: .keyDown, menusOpen: 0))
        #expect(!MenuBarDelegate.isKeyEquivalentSearch(eventType: .keyDown, menusOpen: 1))
        #expect(!MenuBarDelegate.isKeyEquivalentSearch(eventType: .leftMouseDown, menusOpen: 0))
        #expect(!MenuBarDelegate.isKeyEquivalentSearch(eventType: nil, menusOpen: 0))
        #expect(DynamicMenus.keylessFills.isSuperset(of: ["Product ▸ Destination", "Product ▸ Test Plan", "Debug ▸ Attach to Process"]))
        #expect(!DynamicMenus.keylessFills.contains("Editor") && !DynamicMenus.keylessFills.contains("View ▸ Inspectors"))
    }

    /// The light update leaves the menus filled from state alone; the full
    /// one, when the menu opens, fills them.
    @Test func lightUpdateSkipsTheFillsUntilTheMenuOpens() throws {
        _ = NSApplication.shared
        let bar = MainMenu.make()
        let plans = try submenu(bar, ["Product", "Test Plan"])
        let marker = NSMenuItem(title: "marker", action: nil, keyEquivalent: "")
        marker.tag = MenuBarDelegate.dynamicTag
        plans.addItem(marker)
        let d = MenuBarDelegate.shared
        d.update(plans, controller: nil, context: nil, light: true)
        #expect(plans.items.contains(marker))
        d.stale.insert(ObjectIdentifier(plans))
        let open = d.openMenus
        d.menuWillOpen(plans)
        #expect(!plans.items.contains(marker) && !d.stale.contains(ObjectIdentifier(plans)))
        #expect(d.openMenus == open + 1)
        d.menuDidClose(plans)
        #expect(d.openMenus == open)
        // Titles and conditions still follow in the light update.
        let debug = try submenu(bar, ["Debug"])
        var ctx = MenuContext()
        ctx.isDebugging = true
        ctx.isPaused = true
        d.update(debug, controller: nil, context: ctx, light: true)
        #expect(debug.items.contains { $0.title == "Continue" })
    }
}
