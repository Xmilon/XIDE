import Foundation
import Testing
import YcodeBuild
import YcodeIDECore
@testable import YcodeIDEShell

/// Run on the iPhone, with small scripts in place of xtool and xide-phone.
@MainActor
struct PhoneRunTests {
    private struct Tools {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phonerun-\(UUID().uuidString)")
        var app: URL { root.appendingPathComponent("project/xtool/Hello.app") }
        var calls: [String] { ((try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        var environment: [String: String] { ["PATH": root.path + "/bin:/usr/bin:/bin", "CALLS": root.path + "/calls", "HOME": root.path] }

        init(install: String, check: String = "") throws {
            let fm = FileManager.default
            for d in ["bin", "project/xtool/Hello.app"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
            try script("bin/xtool", install)
            try script("bin/xide-phone", """
            echo "xide-phone $*" >> "$CALLS"
            if [ "$1" = launcher-run ]; then
              if [ -n "$OFF" ]; then echo "Debug mode is off in XLauncher." >&2; exit 1; fi
              echo '[Installing]'
              echo 'opened XLauncher:My Hello'
            elif [ "$1" = tweak-run ]; then
              echo '[Adding tweak]'
              echo 'opened XLauncher:My Hello'
            elif [ "$1" = check ]; then printf '\(check)'; exit 0
            elif [ "$1" = run ]; then echo "opened XTL-ABCD1234.$3"
            else exit 0; fi
            echo 'hello: world'
            [ -n "$ENDS" ] || exec sleep 60
            """)
            let info: NSDictionary = ["CFBundleIdentifier": "com.me.hello", "CFBundleExecutable": "Hello"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        }

        private func script(_ name: String, _ body: String) throws {
            let u = root.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body + "\n").write(to: u, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        }
    }

    @Test func devicesAreListedOnce() {
        let id = "00008130-0011223344556677"
        let l = XtoolBuild.phones(fromDevices: "Waiting for devices to be connected...\nMy [old] iPhone [usb]: \(id)\nMy [old] iPhone [network]: \(id)\n")
        #expect(l.map(\.name) == ["My [old] iPhone"] && l.first.flatMap(XtoolBuild.udid) == id)
        #expect(l.first?.specifier == XtoolBuild.anyDevice.specifier, "xtool builds for it")
        #expect(XtoolBuild.udid(of: XtoolBuild.anyDevice) == nil)
    }

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func installsOpensAndFollowsTheOutput() async throws {
        let t = try Tools(install: "read x; echo \"xtool $* [$x]\" >> \"$CALLS\"; printf '[Signing]  0%%\\r[Signing] 100%%\\r[Installing] 100%%\\n'")
        defer { try? FileManager.default.removeItem(at: t.root) }
        for ends in [false, true] {
            let run = PhoneRun(environment: t.environment.merging(ends ? ["ENDS": "1"] : [:]) { $1 })
            var said: [String] = [], printed: [String] = [], hasEnded = false
            #expect(XtoolBuild.builtApp(in: t.root.path + "/project")?.lastPathComponent == "Hello.app")
            try await run.start(t.app, udid: "U1") { said.append($0) } line: { printed.append($0) } ended: { hasEnded = true }
            for _ in 0..<100 where printed.isEmpty || (ends && !hasEnded) { try await Task.sleep(nanoseconds: 20_000_000) }
            // The app is ended first, the device is named, and xtool's input is empty.
            #expect(t.calls.suffix(3) == ["xide-phone stop U1 com.me.hello", "xtool install --udid U1 \(t.app.path) []", "xide-phone run U1 com.me.hello"])
            #expect(said == ["Signing", "Installing"] && printed == ["hello: world"])
            #expect(run.lastInstalledBundleID == "XTL-ABCD1234.com.me.hello")
            let all = run.consoleLines(since: 0)
            #expect(all.lines == printed && all.next == 1 && run.consoleLines(since: 1).lines.isEmpty)
            run.stop()
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(hasEnded == ends, "Stop is not the app ending by itself")
        }
    }
    #endif

    @Test func xlauncherIsASecondPlaceOnlyWhereItIsInstalled() {
        let phones = XtoolBuild.phones(fromDevices: "One [usb]: 00008130-0011223344556677\nTwo [usb]: 00008130-0011223344556688\n")
        let all = XtoolBuild.withLaunchers(phones, check: "00008130-0011223344556677\tready\tXTL-A.com.example.XLauncher\n00008130-0011223344556688\tready\t-\n")
        #expect(all.map(\.name) == ["One", "One (in XLauncher)", "Two"], "the iPhone itself stays first, the default")
        #expect(all.map(XtoolBuild.isInLauncher) == [false, true, false])
        #expect(all.prefix(2).allSatisfy { XtoolBuild.udid(of: $0) == "00008130-0011223344556677" && $0.specifier == XtoolBuild.anyDevice.specifier })
    }

    @Test func withoutASignInXLauncherIsThePlace() {
        let phones = XtoolBuild.phones(fromDevices: "One [usb]: 00008130-0011223344556677\n")
        let both = XtoolBuild.withLaunchers(phones, check: "00008130-0011223344556677\tready\tXTL-A.com.example.XLauncher\n")
        func first(_ places: [Destination], isTweak: Bool = false, isSignedIn: Bool) -> String? {
            XtoolBuild.firstPlace(places, isTweak: isTweak, isSignedIn: isSignedIn)?.name
        }
        #expect(first(both, isSignedIn: false) == "One (in XLauncher)")
        #expect(first(both, isSignedIn: true) == "One" && first(both, isTweak: true, isSignedIn: true) == "One (in XLauncher)")
        #expect(first(phones, isSignedIn: false) == "One" && first([], isSignedIn: false) == nil)
    }

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    /// Only "Any iOS Device" and an iPhone that is gone are replaced.
    @Test func aChosenIPhoneStaysChosen() async throws {
        let t = try Tools(install: """
        case "$1" in
          devices) echo 'One [usb]: 00008130-0011223344556677';;
          auth) echo 'Logged out';;
        esac
        """, check: "00008130-0011223344556677\\tready\\tXTL-A.com.example.XLauncher\\n")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let project = t.root.appendingPathComponent("project")
        try "version: 1\nbundleID: com.me.hello\n".write(to: project.appendingPathComponent("xtool.yml"), atomically: true, encoding: .utf8)
        try "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Hello\")\n"
            .write(to: project.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let m = try WorkspaceShellModel(url: project, engine: ScriptedEngine(lines: [], issues: []))
        m.phoneRun = PhoneRun(environment: t.environment)
        #expect(m.destination == XtoolBuild.anyDevice)
        // The model looks for iPhones by itself when it opens.
        for _ in 0..<250 where m.destination == XtoolBuild.anyDevice { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(m.destination?.name == "One (in XLauncher)")
        m.destination = m.destinations.first { $0.name == "One" }
        await m.findPhones()
        #expect(m.destination?.name == "One")
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func runsInsideXLauncherWithoutInstalling() async throws {
        let t = try Tools(install: "echo xtool >> \"$CALLS\"")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        var said: [String] = [], printed: [String] = []
        try await run.start(t.app, udid: "U1", inLauncher: true) { said.append($0) } line: { printed.append($0) } ended: {}
        for _ in 0..<100 where printed.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        run.stop()
        #expect(t.calls == ["xide-phone launcher-run U1 \(t.app.path)"], "xtool installs nothing, so no place is used")
        #expect(said.count == 2 && said[0].contains("other apps open in it close") && said[1] == "XLauncher installs the app" && printed == ["hello: world"])
        #expect(run.lastInstalledBundleID == "XLauncher:MyHello")
        let off = PhoneRun(environment: t.environment.merging(["OFF": "1"]) { $1 })
        await #expect(throws: PhoneRun.Failure.message("The app did not open in XLauncher.\nDebug mode is off in XLauncher.")) {
            try await off.start(t.app, udid: "U1", inLauncher: true, say: { _ in }, line: { _ in }, ended: {})
        }
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func aTweakGoesIntoTheAppItNames() async throws {
        let t = try Tools(install: "echo xtool >> \"$CALLS\"")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        var said: [String] = []
        try await run.start(t.root.appendingPathComponent("a.deb"), udid: "U1", inLauncher: true, tweaked: "com.me.app") { said.append($0) } line: { _ in } ended: {}
        run.stop()
        #expect(t.calls == ["xide-phone tweak-run U1 \(t.root.path)/a.deb com.me.app"] && said.last == "XLauncher adds the tweak to the app")
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func aFailedInstallSaysWhyAndOpensNothing() async throws {
        let t = try Tools(install: "echo; echo 'Error: too many apps'; exit 1")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        await #expect(throws: PhoneRun.Failure.message("The app was not installed on the iPhone.\nError: too many apps")) {
            try await run.start(t.app, udid: "U1", say: { _ in }, line: { _ in }, ended: {})
        }
        #expect(t.calls == ["xide-phone stop U1 com.me.hello"] && run.lastInstalledBundleID == nil)
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func anOldXtoolIsNamed() async throws {
        let t = try Tools(install: "echo 'Error: keyNotFound X-Apple-I-MD-M'; exit 1")
        defer { try? FileManager.default.removeItem(at: t.root) }
        await #expect(throws: PhoneRun.Failure.message("This xtool is too old to sign apps. Get xtool 1.26 or later from xtool.sh.")) {
            try await PhoneRun(environment: t.environment).start(t.app, udid: "U1", say: { _ in }, line: { _ in }, ended: {})
        }
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func aWaitingInstallAsksTheUserAndStops() async throws {
        let t = try Tools(install: "echo '[Verifying] 40%'; exec sleep 60")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        run.patience = 0.5
        var said: [String] = []
        await #expect(throws: PhoneRun.Failure.stopped) {
            try await run.start(t.app, udid: "U1", say: {
                said.append($0)
                if said.count == 2 { run.stop() }
            }, line: { _ in }, ended: {})
        }
        #expect(said.count == 2 && said[1].contains("Unlock it"))
    }
    #endif

    /// Live: `XIDE_PHONE_PROJECT=<xtool project>` runs it twice on the connected
    /// iPhone, as the toolbar's Run does, and prints what the console got.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XIDE_PHONE_PROJECT"] != nil))
    func runsARealProjectTwice() async throws {
        let w = try WorkspaceShellModel(url: URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["XIDE_PHONE_PROJECT"])))
        for _ in 1...2 {
            let r = await w.agentRun()
            print("run: \(r.succeeded) \(r.text)")
            try #require(r.succeeded, "\(w.session.console.suffix(1500))")
            try await Task.sleep(nanoseconds: 12_000_000_000)
            #expect(w.isBusy)
        }
        w.stop()
        #expect(!w.isBusy)
        let lines = w.consoleLines(since: 0).lines
        print("log: \(lines.joined(separator: "\nlog: "))")
        #expect(lines.contains { $0.contains("XIDE print") } && lines.contains { $0.contains("XIDE launch") })
    }
}
