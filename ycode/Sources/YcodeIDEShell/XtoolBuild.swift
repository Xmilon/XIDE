// XIDE: building iPhone and iPad apps on Linux with xtool (https://xtool.sh),
// which brings its own Darwin SDK; this only runs its command line and reads
// its output as SwiftPM's. Packages build with `xtool`; Xcode projects need
// version 2, installed beside it as `xtool2` while it is a beta.

import Foundation
import YcodeBuild
import YcodeIDECore

public enum XtoolBuild {
    /// "Any iOS Device": builds, unsigned; nothing is installed.
    public static let anyDevice = Destination(name: "Any iOS Device (arm64)", specifier: "generic/platform=iOS", platform: "iOS", kind: .generic)
    /// xtool 2 builds Mac apps but cannot sign them, and nothing here can run them.
    public static let anyMac = Destination(name: "Any Mac (experimental)", specifier: "generic/platform=macOS", platform: "macOS", kind: .generic)

    /// The folder that holds the project and its `xtool.yml`.
    public static func folder(of container: BuildRequest.Container) -> String {
        switch container {
        case .package(let dir): dir
        case .project(let p), .workspace(let p): (p as NSString).deletingLastPathComponent
        }
    }

    /// The command that builds a container.
    public static func command(for container: BuildRequest.Container) -> String {
        if case .package = container { return "xtool" }
        return "xtool2"
    }

    /// An xtool project has an `xtool.yml` (Product ▸ Make iOS Project writes one).
    public static func isProject(_ container: BuildRequest.Container) -> Bool {
        FileManager.default.fileExists(atPath: (folder(of: container) as NSString).appendingPathComponent("xtool.yml"))
    }

    /// Connects sourcekit-lsp to xtool's build server, so that completion and live issues know the iOS SDK. xtool writes the
    /// same file, but only at its first build; until then every iOS import would be an error. True if it was written now.
    @discardableResult
    static func prepareLanguageServer(_ container: BuildRequest.Container) -> Bool {
        guard case .package(let dir) = container, let options = try? String(contentsOfFile: dir + "/xtool.yml", encoding: .utf8),
              options.firstMatch(of: /(?m)^skipLSP:\s*true/) == nil else { return false }
        let file = URL(fileURLWithPath: dir + "/.bsp/xtool.json")
        let connection = """
            {
                "name": "xtool",
                "version": "1.0",
                "bspVersion": "2.2.0",
                "languages": ["c", "cpp", "objective-c", "objective-cpp", "swift"],
                "argv": ["/usr/bin/env", "xtool", "dev", "build-server"]
            }

            """
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(connection.utf8).write(to: file, options: .withoutOverwriting)
        } catch { return false }   // it is there already, or the folder is read-only
        return true
    }

    public static func destinationGroups(_ container: BuildRequest.Container, environment: [String: String] = ProcessInfo.processInfo.environment) -> [DestinationGroup] {
        guard isProject(container) else { return [] }
        if case .package = container { return [DestinationGroup(title: "iOS Device", destinations: [anyDevice])] }
        return [DestinationGroup(title: "iOS Device", destinations: [anyDevice]), DestinationGroup(title: "Mac", destinations: [anyMac])]
    }

    /// xtool 2 writes "error: /file:1:2: text"; compilers, and the parser of
    /// issues, use "/file:1:2: error: text". Other lines come back unchanged.
    static func compilerLine(_ line: String) -> String {
        guard let m = line.wholeMatch(of: /(error|warning|note): (\/.+?:\d+:\d+): (.*)/) else { return line }
        return "\(m.2): \(m.1): \(m.3)"
    }

    static func missing(_ command: String) -> String {
        command == "xtool2"
            ? "XIDE builds Xcode projects with xtool 2, which was not found in PATH as \u{201C}xtool2\u{201D}. Get the 2.0 beta from https://github.com/xtool-org/xtool/releases, then build again."
            : "XIDE builds iPhone apps with xtool, which was not found in PATH. Install it from https://xtool.sh, then build again."
    }
}

/// Sends iOS device builds to `xtool dev build`; the rest goes to `fallback`.
public struct XtoolEngine: BuildEngine {
    public var fallback: BuildEngine
    public var environment: [String: String]
    public var name: String { fallback.name }

    public init(fallback: BuildEngine, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.fallback = fallback
        self.environment = environment
    }

    static func handles(_ destination: String?) -> Bool {
        destination == XtoolBuild.anyDevice.specifier || destination == XtoolBuild.anyMac.specifier
    }

    /// The xtool arguments for a request; nil when it is not one for xtool.
    public static func arguments(for r: BuildRequest) -> [String]? {
        guard handles(r.destination), r.action == .build, XtoolBuild.isProject(r.container) else { return nil }
        var args = ["dev", "build", "--configuration", r.configuration?.lowercased() == "release" ? "release" : "debug"]
        if case .package = r.container {} else if let scheme = r.scheme { args += ["--scheme", scheme] }
        if r.destination == XtoolBuild.anyMac.specifier { args += ["--triple", "arm64-apple-macosx14.0"] }
        return args
    }

    public func start(_ r: BuildRequest) -> BuildOperation {
        guard let args = Self.arguments(for: r) else { return fallback.start(r) }
        let folder = XtoolBuild.folder(of: r.container)
        if TweakBuild.isProject(folder) {
            guard let swift = ShellToolchain.locate("swift", environment: environment) else { return PackageBuildEngine.failed(issue: ShellToolchain.noSwift) }
            return SwiftPMRun.start(TweakBuild.command(swift: swift, configuration: args[3]), currentDirectory: folder)
        }
        let command = XtoolBuild.command(for: r.container)
        guard let xtool = ShellToolchain.locate(command, environment: environment) else { return PackageBuildEngine.failed(issue: XtoolBuild.missing(command)) }
        // Its input is /dev/null, so xtool can never get a yes to a question,
        // such as whether it may delete certificates.
        if case .package = r.container, CodeLibrary.hasRust(folder) {
            guard ShellToolchain.locate("cargo", environment: environment) != nil else { return PackageBuildEngine.failed(issue: CodeLibrary.noRust) }
            return SwiftPMRun.start(["/bin/sh", "-c", CodeLibrary.rustThenXtool, "sh", xtool] + args, currentDirectory: folder)
        }
        return SwiftPMRun.start([xtool] + args, currentDirectory: folder)
    }

    public func executablePath(for r: BuildRequest) -> String? {
        Self.arguments(for: r) != nil ? nil : fallback.executablePath(for: r)
    }
}
