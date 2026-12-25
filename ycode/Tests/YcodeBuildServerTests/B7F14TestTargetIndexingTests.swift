#if os(macOS)
import Foundation
import Testing
import YcodeBuild
@testable import YcodeBuildServer
import YcodeIDECore
import YcodeLanguage
import YcodeSubprocess
import YcodeWorkspace

/// B7-F14-TESTS, bug 1: no false "No such module 'XCTest'". A macOS App
/// with an XCTest unit-test target (the New Project generator): the test
/// target's Swift files are indexed with the test target's own settings
/// (its SDK, the platform's developer frameworks and libraries), not the
/// app's, and the editor shows no diagnostic for `import XCTest`.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(8))) struct B7F14TestTargetIndexingTests {
    static let tests = """
    import XCTest
    @testable import Probe

    final class ProbeTests: XCTestCase {
        func testAdds() {
            XCTAssertEqual(1 + 1, 2)
        }
    }

    """

    func makeProject(in dir: URL) throws -> (project: URL, tests: URL) {
        let d = try #require(ProjectTemplates.find("macos.app"))
        let form = d.makeForm([TemplateOptionID.productName: "Probe", TemplateOptionID.organizationIdentifier: "org.ycode.tests",
                               TemplateOptionID.testingSystem: "XCTest"])
        let project = try ProjectGenerator.create(d, form, in: dir)
        let tests = project.deletingLastPathComponent().appendingPathComponent("ProbeTests/ProbeTests.swift")
        try Self.tests.write(to: tests, atomically: true, encoding: .utf8)
        return (project, tests)
    }

    /// The build server's arguments for the test file: the test target's,
    /// with the platform's test frameworks and libraries.
    @Test func testFileGetsTheTestTargetsArguments() throws {
        guard let dev = Workspace.activeDeveloperDirectory() else { return }
        let dir = try freshScratch("b7f14-index-args")
        let (project, tests) = try makeProject(in: dir)
        let ctx = BuildContext(destination: "platform=macOS,arch=\(BuildContext.currentArchitecture)",
                               derivedDataFolder: dir.appendingPathComponent("DD").path, developerDirectory: dev, isLinuxHost: false)
        let model = try IndexModel(containerURL: project, context: ctx)
        let path = tests.standardizedFileURL.path
        let owners = model.graph.targets(containing: path).map(\.name)
        #expect(owners == ["ProbeTests"])
        let args = try #require(model.arguments(for: path, targetID: nil)?.arguments, "\(model.missingArgumentsReason(for: path, targetID: nil))")
        #expect(args.contains("ProbeTests") && !args.contains { $0.hasSuffix("/Probe/ContentView.swift") }, "\(args)")
        let platform = dev + "/Platforms/MacOSX.platform"
        #expect(args.contains(platform + "/Developer/Library/Frameworks"), "\(args)")
        #expect(args.contains(platform + "/Developer/usr/lib"), "\(args)")
        let sdk = try #require(args.firstIndex(of: "-sdk").map { args[$0 + 1] })
        #expect(sdk.contains("MacOSX"), "\(sdk)")
        let triple = try #require(args.firstIndex(of: "-target").map { args[$0 + 1] })
        #expect(triple.contains("-apple-macos"), "\(triple)")
    }

    /// Through the session, sourcekit-lsp and the build server, as in the
    /// IDE: the test file has no error.
    @Test func importXCTestHasNoDiagnostic() async throws {
        guard SourceKitLSP.locate() != nil, let bsp = CrossFileLiveIssuesTests.server else { return }
        let dir = try freshScratch("b7f14-index-live")
        setenv("YCODE_BSP", bsp, 1)
        setenv("YCODE_DERIVED_DATA", dir.appendingPathComponent("DD").path, 1)
        defer { for v in ["YCODE_BSP", "YCODE_DERIVED_DATA"] { unsetenv(v) } }
        let (project, tests) = try makeProject(in: dir)
        let session = WorkspaceSession(model: try WorkspaceModel(url: project))
        session.scheme = "Probe"
        let text = try String(contentsOf: tests, encoding: .utf8)
        await session.startLanguageService(opening: [(url: tests, text: text)])
        let language = try #require(session.language)
        defer { Task { await language.stop() } }
        #expect(session.languageServedContext != nil)
        let path = tests.standardizedFileURL.path
        func problems() -> [Diagnostic] {
            session.displayedIssues.filter { $0.severity == .error && ($0.location?.file).map { URL(fileURLWithPath: $0).standardizedFileURL.path } == path }
        }
        // A first check with the app's arguments (a slow build server) may say "No such
        // module"; that error waits for a second check (B7-F15) and is not among the
        // problems meanwhile, so wait for the diagnostics themselves to be right.
        func settled() -> Bool {
            guard let live = language.liveDiagnostics[path] else { return false }
            return !live.contains { $0.message.contains("No such module") } && problems().isEmpty
        }
        let end = Date().addingTimeInterval(240)
        while Date() < end {
            if settled() { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(language.liveDiagnostics[path] != nil)
        #expect(problems().isEmpty, "\(problems().map(\.message))")
        #expect(!(language.liveDiagnostics[path] ?? []).contains { $0.message.contains("No such module") })
    }
}
#endif
