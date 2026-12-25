import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
#if os(Linux)
import OVPlatform
#endif

// YCODE_IDE_B7AXINSPECT=<prefix>  The Accessibility Inspector (B7-AXINSPECT):
//   Ycode ▸ Open Developer Tool ▸ Accessibility Inspector from the menu bar;
//   the target (YCODE_AXINSPECT_FIXTURE=1: the sample app; otherwise the
//   live simulators); the pointer: hover and click on the screen select an
//   element; Next in VoiceOver order; an action; the Audit section: Run
//   Audit, an issue opened with its fix suggestions and capture and
//   highlighted, Show Element, the HTML report; the Settings section: a
//   switch and Dynamic Type; the contrast calculator. Writes <prefix>-ax-<state>.png and prints one
//   "axinspect: …" line per check, then "axinspect: ok" or
//   "axinspect: FAILED <checks>".

#if os(Linux)
extension ShellDriver {
    static func b7AXInspectWalk(_ app: ShellAppModel, prefix: String) async {
        var failed: [String] = []
        func check(_ ok: Bool, _ what: String) {
            say("axinspect: \(ok ? "ok" : "FAILED") \(what)")
            if !ok { failed.append(what) }
        }
        let viaMenu = await DeviceHubDriver.choose(["XIDE", "Open Developer Tool", AXInspectorConstants.menuTitle])
        if !viaMenu { app.showAccessibilityInspector() }
        if viaMenu || ProcessInfo.processInfo.environment["OV_PLATFORM"] == "headless" {
            check(viaMenu, "Open Developer Tool ▸ Accessibility Inspector")
        } else {
            // On SDL the Welcome window's menu popups are not reachable by the
            // automation (no popup opens); the headless back end and the shell
            // tests check the menu path, this run opens it through its action.
            say("axinspect: note: menu popup not reachable on this back end; opened through the menu item's action")
        }
        let m = ShellAXInspector.shared
        let core = m.core
        // A live simulator answers over ssh or its control socket: allow a minute.
        let tries = AXFixtureSource.isRequested ? 100 : 300
        for _ in 0..<tries where core.snapshot == nil || core.isLoading {
            await pause(0.2)
            if core.targets.isEmpty && !core.isLoading && core.status == AXInspectorConstants.noTargets { break }
        }
        await pause(1.0)
        guard let window = OpenViewsAutomation.windowIndex(sceneID: ShellAppModel.accessibilityInspectorWindowID) else {
            check(false, "the window opened")
            say("axinspect: FAILED \(failed)")
            return
        }
        func shot(_ state: String) async {
            await pause(0.8)
            say("axinspect \(state): " + OpenViewsAutomation.screenshot(window, to: "\(prefix)-ax-\(state).png"))
        }
        func frame(_ name: String) -> CGRect? { OpenViewsAutomation.identifiedFrames(window)[name] }
        func click(_ name: String) async -> Bool {
            guard let f = frame(name) else { say("axinspect: no target \(name)"); return false }
            await OpenViewsAutomation.click(at: CGPoint(x: f.midX, y: f.midY), window: window)
            await pause(0.5)
            return true
        }
        say("axinspect: targets=\(core.targets.map(\.title)) target=\"\(core.targetTitle)\" selected=\(core.selectedID ?? "-")")
        guard let snapshot = core.snapshot, let screen = frame("axinspect screen") else {
            check(false, "a target with a screen (\(core.status))")
            await shot("0-no-target")
            say("axinspect: FAILED \(failed)")
            return
        }
        check(frame("axinspect section Basic") != nil && frame("axinspect row Label") != nil, "Basic section shown")
        await shot("1-inspection")

        // The pointer: hover, then click, on an element of the screen.
        let r = AXInspectorScreen.screenRect(snapshot.info, in: screen.size)
        let scale = Double(r.width) / snapshot.info.screenWidth
        func point(_ id: String) -> CGPoint? {
            guard let f = snapshot.element(id)?.frame else { return nil }
            return CGPoint(x: screen.minX + r.minX + f.midX * scale, y: screen.minY + r.minY + f.midY * scale)
        }
        check(await click("axinspect pointer") && core.isInspecting, "pointer on")
        // The sample's star, else an element in the middle of the visible screen.
        let visible = snapshot.navigationOrder.filter { e in
            e.frame.width > 0 && e.frame.y >= 0 && e.frame.y + e.frame.height <= snapshot.info.screenHeight
        }
        let hoverTarget = snapshot.element("favorite") != nil ? "favorite" : (visible.dropFirst(visible.count / 2).first?.id ?? "")
        if let p = point(hoverTarget) {
            OpenViewsAutomation.move(to: p, window: window)
            await pause(0.6)
            check(core.hoverID == hoverTarget, "hover highlights \(hoverTarget) (\(core.hoverID ?? "-"))")
            await shot("2-hover")
            await OpenViewsAutomation.click(at: p, window: window)
            await pause(0.6)
            check(core.selectedID == hoverTarget && !core.isInspecting, "click selects \(hoverTarget) and ends Target an element")
            await shot("3-selected")
        }
        // VoiceOver order: Next moves to the following element.
        let order = core.navigationList.map(\.id)
        let at = core.selectedID.flatMap { order.firstIndex(of: $0) }
        if let at, at + 1 < order.count, await click("axinspect next") {
            check(core.selectedID == order[at + 1], "Next follows VoiceOver order")
        }
        for title in ["Actions", "Element", "Hierarchy", "Notifications"] where !core.isOpen(title) { core.toggleSection(title) }
        // An action on the switch of the sample (any element otherwise).
        let actionTarget = snapshot.element("alerts") != nil ? "alerts" : core.selectedID
        core.select(actionTarget)
        await pause(0.4)
        let before = core.selected?.value
        if await click("axinspect action activate") {
            // A live action settles on the device first (several seconds).
            let waits = AXFixtureSource.isRequested ? 20 : 300
            for _ in 0..<waits where core.selected?.value == before && !core.status.hasPrefix("Activate") { await pause(0.2) }
            check(core.status.hasPrefix("Activate"), "Activate performed (\(core.status); value \(before ?? "-") → \(core.selected?.value ?? "-"))")
        }
        await shot("4-action")

        // Audit.
        core.pane = .audit
        await pause(0.5)
        check(await click("axinspect run audit"), "Run Audit")
        for _ in 0..<50 where core.runs.isEmpty { await pause(0.2) }
        let run = core.runs.first
        say("axinspect: \(run?.name ?? "-") \(run?.summary ?? "-")")
        check((run?.issues.count ?? 0) > 0, "the audit lists issues")
        if let issue = run?.issues.first(where: { $0.kind == .contrast }) ?? run?.issues.first {
            core.toggleExplanation(issue)
            core.toggleFix(issue)
            core.toggleCapture(issue)
            await pause(0.4)
            _ = await click("axinspect issue \(issue.id)")
            check(core.selectedIssueID == issue.id && core.highlights.first?.kind == .issue, "a click on the issue highlights its element")
            await shot("5-audit")
            core.showElement(issue)
            await pause(0.4)
            check(core.pane == .inspection && core.selectedID == issue.elementID, "Show Element")
            await shot("6-show-element")
        }
        let report = core.reportHTML()
        check(report.contains("Fix Suggestion:") && report.contains("data:image/png;base64,"), "audit report (\(report.utf8.count) bytes)")
        try? report.write(toFile: "\(prefix)-ax-report.html", atomically: true, encoding: .utf8)

        // Settings.
        core.pane = .settings
        await pause(0.5)
        if let t = core.target {
            let on = core.settings.isOn(.reduceMotion)
            m.set(.reduceMotion, on: !on)
            for _ in 0..<20 where core.settings.isOn(.reduceMotion) == on { await pause(0.2) }
            check(core.settings.isOn(.reduceMotion) != on, "Reduce Motion switched on \(t.deviceName)")
            m.setContentSize(.accessibilityMedium)
            for _ in 0..<20 where core.settings.contentSize != .accessibilityMedium { await pause(0.2) }
            check(core.settings.contentSize == .accessibilityMedium, "Dynamic Type set")
            check(!core.isAvailable(.boldText) && core.unavailableHelp(.boldText) != nil, "Bold text disabled with a tooltip (guest key OPEN)")
            await shot("7-settings")
            // Leave the device as it was.
            m.set(.reduceMotion, on: on)
            m.setContentSize(.large)
            await pause(1.0)
        }

        // The Color Contrast Calculator (⌥⌘C).
        core.isCalculatorShown = true
        if let grey = AXColor(hex: "#767676") { core.calculator.foreground = grey }
        await pause(0.4)
        check(frame("axinspect calculator") != nil && core.calculator.ratioText == "4.5:1", "contrast calculator \(core.calculator.ratioText)")
        await shot("8-calculator")
        say(failed.isEmpty ? "axinspect: ok" : "axinspect: FAILED \(failed)")
    }
}
#endif
