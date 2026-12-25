#if !os(macOS)
import Foundation
import Testing
import YcodeBuild
@testable import YcodeIDECore
@testable import YcodeIDEShell

/// XIDE: everything New Project offers on Linux and Windows can be made,
/// opened and built there.
@MainActor
@Suite(.serialized) struct OfferedTemplatesTests {
    typealias ID = TemplateOptionID

    struct Offer: Sendable {
        var template: ProjectTemplateDescriptor
        var form: TemplateOptionsForm
        /// "iPhone Game, Metal"
        var name: String
        var isPhone: Bool { template.section == ProjectTemplates.phone }
    }

    /// Every offered type with every combination of its options.
    static let offers: [Offer] = ProjectTemplates.buildable.templates.flatMap { d -> [Offer] in
        var choices: [[String: String]] = [[:]]
        for f in d.makeForm([:]).visibleFields where f.id != ID.team {
            let values = f.kind == .checkbox ? ["true", "false"] : f.values
            if !values.isEmpty { choices = choices.flatMap { c in values.map { c.merging([f.id: $0]) { $1 } } } }
        }
        return choices.compactMap { c -> Offer? in
            let form = d.makeForm(c.merging([ID.productName: "My 2nd App", ID.organizationIdentifier: "com.example"]) { $1 })
            guard c.allSatisfy({ form.value($0) == $1 }) else { return nil }   // values that exclude each other
            return Offer(template: d, form: form, name: ([d.title] + c.sorted { $0.key < $1.key }.map(\.value)).joined(separator: ", "))
        }
    }

    @Test func everyTypeOpensReadyToBuild() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("offered-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Set(Self.offers.map(\.template.id)) == Set(ProjectTemplates.buildable.templates.map(\.id)))
        for (i, o) in Self.offers.enumerated() {
            let location = dir.appendingPathComponent("\(i)")
            let created = try NewProjectCreator.create(o.template, o.form, save: NewProjectSaveOptions(location: location, createGitRepository: false))
            let folder = created.openURL.path, name = Comment(rawValue: o.name)
            let files = try FileManager.default.subpathsOfDirectory(atPath: folder)
            #expect(files.contains("Package.swift") && files.contains("xtool.yml") == o.isPhone, name)
            #expect(!files.contains { ["xcodeproj", "storyboard", "xib", "metal", "xcassets"].contains(($0 as NSString).pathExtension) }, name)
            if let entry = created.entryFile { #expect(FileManager.default.fileExists(atPath: entry.path), name) }
            // An iPhone project never starts at My Computer.
            let w = try WorkspaceShellModel(url: created.openURL, engine: PackageBuildEngine())
            #expect(w.destination == (o.isPhone ? XtoolBuild.anyDevice : ShellBuildSetup.hostDestination), name)
        }
    }

    /// packaging/xide/templates-check: builds every type for real, as the
    /// Build button does, in the folder XIDE_TEMPLATES_CHECK.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XIDE_TEMPLATES_CHECK"] != nil)) func everyTypeBuilds() async throws {
        let environment = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: try #require(environment["XIDE_TEMPLATES_CHECK"])), only = environment["XIDE_TEMPLATES_ONLY"] ?? ""
        for (i, o) in Self.offers.enumerated() where only.isEmpty || o.name.contains(only) {
            let start = Date()
            let created = try NewProjectCreator.create(o.template, o.form, save: NewProjectSaveOptions(location: dir.appendingPathComponent("\(i)"), createGitRepository: false))
            let folder = created.openURL.path, model = try WorkspaceModel(url: created.openURL), engine = ShellBuildSetup.engine()
            let request = model.buildRequest(scheme: model.schemeNames.first, destination: o.isPhone ? XtoolBuild.anyDevice : ShellBuildSetup.hostDestination, action: .build)
            var log: [String] = []
            var made = "no error", isBuilt = false
            for await event in engine.start(request).events {
                switch event {
                case .output(let line): log.append(line)
                case .issue(let d): log.append(d.message)
                case .finished(let result): isBuilt = result.status == .succeeded
                default: break
                }
            }
            if o.isPhone {
                let product = o.template.id == "ios.iphone-tweak" ? TweakBuild.builtPackage(in: folder) : XtoolBuild.builtApp(in: folder)
                made = product?.lastPathComponent ?? "no app"
                isBuilt = isBuilt && product != nil
            } else if o.template.id == "computer.command-line-tool" {
                let said = engine.executablePath(for: request).flatMap { PackageBuildEngine.run([$0]) } ?? ""
                made = said.isEmpty ? "does not run" : said.trimmingCharacters(in: .whitespacesAndNewlines)
                isBuilt = isBuilt && said.contains("Hello from")
            }
            print("templates-check: \(isBuilt ? "built    " : "NOT BUILT") \(o.name) (\(made), \(Int(Date().timeIntervalSince(start))) s)")
            #expect(isBuilt, Comment(rawValue: o.name + "\n" + log.suffix(40).joined(separator: "\n")))
        }
    }
}
#endif
