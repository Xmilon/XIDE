import Foundation
import YcodeSubprocess

/// Building for an Apple simulator on Linux with the user's own SDK copy
/// (`scripts/ycode-ios-build-linux`'s recipe, `docs/beta7/b7-simtest.md`):
/// `YCODE_USER_SDK` names a developer folder holding the user's copy of the
/// simulator platforms and `Toolchains/XcodeDefault.xctoolchain` (its Swift
/// resources and clang runtime); `YCODE_LD64` an upstream `ld64.lld` (else
/// the newest `/usr/lib/llvm-*/bin/ld64.lld`); `YCODE_SWIFT_BIN` the Swift
/// toolchain's bin folder (else swiftly's newest). Nothing of the SDK is ever
/// copied into Ycode; its paths stay in the user's environment.
///
/// Callers (`ycrun test`, the Linux IDE's tests on a Ycode simulator) put
/// `environment` into ycodebuild's environment; ycodebuild adds `settings`
/// to builds for a simulator SDK (`BuildActions`, one hook).
public struct UserSDKRecipe: Equatable, Sendable {
    public var developer: String
    public var resourceDirectory: String
    public var clangRuntime: String
    public var linker: String
    public var swiftBin: String?
    /// Ycode's plug-in for the SDK macros whose plug-ins come with Xcode for
    /// macOS only (`Tools/ycode-sdk-macros`: `@State`, `@Entry`, `#Preview`,
    /// `@Model`…; docs/beta7/b7-macros.md), or nil: sources using them then
    /// don't compile.
    public var macroPlugin: String?

    /// The pieces from the environment, or what is missing. Nil without
    /// `YCODE_USER_SDK`.
    public static func locate(environment env: [String: String] = ProcessInfo.processInfo.environment,
                              executable: URL? = Bundle.main.executableURL,
                              fileManager fm: FileManager = .default) -> Result<UserSDKRecipe, Failure>? {
        guard let dev = env["YCODE_USER_SDK"], !dev.isEmpty else { return nil }
        guard fm.fileExists(atPath: dev + "/Platforms/iPhoneSimulator.platform") else {
            return .failure(Failure(description: "YCODE_USER_SDK (\(dev)) has no Platforms/iPhoneSimulator.platform."))
        }
        let lib = dev + "/Toolchains/XcodeDefault.xctoolchain/usr/lib"
        let clang = lib + "/clang"
        let rt = ((try? fm.contentsOfDirectory(atPath: clang)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { clang + "/" + $0 + "/lib/darwin/libclang_rt.iossim.a" }.first { fm.fileExists(atPath: $0) }
        guard fm.fileExists(atPath: lib + "/swift"), let rt else {
            return .failure(Failure(description: "The SDK copy in \(dev) has no XcodeDefault toolchain resources (usr/lib/swift, libclang_rt.iossim.a)."))
        }
        var linker = env["YCODE_LD64"].flatMap { $0.isEmpty ? nil : $0 }
        if linker == nil {
            let llvm = ((try? fm.contentsOfDirectory(atPath: "/usr/lib")) ?? []).filter { $0.hasPrefix("llvm-") }
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            linker = llvm.map { "/usr/lib/\($0)/bin/ld64.lld" }.first { fm.isExecutableFile(atPath: $0) }
        }
        guard let linker, fm.isExecutableFile(atPath: linker) else {
            return .failure(Failure(description: "Building for the simulator on Linux needs an upstream ld64.lld: install LLVM's lld or set YCODE_LD64."))
        }
        var bin = env["YCODE_SWIFT_BIN"].flatMap { $0.isEmpty ? nil : $0 }
        if bin == nil {
            let tcs = (env["HOME"] ?? NSHomeDirectory()) + "/.local/share/swiftly/toolchains"
            bin = ((try? fm.contentsOfDirectory(atPath: tcs)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { tcs + "/" + $0 + "/usr/bin" }.first { fm.isExecutableFile(atPath: $0 + "/swiftc") }
        }
        return .success(UserSDKRecipe(developer: dev, resourceDirectory: lib + "/swift", clangRuntime: rt, linker: linker, swiftBin: bin,
                                      macroPlugin: macroPlugin(environment: env, executable: executable)?.path))
    }

    /// The plug-in modules `macroPlugin` answers for.
    public static let macroPluginModules = ["SwiftUIMacros", "PreviewsMacros", "SwiftDataMacros"]

    /// Ycode's SDK macro plug-in (the search `scripts/ycode-sdk-macros`
    /// makes, without building): `YCODE_SDK_MACROS`, else `ycode-sdk-macros`
    /// next to this program (a release's or the Flatpak's `bin/`), else the
    /// one that script built into `${XDG_CACHE_HOME:-~/.cache}/ycode/sdk-macros`.
    public static func macroPlugin(environment: [String: String], executable: URL? = Bundle.main.executableURL) -> URL? {
        let fm = FileManager.default
        if let path = environment["YCODE_SDK_MACROS"], !path.isEmpty {
            return fm.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        let cache = environment["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory()).appendingPathComponent(".cache")
        let folders = [executable?.deletingLastPathComponent(), cache.appendingPathComponent("ycode/sdk-macros/release")]
        return folders.lazy.compactMap { $0.flatMap { SearchPath.program("ycode-sdk-macros", in: $0.path) } }.first.map { URL(fileURLWithPath: $0) }
    }

    /// The compiler flags that load `plugin` and, next to it, the relay for
    /// Foundation's `#Predicate` (`ycode-foundation-macros`); none without a
    /// plug-in.
    public static func macroPluginArguments(plugin: String?) -> [String] {
        guard let plugin else { return [] }
        var flags = ["-load-plugin-executable", plugin + "#" + macroPluginModules.joined(separator: ",")]
        if let relay = SearchPath.program("ycode-foundation-macros", in: (plugin as NSString).deletingLastPathComponent) {
            flags += ["-load-plugin-executable", relay + "#FoundationMacros"]
        }
        return flags
    }

    /// The flags every Swift compile of an iOS target on Linux needs for the
    /// SDK's macros (B7-MACROS' set): the plug-ins and the cross-import
    /// overlays (`_SwiftData_SwiftUI`: `@Query`, `.modelContainer`), which the
    /// compiler loads by default only on macOS.
    public var macroFlags: [String] {
        Self.macroPluginArguments(plugin: macroPlugin) + ["-Xfrontend", "-enable-cross-import-overlays"]
    }

    /// One build-setting word (quoted when it has a space).
    static func settingWord(_ s: String) -> String {
        s.contains(" ") ? "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : s
    }

    public struct Failure: Error, Equatable, CustomStringConvertible { public var description: String }

    /// ycodebuild's environment: the developer folder (`DEVELOPER_DIR`,
    /// which registers the SDK's platforms with swift-build) and the Swift
    /// toolchain first on `PATH`.
    public func environment(base: [String: String]) -> [String: String] {
        var e: [String: String] = ["DEVELOPER_DIR": developer, "YCODE_USER_SDK": developer, "YCODE_LD64": linker]
        if let swiftBin {
            let path = base["PATH"] ?? "/usr/bin:/bin"
            e["PATH"] = path.split(separator: ":").first.map(String.init) == swiftBin ? path : swiftBin + ":" + path
        }
        return e
    }

    /// The build settings for a simulator SDK build.
    public var settings: [(String, String)] {
        [("CODE_SIGNING_ALLOWED", "NO"), ("ARCHS", "arm64"),
         ("OTHER_SWIFT_FLAGS", (["$(inherited)", "-resource-dir", resourceDirectory] + macroFlags).map(Self.settingWord).joined(separator: " ")),
         ("OTHER_LDFLAGS", "$(inherited) -fuse-ld=lld --ld-path=" + linker + " " + clangRuntime),
         ("DONT_RUN_SWIFT_STDLIB_TOOL", "YES"), ("LM_SKIP_METADATA_EXTRACTION", "YES")]
    }

    /// The settings ycodebuild adds: on Linux, with `YCODE_USER_SDK` set,
    /// for a simulator SDK (`sdk`: the run destination's SDK or `SDKROOT`),
    /// leaving out any the command line sets itself.
    public static func overrides(sdk: String?, commandLine: [(String, String)],
                                 environment: [String: String] = ProcessInfo.processInfo.environment, isLinux: Bool = isLinuxHost) -> [(String, String)] {
        guard isLinux, let sdk, (sdk as NSString).lastPathComponent.lowercased().contains("simulator"),
              case .success(let r)? = locate(environment: environment) else { return [] }
        let given = Set(commandLine.map(\.0))
        return r.settings.filter { !given.contains($0.0) }
    }

    /// Code coverage cannot be gathered for such builds yet: the toolchain's
    /// profile runtime and `llvm-profdata` for the simulator are not on
    /// Linux. True when a test build of these destinations must leave it off.
    public static func blocksCoverage(destinations: [String], commandLine: [(String, String)],
                                      environment: [String: String] = ProcessInfo.processInfo.environment, isLinux: Bool = isLinuxHost) -> Bool {
        guard isLinux, environment["YCODE_USER_SDK"].map({ !$0.isEmpty }) == true else { return false }
        let sdk = commandLine.last { $0.0 == "SDKROOT" }?.1.lowercased() ?? ""
        return sdk.contains("simulator") || destinations.contains { $0.contains("Simulator") }
    }

    public static var isLinuxHost: Bool {
        #if os(Linux)
        true
        #else
        false
        #endif
    }
}
