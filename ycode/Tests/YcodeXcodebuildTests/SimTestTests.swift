import Foundation
import Testing
import YcodeBuild
@testable import YcodeXcodebuild

/// Tests on the Ycode simulator (docs/beta7/b7-simtest.md): UI test bundles
/// in the app, the app's staging, local runs, the user's SDK on Linux and
/// the JUnit report.
@Suite struct SimTestTests {
    func temporaryDirectory() throws -> String {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-simtest-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    func touch(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data("x".utf8))
    }

    func target(_ name: String, products: String, host: String? = nil, ui: String? = nil) -> TestTarget {
        var t = TestTarget(blueprintName: name, projectName: "App", projectRelativePath: "App.xcodeproj", blueprintIdentifier: "",
                           moduleName: name, bundleIdentifier: "", bundlePath: (host.map { products + "/" + $0 + ".app/PlugIns" } ?? products) + "/\(name).xctest",
                           executablePath: "", productsDirectory: products, testHost: host.map { products + "/\($0).app/\($0)" })
        t.platform = "iphonesimulator"
        if let ui {
            t.productType = UITestsInApp.uiTesting
            t.uiTargetName = ui
        }
        return t
    }

    // MARK: UI test bundles built as unit-test bundles

    @Test func uiTestTargetsBuildAsBundlesWhenAsked() {
        var t: [String: Any] = ["productTypeIdentifier": UITestsInApp.uiTesting,
                                "buildConfigurations": [["name": "Debug", "buildSettings": ["A": "1"]]]]
        UITestsInApp.adjust(&t, environment: [:])
        #expect(t["productTypeIdentifier"] as? String == UITestsInApp.uiTesting)
        UITestsInApp.adjust(&t, environment: [UITestsInApp.variable: "1"])
        #expect(t["productTypeIdentifier"] as? String == "com.apple.product-type.bundle.unit-test")
        let settings = (t["buildConfigurations"] as? [[String: Any]])?.first?["buildSettings"] as? [String: String]
        #expect(settings?[UITestsInApp.setting] == "YES" && settings?["A"] == "1")
        #expect(UITestsInApp.productType([UITestsInApp.setting: "YES", "PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test"]) == UITestsInApp.uiTesting)
        #expect(UITestsInApp.productType(["PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test"]) == "com.apple.product-type.bundle.unit-test")
    }

    @Test func planMarksUIBundles() {
        let plan = TestHostProtocol.Plan(session: "S", bundles: [.init(path: "U.xctest", module: "U", ui: true), .init(path: "T.xctest", module: "T")])
        #expect(plan.json.contains("\"ui\":true"))
        #expect(plan.json.components(separatedBy: "\"ui\"").count == 2)
    }

    // MARK: Staging

    @Test func uiTargetAppComesFromTheHostedTargetsOrTheProductsFolder() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try touch(dir + "/Counter.app/Counter")
        try touch(dir + "/CounterUITests-Runner.app/CounterUITests-Runner")
        let ui = target("CounterUITests", products: dir, ui: "Counter")
        let unit = target("CounterTests", products: dir, host: "Counter")
        #expect(SimTestStaging.uiTargetApp(ui, others: [unit, ui]) == dir + "/Counter.app")
        #expect(SimTestStaging.uiTargetApp(ui, others: [ui]) == dir + "/Counter.app")
        var unnamed = ui
        unnamed.uiTargetName = "Missing"
        // The one app that is not a runner.
        #expect(SimTestStaging.uiTargetApp(unnamed, others: [unnamed]) == dir + "/Counter.app")
    }

    @Test func testingLibrariesComeFromTheRunnerOrThePlatform() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let products = dir + "/Products"
        try touch(products + "/Counter.app/Counter")
        let ui = target("CounterUITests", products: products, ui: "Counter")
        // No runner, no platform: nothing to copy from.
        #expect(SimTestStaging.frameworkSource(app: products + "/Counter.app", targets: [ui], developerDirectory: dir + "/Dev") == nil)
        let platform = dir + "/Dev/Platforms/iPhoneSimulator.platform/Developer"
        try touch(platform + "/Library/Frameworks/XCTest.framework/XCTest")
        try touch(platform + "/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore")
        try touch(platform + "/usr/lib/libXCTestSwiftSupport.dylib")
        #expect(SimTestStaging.frameworkSource(app: products + "/Counter.app", targets: [ui], developerDirectory: dir + "/Dev") == platform)
        let runner = products + "/CounterUITests-Runner.app/Frameworks"
        try touch(runner + "/XCTest.framework/XCTest")
        #expect(SimTestStaging.frameworkSource(app: products + "/Counter.app", targets: [ui], developerDirectory: dir + "/Dev") == runner)
        // Copying from the platform: its testing libraries, nothing else.
        let staged = dir + "/Staged/Frameworks"
        try SimTestStaging.copyTestingFrameworks(from: platform, into: staged)
        let copied = try FileManager.default.contentsOfDirectory(atPath: staged).sorted()
        #expect(copied == ["XCTest.framework", "XCTestCore.framework", "libXCTestSwiftSupport.dylib"])
        // An app that has them already needs none.
        try touch(products + "/Counter.app/Frameworks/XCTest.framework/XCTest")
        #expect(SimTestStaging.frameworkSource(app: products + "/Counter.app", targets: [ui], developerDirectory: dir + "/Dev") == nil)
    }

    // MARK: Local runs

    @Test func localSimulatorRunsInALocalShell() throws {
        let env = ["YCODE_SIM_HOST": "local", "YCODE_SIM_DATA": "/data", "YCODE_SIM_RUNTIME": "/rt", "YCODE_SIM_SIMD": "/bin/ycode-sim"]
        let s = try #require(RemoteTestHost.Settings.from(environment: env))
        #expect(s.isLocal)
        var empty = env
        empty["YCODE_SIM_HOST"] = ""
        #expect(try #require(RemoteTestHost.Settings.from(environment: empty)).isLocal)
        var remote = env
        remote["YCODE_SIM_HOST"] = "u@h"
        #expect(try #require(RemoteTestHost.Settings.from(environment: remote)).isLocal == false)
        let host = RemoteTestHost(settings: s, context: XcodebuildContext.current(console: CapturingConsole().console))
        let (tool, args) = host.shell("echo hi")
        #expect(tool == "/bin/sh" && args == ["-c", "/bin/sh -c \"$1\"", "sh", "echo hi"])
    }

    // MARK: The user's SDK on Linux

    func fakeSDK() throws -> String {
        let dir = try temporaryDirectory()
        try touch(dir + "/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator27.1.sdk/SDKSettings.json")
        try touch(dir + "/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/iphonesimulator/x")
        try touch(dir + "/Toolchains/XcodeDefault.xctoolchain/usr/lib/clang/9/lib/darwin/libclang_rt.iossim.a")
        try touch(dir + "/Toolchains/XcodeDefault.xctoolchain/usr/lib/clang/21/lib/darwin/libclang_rt.iossim.a")
        try touch(dir + "/bin/ld64.lld")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/bin/ld64.lld")
        return dir
    }

    #if !os(Windows)   // simulator builds
    @Test func userSDKRecipeFromTheEnvironment() throws {
        let dir = try fakeSDK()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(UserSDKRecipe.locate(environment: [:]) == nil)
        guard case .success(let r)? = UserSDKRecipe.locate(environment: ["YCODE_USER_SDK": dir, "YCODE_LD64": dir + "/bin/ld64.lld", "YCODE_SWIFT_BIN": "/tc/bin"]) else {
            Issue.record("no recipe")
            return
        }
        #expect(r.clangRuntime.hasSuffix("/clang/21/lib/darwin/libclang_rt.iossim.a"))
        #expect(r.resourceDirectory == dir + "/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift")
        let e = r.environment(base: ["PATH": "/usr/bin"])
        #expect(e["DEVELOPER_DIR"] == dir && e["PATH"] == "/tc/bin:/usr/bin")
        guard case .failure? = UserSDKRecipe.locate(environment: ["YCODE_USER_SDK": dir, "YCODE_LD64": dir + "/missing"]) else {
            Issue.record("a missing linker is a failure")
            return
        }
        guard case .failure? = UserSDKRecipe.locate(environment: ["YCODE_USER_SDK": "/nonexistent"]) else {
            Issue.record("a missing SDK copy is a failure")
            return
        }
    }
    #endif

    #if !os(Windows)   // simulator builds
    @Test func userSDKSettingsOnLinuxForSimulatorBuildsOnly() throws {
        let dir = try fakeSDK()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let env = ["YCODE_USER_SDK": dir, "YCODE_LD64": dir + "/bin/ld64.lld"]
        let dest = ["platform=iOS Simulator,name=Ycode Simulator,arch=arm64"]
        let s = UITestsInApp.userSDKOverrides(sdk: "iphonesimulator", overrides: [], destinations: dest, environment: env, isLinux: true)
        #expect(s.first?.0 == "SDKROOT" && s.first?.1 == "iphonesimulator")
        #expect(s.contains { $0.0 == "CODE_SIGNING_ALLOWED" && $0.1 == "NO" })
        #expect(s.contains { $0.0 == "OTHER_LDFLAGS" && $0.1.contains("--ld-path=" + dir + "/bin/ld64.lld") })
        // A setting the command line gives wins.
        let given = UITestsInApp.userSDKOverrides(sdk: "iphonesimulator", overrides: [("ARCHS", "x86_64"), ("SDKROOT", "iphonesimulator")],
                                                  destinations: dest, environment: env, isLinux: true)
        #expect(!given.contains { $0.0 == "ARCHS" || $0.0 == "SDKROOT" })
        // The generic destination names the SDK too.
        #expect(!UITestsInApp.userSDKOverrides(sdk: nil, overrides: [], destinations: ["generic/platform=iOS Simulator"], environment: env, isLinux: true).isEmpty)
        #expect(UITestsInApp.userSDKOverrides(sdk: "macosx", overrides: [], destinations: [], environment: env, isLinux: true).isEmpty)
        #expect(UITestsInApp.userSDKOverrides(sdk: "iphonesimulator", overrides: [], destinations: dest, environment: env, isLinux: false).isEmpty)
        #expect(UserSDKRecipe.blocksCoverage(destinations: dest, commandLine: [], environment: env, isLinux: true))
        #expect(!UserSDKRecipe.blocksCoverage(destinations: dest, commandLine: [], environment: env, isLinux: false))
    }
    #endif

    #if !os(Windows)   // simulator builds
    @Test func userSDKBuildsLoadTheSDKMacroPlugIns() throws {
        // B7-SIMFIX §6: B7-MACROS' flags in every simulator build of the recipe.
        let dir = try fakeSDK()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for tool in ["ycode-sdk-macros", "ycode-foundation-macros"] {
            try touch(dir + "/plug ins/" + tool)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/plug ins/" + tool)
        }
        let plugin = dir + "/plug ins/ycode-sdk-macros"
        let env = ["YCODE_USER_SDK": dir, "YCODE_LD64": dir + "/bin/ld64.lld", "YCODE_SDK_MACROS": plugin]
        guard case .success(let r)? = UserSDKRecipe.locate(environment: env, executable: nil) else {
            Issue.record("no recipe")
            return
        }
        #expect(r.macroPlugin == plugin)
        #expect(r.macroFlags == ["-load-plugin-executable", plugin + "#SwiftUIMacros,PreviewsMacros,SwiftDataMacros",
                                 "-load-plugin-executable", dir + "/plug ins/ycode-foundation-macros#FoundationMacros",
                                 "-Xfrontend", "-enable-cross-import-overlays"])
        let flags = try #require(r.settings.first { $0.0 == "OTHER_SWIFT_FLAGS" }?.1)
        #expect(flags.hasPrefix("$(inherited) -resource-dir " + r.resourceDirectory + " -load-plugin-executable \"" + plugin + "#SwiftUIMacros"))
        #expect(flags.hasSuffix(" -Xfrontend -enable-cross-import-overlays"))
        let s = UITestsInApp.userSDKOverrides(sdk: "iphonesimulator", overrides: [], destinations: [], environment: env, isLinux: true)
        #expect(s.contains { $0.0 == "OTHER_SWIFT_FLAGS" && $0.1.contains("FoundationMacros") })
        // Without a plug-in: only the overlays, and the same search as previews.
        let none = ["YCODE_USER_SDK": dir, "YCODE_LD64": dir + "/bin/ld64.lld", "HOME": dir]
        guard case .success(let bare)? = UserSDKRecipe.locate(environment: none, executable: nil) else {
            Issue.record("no recipe")
            return
        }
        #expect(bare.macroPlugin == nil && bare.macroFlags == ["-Xfrontend", "-enable-cross-import-overlays"])
        #expect(UserSDKRecipe.macroPlugin(environment: ["HOME": dir], executable: URL(fileURLWithPath: plugin))?.path == plugin)
    }
    #endif

    // MARK: JUnit

    @Test func junitReport() throws {
        var failed = TestCaseResult(library: .xctest, module: "CounterTests", suite: "CounterTests", name: "testFailsOnPurpose", status: .failed, duration: 0.012)
        failed.issues = [.init(message: "XCTAssertEqual failed: (\"Count: 0\") is not equal to (\"Count: 1\") - fails & <as written>",
                               file: "/p/CounterTests.swift", line: 21)]
        var skipped = TestCaseResult(library: .swiftTesting, module: "CounterTests", suite: "Later", name: "notYet()", status: .skipped, duration: 0)
        skipped.skipMessage = "later"
        var outcome = TestActions.Outcome()
        let t = target("CounterTests", products: "/p", host: "Counter")
        outcome.targets = [.init(target: t, results: [
            TestCaseResult(library: .xctest, module: "CounterTests", suite: "CounterTests", name: "testIncrement", status: .passed, duration: 0.5),
            failed, skipped,
        ], selected: false)]
        outcome.errors = ["The test host did not start."]
        let xml = JUnitReport.xml(suites: JUnitReport.suites(outcome), name: "Counter", timestamp: Date(timeIntervalSince1970: 0))
        #expect(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites name=\"Counter\" tests=\"4\" failures=\"1\" errors=\"1\" skipped=\"1\" time=\"0.512\">"))
        #expect(xml.contains("<testsuite name=\"CounterTests\" tests=\"3\" failures=\"1\" errors=\"0\" skipped=\"1\" time=\"0.512\" timestamp=\"1970-01-01T00:00:00Z\">"))
        #expect(xml.contains("<testcase classname=\"CounterTests.CounterTests\" name=\"testIncrement\" time=\"0.500\"/>"))
        #expect(xml.contains("<failure message=\"XCTAssertEqual failed: (&quot;Count: 0&quot;) is not equal to (&quot;Count: 1&quot;) - fails &amp; &lt;as written&gt;\" type=\"Failure\">/p/CounterTests.swift:21: XCTAssertEqual"))
        #expect(xml.contains("<testcase classname=\"CounterTests.Later\" name=\"notYet()\" time=\"0.000\">\n      <skipped message=\"later\"/>"))
        #expect(xml.contains("<testsuite name=\"ycodebuild\" tests=\"1\" failures=\"0\" errors=\"1\""))
        #expect(xml.hasSuffix("</testsuites>\n"))
        #expect(JUnitReport.escape("a\u{1}b\tc") == "ab\tc")
    }

    @Test func junitWrittenWhenAsked() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let capture = CapturingConsole()
        let path = dir + "/out/junit.xml"
        JUnitReport.write(TestActions.Outcome(), name: "S", environment: [:], console: capture.console)
        #expect(!FileManager.default.fileExists(atPath: path))
        JUnitReport.write(TestActions.Outcome(), name: "S", environment: [JUnitReport.variable: path], console: capture.console)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.contains("<testsuites name=\"S\" tests=\"0\""))
    }
}
