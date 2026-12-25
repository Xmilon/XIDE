import Foundation
import Testing
@testable import YcodeBuild

/// B7-SIGNBUILD: signing as a build step on swift-build. `CodesignHook`
/// points swift-build's `CODESIGN` at a wrapper running `ycode codesign`,
/// and the message reader turns swift-build's CodeSign tasks into the build
/// log's Sign rows in xcodebuild's form (signing.md §10.2, §10.3).
@Suite struct SignBuildStepTests {
    func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-signhook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A stand-in `ycode` (any executable file).
    func fakeYcode(in dir: URL) throws -> String {
        let p = dir.appendingPathComponent("ycode")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: p)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p.path)
        return p.path
    }

    @Test func choiceDefaultsByPlatformAndFollowsTheSetting() {
        #if os(macOS)
        #expect(CodesignHook.choice(settings: [], environment: [:]) == .codesign)
        #else
        #expect(CodesignHook.choice(settings: [], environment: [:]) == .ycode)
        #endif
        #expect(CodesignHook.choice(settings: [("YCODE_CODE_SIGNER", "ycode")], environment: [:]) == .ycode)
        #expect(CodesignHook.choice(settings: [("YCODE_CODE_SIGNER", "ycode"), ("YCODE_CODE_SIGNER", "codesign")], environment: [:]) == .codesign)
        #expect(CodesignHook.choice(settings: [], environment: ["YCODE_CODE_SIGNER": "YCODE"]) == .ycode)
    }

    #if !os(Windows)   // the wrappers are shell scripts for swift-build, which Windows does not have
    @Test func wrapperRunsYcodeCodesignAndCarriesTheStore() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ycode = try fakeYcode(in: dir)
        let env = ["YCODE_ASSETS_TOOL": ycode, "YCODE_SIGNING_STORE": "/tmp/it's here", "YCODE_SIGNING_STORE_KEY": "file", "HOME": "/h"]
        let out = CodesignHook.overrides(settings: [("YCODE_CODE_SIGNER", "ycode")], directory: dir.appendingPathComponent("w"), environment: env)
        #expect(out.map(\.0) == ["CODESIGN"])
        let wrapper = try #require(out.first?.1)
        let text = try String(contentsOfFile: wrapper, encoding: .utf8)
        #expect(text.hasPrefix("#!/bin/sh\n"))
        #expect(text.contains("YCODE_SIGNING_STORE='/tmp/it'\\''s here'; export YCODE_SIGNING_STORE"))
        #expect(text.contains("YCODE_SIGNING_STORE_KEY='file'; export YCODE_SIGNING_STORE_KEY"))
        #expect(!text.contains("HOME"))
        #expect(text.hasSuffix("exec '\(ycode)' codesign \"$@\"\n"))
        #expect(FileManager.default.isExecutableFile(atPath: wrapper))
    }
    #endif

    #if !os(Windows)   // the wrappers are shell scripts for swift-build, which Windows does not have
    @Test func leftAloneWhenNotAllowedSetOrNotChosen() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["YCODE_ASSETS_TOOL": try fakeYcode(in: dir)]
        let w = dir.appendingPathComponent("w")
        #expect(CodesignHook.overrides(settings: [("YCODE_CODE_SIGNER", "codesign")], directory: w, environment: env).isEmpty)
        #expect(CodesignHook.overrides(settings: [("YCODE_CODE_SIGNER", "ycode"), ("CODE_SIGNING_ALLOWED", "NO")], directory: w, environment: env).isEmpty)
        #expect(CodesignHook.overrides(settings: [("YCODE_CODE_SIGNER", "ycode"), ("CODESIGN", "/x/cs")], directory: w, environment: env).isEmpty)
        // A later YES wins over an earlier NO, as on the command line.
        #expect(!CodesignHook.overrides(settings: [("YCODE_CODE_SIGNER", "ycode"), ("CODE_SIGNING_ALLOWED", "NO"), ("CODE_SIGNING_ALLOWED", "YES")],
                                        directory: w, environment: env).isEmpty)
        // No ycode to run: nothing (swift-build keeps its own codesign).
        #expect(CodesignHook.overrides(settings: [("YCODE_CODE_SIGNER", "ycode")], directory: w,
                                       environment: ["YCODE_ASSETS_TOOL": dir.appendingPathComponent("missing").path]).isEmpty)
    }
    #endif

    @Test func codeSignTasksBecomeSignRows() {
        var r = SwiftBuildMessageReader()
        let lines = [
            #"{"kind":"targetStarted","id":3,"name":"SignDemo","projectName":"SignDemo","guid":"g"}"#,
            #"{"kind":"taskStarted","id":9,"targetID":3,"ruleInfo":"CodeSign /dd/Build/Products/Debug-iphonesimulator/Sign Demo.app","#
                + #""executionDescription":"Sign Sign Demo.app","commandLineDisplayString":"/w/codesign --force --sign - --timestamp=none /dd/Sign\\ Demo.app"}"#,
            #"{"kind":"taskStarted","id":10,"targetID":3,"ruleInfo":"Ld /dd/x","executionDescription":"Link SignDemo"}"#,
        ]
        let out = lines.flatMap { r.feed($0) }.compactMap { e -> String? in if case .output(let s) = e { return s }; return nil }
        #expect(out == [
            "CodeSign /dd/Build/Products/Debug-iphonesimulator/Sign\\ Demo.app (in target 'SignDemo' from project 'SignDemo')",
            "    /w/codesign --force --sign - --timestamp=none /dd/Sign\\ Demo.app",
            "",
        ])
    }

    // MARK: Signing after the build (no /usr/bin/derq)

    func request(_ settings: [(String, String)] = [], destination: String? = "generic/platform=iOS Simulator",
                 action: BuildRequest.Action = .build, container: String = "/p/App.xcodeproj") -> BuildRequest {
        var r = BuildRequest(container: .init(path: container), action: action)
        r.destination = destination
        r.settings = settings
        return r
    }

    @Test func signsAfterTheBuildWhereSwiftBuildCannot() {
        #expect(PostBuildSigning.applies(request(), environment: [:], derqExists: false))
        #expect(!PostBuildSigning.applies(request(), environment: [:], derqExists: true))
        #expect(PostBuildSigning.applies(request(), environment: ["YCODE_SIGN_AFTER_BUILD": "YES"], derqExists: true))
        #expect(!PostBuildSigning.applies(request([("YCODE_SIGN_AFTER_BUILD", "NO")]), environment: [:], derqExists: false))
        #expect(!PostBuildSigning.applies(request([("CODE_SIGNING_ALLOWED", "NO")]), environment: [:], derqExists: false))
        #expect(PostBuildSigning.applies(request([("CODE_SIGNING_ALLOWED", "NO"), ("CODE_SIGNING_ALLOWED", "YES")]), environment: [:], derqExists: false))
        #expect(!PostBuildSigning.applies(request([("CODESIGN", "/x")]), environment: [:], derqExists: false))
        #expect(!PostBuildSigning.applies(request(action: .clean), environment: [:], derqExists: false))
        #expect(!PostBuildSigning.applies(request(container: "/p/Pkg"), environment: [:], derqExists: false))
    }

    @Test func sdkFromTheSettingOrTheDestination() {
        #expect(PostBuildSigning.sdk(request()) == "iphonesimulator")
        #expect(PostBuildSigning.sdk(request(destination: "platform=iOS Simulator,name=Ycode Simulator")) == "iphonesimulator")
        #expect(PostBuildSigning.sdk(request(destination: "generic/platform=iOS")) == "iphoneos")
        #expect(PostBuildSigning.sdk(request(destination: "generic/platform=visionOS Simulator")) == "xrsimulator")
        #expect(PostBuildSigning.sdk(request([("SDKROOT", "watchsimulator")], destination: nil)) == "watchsimulator")
        #expect(PostBuildSigning.sdk(request(destination: nil)) == nil)
        #expect(PostBuildSigning.macro(for: "Sign Demo-2") == "YCODE_SIMULATED_ENTITLEMENTS_Sign_Demo_2")
    }

    /// The Hello fixture as an iOS app with an entitlements file.
    func iosProject(in dir: URL) throws -> URL {
        let ycode = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let src = ycode.appendingPathComponent("Tests/YcodeProjectTests/Fixtures/Hello.xcodeproj/project.pbxproj")
        let text = try String(contentsOf: src, encoding: .utf8)
            .replacingOccurrences(of: "SDKROOT = macosx;", with: "SDKROOT = iphoneos;")
            .replacingOccurrences(of: "CODE_SIGN_STYLE = Automatic;",
                                  with: "CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = YCODETEST1; CODE_SIGN_ENTITLEMENTS = Hello.entitlements;")
        let proj = dir.appendingPathComponent("Hello.xcodeproj")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        try text.write(to: proj.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
        let ent: [String: Any] = ["keychain-access-groups": ["$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)"]]
        try PropertyListSerialization.data(fromPropertyList: ent, format: .xml, options: 0).write(to: dir.appendingPathComponent("Hello.entitlements"))
        return proj
    }

    @Test func simulatorEntitlementsAreLinkedThroughTheSection() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let proj = try iosProject(in: dir)
        let r = request(container: proj.path)
        let targets = PostBuildSigning.targets(r, projects: [proj], sdk: "iphonesimulator")
        let app = try #require(targets.first { $0.productType == "com.apple.product-type.application" })
        #expect(app.settings["DEVELOPMENT_TEAM"] == "YCODETEST1" && app.settings["SDK_NAME"] == "iphonesimulator")
        #expect(app.productFileName?.hasSuffix(".app") == true)
        #expect(app.settings["CODE_SIGN_IDENTITY"] == "-")
        #expect(PostBuildSigning.targets(r, projects: [proj], sdk: "iphoneos").first { $0.name == app.name }?.settings["CODE_SIGN_IDENTITY"] == "Apple Development")
        let derived = dir.appendingPathComponent("dd")
        let out = PostBuildSigning.overrides(r, projects: [proj], derived: derived)
        #expect(out.first! == ("CODE_SIGNING_ALLOWED", "NO"))
        #expect(out.last! == ("LD_ENTITLEMENTS_SECTION", "$(YCODE_SIMULATED_ENTITLEMENTS_$(TARGET_NAME:c99extidentifier))"))
        let file = try #require(out.first { $0.0 == PostBuildSigning.macro(for: app.name) }?.1)
        let plist = try #require(PropertyListSerialization.propertyList(from: try Data(contentsOf: URL(fileURLWithPath: file)), format: nil) as? [String: Any])
        let groups = plist["keychain-access-groups"] as? [String]
        #expect(groups?.first?.hasPrefix("YCODETEST1.") == true && groups?.first?.contains("$(") == false)
        // A device build links nothing; it is signed after the build.
        #expect(PostBuildSigning.overrides(request(destination: "generic/platform=iOS", container: proj.path), projects: [proj], derived: derived)
            .map(\.0) == ["CODE_SIGNING_ALLOWED"])
    }
}
