import Foundation
import Testing
@testable import YcodeIDECore

/// What the app says about itself (the About window, Help ▸ Report a Bug…,
/// the icon's drawing) on macOS and Linux.
@Suite struct ProductIdentityTests {
    @Test func bugReportCarriesVersionAndPlatformAndNothingPrivate() throws {
        let url = ProductIdentity.bugReportURL()
        #expect(url.absoluteString.hasPrefix("https://github.com/Xmilon/XIDE/issues/new?"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }) == [
            "template": "bug_report.yml", "version": ProductIdentity.version,
            "platform": ProductIdentity.platformOption, "os": ProductIdentity.systemVersion,
        ])
        #expect(!url.absoluteString.contains(NSUserName()))
    }

    /// The query's names and the platform choice are the form's.
    @Test func bugReportMatchesTheForm() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // An rsync of ycode/ alone has no .github folder.
        guard let form = try? String(contentsOf: root.appendingPathComponent(".github/ISSUE_TEMPLATE/bug_report.yml"), encoding: .utf8) else { return }
        for id in ["id: version", "id: platform", "id: os"] { #expect(form.contains(id)) }
        #if arch(arm64) || os(Linux)
        #expect(form.contains(ProductIdentity.platformOption))
        #endif
    }

    @Test func systemVersionNamesNoUser() {
        #expect(!ProductIdentity.systemVersion.isEmpty)
        #expect(!ProductIdentity.systemVersion.contains(NSUserName()))
    }

    @Test func notAffiliatedAndLicenseAreStated() {
        #expect(ProductIdentity.notAffiliated.contains("not affiliated"))
        #expect(ProductIdentity.license == "MIT License")
        #expect(ProductIdentity.fullVersionText.contains(ProductIdentity.version))
    }

    @Test func experimentalNoticeSaysWhatTheSimulatorNeeds() {
        #expect(ExperimentalNotice.simulator.contains("Linux arm64"))
        #expect(ExperimentalNotice.simulator.contains("KVM"))
        #expect(ExperimentalNotice.simulator.contains("obtain yourself"))
    }

    @Test func cloneFolderNames() {
        #expect(GitRepository.cloneFolderName(for: "https://example.com/a/Widget.git") == "Widget")
        #expect(GitRepository.cloneFolderName(for: "https://example.com/a/Widget/") == "Widget")
        #expect(GitRepository.cloneFolderName(for: "git@example.com:a/Widget.git") == "Widget")
        #expect(GitRepository.cloneFolderName(for: "git@example.com:Widget.git") == "Widget")
        #expect(GitRepository.cloneFolderName(for: "/srv/git/Widget.git") == "Widget")
        #expect(GitRepository.cloneFolderName(for: "  ") == "Repository")
    }

    @Test func gitErrorsReadAsMessages() {
        let e: Error = GitRepository.GitError(description: "Cloning into 'x'...\nfatal: repository 'y' does not exist\n")
        #expect(e.localizedDescription == "repository 'y' does not exist")
    }

    @Test func openingWhatIsNotAProjectSaysSo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect {
            _ = try WorkspaceModel(url: dir)
        } throws: { error in
            error.localizedDescription.contains("is not a project, workspace or package")
        }
    }

    /// The data of a version that called its folder "Ycode" moves over once, and nothing is ever replaced.
    @Test func dataMovesOutOfTheOldFolder() throws {
        let files = FileManager.default, support = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: support) }
        func put(_ path: String, _ text: String) throws {
            let url = support.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func themes() -> URL { ProductIdentity.dataFolder("Themes", in: support) }
        #expect(themes().path.hasSuffix("xide/Themes") && !files.fileExists(atPath: themes().path))   // nothing old: nothing is made
        try put("Ycode/Themes/a", "old")
        #expect(try String(contentsOf: themes().appendingPathComponent("a"), encoding: .utf8) == "old")
        #expect(!files.fileExists(atPath: support.path + "/Ycode/Themes"))
        try put("Ycode/Themes/a", "older version again")
        #expect(try String(contentsOf: themes().appendingPathComponent("a"), encoding: .utf8) == "old")
        try put("Ycode/Conversations/b", "kept"); try files.removeItem(at: support.appendingPathComponent("xide")); try put("xide", "a file in the way")
        #expect(ProductIdentity.dataFolder("Conversations", in: support).path.hasSuffix("Ycode/Conversations"))
    }

    /// The views draw the icon from `ProductIconGeometry`; its source is the SVG.
    @Test func iconGeometryMatchesTheSVG() throws {
        typealias G = ProductIconGeometry
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let svg = root.appendingPathComponent("packaging/icon/ycode-icon.svg")
        // An rsync of ycode/ alone has no packaging folder.
        guard let text = try? String(contentsOf: svg, encoding: .utf8) else { return }
        for color in [G.fieldTop, G.fieldBottom, G.chevronColor, G.caretColor] { #expect(text.contains(color)) }
        func n(_ v: Double) -> String { String(Int(v)) }
        #expect(text.contains("stroke-width=\"\(n(G.strokeWidth))\""))
        let c = G.chevron
        #expect(text.contains("M\(n(c[0].0)) \(n(c[0].1))L\(n(c[1].0)) \(n(c[1].1))L\(n(c[2].0)) \(n(c[2].1))"))
        let d = G.caret
        #expect(text.contains("M\(n(d[0].0)) \(n(d[0].1))L\(n(d[1].0)) \(n(d[1].1))L\(n(d[2].0)) \(n(d[2].1))"))
        let a = G.fieldMin, b = G.fieldMax, s = G.cornerStart, k = G.cornerControl
        #expect(text.contains("M\(n(a + s)) \(n(a))H\(n(b - s))C\(n(b - k)) \(n(a)) \(n(b)) \(n(a + k)) \(n(b)) \(n(a + s))V"))
    }
}
