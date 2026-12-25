import Foundation
import SwiftUI
import YcodeBuild
import YcodeIDECore
import YcodeIDEShell

// YCODE_IDE_B7SIMTEST=<prefix>: beta 7's tests on a Ycode simulator
// (B7-SIMTEST, docs/beta7/b7-simtest.md), with an iOS project open:
//
//   1. the destination: YCODE_IDE_B7SIMTEST_DEST names a link destination
//      (`ycode-link:<host>/<device>`, default `ycode-link:localhost/
//      ycode-device`), chosen as the scheme's run destination
//   2. Product ▸ Test (⌘U): the run's progress, then the Test navigator
//      with each test's result
//   3. the test report (Failed Tests first, then All Tests) and the Issue
//      navigator with the failure's file and line
//
// Each state writes <prefix>-<state>.png; each step prints
// "b7simtest <state>: …".
extension ShellDriver {
    #if os(Linux)
    static func b7SimTestWalk(_ app: ShellAppModel, prefix: String) async {
        guard let w = app.workspace else {
            say("b7simtest: no project")
            return
        }
        func shot(_ state: String) async {
            await pause(0.6)
            say("b7simtest \(state): " + OpenViewsAutomation.screenshot(to: "\(prefix)-\(state).png"))
        }
        let id = ProcessInfo.processInfo.environment["YCODE_IDE_B7SIMTEST_DEST"] ?? ShellRemoteRun.prefix + "localhost/ycode-device"
        let device = id.split(separator: "/").last.map(String.init) ?? "ycode-device"
        let d = Destination(name: "\(device) (this computer)", specifier: "generic/platform=iOS Simulator", platform: "iOS", kind: .simulator,
                            osVersion: "27.1", identifier: id)
        w.session.destination = d
        await pause(0.5)
        let env = w.session.simulatorTestEnvironment?(d)
        say("b7simtest destination: \(d.name) → " + (env.map { e in
            ["YCODE_SIM_HOST", "YCODE_SIM_DEVICE", "YCODE_UI_TESTS_IN_APP"].map { "\($0)=\(e[$0] ?? "-")" }.joined(separator: " ")
        } ?? "no XIDE simulator"))
        await shot("workspace")

        // 2. ⌘U (Ctrl+U here).
        let started = Date()
        OpenViewsAutomation.press(.character("u"), modifiers: [.control])
        await pause(3)
        say("b7simtest running: activity \(String(describing: w.session.activity))")
        await shot("running")
        var shots = 0
        let limit = Double(ProcessInfo.processInfo.environment["YCODE_IDE_B7SIMTEST_TIMEOUT"] ?? "") ?? 2400
        while w.session.isBusy, Date().timeIntervalSince(started) < limit {
            await pause(30)
            shots += 1
            if shots % 4 == 0 { await shot("running-\(shots / 4)") }
        }
        let results = w.session.testResults.map { "\($0.key.suite ?? "")/\($0.key.name)=\($0.value)" }.sorted()
        say(String(format: "b7simtest finished in %.0f s: %@; %d failing; activity %@", Date().timeIntervalSince(started),
                   results.joined(separator: " "), w.session.failedTestCount, String(describing: w.session.activity)))
        // No results: the run's last lines say why.
        if results.isEmpty { for line in w.session.buildLog.suffix(40) { say("b7simtest log: " + line) } }
        w.navigator = .tests
        w.isNavigatorShown = true
        await pause(0.8)
        await shot("test-navigator")

        // 3. The report and the issues.
        if let i = w.session.lastTestReportIndex {
            w.navigator = .reports
            w.testing.selectReport("report:\(i)/Tests")
            await pause(0.8)
            let r = w.session.reports[i]
            say("b7simtest report: \(TestReportModel.title(r)) tests \(r.context.tests.map { "\($0.name) \($0.status)" })")
            await shot("test-report")
            if let tests = frame("test report filter 1") {
                OpenViewsAutomation.move(to: CGPoint(x: tests.midX, y: tests.midY))
                _ = await click("test report filter 1")
                await pause(0.6)
                await shot("test-report-all")
            }
        } else {
            say("b7simtest report: none")
        }
        w.navigator = .issues
        await pause(0.6)
        say("b7simtest issues: \(w.session.issues.map { "\($0.message) \($0.location?.file ?? "-"):\($0.location?.line ?? 0)" })")
        await shot("issues")
    }
    #else
    static func b7SimTestWalk(_ app: ShellAppModel, prefix: String) async {}
    #endif
}
