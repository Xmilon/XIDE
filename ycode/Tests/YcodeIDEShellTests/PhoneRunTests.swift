import Foundation
import Testing
import YcodeBuild
import YcodeIDECore
@testable import YcodeIDEShell

/// Run on the iPhone, with small scripts in place of xtool, XLauncher's
/// phone tool and idevicesyslog.
@MainActor
struct PhoneRunTests {
    private struct Tools {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phonerun-\(UUID().uuidString)")
        var app: URL { root.appendingPathComponent("project/xtool/Hello.app") }
        var calls: [String] { ((try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        var environment: [String: String] { ["PATH": root.path + "/bin:/usr/bin:/bin", "XIDE_XLAUNCHER": root.path + "/xl", "CALLS": root.path + "/calls", "HOME": root.path] }

        init(install: String) throws {
            let fm = FileManager.default
            for d in ["bin", "xl/tools", "project/xtool/Hello.app"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
            try script("bin/xtool", install)
            try script("xl/tools/phone", "echo \"phone $*\" >> \"$CALLS\"")
            try script("bin/idevicesyslog", """
            echo 'Dec 24 04:00:00 Phone Hello(UIKitCore)[7] <Notice>: framework talk'
            echo 'Dec 24 04:00:00 Phone Hello[7] <Notice>: hello: world'
            exec sleep 60
            """)
            try "udid=1\napp=XTL-ABCD1234.com.me.launcher\n".write(to: root.appendingPathComponent("xl/tools/local.env"), atomically: true, encoding: .utf8)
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

    @Test func installsOpensAndFollowsTheLog() async throws {
        let t = try Tools(install: "read x; echo \"xtool $* [$x]\" >> \"$CALLS\"; printf '[Signing]  0%%\\r[Signing] 100%%\\r[Installing] 100%%\\n'")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        var said: [String] = []
        #expect(XtoolBuild.builtApp(in: t.root.path + "/project")?.lastPathComponent == "Hello.app")
        try await run.start(t.app, udid: "U1") { said.append($0) }
        // The device is named, and xtool's input is empty.
        #expect(t.calls == ["xtool install --udid U1 \(t.app.path) []", "phone open XTL-ABCD1234.com.me.hello"])
        #expect(said == ["Signing", "Installing"])
        #expect(run.lastInstalledBundleID == "XTL-ABCD1234.com.me.hello")
        await run.followLog(of: t.app, udid: "U1") { _ in run.stop() }
        let all = run.consoleLines(since: 0)
        #expect(all.lines == ["hello: world"] && all.next == 1 && run.consoleLines(since: 1).lines.isEmpty)
    }

    @Test func aFailedInstallSaysWhyAndOpensNothing() async throws {
        let t = try Tools(install: "echo; echo 'Error: too many apps'; exit 1")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        await #expect(throws: PhoneRun.Failure.message("The app was not installed on the iPhone.\nError: too many apps")) {
            try await run.start(t.app, udid: "U1") { _ in }
        }
        #expect(t.calls.isEmpty && run.lastInstalledBundleID == nil)
    }

    @Test func anOldXtoolIsNamed() async throws {
        let t = try Tools(install: "echo 'Error: keyNotFound X-Apple-I-MD-M'; exit 1")
        defer { try? FileManager.default.removeItem(at: t.root) }
        await #expect(throws: PhoneRun.Failure.message("This xtool is too old to sign apps. Get xtool 1.26 or later from xtool.sh.")) {
            try await PhoneRun(environment: t.environment).start(t.app, udid: "U1") { _ in }
        }
    }

    @Test func aWaitingInstallAsksTheUserAndStops() async throws {
        let t = try Tools(install: "echo '[Verifying] 40%'; exec sleep 60")
        defer { try? FileManager.default.removeItem(at: t.root) }
        let run = PhoneRun(environment: t.environment)
        run.patience = 0.5
        var said: [String] = []
        await #expect(throws: PhoneRun.Failure.stopped) {
            try await run.start(t.app, udid: "U1") {
                said.append($0)
                if said.count == 2 { run.stop() }
            }
        }
        #expect(said.count == 2 && said[1].contains("Unlock it"))
    }
}
