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
        #expect(XtoolBuild.destinationGroups(packageFolder: app).count == 1)
        #expect(XtoolBuild.destinationGroups(packageFolder: plain).isEmpty)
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
