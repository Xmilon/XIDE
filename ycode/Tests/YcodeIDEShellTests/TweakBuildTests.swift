import Foundation
import Testing
import YcodeBuild
import YcodeIDECore
@testable import YcodeIDEShell

struct TweakBuildTests {
    private func make(_ id: String, name: String, language: String = "Swift", in dir: URL) throws -> String {
        let d = try #require(ProjectTemplates.find(id))
        let form = d.makeForm([TemplateOptionID.productName: name, TemplateOptionID.organizationIdentifier: "com.example", TemplateOptionID.language: language])
        return try ProjectGenerator.generate(d, form).write(in: dir).path
    }

    @Test func templatesGiveProjectsThatXIDEBuilds() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tweak-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let swift = try #require(ShellToolchain.locate("swift"))
        let app = try make("ios.iphone-app", name: "My App", in: dir)
        #expect(XtoolBuild.isProject(.package(app)) && !TweakBuild.isProject(app))
        for (name, language) in [("My Tweak", "Swift"), ("Old-Tweak", "Objective-C")] {
            let tweak = try make("ios.iphone-tweak", name: name, language: language, in: dir)
            #expect(TweakBuild.isProject(tweak) && XtoolBuild.isProject(.package(tweak)))
            #expect(TweakBuild.app(in: tweak) == "com.example.MyApp")
            #expect(PackageBuildEngine.run([swift, "package", "--package-path", tweak, "dump-package"]) != nil)
        }
    }

    /// Run must not start with "My Computer", which cannot build iOS code.
    @MainActor @Test func aNewAppStartsWithAnIOSDestination() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try make("ios.iphone-app", name: "My App", in: dir)
        #expect(try WorkspaceShellModel(url: URL(fileURLWithPath: app)).destination == XtoolBuild.anyDevice)
    }

    /// The package around a stand-in library: `swift` is a script here.
    @Test func thePackageIsAWellFormedDeb() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tweak = try make("ios.iphone-tweak", name: "Tiny", in: dir), swift = dir.path + "/swift"
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" >> '\(dir.path)/arguments'\nfor a; do [ \"$a\" = --show-bin-path ] && { echo '\(dir.path)'; exit; }; done\nprintf odd > '\(dir.path)/libTiny.dylib'\n".write(toFile: swift, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift)
        func build() async -> BuildResult? {
            for await e in SwiftPMRun.start(TweakBuild.command(swift: swift, configuration: "debug", options: ["--swift-sdks-path", "/my sdks"]), currentDirectory: tweak).events {
                if case .finished(let r) = e { return r }
            }
            return nil
        }
        #expect(await build()?.status == .succeeded)
        let arguments = try String(contentsOfFile: dir.path + "/arguments", encoding: .utf8)
        #expect(arguments.components(separatedBy: "--product\nTiny\n--swift-sdks-path\n/my sdks\n").count == 3, "the build and the question for its folder")
        let deb = try #require(TweakBuild.builtPackage(in: tweak))
        #expect(deb.lastPathComponent == "com.example.tiny_0.0.1_iphoneos-arm64.deb")
        let data = try Data(contentsOf: deb)
        #expect(data.starts(with: Data("!<arch>\ndebian-binary   0           0     0     100644  4         `\n2.0\ncontrol.tar.gz  ".utf8)))
        // Each member starts at an even offset, after a header of 60 bytes.
        var at = 8, names: [String] = [], last = Data()
        while at < data.count {
            let head = String(decoding: data[at ..< at + 60], as: UTF8.self)
            names.append(head.prefix(16).trimmingCharacters(in: .whitespaces))
            let size = try #require(Int(head.dropFirst(48).prefix(10).trimmingCharacters(in: .whitespaces)))
            last = data[(at + 60) ..< (at + 60 + size)]
            at += 60 + size + size % 2
        }
        #expect(names == ["debian-binary", "control.tar.gz", "data.tar.gz"] && at == data.count)
        let tar = dir.appendingPathComponent("data.tar.gz")
        try last.write(to: tar)
        let list = PackageBuildEngine.run(["/usr/bin/env", "tar", "-tzf", tar.path]) ?? ""
        #expect(list.contains("./var/jb/Library/MobileSubstrate/DynamicLibraries/Tiny.dylib") && list.contains("/Tiny.plist"))
        // A wrong control file is an issue on that file.
        try "Package: Bad Name\nVersion: 1\nArchitecture: iphoneos-arm64\n".write(toFile: tweak + "/control", atomically: true, encoding: .utf8)
        let failed = await build()
        #expect(failed?.status == .failed && failed?.issues.first?.location?.file == tweak + "/control")
    }
}
