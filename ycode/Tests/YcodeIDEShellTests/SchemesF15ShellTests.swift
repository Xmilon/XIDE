import Foundation
import Testing
@testable import YcodeIDECore
@testable import YcodeIDEShell
import YcodeProject
import YcodeWorkspace

/// The second scheme fix round (B7-F15-SCHEME, 1–5) on the Linux IDE's
/// shell models, as `B7F15SchemeUITests` checks them on macOS.
@MainActor
@Suite(.serialized) struct SchemesF15ShellTests {
    /// As `B7F15SchemeUITests.project`: the recheck sample's shape (Parity,
    /// ParityTests without `TestTargetID`, ParityKit, ParityPhone; only the
    /// shared `Parity.xcscheme`; order hints 0, 1, 2).
    func project() throws -> (URL, URL, WorkspaceShellModel) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-f15-scheme-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var made: String?
        let status = NewProjectCLI.run(["--template", "macos.app", "--name", "Parity", "--org", "org.ycode.tests",
                                        "--option", "testingSystem=XCTest", dir.path], out: { made = $0 }, err: { _ in })
        let url = URL(fileURLWithPath: try #require(status == 0 ? made : nil))
        var proj = try PBXProj(contentsOf: url)
        // The sample has no UI tests target.
        if let ui = proj.targets.first(where: { $0.string("name") == "ParityUITests" }) { proj.removeTarget(ui.id) }
        proj.addTarget(.init(name: "ParityKit", productType: "com.apple.product-type.framework", productPath: "ParityKit.framework",
                             productFileType: "wrapper.framework", settings: [("SDKROOT", "macosx")], phases: ["PBXSourcesBuildPhase"]))
        proj.addTarget(.init(name: "ParityPhone", productType: "com.apple.product-type.application", productPath: "ParityPhone.app",
                             productFileType: "wrapper.application", settings: [("SDKROOT", "iphoneos")], phases: ["PBXSourcesBuildPhase"]))
        let text = proj.serialized(projectName: "Parity")
            .replacingOccurrences(of: #"TestTargetID = [0-9A-F]{24};"#, with: "", options: .regularExpression)
        try text.write(to: url.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
        let p = try PBXProj(contentsOf: url)
        let app = try #require(p.targets.first { $0.string("name") == "Parity" })
        let tests = try #require(p.targets.first { $0.string("name") == "ParityTests" })
        let c = url.lastPathComponent
        var s = Scheme.autocreated(for: SchemeAutocreation.reference(app, in: p, containerName: c), isTestBundle: false, isRunnable: true,
                                   hostedTests: [SchemeAutocreation.reference(tests, in: p, containerName: c)], autocreateTestPlan: false)
        s.name = "Parity"
        s.isShared = true
        s.url = Scheme.fileURL(container: url, name: "Parity", shared: true)
        try s.save()
        let plist = SchemeManagementFile.url(container: url)
        for (i, n) in ["Parity", "ParityKit", "ParityPhone"].enumerated() { try SchemeManagementFile.write(plist, name: n, shared: true, order: i) }
        return (dir, url, try WorkspaceShellModel(url: url, engine: ScriptedEngine(lines: [], issues: [])))
    }

    func schemeFiles(_ url: URL) -> [String] {
        let files = FileManager.default.enumerator(atPath: url.path)?.compactMap { ($0 as? String)?.replacingOccurrences(of: "\\", with: "/") } ?? []   // Windows lists with backslashes
        return files.filter { $0.hasSuffix(".xcscheme") }.sorted()
    }

    // MARK: 1

    @Test func automaticSchemesAreListedSharedInOrderAndWrittenOnlyWhenEdited() throws {
        let (dir, proj, m) = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(m.schemes == ["Parity", "ParityKit", "ParityPhone"])
        let manage = try #require(m.showManageSchemes())
        #expect(manage.rows.map(\.name) == ["Parity", "ParityKit", "ParityPhone"])
        #expect(manage.rows.allSatisfy(\.isShared) && manage.autocreates)
        m.closeManageSchemes()
        #expect(schemeFiles(proj) == ["xcshareddata/xcschemes/Parity.xcscheme"])
        let parity = try Data(contentsOf: proj.appendingPathComponent("xcshareddata/xcschemes/Parity.xcscheme"))
        let e = try #require(m.showSchemeEditor(named: "ParityKit", action: 1, tab: 1))
        #expect(e.scheme.isShared)
        e.addListRow("arguments")
        e.updateListEdit("-verbose")
        e.close()
        #expect(schemeFiles(proj) == ["xcshareddata/xcschemes/Parity.xcscheme", "xcshareddata/xcschemes/ParityKit.xcscheme"])
        #expect(try Data(contentsOf: proj.appendingPathComponent("xcshareddata/xcschemes/Parity.xcscheme")) == parity)
        #expect(m.schemes == ["Parity", "ParityKit", "ParityPhone"])
    }

    @Test func autocreateOffDropsTheAutomaticSchemesFromTheMenu() throws {
        let (dir, proj, m) = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manage = try #require(m.showManageSchemes())
        try manage.setAutocreates(false)
        manage.reload()
        #expect(manage.rows.map(\.name) == ["Parity"])
        m.closeManageSchemes()
        #expect(m.schemes == ["Parity"])
        let again = try WorkspaceShellModel(url: proj, engine: ScriptedEngine(lines: [], issues: []))
        #expect(again.schemes == ["Parity"] && again.showManageSchemes()?.autocreates == false)
    }

    // MARK: 2

    @Test func addingAnArgumentToTheSharedSchemeWritesItBackShared() throws {
        let (dir, proj, m) = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = try #require(m.showSchemeEditor(named: "Parity", action: 1, tab: 1))
        #expect(e.scheme.isShared)
        e.addListRow("arguments")
        e.updateListEdit("-verbose")
        e.close()
        #expect(try String(contentsOf: Scheme.fileURL(container: proj, name: "Parity", shared: true), encoding: .utf8).contains("argument = \"-verbose\""))
        #expect(!schemeFiles(proj).contains { $0.hasPrefix("xcuserdata/") })
        let again = try #require(m.showSchemeEditor(named: "Parity"))
        #expect(again.scheme.isShared && again.scheme.launchArguments.map(\.value) == ["-verbose"])
    }

    // MARK: 3

    @Test func plusThenEscapeLeavesNoEmptyArgument() throws {
        let (dir, proj, m) = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = Scheme.fileURL(container: proj, name: "Parity", shared: true)
        let bytes = try Data(contentsOf: file)
        let e = try #require(m.showSchemeEditor(named: "Parity", action: 1, tab: 1))
        for list in ["arguments", "environment"] {
            e.addListRow(list)
            #expect(e.listRows(list).count == 1)
            e.escapePressed()
            #expect(e.listRows(list).isEmpty && e.listEdit == nil && e.listSelection[list] == nil)
        }
        e.addListRow("arguments")
        e.updateListEdit("-x")
        e.escapePressed()
        #expect(e.listRows("arguments").isEmpty)
        e.close()
        #expect(try Data(contentsOf: file) == bytes)
    }

    // MARK: 4

    @Test func plusAndMinusHaveAccessibilityLabels() {
        #expect(SchemeEditorSpec.listButtonLabels("arguments") == ("Add argument", "Remove argument"))
        #expect(SchemeEditorSpec.listButtonLabels("environment") == ("Add environment variable", "Remove environment variable"))
    }

    // MARK: 5

    @Test func testInfosTitleColumnTakesTheSlack() throws {
        #expect(SchemeEditorSpec.flexibleColumn(SchemeEditorSpec.testColumns) == 1)
        #expect(SchemeEditorSpec.flexibleColumn(SchemeEditorSpec.buildColumns) == 0)
        #expect(SchemeEditorSpec.flexibleColumn(["Test Plans", "Default"]) == 0)
        let (dir, _, m) = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = try #require(m.showSchemeEditor(named: "Parity", action: 2, tab: 0))
        guard case .table(let t)? = e.rows.first(where: { $0.id == "TestAction.testables" })?.control else {
            Issue.record("no Test table")
            return
        }
        #expect(t.columns == ["Included", "Test Preview"])
        guard case .textWithMenu(let title, let subtitle?, let menu, _, _)? = t.rows.first?.cells.last else {
            Issue.record("no test target row with its Options")
            return
        }
        #expect(title == "ParityTests" && !subtitle.isEmpty && menu == SchemeEditorSpec.testOptionsButton)
    }
}
