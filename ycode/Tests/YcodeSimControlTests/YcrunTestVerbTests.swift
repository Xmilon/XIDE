import Foundation
import Testing
@testable import YcodeSimControl
import YcodeIDECore

/// `ycrun test` (docs/beta7/b7-simtest.md): its options, ycodebuild's
/// arguments and the simulator environment it gives ycodebuild.
@Suite struct YcrunTestVerbTests {
    /// The user's SDK copy ycrun needs on Linux (a stand-in folder there; nothing elsewhere).
    static func sdk() throws -> [String: String] {
        #if os(Linux)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycrun-test-sdk-\(UUID().uuidString)").path
        let fm = FileManager.default
        for f in ["/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator27.1.sdk/SDKSettings.json",
                  "/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/iphonesimulator/x",
                  "/Toolchains/XcodeDefault.xctoolchain/usr/lib/clang/21/lib/darwin/libclang_rt.iossim.a", "/bin/ld64.lld"] {
            try fm.createDirectory(atPath: (dir + f as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: dir + f, contents: Data())
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/bin/ld64.lld")
        return ["YCODE_USER_SDK": dir, "YCODE_LD64": dir + "/bin/ld64.lld"]
        #else
        return [:]
        #endif
    }

    static func remove(_ sdk: [String: String]) {
        if let dir = sdk["YCODE_USER_SDK"] { try? FileManager.default.removeItem(atPath: dir) }
    }

    @Test func options() throws {
        let o = try YcrunTest.parse(["--device", "p18", "-scheme", "App", "--junit", "out/j.xml", "--no-build", "-only-testing:AppTests"])
        #expect(o.device == "p18" && o.junit == "out/j.xml" && !o.build)
        #expect(o.passThrough == ["-scheme", "App", "-only-testing:AppTests"])
        #expect(YcrunTest.arguments(o) == ["test-without-building", "-scheme", "App", "-only-testing:AppTests",
                                           "-destination", RemoteSimulator.testDestination])
        let given = try YcrunTest.parse(["-destination", "platform=iOS Simulator,name=Ycode Simulator"])
        #expect(YcrunTest.arguments(given) == ["test", "-destination", "platform=iOS Simulator,name=Ycode Simulator"])
        #expect(throws: YcrunError.self) { try YcrunTest.parse(["--junit"]) }
        #expect(throws: YcrunError.self) { try YcrunTest.parse(["--device"]) }
        #expect(try YcrunTest.parse(["--help"]).help)
    }

    /// B7-CI's contract (docs/beta7/b7-ci.md §3): `-destination id=<UDID>`
    /// names the device, `--attachments` keeps the result bundle, the status is 0, 1 or 64.
    @Test func ciContract() throws {
        let o = try YcrunTest.parse(["-project", "A.xcodeproj", "-scheme", "A", "-destination", "id=1234-ABCD", "-only-testing:ATests",
                                     "--junit", "j.xml", "--attachments", "out"])
        #expect(o.device == "1234-ABCD" && o.attachments == "out")
        #expect(YcrunTest.arguments(o, cwd: "/w") == ["test", "-project", "A.xcodeproj", "-scheme", "A", "-only-testing:ATests",
                                                      "-resultBundlePath", "/w/out/A.xcresult", "-destination", RemoteSimulator.testDestination])
        let again = YcrunTest.arguments(o, cwd: "/w") { $0 == "/w/out/A.xcresult" || $0 == "/w/out/A-2.xcresult" }
        #expect(again.contains("/w/out/A-3.xcresult"))
        #expect(YcrunTest.deviceDestination("platform=iOS Simulator,name=iPhone 18 Pro") == "iPhone 18 Pro")
        #expect(YcrunTest.deviceDestination("platform=iOS Simulator,name=Ycode Simulator,arch=arm64") == nil)
        #expect(YcrunTest.deviceDestination("platform=iOS Simulator,id=ycode-remote-simulator") == nil)
        #expect(YcrunTest.deviceDestination("platform=macOS") == nil)
        #expect(YcrunTest.status(0) == 0 && YcrunTest.status(65) == 1 && YcrunTest.status(64) == 64 && YcrunTest.status(70) == 1)
    }

    @Test func environmentForTheDefaultRemoteHost() throws {
        let h = Harness()
        h.configureRemote()
        let env = h.env(Harness.mac)
        let ctx = try env.context(.remote(host: nil))
        var o = try YcrunTest.parse(["--junit", "j.xml"])
        o.device = nil
        let sdk = try Self.sdk()
        defer { Self.remove(sdk) }
        let e = try YcrunTest.environment(o, context: ctx, device: nil, base: sdk, cwd: "/work")
        #expect(e["YCODE_SIM_HOST"] == "me@sim-host" && e["YCODE_SIM_DATA"] == "/data/ycode")
        #expect(e["YCODE_SIM_SIMD"] == "/data/ycode/bin/ycode-sim" && e["YCODE_SIM_DEVICE"] == "ycode-device")
        #expect(e["YCODE_JUNIT_PATH"] == "/work/j.xml" && e["YCODE_UI_TESTS_IN_APP"] == "1")
        // The user's own choices stay.
        let kept = try YcrunTest.environment(o, context: ctx, device: nil, base: sdk.merging(["YCODE_UI_TESTS_IN_APP": "0", "YCODE_SIM_TEST_TIMEOUT": "60"]) { _, new in new }, cwd: "/w")
        #expect(kept["YCODE_UI_TESTS_IN_APP"] == nil && kept["YCODE_SIM_TEST_TIMEOUT"] == "60")
    }

    /// A named device runs as its own type (its target's `--device-type`) in its own folder.
    @Test func aNamedDeviceKeepsItsType() throws {
        let h = Harness()
        h.configureRemote()
        let ctx = try h.env(Harness.mac).context(.remote(host: nil))
        let sdk = try Self.sdk()
        defer { Self.remove(sdk) }
        for d in ctx.devices {
            let e = try YcrunTest.environment(YcrunTest.Options(), context: ctx, device: d, base: sdk)
            #expect(e["YCODE_SIM_DEVICE"] == d.directory)
            let t = try #require(ctx.settings.hubTargets.first { $0.deviceDirectoryName == d.directory })
            // The default type has no argument.
            if let type = t.deviceTypeArguments.last { #expect((e["YCODE_SIM_OPTIONS"] ?? "").contains(type)) }
        }
    }

    @Test func thisMachineIsLocal() throws {
        let h = Harness()
        try h.store.save(SimHostEntry(name: "local", destination: "", dataDirectory: "/d", runtimeRoot: "/d/r", launcher: "/d/bin/ycode-sim"))
        let ctx = try h.env(Harness.linuxARM).context(.local)
        #if os(Linux)
        // Building for the simulator on Linux needs the user's SDK copy.
        #expect(throws: YcrunError.self) { try YcrunTest.environment(YcrunTest.Options(), context: ctx, device: nil, base: [:]) }
        #else
        let e = try YcrunTest.environment(YcrunTest.Options(), context: ctx, device: nil, base: [:])
        #expect(e["YCODE_SIM_HOST"] == "local" && e["YCODE_SIM_DATA"] == "/d" && e["YCODE_SIM_RUNTIME"] == "/d/r")
        #endif
    }

    @Test func verbRunsYcodebuildNextToYcrun() throws {
        let h = Harness()
        h.configureRemote()
        let status = Ycrun.main(["--remote", "test", "-scheme", "App"], env: h.env(Harness.mac))
        #if os(Linux)
        // This harness has no SDK copy: on Linux ycrun says what to set.
        #expect(status != 0 && h.err.contains { $0.contains("YCODE_USER_SDK") })
        #else
        #expect(status == 0)
        #expect(h.foregrounds == [["/opt/ycode/bin/ycodebuild", "test", "-scheme", "App", "-destination", RemoteSimulator.testDestination]]
                || h.foregrounds == [["ycodebuild", "test", "-scheme", "App", "-destination", RemoteSimulator.testDestination]])
        #expect(h.err.contains { $0.contains("XIDE simulator") })
        #endif
        #expect(Ycrun.main(["test", "--help"], env: h.env(Harness.mac)) == 0)
        #expect(h.out.contains { $0.contains("usage: ycrun") && $0.contains("test") })
    }
}
