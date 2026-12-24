// XIDE: building an xtool Swift package for a real iPhone on Linux. xtool
// (https://xtool.sh) brings its own Darwin SDK; this only runs its command
// line and reads its output as SwiftPM's. Run on the phone comes later.

import Foundation
import YcodeBuild
import YcodeIDECore

public enum XtoolBuild {
    /// "Any iOS Device": builds, unsigned; nothing is installed.
    public static let anyDevice = Destination(name: "Any iOS Device (arm64)", specifier: "generic/platform=iOS", platform: "iOS", kind: .generic)

    /// An xtool project is a package folder with an `xtool.yml`.
    public static func isProject(_ folder: String) -> Bool {
        FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent("xtool.yml"))
    }

    public static func destinationGroups(packageFolder: String) -> [DestinationGroup] {
        isProject(packageFolder) ? [DestinationGroup(title: "iOS Device", destinations: [anyDevice])] : []
    }

    static let missing = "XIDE builds iPhone apps with xtool, which was not found in PATH. Install it from https://xtool.sh, then build again."
}

/// Sends an xtool package's iOS builds to `xtool dev build`; the rest goes to `fallback`.
public struct XtoolEngine: BuildEngine {
    public var fallback: BuildEngine
    public var environment: [String: String]
    public var name: String { fallback.name }

    public init(fallback: BuildEngine, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.fallback = fallback
        self.environment = environment
    }

    /// The xtool arguments for a request; nil when it is not one for xtool.
    public static func arguments(for r: BuildRequest) -> [String]? {
        guard case .package(let dir) = r.container, r.destination == XtoolBuild.anyDevice.specifier,
              r.action == .build, XtoolBuild.isProject(dir) else { return nil }
        return ["dev", "build", "--configuration", r.configuration?.lowercased() == "release" ? "release" : "debug"]
    }

    public func start(_ r: BuildRequest) -> BuildOperation {
        guard let args = Self.arguments(for: r) else { return fallback.start(r) }
        guard let xtool = ShellToolchain.locate("xtool", environment: environment) else { return PackageBuildEngine.failed(issue: XtoolBuild.missing) }
        // Its input is /dev/null, so xtool can never get a yes to a question,
        // such as whether it may delete certificates.
        return SwiftPMRun.start([xtool] + args, currentDirectory: r.container.path)
    }

    public func executablePath(for r: BuildRequest) -> String? {
        r.destination == XtoolBuild.anyDevice.specifier ? nil : fallback.executablePath(for: r)
    }
}
