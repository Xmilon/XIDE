import Foundation
import Testing
@testable import YcodeIDECore
import YcodeProject
import YcodeWorkspace

/// A project shaped like the beta 7 recheck's sample: a macOS app "Parity",
/// its unit tests "ParityTests" (no `TestTargetID`), a framework
/// "ParityKit" and an iOS app "ParityPhone"; one scheme file, the shared
/// `Parity.xcscheme` (builds the app, tests the unit tests), and the user's
/// `xcschememanagement.plist` naming the three schemes with the shared key
/// and an `orderHint` each (`orders`, by scheme).
enum ParitySample {
    static func make(in dir: URL, user: String = NSUserName(),
                     orders: [String: Int] = ["Parity": 0, "ParityKit": 1, "ParityPhone": 2]) throws -> URL {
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
        let plist = SchemeManagementFile.url(container: url, user: user)
        for (name, order) in orders { try SchemeManagementFile.write(plist, name: name, shared: true, order: order) }
        return url
    }

    static func folder(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-f15-scheme-\(tag)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Every scheme file under the project bundle (relative paths).
    static func schemeFiles(_ url: URL) -> [String] {
        let files = FileManager.default.enumerator(atPath: url.path)?.compactMap { ($0 as? String)?.replacingOccurrences(of: "\\", with: "/") } ?? []   // Windows lists with backslashes
        return files.filter { $0.hasSuffix(".xcscheme") }.sorted()
    }
}

/// The second scheme fix round (B7-F15-SCHEME item 1, the model both IDEs
/// draw): automatic schemes for targets without one, their order, Shared,
/// and writing only the scheme the user changed.
@MainActor
@Suite struct SchemesF15Tests {
    @Test func everyBuildableTargetWithoutASchemeGetsOneInOrderHintOrder() throws {
        let dir = try ParitySample.folder("list")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ParitySample.make(in: dir)
        let ws = try WorkspaceModel(url: url)
        // Only Parity.xcscheme exists; the test-only target is part of
        // Parity's scheme, not a scheme of its own.
        #expect(ParitySample.schemeFiles(url) == ["xcshareddata/xcschemes/Parity.xcscheme"])
        #expect(ws.schemeNames == ["Parity", "ParityKit", "ParityPhone"])
        let m = ManageSchemesModel(model: ws)
        #expect(m.rows.map(\.name) == ["Parity", "ParityKit", "ParityPhone"])
        #expect(m.rows.allSatisfy { $0.isShared && $0.isShown && $0.container == "Parity.xcodeproj" })
        #expect(m.rows.map(\.isAutocreated) == [false, true, true])
        // Listing them wrote nothing.
        #expect(ParitySample.schemeFiles(url) == ["xcshareddata/xcschemes/Parity.xcscheme"])
    }

    @Test func orderHintsComeBeforeNames() throws {
        let dir = try ParitySample.folder("order")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ParitySample.make(in: dir, orders: ["ParityPhone": 0, "Parity": 1, "ParityKit": 2])
        let ws = try WorkspaceModel(url: url)
        #expect(ws.schemeNames == ["ParityPhone", "Parity", "ParityKit"])
        #expect(ManageSchemesModel(model: ws).rows.map(\.name) == ["ParityPhone", "Parity", "ParityKit"])
    }

    @Test func anAutocreatedSchemeIsBuiltFromItsTargetsDefaults() throws {
        let dir = try ParitySample.folder("defaults")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ParitySample.make(in: dir)
        let ws = try WorkspaceModel(url: url)
        let kit = try #require(ws.schemeForEditing(named: "ParityKit"))
        #expect(kit.isShared && kit.url?.path.hasSuffix("Parity.xcodeproj/xcshareddata/xcschemes/ParityKit.xcscheme") == true)
        #expect(kit.buildEntries.map(\.reference.blueprintName) == ["ParityKit"])
        #expect(kit.launchTarget == nil)
        let phone = try #require(ws.schemeForEditing(named: "ParityPhone"))
        #expect(phone.launchTarget?.blueprintName == "ParityPhone")
        #expect(phone.configuration(for: "LaunchAction") == "Debug" && phone.configuration(for: "ArchiveAction") == "Release")
    }

    @Test func editingOneAutocreatedSchemeWritesOnlyThatOneSharedAndKeepsTheOthersListed() throws {
        let dir = try ParitySample.folder("edit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ParitySample.make(in: dir)
        let parity = try Data(contentsOf: url.appendingPathComponent("xcshareddata/xcschemes/Parity.xcscheme"))
        let ws = try WorkspaceModel(url: url)
        var kit = try #require(ws.schemeForEditing(named: "ParityKit"))
        kit.setArguments([Scheme.Argument("-verbose", enabled: true)], of: "LaunchAction")
        #expect(try kit.save())
        #expect(ParitySample.schemeFiles(url) == ["xcshareddata/xcschemes/Parity.xcscheme", "xcshareddata/xcschemes/ParityKit.xcscheme"])
        #expect(try Data(contentsOf: url.appendingPathComponent("xcshareddata/xcschemes/Parity.xcscheme")) == parity)
        let again = try WorkspaceModel(url: url)
        #expect(again.schemeNames == ["Parity", "ParityKit", "ParityPhone"])
        #expect(ManageSchemesModel(model: again).rows.map(\.isAutocreated) == [false, false, true])
    }

    @Test func showAndAutocreateOffWriteNoSchemeAndHideFromTheMenu() throws {
        let dir = try ParitySample.folder("show")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ParitySample.make(in: dir)
        let ws = try WorkspaceModel(url: url)
        let m = ManageSchemesModel(model: ws)
        try m.setShown(false, name: "ParityPhone")
        #expect(ParitySample.schemeFiles(url) == ["xcshareddata/xcschemes/Parity.xcscheme"])
        #expect(ws.visibleSchemeNames() == ["Parity", "ParityKit"])
        // Autocreate schemes: on by default, kept per workspace.
        #expect(m.autocreates)
        try m.setAutocreates(false)
        #expect(try WorkspaceModel(url: url).schemeNames == ["Parity"])
        #expect(ManageSchemesModel(model: try WorkspaceModel(url: url)).autocreates == false)
        #expect(ParitySample.schemeFiles(url) == ["xcshareddata/xcschemes/Parity.xcscheme"])
        // Autocreate Schemes Now writes them, shared.
        #expect(ManageSchemesModel(model: try WorkspaceModel(url: url)).autocreateNow().sorted() == ["ParityKit", "ParityPhone"])
        #expect(ParitySample.schemeFiles(url).count == 3 && ParitySample.schemeFiles(url).allSatisfy { $0.hasPrefix("xcshareddata/") })
    }

    @Test func addingATargetToAnotherSchemesBuildKeepsItsOwnScheme() throws {
        let dir = try ParitySample.folder("build-in")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ParitySample.make(in: dir)
        var ws = try WorkspaceModel(url: url)
        #expect(try ws.setSchemeBuilds("Parity", target: "ParityKit", project: url.path, builds: true))
        ws = try WorkspaceModel(url: url)
        #expect(ws.schemeNames == ["Parity", "ParityKit", "ParityPhone"])
        #expect(ParitySample.schemeFiles(url) == ["xcshareddata/xcschemes/Parity.xcscheme"])
    }

    @Test func aProjectWithoutSchemeFilesGetsOneSchemePerTargetHostedTestsJoinTheirApp() throws {
        let dir = try ParitySample.folder("none")
        defer { try? FileManager.default.removeItem(at: dir) }
        var made: String?
        let status = NewProjectCLI.run(["--template", "macos.app", "--name", "Solo", "--org", "org.ycode.tests",
                                        "--option", "testingSystem=XCTest", dir.path], out: { made = $0 }, err: { _ in })
        let url = URL(fileURLWithPath: try #require(status == 0 ? made : nil))
        let ws = try WorkspaceModel(url: url)
        #expect(ws.schemeNames == ["Solo"])
        let s = try #require(ws.schemeForEditing(named: "Solo"))
        #expect(s.testables.map(\.reference.blueprintName) == ["SoloTests", "SoloUITests"])
    }
}
