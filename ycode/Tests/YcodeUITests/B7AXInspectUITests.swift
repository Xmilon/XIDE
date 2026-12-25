import AppKit
import Foundation
import Testing
@testable import YcodeIDECore
@testable import YcodeUI

/// B7-AXINSPECT on the macOS IDE: Ycode ▸ Open Developer Tool ▸
/// Accessibility Inspector, the window over the sample (`AXFixtureSource`):
/// the target menu, the pointer on the screen view, the Inspection pane's
/// sections, an action, the Audit pane with issues, the Settings pane.
/// Offscreen (the test guard keeps windows off the displays). With
/// `YCODE_AXINSPECT_SHOTS=<dir>` the states are saved as PNGs.
@MainActor
@Suite(.serialized) struct B7AXInspectUITests {
    func window(_ source: AXInspectorSource = AXFixtureSource()) async -> AccessibilityInspectorWindowController {
        _ = NSApplication.shared
        let w = AccessibilityInspectorWindowController(source: source)
        w.window?.setFrame(NSRect(x: 0, y: 0, width: AXInspectorLayout.windowWidth, height: AXInspectorLayout.windowHeight), display: false)
        await w.model.refreshTargets()
        w.window?.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    func views<T: NSView>(_ type: T.Type, in v: NSView) -> [T] {
        ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { views(type, in: $0) }
    }

    func identified(_ id: String, in v: NSView) -> NSView? {
        if v.accessibilityIdentifier() == id { return v }
        for s in v.subviews { if let f = identified(id, in: s) { return f } }
        return nil
    }

    func shot(_ w: AccessibilityInspectorWindowController, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["YCODE_AXINSPECT_SHOTS"], let view = w.window?.contentView?.superview ?? w.window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("mac-ax-\(name).png"))
    }

    @Test func menuItemOpensTheInspector() throws {
        _ = NSApplication.shared
        #expect(AppCommands.handles("showAccessibilityInspector:"))
        #expect(AppCommands.shared.responds(to: NSSelectorFromString("showAccessibilityInspector:")))
        let tools = try #require(MainMenu.make().item(withTitle: "XIDE")?.submenu?.item(withTitle: "Open Developer Tool")?.submenu)
        let item = try #require(tools.item(withTitle: "Accessibility Inspector"))
        #expect(item.target === AppCommands.shared && item.action == NSSelectorFromString("showAccessibilityInspector:"))
        // Apple's own tool of that name is not listed twice.
        let found = [DeveloperTools.Tool(name: "Accessibility Inspector", url: URL(fileURLWithPath: "/Dev/Applications/Accessibility Inspector.app")),
                     DeveloperTools.Tool(name: "Instruments", url: URL(fileURLWithPath: "/Dev/Applications/Instruments.app"))]
        DynamicMenus.fillDeveloperTools(tools, tools: found.filter { $0.name != AXInspectorConstants.menuTitle })
        #expect(tools.items.filter { $0.title == "Accessibility Inspector" }.count == 1)
    }

    @Test func showOpensOneWindow() async {
        AccessibilityInspectorWindowController.makeSource = { AXFixtureSource() }
        defer { AccessibilityInspectorWindowController.makeSource = { AXInspectorSources.standard() } }
        let a = AccessibilityInspectorWindowController.show()
        let b = AccessibilityInspectorWindowController.show()
        #expect(a === b && a.window?.title == "Accessibility Inspector")
        a.close()
        #expect(AccessibilityInspectorWindowController.shared == nil)
    }

    @Test func inspectionPane() async throws {
        let w = await window()
        let content = try #require(w.window?.contentView)
        #expect(w.targetMenu.itemTitles == ["iPhone 18 Pro \u{2014} Trails"] && w.targetMenu.isEnabled)
        #expect(w.processMenu.itemTitles == ["All processes", "Trails"] && w.processMenu.titleOfSelectedItem == "All processes")
        #expect(w.paneControl.segmentCount == 3 && w.paneControl.toolTip(forSegment: 1) == "Audit")
        for s in AXInspectorConstants.sectionTitles { #expect(identified("axinspect section \(s)", in: content) != nil, "\(s)") }
        // Only Basic is open at first (§3.1).
        #expect(identified("axinspect row Label", in: content) != nil && identified("axinspect breadcrumb", in: content) == nil)
        #expect(identified("axinspect preview", in: content) != nil && identified("axinspect navigation", in: content) != nil)
        w.model.toggleSection("Hierarchy")
        w.model.toggleSection("Element")
        #expect(identified("axinspect breadcrumb", in: content) != nil && identified("axinspect row Frame", in: content) != nil)
        #expect(!w.model.canSelectPrevious && w.model.canSelectNext)
        // The pointer: hover and click on the screen view.
        w.pointerButton.performClick(nil)
        #expect(w.model.isInspecting)
        w.screenView.frame = NSRect(x: 0, y: 0, width: AXInspectorLayout.screenColumnWidth, height: 560)
        let share = try #require(w.model.snapshot?.element("share")).frame
        let p = w.screenView.viewRect(share)
        let pt = try #require(w.screenView.screenPoint(NSPoint(x: p.midX, y: p.midY)))
        w.model.hover(x: pt.x, y: pt.y)
        #expect(w.model.hoverID == "share")
        shot(w, "2-hover")
        w.model.click(x: pt.x, y: pt.y)
        // A click selects and ends Target an element.
        #expect(w.model.selectedID == "share" && !w.model.isInspecting && identified("axinspect tree share", in: content) != nil)
        #expect(w.screenView.screenPoint(NSPoint(x: 1, y: 1)) == nil)
        // A collapsed section hides its rows.
        w.model.toggleSection("Basic")
        #expect(identified("axinspect row Label", in: content) == nil)
        w.model.toggleSection("Basic")
        shot(w, "1-inspection")
        // ⌥Space and ⌃⌘→.
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0, context: nil,
                                                  characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        #expect(w.handleKey(space) && w.model.isInspecting)
        let right = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command], timestamp: 0, windowNumber: 0,
                                                  context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124))
        #expect(w.handleKey(right) && w.model.selectedID == "details")
        w.close()
    }

    @Test func actionsAuditAndSettings() async throws {
        let source = AXFixtureSource()
        let w = await window(source)
        let content = try #require(w.window?.contentView)
        w.model.select("alerts")
        w.model.toggleSection("Actions")
        let row = try #require(identified("axinspect action activate", in: content))
        let activate = try #require(views(NSButton.self, in: row).first { $0.title == AXInspectorConstants.perform })
        activate.performClick(nil)
        for _ in 0..<50 where w.model.selected?.value != "1" { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(w.model.selected?.value == "1")
        shot(w, "4-action")
        // Audit.
        w.paneControl.selectedSegment = 1
        w.paneControl.sendAction(w.paneControl.action, to: w.paneControl.target)
        #expect(w.model.pane == .audit)
        let run = try #require(views(NSButton.self, in: content).first { $0.title == "Run Audit" })
        run.performClick(nil)
        for _ in 0..<100 where w.model.runs.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        let issues = try #require(w.model.runs.first?.issues)
        #expect(issues.count >= 10 && identified("axinspect group Audit 1", in: content) != nil)
        let contrast = try #require(issues.first { $0.kind == .contrast })
        w.model.highlight(contrast)
        w.model.toggleExplanation(contrast)
        w.model.toggleFix(contrast)
        w.model.toggleCapture(contrast)
        #expect(identified("axinspect issue \(contrast.id)", in: content) != nil && identified("axinspect capture", in: content) != nil)
        #expect(views(NSTextField.self, in: content).contains { $0.stringValue.hasPrefix("Try text color #") })
        shot(w, "5-audit")
        // Group by Screen, then the report through the (replaced) save panel.
        w.model.grouping = .screen
        #expect(identified("axinspect group Screen 1", in: content) != nil)
        w.model.grouping = .audit
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("axinspect-ui-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: url) }
        let saved = AXInspectorReportSaver.choose
        AXInspectorReportSaver.choose = { _, done in done(url) }
        defer { AXInspectorReportSaver.choose = saved }
        let save = try #require(views(NSButton.self, in: content).first { $0.toolTip == AXInspectorConstants.saveReport })
        save.performClick(nil)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("<h2>Audit 1"))
        if let dir = ProcessInfo.processInfo.environment["YCODE_AXINSPECT_SHOTS"] {
            try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: dir).appendingPathComponent("mac-ax-report.html"))
        }
        let show = try #require(views(NSButton.self, in: identified("axinspect issue \(contrast.id)", in: content) ?? content)
            .first { $0.toolTip == AXInspectorConstants.showElement })
        show.performClick(nil)
        #expect(w.model.pane == .inspection && w.model.selectedID == contrast.elementID && w.paneControl.selectedSegment == 0)
        // Settings.
        w.model.pane = .settings
        let rows = AXInspectorSetting.allCases.map { identified("axinspect setting \($0.rawValue)", in: content) }
        #expect(rows.allSatisfy { $0 != nil } && identified("axinspect setting dynamic-type", in: content) != nil)
        let reduceRow = try #require(identified("axinspect setting reduce-motion", in: content))
        let reduce = try #require(views(NSSwitch.self, in: reduceRow).first)
        reduce.performClick(nil)
        for _ in 0..<50 where !w.model.settings.isOn(.reduceMotion) { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(w.model.settings.isOn(.reduceMotion))
        #expect(await source.sent.first == ["accessibility", "reduce-motion", "on"])
        // Switches whose guest setting is OPEN are disabled with a tooltip (§8).
        let bold = try #require(identified("axinspect setting bold-text", in: content))
        #expect(views(NSSwitch.self, in: bold).first?.isEnabled == false && bold.toolTip == AXInspectorConstants.unknownGuestSetting)
        shot(w, "7-settings")
        w.close()
    }

    @Test func contrastCalculatorAndClear() async throws {
        let w = await window()
        let content = try #require(w.window?.contentView)
        // ⌥⌘C.
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command], timestamp: 0, windowNumber: 0,
                                                context: nil, characters: "\u{E7}", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        #expect(w.handleKey(key) && w.model.isCalculatorShown && identified("axinspect calculator", in: content) != nil)
        let textRow = try #require(identified("axinspect calculator text", in: content))
        let text = try #require(views(NSTextField.self, in: textRow).first { $0.isEditable })
        text.stringValue = "#767676"
        text.sendAction(text.action, to: text.target)
        #expect(w.model.calculator.ratioText == "4.5:1")
        #expect(views(NSTextField.self, in: content).contains { $0.stringValue == "4.5:1" })
        #expect(views(NSTextField.self, in: content).contains { $0.stringValue == "Passes at 17pt Regular" })
        shot(w, "8-calculator")
        w.model.isCalculatorShown = false
        // Clear asks first.
        w.model.pane = .audit
        await w.model.runAudit()
        let clear = try #require(views(NSButton.self, in: content).first { $0.toolTip == AXInspectorConstants.clear })
        clear.performClick(nil)
        #expect(identified("axinspect confirm clear", in: content) != nil && w.model.runs.count == 1)
        let confirmRow = try #require(identified("axinspect confirm clear", in: content))
        let confirm = try #require(views(NSButton.self, in: confirmRow).first { $0.title == "Clear" })
        confirm.performClick(nil)
        #expect(w.model.runs.isEmpty)
        w.close()
    }

    @Test func noSimulators() async throws {
        let w = await window(AXFixtureSource(available: false))
        let content = try #require(w.window?.contentView)
        #expect(w.targetMenu.itemTitles == ["No target"] && !w.targetMenu.isEnabled && !w.pointerButton.isEnabled)
        #expect(views(NSTextField.self, in: content).contains { $0.stringValue == AXInspectorConstants.noTargets })
        shot(w, "0-no-target")
        w.close()
    }
}
