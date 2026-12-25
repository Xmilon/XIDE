import Foundation
import Testing
@testable import YcodeIDECore

/// XIDE's iPhone projects: packages that build without Apple's tools.
@Suite struct PhoneTemplateTests {
    typealias ID = TemplateOptionID

    /// Every kind, with each value of its own option.
    static let kinds: [(id: String, option: [String: String])] = [
        ("ios.iphone-app", [ID.interface: "SwiftUI"]), ("ios.iphone-app", [ID.interface: "UIKit"]),
        ("ios.iphone-game", [ID.gameTechnology: "SpriteKit"]), ("ios.iphone-game", [ID.gameTechnology: "SceneKit"]), ("ios.iphone-game", [ID.gameTechnology: "Metal"]),
        ("ios.iphone-document-app", [:]), ("ios.iphone-ar-app", [:]), ("ios.iphone-app-with-widget", [:]), ("ios.iphone-library", [:]), ("ios.iphone-tweak", [:]),
    ]

    @Test func everyKindIsCovered() {
        let offered = ProjectTemplates.all.filter { $0.section == ProjectTemplates.phone }.map(\.id)
        #expect(Set(offered) == Set(Self.kinds.map(\.id)))
    }

    @Test(arguments: kinds.indices) func isAPackageThatNeedsNoAppleTool(_ index: Int) throws {
        let (id, option) = Self.kinds[index]
        let d = try #require(ProjectTemplates.find(id))
        let form = d.makeForm([ID.productName: "My 2nd App", ID.organizationIdentifier: "com.example"].merging(option) { $1 })
        for (key, value) in option { #expect(form.value(key) == value) }
        let project = try ProjectGenerator.generate(d, form)
        #expect(project.project == nil)
        #expect(!project.paths.contains { p in [".storyboard", ".xib", ".metal", ".xcassets", ".scnassets/"].contains { p.contains($0) } })
        #expect(project.paths.count == Set(project.paths).count)
        #expect(project.entryFile.map { project.contents($0) != nil } == true)

        // What xtool.yml names is there.
        let manifest = try #require(project.contents("Package.swift")), yml = try #require(project.contents("xtool.yml"))
        #expect(yml.hasPrefix("version: 1\nbundleID: com.example.My-2nd-App\n"))
        // The library's demo app has no name of its own.
        if id != "ios.iphone-library", id != "ios.iphone-tweak" { #expect(project.contents("Info.plist")?.contains("<string>My 2nd App</string>") == true) }
        for line in yml.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: CharacterSet(charactersIn: " -")).components(separatedBy: ": ")
            if parts[0] == "product" { #expect(manifest.contains(".library(name: \"\(parts[1])\"")) }
            // Apple refuses other characters in an app's identifier.
            if parts[0] == "bundleID" { #expect(parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) }
            if parts[0] == "infoPath" {
                let info = try #require(project.contents(parts[1]))
                #expect(try PropertyListSerialization.propertyList(from: Data(info.utf8), format: nil) is [String: Any])
            }
        }
        // More than one library: the app has to be named.
        #expect(manifest.components(separatedBy: ".library(").count == 2 || yml.contains("\nproduct: "))
    }
}
