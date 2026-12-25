// `ycrun test` and `ycode test` (docs/beta7/b7-simtest.md): an app's XCTest
// and Swift Testing bundles, unit and UI tests, on a Ycode simulator through
// ycodebuild's `test` action.

import Foundation
import YcodeBuild
import YcodeIDECore

public enum YcrunTest {
    public static let usage = """
        usage: ycrun [--local | --remote | --host <name>] test [--device <name|udid>] [--junit <path>] [--attachments <dir>] [--no-build]
                     [-project <p> | -workspace <w>] [-scheme <s>] [-destination id=<udid>] [other ycodebuild test options]

        Builds the scheme's test bundles and runs them on an XIDE simulator: unit tests inside their host
        app, UI tests inside the app they test (driven by XIDE's test agent). Results stream like
        `ycodebuild test`; --junit writes JUnit XML; the status is non-zero when a test fails.
        --device or -destination id=<udid> picks the device (default: the host's device); --no-build runs
        test-without-building; --attachments puts the run's result bundle in <dir>. Status: 0 all tests passed,
        1 a build or a test failed, 64 a usage error.
        On Linux, YCODE_USER_SDK names your own SDK copy (docs/beta7/b7-simtest.md).
        """

    /// What the arguments ask for.
    public struct Options: Equatable, Sendable {
        public var device: String?
        public var junit: String?
        public var attachments: String?
        public var build = true
        /// Everything else, passed to ycodebuild.
        public var passThrough: [String] = []
        public var help = false

        public init() {}

        public var hasDestination: Bool { passThrough.contains("-destination") }
    }

    public static func parse(_ arguments: [String]) throws -> Options {
        var o = Options()
        var a = arguments[...]
        while let first = a.popFirst() {
            switch first {
            case "-h", "--help", "help": o.help = true
            case "--device":
                guard let v = a.popFirst() else { throw YcrunError.usage("--device needs a device name or UDID") }
                o.device = v
            case "--junit":
                guard let v = a.popFirst() else { throw YcrunError.usage("--junit needs a file path") }
                o.junit = v
            case "--attachments":
                guard let v = a.popFirst() else { throw YcrunError.usage("--attachments needs a folder") }
                o.attachments = v
            case "--no-build": o.build = false
            case "-destination":
                guard let v = a.popFirst() else { throw YcrunError.usage("-destination needs a specifier") }
                // A device of Ycode's simulator by its UDID (or name): the
                // device, on Ycode's own destination.
                if let id = deviceDestination(v) { o.device = o.device ?? id } else { o.passThrough += ["-destination", v] }
            default: o.passThrough.append(first)
            }
        }
        return o
    }

    /// The device a `-destination` names when it is not Ycode's own
    /// destination: `id=<udid>` or `name=<device>` (with or without a platform).
    public static func deviceDestination(_ spec: String) -> String? {
        var fields: [String: String] = [:]
        for part in spec.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { fields[kv[0]] = kv[1] }
        }
        if let id = fields["id"], id != "ycode-remote-simulator" { return id }
        if let name = fields["name"], !name.contains("Ycode"), fields["platform"]?.hasSuffix("Simulator") ?? true { return name }
        return nil
    }

    /// ycodebuild's arguments.
    /// With --attachments the result bundle is `<dir>/<scheme>.xcresult`, or
    /// `<scheme>-2.xcresult` and on when an earlier run left one (ycodebuild,
    /// like xcodebuild, refuses an existing bundle path).
    public static func arguments(_ o: Options, cwd: String = FileManager.default.currentDirectoryPath,
                                 exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        var bundle: [String] = []
        if let dir = o.attachments, !o.passThrough.contains("-resultBundlePath") {
            let abs = dir.hasPrefix("/") ? dir : URL(fileURLWithPath: cwd).appendingPathComponent(dir).standardizedFileURL.path
            let scheme = o.passThrough.firstIndex(of: "-scheme").flatMap { $0 + 1 < o.passThrough.count ? o.passThrough[$0 + 1] : nil } ?? "Tests"
            var path = abs + "/" + scheme + ".xcresult"
            var n = 2
            while exists(path) {
                path = abs + "/" + scheme + "-\(n).xcresult"
                n += 1
            }
            bundle = ["-resultBundlePath", path]
        }
        return [o.build ? "test" : "test-without-building"] + o.passThrough + bundle
            + (o.hasDestination ? [] : ["-destination", RemoteSimulator.testDestination])
    }

    /// ycrun's status for ycodebuild's: 0, 64 for a usage error, else 1.
    public static func status(_ ycodebuild: Int32) -> Int32 {
        ycodebuild == 0 ? YcrunExit.ok : ycodebuild == YcrunExit.usage ? YcrunExit.usage : YcrunExit.failure
    }

    /// ycodebuild's environment for a host's simulator (the device's own
    /// runtime when one is named), the user's SDK copy, UI tests in the app,
    /// and the JUnit file. `cwd` makes a relative --junit path absolute.
    public static func environment(_ o: Options, context ctx: SimHostContext, device: SimDevice?, base: [String: String],
                                   cwd: String = FileManager.default.currentDirectoryPath) throws -> [String: String] {
        // The device's own target: its folder and its device type (--device-type).
        let target = device.flatMap { d in ctx.settings.hubTargets.first { $0.deviceDirectoryName == d.directory } }
        var e = RemoteSimulator(settings: ctx.settings, target: target).testEnvironment
        if ctx.entry.isLocal { e["YCODE_SIM_HOST"] = "local" }
        if let device {
            e["YCODE_SIM_DEVICE"] = device.directory
            if !device.runtime.root.isEmpty { e["YCODE_SIM_RUNTIME"] = device.runtime.root }
        }
        // ycodebuild's settings and Ycode's simulator: the base wins for
        // variables the user set on purpose.
        for k in ["YCODE_SIM_OPTIONS", "YCODE_SIM_ENV", "YCODE_SIM_TEST_TIMEOUT", "YCODE_SIM_TEST_LAUNCH_TIMEOUT"] where base[k] != nil { e[k] = base[k] }
        if base["YCODE_UI_TESTS_IN_APP"] == nil { e["YCODE_UI_TESTS_IN_APP"] = "1" }
        if let junit = o.junit {
            e["YCODE_JUNIT_PATH"] = junit.hasPrefix("/") ? junit : URL(fileURLWithPath: cwd).appendingPathComponent(junit).standardizedFileURL.path
        }
        switch UserSDKRecipe.locate(environment: base) {
        case .failure(let f)?:
            if UserSDKRecipe.isLinuxHost { throw YcrunError(f.description) }
        case .success(let r)?:
            if UserSDKRecipe.isLinuxHost {
                e.merge(r.environment(base: base)) { _, new in new }
                // ycodebuild adds the SDK macros' flags (`UserSDKRecipe.macroFlags`)
                // with the plug-in this program found.
                if let plugin = r.macroPlugin { e["YCODE_SDK_MACROS"] = plugin }
            }
        case nil:
            if UserSDKRecipe.isLinuxHost {
                throw YcrunError("Building for the simulator on Linux needs your own SDK copy: set YCODE_USER_SDK to its developer folder (docs/beta7/b7-simtest.md).")
            }
        }
        return e
    }

    public static func run(_ arguments: [String], request: SimPlacementRequest, env: YcrunEnvironment) throws -> Int32 {
        let o = try parse(arguments)
        if o.help { env.out(usage); return YcrunExit.ok }
        let simctl = Simctl(env: env, request: request)
        let ctx = try simctl.context()
        try simctl.requireLauncher(ctx)
        let device = try o.device.map { try simctl.device($0, in: ctx) }
        let extra = try environment(o, context: ctx, device: device, base: env.environment)
        let tool = SimctlFormat.toolPath("ycodebuild", next: env.executable, environment: env.environment)
        env.err("Testing on \(ctx.label == "local" ? "this machine" : ctx.label)'s XIDE simulator (\(extra["YCODE_SIM_DEVICE"] ?? "its device"))")
        if extra["YCODE_USER_SDK"] != nil, extra["YCODE_SDK_MACROS"] == nil {
            env.err("No plug-in for the SDK's macros (@State, @Entry, #Preview, @Model): run scripts/ycode-sdk-macros once, or set YCODE_SDK_MACROS")
        }
        if let dir = o.attachments { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        return status(env.foreground([tool] + Self.arguments(o), extra))
    }
}
