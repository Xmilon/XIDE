// XIDE: Product ▸ Make iOS Project and Create Xcode Project. The first adds an
// `xtool.yml` beside a package or an Xcode project; nothing that exists is
// changed. The second is xtool's own generator.

import Foundation
import YcodeBuild
import YcodeIDECore

public enum XtoolConvert {
    public enum Outcome: Equatable, Sendable {
        /// The file written, and what may not build.
        case made(String, warnings: [String])
        case refused(String)
    }

    /// Writes `xtool.yml` for `container`; never replaces one.
    public static func makeIOSProject(_ container: BuildRequest.Container, scheme: String?, user: String = NSUserName(),
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        let folder = URL(fileURLWithPath: XtoolBuild.folder(of: container)), file = folder.appendingPathComponent("xtool.yml")
        var lines = ["version: 1"], warnings: [String] = []
        switch container {
        case .package:
            guard let manifest = try? String(contentsOf: folder.appendingPathComponent("Package.swift"), encoding: .utf8) else { return .refused("There is no readable Package.swift in \(folder.path).") }
            guard manifest.contains(".library(") else {
                return .refused("An iOS app is built from a library product that holds the app\u{2019}s code, and this package has none. Add a .library product for the target with your SwiftUI App to Package.swift, then try again.")
            }
            lines.append("bundleID: " + quoted("com.\(identifier(user)).\(identifier(folder.lastPathComponent))"))
        case .project(let path), .workspace(let path):
            #if os(Windows)
            return .refused(XtoolBuild.missing("xtool2"))
            #else
            // What is sure to fail is said before a file is added.
            let found = problems(in: folder)
            guard found.sure.isEmpty else { return .refused(found.sure.joined(separator: "\n\n")) }
            guard ShellToolchain.locate("xtool2", environment: environment) != nil else { return .refused(XtoolBuild.missing("xtool2")) }
            lines.append("project: " + quoted((path as NSString).lastPathComponent))
            if let scheme { lines.append("scheme: " + quoted(scheme)) }
            warnings = found.possible
            #endif
        }
        do {
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            return .refused("This project already has an xtool.yml. Choose \u{201C}\(XtoolBuild.anyDevice.name)\u{201D} as the destination to build it.")
        } catch { return .refused("Could not write \(file.path): \(error.localizedDescription)") }
        return .made(file.path, warnings: warnings)
    }

    /// A YAML double-quoted string (JSON's form is one).
    static func quoted(_ s: String) -> String {
        let e = JSONEncoder()
        e.outputFormatting = .withoutEscapingSlashes
        return (try? e.encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    /// Letters, digits and hyphens: what a bundle ID allows.
    static func identifier(_ s: String) -> String {
        let t = String(s.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return t.isEmpty ? "app" : t
    }

    /// What xtool cannot build on Linux, and what it may not build.
    // shortcut: files of targets that the scheme does not build count too; read the project's targets if that refuses a good project.
    static func problems(in folder: URL) -> (sure: [String], possible: [String]) {
        var sure: [String] = [], possible: [String] = [], interfaces = 0, shaders = 0
        let fm = FileManager.default
        for (file, tool) in [("Podfile", "CocoaPods"), ("Cartfile", "Carthage")] where fm.fileExists(atPath: folder.appendingPathComponent(file).path) {
            possible.append("It uses \(tool), which xtool does not run.")
        }
        let files = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let u = files?.nextObject() as? URL {
            if ["Pods", "Carthage", "DerivedData", "xtool"].contains(u.lastPathComponent) { files?.skipDescendants(); continue }
            if ["storyboard", "xib"].contains(u.pathExtension) { interfaces += 1 }
            if u.pathExtension == "metal" { shaders += 1 }
        }
        if interfaces > 0 { sure.append("It has \(interfaces) storyboard or XIB file\(interfaces == 1 ? "" : "s"). No Linux tool compiles them: the screens must move to SwiftUI or code.") }
        if shaders > 0 { sure.append("It has \(shaders) .metal file\(shaders == 1 ? "" : "s"). No Linux tool compiles them: the shaders must move to Swift text that the iPhone compiles, as in a new iPhone Game with Metal.") }
        return (sure, possible)
    }
}

extension ShellAppModel {
    /// False once the project has an `xtool.yml`.
    public var canMakeIOSProject: Bool {
        guard let w = workspace else { return false }
        let folder = XtoolBuild.folder(of: BuildRequest.Container(path: w.session.model.url.path))
        return !FileManager.default.fileExists(atPath: folder + "/xtool.yml")
    }

    /// Product ▸ Make iOS Project.
    public func makeIOSProject() {
        guard let w = workspace else { return }
        switch XtoolConvert.makeIOSProject(BuildRequest.Container(path: w.session.model.url.path), scheme: w.scheme) {
        case .refused(let why): notice = ShellNotice("No iOS project was made", why)
        case .made(let file, let warnings):
            #if os(Windows)
            w.replaceDestinationGroups(ShellBuildSetup.destinationGroups(for: w.session.model))
            #else
            w.replaceDestinationGroups(ShellBuildSetup.destinationGroups(for: w.session.model) + ShellLocalSimulator.destinationGroups(for: w.session.model))
            #endif
            w.destination = XtoolBuild.anyDevice
            if XtoolBuild.prepareLanguageServer(BuildRequest.Container(path: w.session.model.url.path)), w.session.language != nil {
                let session = w.session
                Task { await session.restartLanguageService() }
            }
            notice = ShellNotice("This is now an iOS project", (["XIDE added \(file) and changed nothing else. Build with \u{2318}B."] + warnings).joined(separator: "\n\n"))
        }
    }

    /// Product ▸ Create Xcode Project: from an xtool package.
    func createXcodeProject() {
        #if os(Windows)
        notice = ShellNotice("No Xcode project was made", "XIDE cannot do this on Windows yet.")
        #else
        guard let w = workspace else { return }
        let folder = XtoolBuild.folder(of: BuildRequest.Container(path: w.session.model.url.path))
        guard let xtool = ShellToolchain.locate("xtool") else { notice = ShellNotice("No Xcode project was made", XtoolBuild.missing("xtool")); return }
        Task { [weak self] in
            let done = await Task.detached { PackageBuildEngine.run(["/usr/bin/env", "-C", folder, xtool, "dev", "generate-xcode-project"]) != nil }.value
            self?.notice = done
                ? ShellNotice("The Xcode project is ready", "Copy the whole folder \(folder) to a Mac and open the .xcworkspace in its xtool folder. The project uses the package\u{2019}s files, and the next build here removes it.")
                : ShellNotice("No Xcode project was made", "To see why, run this in \(folder):\nxtool dev generate-xcode-project")
        }
        #endif
    }
}
