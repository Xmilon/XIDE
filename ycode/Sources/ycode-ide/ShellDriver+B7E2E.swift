import Foundation
import SwiftUI
import YcodeBuild
import YcodeIDECore
import YcodeIDEShell
#if os(Linux)
import OVPlatform
#endif

// YCODE_IDE_B7E2E=<prefix>: B7-E2E (1.0.0-beta.7 wave 2), one iOS app the
// whole way in the Linux IDE on arm64 Linux, the simulator on the same
// machine (docs/E2E-LINUX.md):
//
//   workspace         a new iOS ▸ App project open, ContentView.swift in the editor
//   destination-menu  Product ▸ Destination with this computer's devices
//   running           after Run (⌘R): the build, the launch, the console
//   device            the device's screen (the app's first frame settled)
//   stopped           after Stop (⌘.)
//   running-2, device-2, stopped-2
//                     the second Run after an edit (incremental build, the
//                     restored device)
//
// Environment: YCODE_B7E2E_DIR (where the project goes; default the
// temporary folder's ycode-b7e2e), YCODE_B7E2E_NAME (default E2EApp),
// YCODE_B7E2E_RUNTIME ("27.1" picks that runtime's iPhone; default the
// newest), YCODE_B7E2E_DEVICE (a device's name, before the runtime's
// iPhone), YCODE_B7E2E_TIMEOUT (seconds per run, default 3600).
// Each state writes <prefix>-<state>.png and prints a "b7e2e …" line; the
// last lines are the timing table.
extension ShellDriver {
    #if os(Linux)
    static func b7E2EWalk(_ app: ShellAppModel, prefix: String) async {
        let env = ProcessInfo.processInfo.environment
        let dir = env["YCODE_B7E2E_DIR"] ?? NSTemporaryDirectory() + "ycode-b7e2e"
        let name = env["YCODE_B7E2E_NAME"] ?? "E2EApp"
        let timeout = Double(env["YCODE_B7E2E_TIMEOUT"] ?? "") ?? 3600
        func shot(_ state: String, popups: Bool = false, settle: Double = 0.6) async {
            await pause(settle)
            let path = "\(prefix)-\(state).png"
            say("b7e2e \(state): " + (popups ? OpenViewsAutomation.screenshotWithPopups(to: path) : OpenViewsAutomation.screenshot(to: path)))
        }

        // The IDE window fills the 1800 × 1190 display (YCODE_B7E2E_SIZE=<w>x<h>).
        let size = (env["YCODE_B7E2E_SIZE"] ?? "1800x1190").split(separator: "x").compactMap { Double($0) }
        if size.count == 2 { OpenViewsAutomation.resize(to: CGSize(width: size[0], height: size[1])); await pause(0.5) }

        // 1. An iOS ▸ App project (the sheet offers no Xcode projects here).
        if app.workspace == nil || env["YCODE_B7E2E_NEW"] == "1" {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let target = dir + "/" + name
            if FileManager.default.fileExists(atPath: target) { try? FileManager.default.removeItem(atPath: target) }
            var made = ""
            guard NewProjectCLI.run(["--template", "ios.app", "--name", name, "--org", "com.example", "--option", "testingSystem=Swift Testing", dir],
                                    out: { made = $0 }, err: { say("b7e2e: \($0)") }) == 0, app.open(path: made) else { say("b7e2e: Create failed"); return }
            say("b7e2e created: \(made)")
            await pause(1.5)
        }
        guard let w = app.workspace else { say("b7e2e: no workspace"); return }
        // The project opens in a new window: it fills the display too.
        if size.count == 2 { OpenViewsAutomation.resize(to: CGSize(width: size[0], height: size[1])); await pause(0.8) }

        // 2. The destination: this computer's iPhone on the newest runtime (or the one asked for).
        let local = w.destinations.filter(ShellLocalSimulator.isLocal)
        say("b7e2e destinations: \(local.count) local, " + local.prefix(6).map { "\($0.name) \($0.osVersion ?? "")" }.joined(separator: ", "))
        if let v = env["YCODE_B7E2E_RUNTIME"], let d = local.first(where: { $0.osVersion == v && ($0.deviceType ?? "").hasPrefix("iphone") }) {
            w.destination = d
        }
        if let v = env["YCODE_B7E2E_DEVICE"], let d = local.first(where: { $0.name == v }) { w.destination = d }
        say("b7e2e destination: \(w.destination.map { "\($0.name) \($0.osVersion ?? "") [\($0.identifier ?? "")]" } ?? "none")")
        await clickTarget("tb destination")
        await shot("destination-menu", popups: true)
        OpenViewsAutomation.press(.escape)
        await pause(0.3)

        // The app prints a line when its view appears (the console's proof),
        // from a SwiftUI `@State` (one of the SDK macros Ycode expands on Linux).
        let content = contentView(of: w)
        edit(w, path: content, replace: "struct ContentView: View {",
             with: "struct ContentView: View {\n    @State private var appearances = 0\n")
        edit(w, path: content, replace: "Text(\"\(name)\")",
             with: "Text(\"\(name)\")\n                .onAppear { appearances += 1; print(\"\(name): ContentView appeared (\\(appearances))\") }")
        await shot("workspace")

        // 3. Run, the first frame, Stop.
        guard await runOnce(w, label: "", prefix: prefix, timeout: timeout, shot: shot) else { return }
        let first = w.localSimRun?.timings ?? ShellIOSRunTimings()

        // 4. An edit, then Run again: an incremental build and a restored device.
        edit(w, path: content, replace: "Text(\"\(name)\")", with: "Text(\"Hello from XIDE on Linux\")")
        guard await runOnce(w, label: "-2", prefix: prefix, timeout: timeout, shot: shot) else { return }
        let second = w.localSimRun?.timings ?? ShellIOSRunTimings()
        say("b7e2e load now: \(loadAverage())")
        say("b7e2e timings run 1: \(first.summary)")
        say("b7e2e timings run 2: \(second.summary)")
        say("b7e2e table: | Step | First run | Second run (after an edit) |")
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f s", $0) } ?? "-" }
        say("b7e2e table: | Build | \(f(first.build)) (cold) | \(f(second.build)) (incremental) |")
        say("b7e2e table: | Sign | \(f(first.sign)) | \(f(second.sign)) |")
        say("b7e2e table: | Install (copy) | \(f(first.install)) | \(f(second.install)) |")
        say("b7e2e table: | Launch (launcher to app launched) | \(f(first.launch)) | \(f(second.launch)) |")
        say("b7e2e table: | Launch to first frame | \(f(first.firstFrame)) | \(f(second.firstFrame)) |")
    }

    /// One Run: waits for the launch and the first frame, takes the shots, stops.
    private static func runOnce(_ w: WorkspaceShellModel, label: String, prefix: String, timeout: Double,
                                shot: (String, Bool, Double) async -> Void) async -> Bool {
        let start = Date()
        let seen = appearances(w)
        say("b7e2e run\(label) load at start: \(loadAverage())")
        w.perform(.run)
        await pause(1)
        // The run starts with its build; it ends at the launch, or earlier with a failure.
        while Date().timeIntervalSince(start) < timeout {
            if let r = w.localSimRun, r.launchedPID != nil { break }
            if let r = w.localSimRun, r.exitStatus != nil { break }
            // The build failed or was stopped: the run never started its launcher.
            if !w.isBusy, w.localSimRun?.isRunning != true, w.localSimRun?.launchStart == nil, Date().timeIntervalSince(start) > 5 { break }
            await pause(1)
        }
        guard let run = w.localSimRun, run.launchedPID != nil else {
            say("b7e2e run\(label): no launch; issues=\(w.issueCounts.errors)E activity=\"\(w.activityText)\" build log: \(w.buildLog.suffix(15).joined(separator: " | "))")
            say("b7e2e run\(label) console: \(w.debug.consoleText.suffix(1500))")
            await shot("failed\(label)", false, 0.5)
            return false
        }
        if let slot = w.buildLog.first(where: { $0.contains("build slot after") }) { say("b7e2e run\(label) \(slot)") }
        say("b7e2e run\(label): launched pid \(run.launchedPID ?? 0) after \(Int(Date().timeIntervalSince(start))) s; \(run.timings.summary)")
        let frame = await waitFirstFrame(run, prefix: "\(prefix)-device\(label)", appeared: { appearances(w) > seen })
        run.timings.firstFrame = frame
        say("b7e2e run\(label) load at first frame: \(loadAverage())")
        await pause(3)   // the app's output reaches the console
        await shot("running\(label)", false, 0.6)
        say("b7e2e run\(label) console: \(w.debug.consoleText.suffix(1200))")
        say("b7e2e run\(label) issues=\(w.issueCounts.errors)E/\(w.issueCounts.warnings)W activity=\"\(w.activityText)\"")
        w.perform(.stop)
        let stopAt = Date()
        while run.isRunning, !run.isSaved, Date().timeIntervalSince(stopAt) < 200 { await pause(0.5) }
        say("b7e2e stop\(label): \(Int(Date().timeIntervalSince(stopAt))) s saved=\(run.isSaved) running=\(run.isRunning)")
        await shot("stopped\(label)", false, 1)
        return true
    }

    /// Device screenshots from the launched line until the screen changed
    /// and settled: the seconds from the launcher's start to the first
    /// changed frame. The settled screen is `<path>.png`.
    /// How often the app's view said it appeared (its `print` in the console).
    private static func appearances(_ w: WorkspaceShellModel) -> Int {
        w.debug.consoleText.components(separatedBy: "ContentView appeared").count - 1
    }

    /// The app's first frame: its view appeared (its `print` reached the
    /// console), and the device's screen differs from the one before the
    /// launch and holds still for three captures (a launch's black frame or
    /// its animation does not count). Seconds from the launcher's start.
    private static func waitFirstFrame(_ run: ShellLocalSimRun, prefix: String, appeared: () -> Bool) async -> Double? {
        guard let remote = run.remote else { return nil }
        let tmp = prefix + "-probe.png"
        func capture() async -> Data? {
            let cmd = remote.controlCommand(["screenshot", "LCD", tmp])
            let ok = await Task.detached { () -> Bool in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", cmd + " >/dev/null 2>&1"]
                do { try p.run() } catch { return false }
                p.waitUntilExit()
                return p.terminationStatus == 0
            }.value
            return ok ? FileManager.default.contents(atPath: tmp) : nil
        }
        let reference = await capture()
        var appearedAt: Date?
        var last: Data?
        var still = 0
        for _ in 0..<480 {
            guard run.isRunning else { break }
            if appearedAt == nil, appeared() { appearedAt = Date() }
            guard let now = await capture() else { await pause(0.5); continue }
            if appearedAt != nil, now != reference {
                still = (now == last) ? still + 1 : 0
                if still >= 2 { break }
            }
            last = now
            await pause(0.5)
        }
        if let last { FileManager.default.createFile(atPath: prefix + ".png", contents: last) }
        try? FileManager.default.removeItem(atPath: tmp)
        say("b7e2e device: \(prefix).png \(last?.count ?? 0) bytes appeared=\(appearedAt != nil) still=\(still)")
        guard let appearedAt, let start = run.launchStart else { return nil }
        return appearedAt.timeIntervalSince(start)
    }

    /// The 1, 5 and 15 minute load averages (timings under a load above
    /// about twice the cores are not representative).
    static func loadAverage() -> String {
        (try? String(contentsOfFile: "/proc/loadavg", encoding: .utf8)).map { $0.split(separator: " ").prefix(3).joined(separator: " ") } ?? "?"
    }

    /// `<project>/<name>/ContentView.swift` (the iOS App template's view).
    private static func contentView(of w: WorkspaceShellModel) -> String {
        let root = w.session.model.url.deletingLastPathComponent()
        let name = w.session.model.url.deletingPathExtension().lastPathComponent
        return root.appendingPathComponent("\(name)/ContentView.swift").path
    }

    /// Opens a file and replaces text in its editor (the edit stays unsaved:
    /// Run saves it).
    private static func edit(_ w: WorkspaceShellModel, path: String, replace: String, with: String) {
        w.open(path)
        guard let e = w.editor, e.path == path else { say("b7e2e edit: \(path) did not open"); return }
        let r = (e.buffer.text as NSString).range(of: replace)
        guard r.location != NSNotFound else { say("b7e2e edit: \"\(replace)\" not in \(path)"); return }
        e.buffer.replace(r, with: with)
        say("b7e2e edit: \(URL(fileURLWithPath: path).lastPathComponent) \"\(replace)\" → \"\(with.prefix(40))…\"")
    }

    private static func clickTarget(_ name: String) async {
        let all = OpenViewsAutomation.identifiedFrames()
        guard let f = all[name] ?? all[name.replacingOccurrences(of: " ", with: "_")] else { say("b7e2e: no \(name)"); return }
        await OpenViewsAutomation.click(at: CGPoint(x: f.midX, y: f.midY))
    }
    #endif
}
