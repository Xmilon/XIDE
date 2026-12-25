import Foundation
import Testing
import YcodeCodeSigner
import YcodeProject
import YcodeSigning
@testable import YcodeIDECore

/// B7-SIGNBUILD: the Signing section's boxes from the real resolver, and
/// Settings ▸ Accounts' identities and profiles (shared by both IDEs).
/// Identities are self-signed and made in the test; nothing reads the
/// user's keychain, identity store or profiles.
@Suite struct SigningStatusTests {
    static let team = "YCODETEST1"

    func model(team: String? = Self.team) throws -> ProjectEditorModel {
        let extra = (team.map { "DEVELOPMENT_TEAM = \($0); " } ?? "") + "PRODUCT_BUNDLE_IDENTIFIER = org.ycode.samples.App;"
        let text = ProjectEditorReferenceTests.pbxproj
            .replacingOccurrences(of: "SDKROOT = iphoneos;", with: "SDKROOT = iphoneos; \(extra)")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-signstatus-\(UUID().uuidString)")
        let proj = dir.appendingPathComponent("App.xcodeproj")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        return ProjectEditorModel(proj: try PBXProj(parsing: text), xcodeprojURL: proj)
    }

    /// A self-signed "Apple Development" identity and a profile that names it.
    func identityAndProfile() throws -> (SigningIdentity, ProvisioningProfile) {
        let (cert, _) = try SelfSignedCertificate.make(commonName: "Apple Development: Ycode Test (\(Self.team))", organizationalUnit: Self.team)
        let plist: [String: Any] = [
            "UUID": "11111111-2222-3333-4444-555555555555", "Name": "Ycode Test Development", "TeamIdentifier": [Self.team],
            "ApplicationIdentifierPrefix": [Self.team], "Platform": ["iOS"], "ExpirationDate": Date().addingTimeInterval(86400),
            "CreationDate": Date(), "ProvisionedDevices": ["00008000-0000000000000000"], "DeveloperCertificates": [Data(cert.der)],
            "Entitlements": ["application-identifier": "\(Self.team).org.ycode.samples.*", "get-task-allow": true,
                             "com.apple.developer.team-identifier": Self.team],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        return (cert.signingIdentity, try ProvisioningProfile(propertyList: data, path: "/dev/null"))
    }

    @Test func withoutAnIdentityTheStatusIsTheResolversError() throws {
        let m = try model()
        let env = SigningEnvironment(identities: { [] }, profiles: { [] })
        let box = try #require(m.signingBoxes(target: "App", configuration: "Debug", environment: env).first)
        #expect(box.statusIsError)
        #expect(box.status.count == 1)
        #expect(box.status[0].hasPrefix("No signing certificate \"Apple Development\" found"))
        #expect(box.provisioningProfile == "None")
    }

    @Test func aMatchingIdentityAndProfileResolve() throws {
        let m = try model()
        let (id, profile) = try identityAndProfile()
        let env = SigningEnvironment(identities: { [id] }, profiles: { [profile] })
        let box = try #require(m.signingBoxes(target: "App", configuration: "Debug", environment: env).first)
        #expect(!box.statusIsError)
        #expect(box.status.isEmpty)
        #expect(box.certificate == "Apple Development: Ycode Test (\(Self.team))")
        #expect(box.provisioningProfile == ProjectEditorModel.managedProfileTitle)
    }

    @Test func anIdentityWithoutAProfileSaysSo() throws {
        let m = try model()
        let (id, _) = try identityAndProfile()
        let env = SigningEnvironment(identities: { [id] }, profiles: { [] })
        let box = try #require(m.signingBoxes(target: "App", configuration: "Debug", environment: env).first)
        #expect(box.statusIsError)
        #expect(box.status.first?.isEmpty == false)
    }

    @Test func withoutATeamTheWarningStays() throws {
        let m = try model(team: nil)
        let env = SigningEnvironment(identities: { [] }, profiles: { [] })
        let box = try #require(m.signingBoxes(target: "App", configuration: "Debug", environment: env).first)
        #expect(!box.statusIsError)
        #expect(box.status.first == "Signing for \u{201C}App\u{201D} requires a development team.")
    }

    @Test func theSourceIsEmptyInTestsAndTakesAnOverride() throws {
        let source = SigningStatusSource()
        #expect(source.environment.identities().isEmpty)
        let (id, profile) = try identityAndProfile()
        source.override = SigningEnvironment(identities: { [id] }, profiles: { [profile] })
        #expect(source.environment.identities().map(\.hash) == [id.hash])
        source.override = nil
        #expect(source.environment.identities().isEmpty)
    }
}

@Suite struct SigningIdentitiesPageTests {
    static var openssl: String? {
        ["/usr/bin/openssl", "/opt/homebrew/bin/openssl", "/usr/local/bin/openssl"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-identities-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func run(_ executable: String, _ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// A self-signed `.p12` made with openssl (a test identity, never a real one).
    func p12(in dir: URL, password: String) -> URL? {
        guard let openssl = Self.openssl else { return nil }
        let key = dir.appendingPathComponent("key.pem").path, cert = dir.appendingPathComponent("cert.pem").path
        guard Self.run(openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "1",
                                 "-subj", "/CN=Apple Development: Ycode Test (YCODETEST1)/OU=YCODETEST1"]) == 0 else { return nil }
        let out = dir.appendingPathComponent("identity.p12")
        let args = ["pkcs12", "-export", "-inkey", key, "-in", cert, "-out", out.path, "-passout", "pass:" + password]
        guard Self.run(openssl, args) == 0 || Self.run(openssl, args + ["-legacy"]) == 0 else { return nil }
        return out
    }

    @Test func importAskingThePasswordThenRemove() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let file = p12(in: dir, password: "test-pass") else { return }
        let store = YcodeIdentityStore(directory: dir.appendingPathComponent("store"), keyProvider: .memory())
        var sheet = SigningIdentitiesSheet(library: StoreIdentityLibrary(store: store))
        #expect(sheet.rows.isEmpty)
        sheet.choose(file)
        #expect(sheet.pendingFile == file)
        sheet.password = "wrong"
        let imported1 = sheet.importPending()
        #expect(!imported1)
        #expect(sheet.problem == "The password for \u{201C}identity.p12\u{201D} is not correct.")
        #expect(sheet.password.isEmpty)
        #expect(sheet.pendingFile == file)
        sheet.password = "test-pass"
        let imported2 = sheet.importPending()
        #expect(imported2)
        #expect(sheet.password.isEmpty && sheet.pendingFile == nil && sheet.problem == nil)
        #expect(sheet.rows.map(\.name) == ["Apple Development: Ycode Test (YCODETEST1)"])
        #expect(sheet.rows.first?.team == "YCODETEST1" && sheet.rows.first?.location == "XIDE")
        #expect(sheet.selected == sheet.rows.first?.hash && sheet.canRemove)
        // Nothing on disk holds the password.
        for name in try FileManager.default.subpathsOfDirectory(atPath: dir.appendingPathComponent("store").path) {
            let data = FileManager.default.contents(atPath: dir.appendingPathComponent("store/" + name).path) ?? Data()
            #expect(data.range(of: Data("test-pass".utf8)) == nil)
        }
        sheet.removeSelected()
        #expect(sheet.rows.isEmpty && store.identities().isEmpty)
    }

    @Test func notAPKCS12FileIsSaidSo() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("junk.p12")
        try Data("not a p12".utf8).write(to: file)
        var sheet = SigningIdentitiesSheet(library: StoreIdentityLibrary(store: YcodeIdentityStore(directory: dir, keyProvider: .memory())))
        sheet.choose(file)
        sheet.password = "x"
        let imported3 = sheet.importPending()
        #expect(!imported3)
        #expect(sheet.problem?.contains("is not a PKCS #12 (.p12) file") == true)
    }

    @Test func storageNotes() {
        #expect(SigningIdentitiesPage.storageNote(keychain: true, keyLocation: "") == "Imported identities go into your login keychain.")
        #expect(SigningIdentitiesPage.storageNote(keychain: false, keyLocation: "a key file").hasSuffix("kept in a key file."))
        #expect(SigningIdentitiesPage.passwordPrompt(file: "a.p12") == "Enter the password for \u{201C}a.p12\u{201D}")
        #expect(!SigningIdentitiesPage.sheetTitle.contains("Xcode") && !SigningIdentitiesPage.passwordNote.contains("Xcode"))
    }

    @Test func importProfilesInstallsByUUID() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plist: [String: Any] = ["UUID": "AAAAAAAA-2222-3333-4444-555555555555", "Name": "Imported Test", "TeamIdentifier": ["YCODETEST1"],
                                    "Platform": ["iOS"], "ExpirationDate": Date().addingTimeInterval(86400),
                                    "Entitlements": ["application-identifier": "YCODETEST1.*"]]
        let file = dir.appendingPathComponent("download.mobileprovision")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file)
        let junk = dir.appendingPathComponent("junk.mobileprovision")
        try Data("junk".utf8).write(to: junk)
        let target = dir.appendingPathComponent("Provisioning Profiles")
        let r = ProfileImporter.importProfiles([file, junk], into: target)
        #expect(r.installed == ["Imported Test"])
        #expect(r.problems == ["\u{201C}junk.mobileprovision\u{201D} is not a provisioning profile."])
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("AAAAAAAA-2222-3333-4444-555555555555.mobileprovision").path))
        #expect(ProfileStore.load(directories: [target.path]).map(\.name) == ["Imported Test"])
        #expect(ProfileImporter.summary(r).hasPrefix("Installed \u{201C}Imported Test\u{201D}."))
    }
}

/// The Sign rows the build step writes (xcodebuild's form, from either
/// engine) as the build log shows them on both IDEs.
@Suite struct SignStepLogTests {
    @Test func signLinesAreASigningStep() {
        let log = [
            "CodeSign /dd/Build/Products/Debug-iphonesimulator/SignDemo.app (in target 'SignDemo' from project 'SignDemo')",
            "    cd /p",
            "    ",
            "    Signing Identity:     \"Sign to Run Locally\"",
            "    ",
            "    /w/codesign --force --sign - --timestamp=none /dd/Build/Products/Debug-iphonesimulator/SignDemo.app",
            "",
        ]
        var r = BuildReport(title: "Build SignDemo", date: Date(), succeeded: true, log: log, errorCount: 0, warningCount: 0)
        r.context.scheme = "SignDemo"
        r.context.containerKind = "Project"
        r.context.containerName = "SignDemo"
        let steps = BuildLogModel.sections(r).flatMap(\.steps)
        let sign = steps.first { $0.title.hasPrefix("Sign") }
        #expect(sign?.title == "Signing SignDemo.app" || sign?.title == "Sign SignDemo.app")
        #expect(sign.map { $0.transcript.contains { $0.contains("Signing Identity:") } || $0.children.contains { $0.transcript.contains { $0.contains("Signing Identity:") } } } == true)
    }
}
