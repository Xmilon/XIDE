import Foundation
import Testing
import YcodeBuild
import YcodeIDECore
@testable import YcodeIDEShell

struct XtoolBuildTests {
    private func folder(xtool: Bool) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xtool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if xtool { try "version: 1\n".write(to: dir.appendingPathComponent("xtool.yml"), atomically: true, encoding: .utf8) }
        return dir.path
    }

    @Test func onlyXtoolPackagesBuiltForIOSGoToXtool() throws {
        let app = try folder(xtool: true), plain = try folder(xtool: false)
        defer { for d in [app, plain] { try? FileManager.default.removeItem(atPath: d) } }
        var r = BuildRequest(container: .package(app), action: .build)
        r.destination = XtoolBuild.anyDevice.specifier
        #expect(XtoolEngine.arguments(for: r) == ["dev", "build", "--configuration", "debug"])
        r.configuration = "Release"
        #expect(XtoolEngine.arguments(for: r)?.last == "release")
        r.action = .clean
        #expect(XtoolEngine.arguments(for: r) == nil)
        r.action = .build
        r.destination = ShellBuildSetup.hostDestination.specifier
        #expect(XtoolEngine.arguments(for: r) == nil)
        r.destination = XtoolBuild.anyDevice.specifier
        r.container = .package(plain)
        #expect(XtoolEngine.arguments(for: r) == nil)
        #expect(XtoolBuild.destinationGroups(.package(app)).count == 1)
        #expect(XtoolBuild.destinationGroups(.package(plain)).isEmpty)
    }

    #if !os(Windows)   // xide-ios has no build server
    @Test func completionKnowsTheSDKBeforeTheFirstBuild() throws {
        let dir = try folder(xtool: true), plain = try folder(xtool: false), file = dir + "/.bsp/xtool.json"
        defer { for d in [dir, plain] { try? FileManager.default.removeItem(atPath: d) } }
        #expect(!XtoolBuild.prepareLanguageServer(.package(plain)))
        try "version: 1\nskipLSP: true\n".write(toFile: dir + "/xtool.yml", atomically: true, encoding: .utf8)
        #expect(!XtoolBuild.prepareLanguageServer(.package(dir)) && !FileManager.default.fileExists(atPath: file))
        try "version: 1\n".write(toFile: dir + "/xtool.yml", atomically: true, encoding: .utf8)
        #expect(XtoolBuild.prepareLanguageServer(.package(dir)))
        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) is [String: Any])
        #expect(!XtoolBuild.prepareLanguageServer(.package(dir)))   // never replaced
    }
    #endif

    @Test func codeInAnotherLanguageIsAddedOnceAndReplacesNothing() throws {
        let dir = try folder(xtool: true), manifest = dir + "/Package.swift"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(CodeLibrary.c.add(to: dir, app: "App") != nil)   // no Package.swift
        let start = "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"App\", products: [.library(name: \"App\", targets: [\"App\"])], targets: [.target(name: \"App\")])\n"
        try start.write(toFile: manifest, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: dir + "/Sources/App", withIntermediateDirectories: true)
        try "".write(toFile: dir + "/Sources/App/App.swift", atomically: true, encoding: .utf8)
        for l in CodeLibrary.allCases {
            #expect(l.add(to: dir, app: "App") == nil)
            #expect(FileManager.default.fileExists(atPath: dir + "/" + l.source))
        }
        let text = try String(contentsOfFile: manifest, encoding: .utf8)
        #expect(text.hasPrefix(start))
        #expect(CodeLibrary.rust.add(to: dir, app: "App") != nil)
        #expect(try String(contentsOfFile: manifest, encoding: .utf8) == text)
        let swift = try #require(ShellToolchain.locate("swift"))
        let dump = try #require(PackageBuildEngine.run([swift, "package", "--package-path", dir, "dump-package"]))
        #expect(CodeLibrary.appTarget(inDump: dump) == "App")
        for l in CodeLibrary.allCases { #expect(dump.contains("\"\(l.target)\"")) }
        #expect(CodeLibrary.hasRust(dir))
    }

    @Test func cargoErrorsGetTheWholePath() {
        #expect(CodeLibrary.rustLine("src/lib.rs:3:5: error[E0425]: cannot find x: y", in: "/p q") == "/p q/rust/src/lib.rs:3:5: error: cannot find x: y")
        #expect(CodeLibrary.rustLine("/c/lib.rs:3:5: warning: unused", in: "/p") == "/c/lib.rs:3:5: warning: unused")
        for same in ["/a/App.swift:1:2: error: x", "error: could not compile", "   Compiling rustcode v0.1.0 (/p/rust)"] { #expect(CodeLibrary.rustLine(same, in: "/p") == same) }
    }

    @Test func projectsGoToXtool2WithTheirScheme() throws {
        let app = try folder(xtool: true)
        defer { try? FileManager.default.removeItem(atPath: app) }
        var r = BuildRequest(container: .project(app + "/My App.xcodeproj"), action: .build)
        r.scheme = "My App"
        r.destination = XtoolBuild.anyDevice.specifier
        #expect(XtoolEngine.arguments(for: r) == ["dev", "build", "--configuration", "debug", "--scheme", "My App"])
        r.destination = XtoolBuild.anyMac.specifier
        #expect(XtoolEngine.arguments(for: r)?.suffix(2) == ["--triple", "arm64-apple-macosx14.0"])
        #expect(XtoolBuild.command(for: r.container) == "xtool2" && XtoolBuild.command(for: .package(app)) == "xtool")
        #expect(XtoolBuild.folder(of: r.container) == app)
    }

    @Test func xtool2ErrorsAreReadAsTheCompilers() {
        #expect(XtoolBuild.compilerLine("error: /a b/App.swift:21:19: cannot: convert") == "/a b/App.swift:21:19: error: cannot: convert")
        for same in ["/a/App.swift:1:2: error: x", "error: Build failed", "error: /a/Assets.xcassets:: Could not parse"] { #expect(XtoolBuild.compilerLine(same) == same) }
    }

    @Test func makingAnIOSProjectAddsOneFileAndReplacesNothing() throws {
        let dir = try folder(xtool: false), file = dir + "/xtool.yml"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func text() throws -> String { try String(contentsOfFile: file, encoding: .utf8) }
        // A package without a library product is refused, and nothing is written.
        try "// no products".write(toFile: dir + "/Package.swift", atomically: true, encoding: .utf8)
        guard case .refused = XtoolConvert.makeIOSProject(.package(dir), scheme: nil) else { Issue.record("not refused"); return }
        #expect(!FileManager.default.fileExists(atPath: file))
        try "products: [.library(name: \"A\")]".write(toFile: dir + "/Package.swift", atomically: true, encoding: .utf8)
        #expect(XtoolConvert.makeIOSProject(.package(dir), scheme: nil, user: "me_1") == .made(file, warnings: []))
        #expect(try text().contains("bundleID: \"com.me-1.xtool-"))
        // An existing file stays as it is.
        guard case .refused = XtoolConvert.makeIOSProject(.package(dir), scheme: nil) else { Issue.record("not refused"); return }
        try FileManager.default.removeItem(atPath: file)
        #if !os(Windows)   // Xcode projects are refused there
        // A project: its name and scheme, and what cannot be built.
        try "".write(toFile: dir + "/Podfile", atomically: true, encoding: .utf8)
        try "".write(toFile: dir + "/Main.storyboard", atomically: true, encoding: .utf8)
        guard case .made(_, let warnings) = XtoolConvert.makeIOSProject(.project(dir + "/My \"App\".xcodeproj"), scheme: "S: 1") else { Issue.record("not made"); return }
        #expect(warnings.count == 2)
        #expect(try text() == "version: 1\nproject: \"My \\\"App\\\".xcodeproj\"\nscheme: \"S: 1\"\n")
        #endif
    }

    /// Live: `XIDE_XTOOL_PROJECT=<xtool project>` builds it as the IDE does.
    /// With `XIDE_XTOOL_ERROR=<file>:<line>` the build must fail there.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XIDE_XTOOL_PROJECT"] != nil))
    @MainActor func buildsARealProject() async throws {
        let env = ProcessInfo.processInfo.environment
        let model = try WorkspaceModel(url: URL(fileURLWithPath: try #require(env["XIDE_XTOOL_PROJECT"])))
        let destinations = ShellBuildSetup.destinationGroups(for: model).flatMap(\.destinations)
        #expect(destinations.contains(XtoolBuild.anyDevice))
        let request = model.buildRequest(scheme: model.schemeNames.first, destination: XtoolBuild.anyDevice, action: .build)
        var result: BuildResult?
        for await e in ShellBuildSetup.engine().start(request).events { if case .finished(let r) = e { result = r } }
        let r = try #require(result)
        if let place = env["XIDE_XTOOL_ERROR"] {
            #expect(r.status == .failed)
            let errors = r.issues.filter { $0.severity == .error }.compactMap { (d: Diagnostic) -> String? in
                d.location.map { "\(($0.file as NSString).lastPathComponent):\($0.line)" }
            }
            #expect(errors.contains(place), "errors at \(errors)")
        } else {
            #expect(r.status == .succeeded)
        }
    }
}
