// Building an iOS app in the Linux IDE (docs/E2E-LINUX.md, specs/ide/run.md
// "Run on a Ycode simulator on this computer"): Product ▸ Build and Run for
// an iOS Simulator destination build with the user's own copy of the iOS
// Simulator SDK through Ycode's swift-build engine
// (scripts/ycode-ios-build-linux). Ycode ships no SDK: the developer folder
// comes from Settings ▸ Locations ▸ iOS Simulator SDK, else from
// `YCODE_USER_SDK`. Without one, the build fails with one issue that says
// how to point Ycode at the user's copy.

import Foundation
import YcodeBuild
import YcodeIDECore

/// The user's iOS Simulator SDK copy and the tools that build with it.
public struct ShellIOSToolchain: Equatable, Sendable {
    /// The developer folder (`Platforms/iPhoneSimulator.platform`,
    /// `Toolchains/XcodeDefault.xctoolchain`).
    public var developer: String
    /// An upstream `ld64.lld` (nil: the build script looks in /usr/lib/llvm-*).
    public var linker: String?
    /// The swift-build helper (nil: the script's default next to Ycode).
    public var swb: String?
    /// The `ycode` command next to the IDE (nil: the script's default).
    public var ycode: String?
    /// "27.2" from the SDK's folder name or SDKSettings.json, when found.
    public var sdkVersion: String?

    public init(developer: String, linker: String? = nil, swb: String? = nil, ycode: String? = nil, sdkVersion: String? = nil) {
        self.developer = developer
        self.linker = linker
        self.swb = swb
        self.ycode = ycode
        self.sdkVersion = sdkVersion
    }

    /// The variables the build script reads.
    public var environment: [String: String] {
        var e = ["YCODE_USER_SDK": developer]
        if let linker { e["YCODE_LD64"] = linker }
        if let swb { e["YCODE_SWB"] = swb }
        if let ycode { e["YCODE"] = ycode }
        return e
    }
}

/// Finding the SDK copy (Settings, then `YCODE_USER_SDK`) and what is missing.
public enum ShellIOSSDK {
    /// Settings ▸ Locations ▸ iOS Simulator SDK: the developer folder.
    public static let developerKey = "Ycode.ios.userSDK"
    /// Settings ▸ Locations ▸ Linker: an upstream `ld64.lld`.
    public static let linkerKey = "Ycode.ios.linker"

    /// What stops an iOS build on this computer, in the user's words.
    public enum Problem: Error, Equatable, Sendable, CustomStringConvertible {
        case notSet
        case noPlatform(String)
        case noToolchain(String)
        case noLinker
        case noBuildScript(String)

        public var description: String {
            switch self {
            case .notSet:
                return "XIDE builds iOS apps on Linux with your own copy of the iOS Simulator SDK, which XIDE does not include. "
                    + "Choose its folder in Settings ▸ Locations ▸ iOS Simulator SDK (or start XIDE with YCODE_USER_SDK set to it): "
                    + "a folder holding Platforms/iPhoneSimulator.platform and Toolchains/XcodeDefault.xctoolchain, copied from your own Xcode."
            case .noPlatform(let dir):
                return "The iOS Simulator SDK folder \(dir) has no Platforms/iPhoneSimulator.platform. "
                    + "Choose the folder that holds Platforms/ and Toolchains/ in Settings ▸ Locations ▸ iOS Simulator SDK."
            case .noToolchain(let dir):
                return "The iOS Simulator SDK folder \(dir) has no Toolchains/XcodeDefault.xctoolchain with usr/lib/swift and "
                    + "usr/lib/clang/<version>/lib/darwin/libclang_rt.iossim.a. Copy them from your own Xcode next to Platforms/."
            case .noLinker:
                return "No linker for iOS apps: XIDE links them with an upstream LLD started as ld64.lld (the lld in the Swift "
                    + "toolchain does not link Apple platforms), and found none in Settings ▸ Locations ▸ Linker, YCODE_LD64 or "
                    + "/usr/lib/llvm-*/bin/ld64.lld. Install your distribution's lld package, or point the setting at an "
                    + "ld64.lld, or at a link named ld64.lld to another upstream LLD (rust-lld from a Rust toolchain works)."
            case .noBuildScript(let path):
                return "XIDE's iOS build script was not found at \(path). XIDE's packages do not contain it: get XIDE's source and set YCODE_IOS_BUILD to its ycode/scripts/ycode-ios-build-linux."
            }
        }
    }

    /// The developer folder the user chose: Settings first, then the environment.
    public static func developerFolder(setting: String?, environment: [String: String]) -> String? {
        for v in [setting, environment["YCODE_USER_SDK"]] {
            if let v = v?.trimmingCharacters(in: .whitespaces), !v.isEmpty { return (v as NSString).expandingTildeInPath }
        }
        return nil
    }

    /// The toolchain, or what is missing. `toolsRoot` is the folder whose
    /// `bin/` or `.build/<config>/` holds Ycode's own tools.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                              setting: @Sendable (String) -> String? = { UserDefaults.standard.string(forKey: $0) },
                              executableDirectory: URL? = Bundle.main.executableURL?.deletingLastPathComponent(),
                              fileManager fm: FileManager = .default) -> Result<ShellIOSToolchain, Problem> {
        guard let dev = developerFolder(setting: setting(developerKey), environment: environment) else { return .failure(.notSet) }
        let platform = dev + "/Platforms/iPhoneSimulator.platform"
        guard fm.fileExists(atPath: platform) else { return .failure(.noPlatform(dev)) }
        let lib = dev + "/Toolchains/XcodeDefault.xctoolchain/usr/lib"
        let clang = ((try? fm.contentsOfDirectory(atPath: lib + "/clang")) ?? [])
            .contains { fm.fileExists(atPath: "\(lib)/clang/\($0)/lib/darwin/libclang_rt.iossim.a") }
        guard fm.fileExists(atPath: lib + "/swift"), clang else { return .failure(.noToolchain(dev)) }
        guard let linker = locateLinker(setting: setting(linkerKey), environment: environment, fileManager: fm) else { return .failure(.noLinker) }
        var t = ShellIOSToolchain(developer: dev, linker: linker, sdkVersion: sdkVersion(developer: dev, fileManager: fm))
        let here = executableDirectory?.path
        t.swb = environment["YCODE_SWB"].flatMap { $0.isEmpty ? nil : $0 } ?? here.map { $0 + "/ycode-swb" }.flatMap { fm.isExecutableFile(atPath: $0) ? $0 : nil }
        t.ycode = environment["YCODE"].flatMap { $0.isEmpty ? nil : $0 } ?? here.map { $0 + "/ycode" }.flatMap { fm.isExecutableFile(atPath: $0) ? $0 : nil }
        return .success(t)
    }

    /// Settings ▸ Locations ▸ Linker, `YCODE_LD64`, else the newest
    /// `/usr/lib/llvm-*/bin/ld64.lld`.
    public static func locateLinker(setting: String?, environment: [String: String], fileManager fm: FileManager = .default) -> String? {
        for v in [setting, environment["YCODE_LD64"]] {
            if let v, !v.isEmpty { return fm.isExecutableFile(atPath: v) ? v : nil }
        }
        let llvm = ((try? fm.contentsOfDirectory(atPath: "/usr/lib")) ?? []).filter { $0.hasPrefix("llvm-") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return llvm.map { "/usr/lib/\($0)/bin/ld64.lld" }.first { fm.isExecutableFile(atPath: $0) }
    }

    /// The SDK's version: the newest versioned `iPhoneSimulator<v>.sdk`.
    public static func sdkVersion(developer: String, fileManager fm: FileManager = .default) -> String? {
        let sdks = developer + "/Platforms/iPhoneSimulator.platform/Developer/SDKs"
        let names = ((try? fm.contentsOfDirectory(atPath: sdks)) ?? []).filter { $0.hasPrefix("iPhoneSimulator") && $0.hasSuffix(".sdk") }
        let versions = names.map { String($0.dropFirst("iPhoneSimulator".count).dropLast(4)) }.filter { !$0.isEmpty }
        return versions.max { $0.compare($1, options: .numeric) == .orderedAscending }
    }
}

/// One iOS Simulator build: the script's command line and environment.
public struct ShellIOSBuildPlan: Equatable, Sendable {
    public var argv: [String]
    public var environment: [String: String]
    public var derivedData: String
    public var scheme: String

    /// `<derived data>/Products/Debug-iphonesimulator`.
    public var productsDirectory: String { derivedData + "/Products/Debug-iphonesimulator" }

    /// The plan for a request: `<script> <project> <scheme> <derived data> [NAME=value …]`.
    public static func make(request: BuildRequest, toolchain: ShellIOSToolchain, script: String, derivedDataRoot: URL,
                            environment: [String: String]) -> ShellIOSBuildPlan? {
        let project: String
        switch request.container {
        case .project(let p), .workspace(let p): project = p
        case .package: return nil
        }
        let scheme = request.scheme ?? URL(fileURLWithPath: project).deletingPathExtension().lastPathComponent
        let dd = request.derivedDataPath ?? derivedDataRoot.appendingPathComponent(scheme).path
        var env = environment
        for (k, v) in toolchain.environment { env[k] = v }
        return ShellIOSBuildPlan(argv: [script, project, scheme, dd] + request.settings.map { "\($0)=\($1)" },
                                 environment: env, derivedData: dd, scheme: scheme)
    }
}

/// The build engine for iOS Simulator destinations on Linux: it runs the
/// build script with the user's SDK (its log, task counts and diagnostics
/// go to the build log and the Issue navigator like any build); every
/// other request goes to `fallback`. Clean Build Folder removes the
/// scheme's derived data.
public struct ShellIOSSimulatorEngine: BuildEngine {
    public var fallback: BuildEngine
    public var environment: [String: String]
    /// A setting by key (tests answer for the user defaults).
    public var setting: @Sendable (String) -> String?
    public var toolsRoot: URL

    public init(fallback: BuildEngine, environment: [String: String] = ProcessInfo.processInfo.environment,
                setting: @escaping @Sendable (String) -> String? = { UserDefaults.standard.string(forKey: $0) },
                toolsRoot: URL = ShellRemoteRun.toolsRoot()) {
        self.fallback = fallback
        self.environment = environment
        self.setting = setting
        self.toolsRoot = toolsRoot
    }

    public var name: String { fallback.name }

    /// The generic iOS Simulator destination every Ycode simulator row builds for.
    public static func isIOSSimulator(_ specifier: String?) -> Bool {
        guard let s = specifier?.lowercased() else { return false }
        return s.contains("platform=ios simulator")
    }

    public func handles(_ r: BuildRequest) -> Bool {
        guard Self.isIOSSimulator(r.destination) else { return false }
        if case .package = r.container { return false }
        return r.action == .build || r.action == .clean
    }

    /// The script: `YCODE_IOS_BUILD`, else `scripts/ycode-ios-build-linux` of Ycode's tools.
    public var script: String {
        environment["YCODE_IOS_BUILD"].flatMap { $0.isEmpty ? nil : $0 } ?? toolsRoot.appendingPathComponent("scripts/ycode-ios-build-linux").path
    }

    public func derivedDataRoot() -> URL { ShellRemoteRun.derivedDataRoot(environment: environment) }

    /// The plan for a request, or why it cannot build here.
    public func plan(_ r: BuildRequest) -> Result<ShellIOSBuildPlan, ShellIOSSDK.Problem> {
        switch ShellIOSSDK.locate(environment: environment, setting: setting) {
        case .failure(let p): return .failure(p)
        case .success(let t):
            guard FileManager.default.isExecutableFile(atPath: script) else { return .failure(.noBuildScript(script)) }
            guard let p = ShellIOSBuildPlan.make(request: r, toolchain: t, script: script, derivedDataRoot: derivedDataRoot(), environment: environment) else {
                return .failure(.noBuildScript(script))
            }
            return .success(p)
        }
    }

    public func start(_ r: BuildRequest) -> BuildOperation {
        guard handles(r) else { return fallback.start(r) }
        if r.action == .clean { return clean(r) }
        switch plan(r) {
        case .failure(let p): return PackageBuildEngine.failed(issue: p.description)
        case .success(let p):
            return ProcessBuild.start(p.argv, environment: p.environment, activity: XcodebuildEngine.activity(for:))
        }
    }

    /// The app Run installs: `<products>/<scheme>.app`, else the first `.app`.
    public func executablePath(for r: BuildRequest) -> String? {
        guard handles(r) else { return fallback.executablePath(for: r) }
        return nil
    }

    /// Clean Build Folder: the scheme's derived data folder goes.
    func clean(_ r: BuildRequest) -> BuildOperation {
        let scheme = r.scheme ?? URL(fileURLWithPath: r.container.path).deletingPathExtension().lastPathComponent
        let dir = r.derivedDataPath ?? derivedDataRoot().appendingPathComponent(scheme).path
        let (stream, c) = AsyncStream<BuildEvent>.makeStream()
        do {
            if FileManager.default.fileExists(atPath: dir) { try FileManager.default.removeItem(atPath: dir) }
            c.yield(.output("Removed \(dir)"))
            c.yield(.finished(BuildResult(status: .succeeded, exitCode: 0, issues: [])))
        } catch {
            c.yield(.output("ycode: cannot remove \(dir): \(error)"))
            c.yield(.finished(BuildResult(status: .failed, exitCode: 1, issues: [])))
        }
        c.finish()
        return BuildOperation(events: stream) {}
    }
}
