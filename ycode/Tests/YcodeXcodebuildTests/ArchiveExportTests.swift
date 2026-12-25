import Crypto
import Foundation
import Testing
import YcodeCodeSigner
import YcodeSigning
@testable import YcodeXcodebuild
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Distribute App's export and upload (specs/ide/distribution.md): iOS
// archives made per run from synthetic Mach-O files, throwaway self-signed
// identities, plain-plist profiles and a mock HTTP layer. Nothing reads a
// keychain or reaches the network.

/// A small arm64 executable or dylib (no signature).
enum ExportMachO {
    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
    static func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }
    static func name16(_ s: String) -> [UInt8] { Array(s.utf8) + [UInt8](repeating: 0, count: 16 - s.utf8.count) }

    static func segment(_ name: String, vmaddr: UInt64, vmsize: UInt64, fileoff: UInt64, filesize: UInt64, prot: UInt32, sections: [[UInt8]] = []) -> [UInt8] {
        var c = le32(0x19) + le32(UInt32(72 + 80 * sections.count)) + name16(name)
        c += le64(vmaddr) + le64(vmsize) + le64(fileoff) + le64(filesize)
        c += le32(prot) + le32(prot) + le32(UInt32(sections.count)) + le32(0)
        return c + sections.flatMap { $0 }
    }

    static func file(dylib: Bool = false, tag: UInt8 = 0) -> [UInt8] {
        let text = name16("__text") + name16("__TEXT") + le64(0x1_0000_3000) + le64(0x10) + le32(0x3000) + le32(2) + le32(0) + le32(0)
            + le32(0x8000_0400) + le32(0) + le32(0) + le32(0)
        var commands: [UInt8] = []
        var n: UInt32 = 0
        if !dylib { commands += segment("__PAGEZERO", vmaddr: 0, vmsize: 0x1_0000_0000, fileoff: 0, filesize: 0, prot: 0); n += 1 }
        commands += segment("__TEXT", vmaddr: 0x1_0000_0000, vmsize: 0x4000, fileoff: 0, filesize: 0x4000, prot: 5, sections: [text]); n += 1
        commands += segment("__LINKEDIT", vmaddr: 0x1_0000_4000, vmsize: 0x4000, fileoff: 0x4000, filesize: 0x80, prot: 1); n += 1
        var b = le32(0xFEED_FACF) + le32(0x0100_000C) + le32(0) + le32(dylib ? 6 : 2) + le32(n) + le32(UInt32(commands.count)) + le32(0x0020_0085) + le32(0) + commands
        b += [UInt8](repeating: 0, count: 0x3000 - b.count)
        b += [0xC0, 0x03, 0x5F, 0xD6, tag, 0, 0, 0] + [UInt8](repeating: 0, count: 8)
        b += [UInt8](repeating: 0, count: 0x4000 - b.count)
        b += (0..<0x80).map { UInt8(truncatingIfNeeded: $0 &+ Int(tag)) }
        return b
    }
}

enum ExportFixture {
    static let team = "TESTTEAM01"
    static let bundleID = "org.ycode.samples.sample"

    static func plist(_ d: [String: Any]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0) }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-export-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// `Sample.xcarchive`: an unsigned iOS app with a framework and an app extension.
    static func archive(in dir: URL, version: String = "1.0", build: String = "7", platform: String = "iphoneos") throws -> URL {
        let fm = FileManager.default
        let archive = dir.appendingPathComponent("Sample.xcarchive")
        let app = archive.appendingPathComponent("Products/Applications/Sample.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createDirectory(at: archive.appendingPathComponent("dSYMs"), withIntermediateDirectories: true)
        func info(_ id: String, _ exe: String, _ type: String) throws -> Data {
            try plist(["CFBundleIdentifier": id, "CFBundleExecutable": exe, "CFBundlePackageType": type, "CFBundleName": exe,
                       "CFBundleVersion": build, "CFBundleShortVersionString": version, "CFBundleSupportedPlatforms": [platform == "iphoneos" ? "iPhoneOS" : "iPhoneSimulator"],
                       "DTPlatformName": platform, "MinimumOSVersion": "27.0", "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconName": "AppIcon"]],
                       "UILaunchScreen": [String: Any](), "UIRequiredDeviceCapabilities": ["arm64"], "ITSAppUsesNonExemptEncryption": false])
        }
        try info(bundleID, "Sample", "APPL").write(to: app.appendingPathComponent("Info.plist"))
        try Data(ExportMachO.file()).write(to: app.appendingPathComponent("Sample"))
        try Data("APPL????".utf8).write(to: app.appendingPathComponent("PkgInfo"))
        try Data((0..<4096).map { UInt8($0 % 7) }).write(to: app.appendingPathComponent("Assets.car"))
        let kit = app.appendingPathComponent("Frameworks/Kit.framework")
        try fm.createDirectory(at: kit, withIntermediateDirectories: true)
        try info("org.ycode.samples.kit", "Kit", "FMWK").write(to: kit.appendingPathComponent("Info.plist"))
        try Data(ExportMachO.file(dylib: true, tag: 1)).write(to: kit.appendingPathComponent("Kit"))
        let widget = app.appendingPathComponent("PlugIns/Widget.appex")
        try fm.createDirectory(at: widget, withIntermediateDirectories: true)
        try info(bundleID + ".widget", "Widget", "XPC!").write(to: widget.appendingPathComponent("Info.plist"))
        try Data(ExportMachO.file(tag: 2)).write(to: widget.appendingPathComponent("Widget"))
        for exe in ["Sample", "PlugIns/Widget.appex/Widget"] { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.appendingPathComponent(exe).path) }
        let props = try #require(Archives.applicationProperties(products: archive.appendingPathComponent("Products").path))
        try plist(["ArchiveVersion": 2, "CreationDate": Date(), "Name": "Sample", "SchemeName": "Sample", "ApplicationProperties": props])
            .write(to: archive.appendingPathComponent("Info.plist"))
        return archive
    }

    static func options(_ d: [String: Any], in dir: URL) throws -> String {
        let url = dir.appendingPathComponent("options-\(UUID().uuidString).plist")
        try plist(d).write(to: url)
        return url.path
    }

    /// A throwaway identity and the export environment with profiles for it.
    static func signing(kinds: [ProvisioningProfile.Kind], in dir: URL, distribution: Bool = true) throws -> (ExportSigningEnvironment, CodeSigningIdentity) {
        let kind = distribution ? "Apple Distribution" : "Apple Development"
        let made = try SelfSignedCertificate.make(commonName: "\(kind): Ycode Test (\(team))", organizationalUnit: team, days: 30)
        let identity = try CodeSigningIdentity(certificate: made.certificate, key: made.key)
        var profiles: [ProvisioningProfile] = []
        for k in kinds {
            var d: [String: Any] = [
                "UUID": UUID().uuidString, "Name": "Sample \(k)", "TeamIdentifier": [team], "TeamName": "Ycode Test Team",
                "Platform": ["iOS"], "CreationDate": Date(), "ExpirationDate": Date().addingTimeInterval(86_400 * 30),
                "DeveloperCertificates": [Data(made.certificate.der)],
                "Entitlements": ["application-identifier": "\(team).org.ycode.samples.*", "com.apple.developer.team-identifier": team,
                                 "keychain-access-groups": ["\(team).*"], "get-task-allow": k == .development, "beta-reports-active": k == .distribution],
            ]
            if k == .adHoc || k == .development { d["ProvisionedDevices"] = ["00008140-000A11112222333E"] }
            if k == .enterprise { d["ProvisionsAllDevices"] = true }
            let url = dir.appendingPathComponent("\(k).mobileprovision")
            try plist(d).write(to: url)
            profiles.append(try ProvisioningProfile(propertyList: try Data(contentsOf: url), path: url.path))
        }
        let env = ExportSigningEnvironment(identities: [ExportIdentity(identity: made.certificate.signingIdentity, signer: identity)], profiles: profiles,
                                           digests: CodeSignerDigests.crypto)
        return (env, identity)
    }

    static func run(_ args: [String], cwd: URL, signing: ExportSigningEnvironment = ExportSigningEnvironment(identities: [], profiles: []),
                    transport: (any AppStoreConnectTransport)? = nil) -> (out: String, err: String, code: Int32) {
        let capture = CapturingConsole()
        let ctx = XcodebuildContext(cwd: cwd.path, environment: ["YCODE_EXPORT_NO_KEYCHAIN": "1"], toolPath: "/usr/local/bin/ycodebuild",
                                    developerDirectory: nil, home: "/Users/tester", user: "tester", hostArchitecture: "arm64", console: capture.console,
                                    settingsProvider: FakeSettings(values: [:]))
        let code = ExportSigningOverride.$value.withValue(signing) {
            UploadTransport.$override.withValue(transport ?? RefusingTransport()) {
                ArchiveExporter.$logsDirectory.withValue(cwd) { Xcodebuild.run(args, context: ctx) }
            }
        }
        return (capture.stdout, capture.stderr, code)
    }

    static func export(_ archive: URL, _ options: [String: Any], to out: String, in dir: URL,
                       signing: ExportSigningEnvironment = ExportSigningEnvironment(identities: [], profiles: [])) throws -> (out: String, err: String, code: Int32) {
        run(["-exportArchive", "-archivePath", archive.path, "-exportPath", out, "-exportOptionsPlist", try Self.options(options, in: dir)], cwd: dir, signing: signing)
    }

    /// Extracts next to the package, so the test's folder holds it.
    static func unzip(_ ipa: URL) throws -> URL {
        let dir = ipa.deletingLastPathComponent().appendingPathComponent("unzipped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try ZipArchive.extract(ipa, to: dir)
        return dir
    }
}

/// A transport that fails every request: proof that nothing was sent.
struct RefusingTransport: AppStoreConnectTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        Issue.record("unexpected request \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")
        throw URLError(.notConnectedToInternet)
    }
}

/// App Store Connect as the public documentation describes it, in memory.
final class FakeAppStoreConnect: AppStoreConnectTransport, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    var takenBuilds: [String]
    var hasApp: Bool
    var states = ["PROCESSING", "COMPLETE"]

    init(takenBuilds: [String] = [], hasApp: Bool = true) {
        self.takenBuilds = takenBuilds
        self.hasApp = hasApp
    }

    func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (n, state): (Int, String) = lock.withLock {
            requests.append(request)
            let s = request.url?.path.hasPrefix("/v1/buildUploads/") == true && request.httpMethod == "GET" ? (states.isEmpty ? "COMPLETE" : states.removeFirst()) : ""
            return (requests.count, s)
        }
        _ = n
        let path = request.url?.path ?? ""
        var body = Data()
        switch (request.httpMethod ?? "GET", path) {
        case ("GET", "/v1/apps"):
            body = json(["data": hasApp ? [["type": "apps", "id": "1234567890", "attributes": ["name": "Sample", "bundleId": ExportFixture.bundleID]]] : []])
        case ("GET", "/v1/builds"):
            body = json(["data": takenBuilds.map { ["type": "builds", "id": "b\($0)", "attributes": ["version": $0]] }])
        case ("POST", "/v1/buildUploads"):
            body = json(["data": ["type": "buildUploads", "id": "UPLOAD-1"]])
        case ("POST", "/v1/buildUploadFiles"):
            let size = ((((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any])?["data"] as? [String: Any])?["attributes"] as? [String: Any])?["fileSize"] as? Int ?? 0
            let half = size / 2
            body = json(["data": ["type": "buildUploadFiles", "id": "FILE-1", "attributes": ["uploadOperations": [
                ["method": "PUT", "url": "https://upload.test.invalid/1", "offset": 0, "length": half, "partNumber": 1,
                 "requestHeaders": [["name": "Content-Type", "value": "application/octet-stream"]]],
                ["method": "PUT", "url": "https://upload.test.invalid/2", "offset": half, "length": size - half, "partNumber": 2, "requestHeaders": []],
            ]]]])
        case ("GET", _) where path.hasPrefix("/v1/buildUploads/"):
            body = json(["data": ["type": "buildUploads", "id": "UPLOAD-1", "attributes": ["state": [
                "state": state, "errors": [], "warnings": [["code": "W1", "description": "A test warning."]], "infos": [],
            ]]]])
        default:
            break
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

@Suite struct ZipArchiveTests {
    @Test func crcAndRoundTrip() throws {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        let big = Data((0..<100_000).map { UInt8($0 % 13) })
        let entries = [ZipArchive.Entry(path: "Payload/", mode: 0o040755, data: Data()),
                       ZipArchive.Entry(path: "Payload/A.app/", mode: 0o040755, data: Data()),
                       ZipArchive.Entry(path: "Payload/A.app/A", mode: 0o100755, data: big),
                       ZipArchive.Entry(path: "Payload/A.app/é.txt", mode: 0o100644, data: Data("hi".utf8))]
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("t.ipa")
        try ZipArchive.write(entries, to: url)
        let read = try ZipArchive.read(url)
        #expect(read.map(\.path) == entries.map(\.path))
        #expect(read[2].data == big && read[2].mode & 0o777 == 0o755 && read[3].data == Data("hi".utf8))
        if Zlib.isAvailable { #expect(try Data(contentsOf: url).count < 20_000) }
        try ZipArchive.extract(url, to: dir.appendingPathComponent("x"))
        #if !os(Windows)   // no mode bits there
        #expect(FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("x/Payload/A.app/A").path))
        #endif
        let evil = dir.appendingPathComponent("evil.zip")
        try ZipArchive.write([ZipArchive.Entry(path: "../out", mode: 0o100644, data: Data())], to: evil)
        #expect(throws: (any Error).self) { try ZipArchive.extract(evil, to: dir.appendingPathComponent("y")) }
    }
}

@Suite struct ExportOptionsTests {
    @Test func decodingNormalizesAndChecksTypes() throws {
        let o = try ExportOptions.decode(["method": "ad-hoc", "unknown": 1])
        #expect(o.method == "release-testing" && o.deprecatedMethod == "ad-hoc" && o.destination == "export" && o.thinning == "<none>")
        #expect(o.uploadSymbols && o.manageAppVersionAndBuildNumber && o.stripSwiftSymbols && !o.testFlightInternalTestingOnly)
        #expect(throws: ExportError("Couldn't load -exportOptionsPlist Failed to decode \"uploadSymbols\". Expected to decode Bool but found a string instead.", plain: true)) {
            _ = try ExportOptions.decode(["uploadSymbols": "YES"])
        }
        #expect(try ExportOptions.decode([:]).method == "debugging")
    }

    @Test func echoRules() throws {
        let asc = try ExportOptions.decode(["method": "app-store-connect", "stripSwiftSymbols": false, "thinning": "<thin-for-all-variants>"])
        #expect(Set(asc.echoed(team: "T").keys) == ["destination", "generateAppStoreInformation", "manageAppVersionAndBuildNumber", "method",
                                                     "stripSwiftSymbols", "teamID", "testFlightInternalTestingOnly", "uploadSymbols"])
        #expect(asc.echoed(team: "T")["stripSwiftSymbols"] as? Bool == true)
        #expect(asc.echoed(team: "T", appHasSwiftLibraries: true)["stripSwiftSymbols"] as? Bool == false)
        let rt = try ExportOptions.decode(["method": "release-testing", "signingStyle": "manual", "signingCertificate": "-", "teamID": "T"])
        #expect(Set(rt.echoed(team: "T").keys) == ["destination", "method", "signingCertificate", "signingStyle", "stripSwiftSymbols", "teamID", "thinning"])
    }
}

@Suite struct ArchiveExportTests {
    @Test func checksInTheSpecOrder() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        func err(_ o: [String: Any]) throws -> String {
            let r = try ExportFixture.export(archive, o, to: "out", in: dir)
            #expect(r.code == 70 && r.out == "** EXPORT FAILED **\n\n")
            return r.err
        }
        #expect(try err(["method": "developer-id"]).hasPrefix(
            "error: exportArchive exportOptionsPlist error for key \"method\" expected one {app-store-connect, release-testing, enterprise, debugging, validation} but found developer-id"))
        #expect(try err(["method": "debugging", "destination": "upload"]).hasPrefix(
            "error: exportArchive exportOptionsPlist error for key \"destination\": expected one of {export}, but found upload"))
        #expect(try err(["method": "validation", "destination": "export"]).contains("expected one of {upload}, but found export"))
        #expect(try err(["method": "debugging"]) == "error: exportArchive No Team Found in Archive\n  Use the Signing & Capabilities editor to assign a team to the targets and build a new archive.\n\n")
        #expect(try err(["method": "debugging", "teamID": "T", "signingStyle": "sometimes"]).hasPrefix(
            "error: exportArchive Unknown \"signingStyle\" specified sometimes. Must be either automatic or manual."))
        #expect(try err(["method": "debugging", "teamID": "T", "thinning": "Phone1,1"]).hasPrefix("error: exportArchive exportOptionsPlist error for key \"thinning\""))
        #expect(try err(["method": "debugging", "teamID": "T", "signingStyle": "manual", "provisioningProfiles": [ExportFixture.bundleID: "Missing"]]) ==
            "error: exportArchive No \"iOS App Development\" profiles for team 'T' matching 'Missing' are installed.\n  \(DistributionValues.Message.profileNotInstalledRecovery)\n\n")
        #expect(try err(["method": "release-testing", "teamID": "T", "signingStyle": "manual", "signingCertificate": "Apple Distribution: Nobody"]).hasPrefix(
            "error: exportArchive No certificate for team 'T' matching 'Apple Distribution: Nobody' found\n  Specify a different signing certificate"))
        #expect(try err(["method": "release-testing", "teamID": "T", "signingStyle": "manual"]) ==
            "error: exportArchive No signing certificate \"iOS Distribution\" found\n  No \"iOS Distribution\" signing certificate matching team ID \"T\" with a private key was found.\n\n")
        #expect(try err(["method": "app-store-connect", "teamID": "T"]).hasPrefix("error: exportArchive No signing certificate \"iOS Distribution\" found"))
        #expect(try err(["method": "debugging", "teamID": "T"]).hasPrefix("error: exportArchive No signing certificate \"iOS Development\" found"))
        let bad = try ExportFixture.export(archive, ["method": "debugging", "uploadSymbols": "x"], to: "out", in: dir)
        #expect(bad.err.hasPrefix("error: Couldn't load -exportOptionsPlist Failed to decode \"uploadSymbols\"."))
    }

    /// §5.4: every iOS method exports ad hoc with no identity or profile.
    @Test(arguments: ["release-testing", "enterprise", "debugging", "app-store-connect", "ad-hoc"])
    func adHocExport(method: String) throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let r = try ExportFixture.export(archive, ["method": method, "signingStyle": "manual", "teamID": ExportFixture.team, "signingCertificate": "-"],
                                         to: "out", in: dir)
        #expect(r.code == 0, "\(r.err)")
        #expect(r.out.hasSuffix("Exported Sample to: \(dir.path)/out\n** EXPORT SUCCEEDED **\n\n") || r.out.contains("** EXPORT SUCCEEDED **"))
        #expect(r.err.contains("Created bundle at path \"") && r.err.contains(".xcdistributionlogs\""))
        if method == "ad-hoc" { #expect(r.out.hasPrefix("Command line name \"ad-hoc\" is deprecated. Use \"release-testing\" instead.\n")) }
        let out = dir.appendingPathComponent("out")
        let files = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        #expect(files == ["DistributionSummary.plist", "ExportOptions.plist", "Packaging.log", "Sample.ipa"])
        let entries = try ZipArchive.read(out.appendingPathComponent("Sample.ipa")).map(\.path)
        #expect(entries.first == "Payload/" && entries.contains("Payload/Sample.app/") && entries.contains("Payload/Sample.app/Sample"))
        #expect(entries.contains("Payload/Sample.app/_CodeSignature/CodeResources") && !entries.contains { $0.contains("embedded.mobileprovision") })
        #expect(!entries.contains { $0.contains("__MACOSX") || $0.contains("/._") })
        let app = try ExportFixture.unzip(out.appendingPathComponent("Sample.ipa")).appendingPathComponent("Payload/Sample.app")
        #expect(SignatureVerifier.check(app).problems.isEmpty)
        let summary = try ArchiveContents.plist(out.appendingPathComponent("DistributionSummary.plist"))
        let item = try #require((summary["Sample.ipa"] as? [[String: Any]])?.first)
        #expect(item["name"] as? String == "Sample.app" && item["versionNumber"] as? String == "1.0" && item["buildNumber"] as? String == "7")
        #expect((item["certificate"] as? [String: Any])?["type"] as? String == "Sign to Run Locally" && item["profile"] == nil)
        // Nested items are the app's extensions (§7.3), not its frameworks.
        #expect((item["embeddedBinaries"] as? [[String: Any]])?.map { $0["name"] as? String } == ["Widget.appex"])
        #expect((item["symbols"] != nil) == (method == "app-store-connect"))
        let echo = try ArchiveContents.plist(out.appendingPathComponent("ExportOptions.plist"))
        #expect(echo["method"] as? String == DistributionValues.deprecatedMethods[method] ?? method && echo["teamID"] as? String == ExportFixture.team)
        // ExportOptions.plist can be given back to -exportOptionsPlist.
        let again = ExportFixture.run(["-exportArchive", "-archivePath", archive.path, "-exportPath", "out2", "-exportOptionsPlist",
                                       out.appendingPathComponent("ExportOptions.plist").path], cwd: dir)
        #expect(again.code == 0)
    }

    @Test func manifestAndThinningOutputs() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let base: [String: Any] = ["method": "release-testing", "signingStyle": "manual", "teamID": ExportFixture.team, "signingCertificate": "-"]
        var o = base
        o["manifest"] = ["appURL": "https://example.test/Sample.ipa", "displayImageURL": "https://example.test/57.png", "fullSizeImageURL": "https://example.test/512.png"]
        #expect(try ExportFixture.export(archive, o, to: "m", in: dir).code == 0)
        let manifest = try ArchiveContents.plist(dir.appendingPathComponent("m/manifest.plist"))
        let item = try #require((manifest["items"] as? [[String: Any]])?.first)
        #expect((item["assets"] as? [[String: Any]])?.map { $0["kind"] as? String } == ["software-package", "display-image", "full-size-image"])
        #expect((item["metadata"] as? [String: Any])?["platform-identifier"] as? String == "com.apple.platform.iphoneos")
        o = base
        o["thinning"] = "<thin-for-all-variants>"
        #expect(try ExportFixture.export(archive, o, to: "t", in: dir).code == 0)
        let t = dir.appendingPathComponent("t")
        #expect(FileManager.default.fileExists(atPath: t.appendingPathComponent("Apps/Sample.ipa").path))
        #expect(!FileManager.default.fileExists(atPath: t.appendingPathComponent("Sample.ipa").path))
        let thin = try ArchiveContents.plist(t.appendingPathComponent("app-thinning.plist"))
        #expect((thin["variants"] as? [String: Any])?["Apps/Sample.ipa"] != nil)
        #expect(try String(contentsOf: t.appendingPathComponent("App Thinning Size Report.txt"), encoding: .utf8).contains("Supported variant descriptors: Universal"))
    }

    /// Team signing with a throwaway identity and profiles: the method picks
    /// the profile kind; entitlements follow §6.2.
    @Test(arguments: [("app-store-connect", ProvisioningProfile.Kind.distribution), ("release-testing", .adHoc), ("enterprise", .enterprise), ("debugging", .development)])
    func teamSignedExport(method: String, kind: ProvisioningProfile.Kind) throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let (env, _) = try ExportFixture.signing(kinds: [.distribution, .adHoc, .enterprise, .development], in: dir, distribution: method != "debugging")
        let r = try ExportFixture.export(archive, ["method": method, "teamID": ExportFixture.team], to: "out", in: dir, signing: env)
        #expect(r.code == 0, "\(r.err)")
        let app = try ExportFixture.unzip(dir.appendingPathComponent("out/Sample.ipa")).appendingPathComponent("Payload/Sample.app")
        #expect(SignatureVerifier.check(app).problems.isEmpty)
        let embedded = try ProvisioningProfile(propertyList: try Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")))
        #expect(embedded.kind == kind)
        let info = try #require(try MachOSignatureReader.read([UInt8](try Data(contentsOf: app.appendingPathComponent("Sample")))).first)
        #expect(info.codeDirectory.teamIdentifier == ExportFixture.team)
        #expect(info.entitlements?["get-task-allow"]?.boolValue == (method == "debugging" ? true : nil))
        #expect(info.entitlements?["application-identifier"]?.stringValue == "\(ExportFixture.team).\(ExportFixture.bundleID)")
        if method == "app-store-connect" { #expect(info.entitlements?["beta-reports-active"]?.boolValue == true) }
        let summary = try ArchiveContents.plist(dir.appendingPathComponent("out/DistributionSummary.plist"))
        let item = try #require((summary["Sample.ipa"] as? [[String: Any]])?.first)
        #expect((item["certificate"] as? [String: Any])?["type"] as? String == (method == "debugging" ? "Apple Development" : "Apple Distribution"))
        #expect((item["profile"] as? [String: Any])?["name"] as? String == "Sample \(kind)")
        #expect((item["team"] as? [String: Any])?["name"] as? String == "Ycode Test Team")
        // The archive is unchanged.
        #expect(!FileManager.default.fileExists(atPath: archive.appendingPathComponent("Products/Applications/Sample.app/_CodeSignature").path))
    }

    @Test func archivePropertiesRecordTheSignature() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let (env, identity) = try ExportFixture.signing(kinds: [.development], in: dir, distribution: false)
        _ = env
        _ = try BundleSigner.sign(archive.appendingPathComponent("Products/Applications/Sample.app"),
                                  options: BundleSigningOptions(signer: identity, deep: true, digests: CodeSignerDigests.crypto))
        let props = try #require(Archives.applicationProperties(products: archive.appendingPathComponent("Products").path))
        #expect(props["Team"] as? String == ExportFixture.team)
        #expect(props["SigningIdentity"] as? String == "Apple Development: Ycode Test (\(ExportFixture.team))")
        #expect(props["Architectures"] as? [String] == ["arm64"])
        // The team of the signature is the archive's team (no teamID needed).
        let contents = try #require(ArchiveContents.read(archive))
        #expect(contents.signatureTeam == ExportFixture.team && contents.platform == "iphoneos" && contents.isFlatBundle)
    }
}

@Suite struct AppStoreConnectUploadTests {
    static func key(in dir: URL) throws -> URL {
        let file = dir.appendingPathComponent("AuthKey_TESTKEY123.p8")
        try P256.Signing.PrivateKey().pemRepresentation.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    static func uploadArgs(_ archive: URL, options: String, key: URL?) -> [String] {
        var a = ["-exportArchive", "-archivePath", archive.path, "-exportPath", "up", "-exportOptionsPlist", options]
        if let key { a += ["-authenticationKeyPath", key.path, "-authenticationKeyID", "TESTKEY123", "-authenticationKeyIssuerID", "00000000-0000-0000-0000-000000000000"] }
        return a
    }

    @Test func uploadFollowsTheBuildUploadsAPI() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let (env, _) = try ExportFixture.signing(kinds: [.distribution], in: dir)
        let asc = FakeAppStoreConnect(takenBuilds: ["7", "8"])
        let options = try ExportFixture.options(["method": "app-store-connect", "destination": "upload", "teamID": ExportFixture.team], in: dir)
        let r = ExportFixture.run(Self.uploadArgs(archive, options: options, key: try Self.key(in: dir)), cwd: dir, signing: env, transport: asc)
        #expect(r.code == 0, "\(r.err)")
        let calls = asc.requests.map { "\($0.httpMethod ?? "") \($0.url?.host ?? "") \($0.url?.path ?? "")" }
        #expect(calls == ["GET api.appstoreconnect.apple.com /v1/apps", "GET api.appstoreconnect.apple.com /v1/builds",
                          "POST api.appstoreconnect.apple.com /v1/buildUploads", "POST api.appstoreconnect.apple.com /v1/buildUploadFiles",
                          "PUT upload.test.invalid /1", "PUT upload.test.invalid /2", "PATCH api.appstoreconnect.apple.com /v1/buildUploadFiles/FILE-1",
                          "GET api.appstoreconnect.apple.com /v1/buildUploads/UPLOAD-1", "GET api.appstoreconnect.apple.com /v1/buildUploads/UPLOAD-1"])
        // The API calls carry the token; the part uploads do not.
        #expect(asc.requests.filter { $0.url?.host == "upload.test.invalid" }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(asc.requests.filter { $0.url?.host != "upload.test.invalid" }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ey") == true })
        // Build 7 was taken: the package says 9, the parts add up to it.
        let created = try JSONSerialization.jsonObject(with: try #require(asc.requests[2].httpBody)) as? [String: Any]
        #expect(((created?["data"] as? [String: Any])?["attributes"] as? [String: Any])?["cfBundleVersion"] as? String == "9")
        let parts = asc.requests[4...5].compactMap(\.httpBody).reduce(Data(), +)
        let staged = dir.appendingPathComponent("parts.ipa")
        try parts.write(to: staged)
        let app = try ExportFixture.unzip(staged).appendingPathComponent("Payload/Sample.app")
        #expect(try ArchiveContents.plist(app.appendingPathComponent("Info.plist"))["CFBundleVersion"] as? String == "9")
        #expect(SignatureVerifier.check(app).problems.isEmpty)
        let commit = try JSONSerialization.jsonObject(with: try #require(asc.requests[6].httpBody)) as? [String: Any]
        let checks = (((commit?["data"] as? [String: Any])?["attributes"] as? [String: Any])?["sourceFileChecksums"] as? [String: Any])?["file"] as? [String: Any]
        #expect(checks?["algorithm"] as? String == "MD5" && (checks?["hash"] as? String)?.count == 32)
        #expect(r.out.contains("Reserved build upload UPLOAD-1") && r.out.contains("Sent part 2 of 2") && r.out.contains("Processing state: COMPLETE"))
        #expect(r.out.contains("Uploaded Sample (1.0 (9)) to App Store Connect: build upload UPLOAD-1, COMPLETE\n** EXPORT SUCCEEDED **"))
        #expect(r.err.contains("warning: A test warning."))
    }

    @Test func uploadNeedsAKeyAndAnAppRecord() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let (env, _) = try ExportFixture.signing(kinds: [.distribution], in: dir)
        let options = try ExportFixture.options(["method": "app-store-connect", "destination": "upload", "teamID": ExportFixture.team], in: dir)
        let none = ExportFixture.run(Self.uploadArgs(archive, options: options, key: nil), cwd: dir, signing: env)
        #expect(none.code == 70 && none.err.hasPrefix("error: exportArchive: Uploading requires an App Store Connect API key."))
        let missing = FakeAppStoreConnect(hasApp: false)
        let r = ExportFixture.run(Self.uploadArgs(archive, options: options, key: try Self.key(in: dir)), cwd: dir, signing: env, transport: missing)
        #expect(r.code == 70 && r.err.contains("has no app record for \(ExportFixture.bundleID)"))
        #expect(missing.requests.count == 1)
        let simDir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: simDir) }
        let simulator = try ExportFixture.archive(in: simDir, platform: "iphonesimulator")
        let s = ExportFixture.run(Self.uploadArgs(simulator, options: options, key: try Self.key(in: dir)), cwd: dir, signing: env)
        #expect(s.code == 70 && s.err.contains("App Store Connect accepts builds for devices only"))
    }

    @Test func dryRunPrintsAndSendsNothing() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ExportFixture.archive(in: dir)
        let (env, _) = try ExportFixture.signing(kinds: [.distribution], in: dir)
        let options = try ExportFixture.options(["method": "app-store-connect", "destination": "upload", "teamID": ExportFixture.team], in: dir)
        let r = ExportFixture.run(Self.uploadArgs(archive, options: options, key: nil) + ["--dry-run"], cwd: dir, signing: env)
        #expect(r.code == 0, "\(r.err)")
        for line in ["[dry run] request 1: GET https://api.appstoreconnect.apple.com/v1/apps?filter%5BbundleId%5D=org.ycode.samples.sample",
                     "[dry run] request 3: POST https://api.appstoreconnect.apple.com/v1/buildUploads", "\"cfBundleShortVersionString\":\"1.0\"",
                     "[dry run] request 5: PUT https://dry-run.invalid/part/1", "bytes of the package", "PATCH https://api.appstoreconnect.apple.com/v1/buildUploadFiles/DRY-RUN-FILE",
                     "Authorization: Bearer <JWT signed with the API key; not shown>", "Processing state: COMPLETE"] {
            #expect(r.out.contains(line), "\(line)")
        }
    }

    @Test func storedKeyFromSettings() throws {
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = dir.appendingPathComponent("AppStoreConnectKeys.json")
        try Data(#"[{"issuerID":"ISSUER","keyFile":"file:///keys/AuthKey_A.p8","keyID":"A"},{"issuerID":"I2","keyFile":"file:///keys/B.p8","keyID":"B"}]"#.utf8).write(to: store)
        #expect(CommandLineAPIKey.resolve(path: nil, keyID: nil, issuerID: nil, cwd: "/", environment: [:], store: store)?.keyID == "A")
        #expect(CommandLineAPIKey.resolve(path: nil, keyID: nil, issuerID: nil, cwd: "/", environment: ["YCODE_ASC_KEY_ID": "B"], store: store)?.keyFile.path == "/keys/B.p8")
        #expect(CommandLineAPIKey.resolve(path: "k.p8", keyID: "X", issuerID: "Y", cwd: "/w", environment: [:], store: store)?.keyFile.path == "/w/k.p8")
    }

    @Test func nextBuildAndLocalIssues() throws {
        #expect(AppStoreConnectDistribution.nextBuild(after: ["7", "12", "9"]) == "13")
        #expect(AppStoreConnectDistribution.nextBuild(after: ["1.2.3", "1.2.10"]) == "1.2.11")
        let dir = try ExportFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try #require(ArchiveContents.read(try ExportFixture.archive(in: dir, version: "1.0b", build: "")))
        let messages = AppStoreConnectDistribution.localIssues(a).filter { $0.severity == .error }.map(\.message)
        #expect(messages.contains { $0.contains("CFBundleShortVersionString \"1.0b\"") } && messages.contains("The app has no CFBundleVersion."))
    }
}
