import Crypto
import Foundation
import YcodeCodeSigner
import YcodeSigning
import YcodeXcodebuild
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the IDE walks (Linux `ShellDriver+B7Archive.swift`) and the macOS
/// UI tests run Distribute App with: a throwaway self-signed identity of a
/// made-up team, plain-plist profiles of every type for it, and an App
/// Store Connect that answers in memory. Nothing here reaches Apple or
/// reads the user's keychain.
public enum DistributionWalkSupport {
    public static let team = "WALKTEAM01"

    /// A runner with a throwaway identity, profiles for `bundlePrefix.*`
    /// (written into `dir`) and the in-memory App Store Connect.
    public static func runner(in dir: URL, bundlePrefix: String, distribution: Bool = true) throws -> DistributionRunner {
        let env = try signing(in: dir, bundlePrefix: bundlePrefix)
        let keyFile = dir.appendingPathComponent("AuthKey_WALKKEY001.p8")
        try P256PEM.make().write(to: keyFile, atomically: true, encoding: .utf8)
        var r = DistributionRunner(signing: FixedSigningSource(env), key: AppStoreConnectKey(keyID: "WALKKEY001", issuerID: "00000000-0000-0000-0000-000000000000", keyFile: keyFile),
                                   transport: InMemoryAppStoreConnect(bundleID: nil))
        r.pollInterval = 0
        r.logsDirectory = dir
        return r
    }

    public static func signing(in dir: URL, bundlePrefix: String) throws -> ExportSigningEnvironment {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var ids: [ExportIdentity] = []
        var certs: [Data] = []
        for kind in ["Apple Distribution", "Apple Development"] {
            let made = try SelfSignedCertificate.make(commonName: "\(kind): XIDE Walk (\(team))", organizationalUnit: team, days: 30)
            let id = try CodeSigningIdentity(certificate: made.certificate, key: made.key)
            ids.append(ExportIdentity(identity: made.certificate.signingIdentity, signer: id))
            certs.append(Data(made.certificate.der))
        }
        var profiles: [ProvisioningProfile] = []
        for (name, kind) in [("App Store", ProvisioningProfile.Kind.distribution), ("Ad Hoc", .adHoc), ("In House", .enterprise), ("Development", .development)] {
            var d: [String: Any] = [
                "UUID": UUID().uuidString, "Name": "Walk \(name)", "TeamIdentifier": [team], "TeamName": "XIDE Walk Team", "Platform": ["iOS"],
                "CreationDate": Date(), "ExpirationDate": Date().addingTimeInterval(86_400 * 30),
                "DeveloperCertificates": kind == .development ? [certs[1]] : [certs[0]],
                "Entitlements": ["application-identifier": "\(team).\(bundlePrefix).*", "com.apple.developer.team-identifier": team,
                                 "get-task-allow": kind == .development, "beta-reports-active": kind == .distribution] as [String: Any],
            ]
            if kind == .adHoc || kind == .development { d["ProvisionedDevices"] = ["00008140-000A11112222333E"] }
            if kind == .enterprise { d["ProvisionsAllDevices"] = true }
            let url = dir.appendingPathComponent("walk-\(name.replacingOccurrences(of: " ", with: "-")).mobileprovision")
            try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: url)
            profiles.append(try ProvisioningProfile(propertyList: try Data(contentsOf: url), path: url.path))
        }
        return ExportSigningEnvironment(identities: ids, profiles: profiles, digests: CodeSignerDigests.crypto)
    }
}

/// A P-256 key in PEM, for the walk's made-up API key.
enum P256PEM {
    static func make() -> String { P256.Signing.PrivateKey().pemRepresentation }
}

/// App Store Connect's Build Uploads resources answered in memory: an app
/// record for every bundle identifier, no builds yet, one upload operation,
/// and `COMPLETE` on the first read of the state.
public final class InMemoryAppStoreConnect: AppStoreConnectTransport, @unchecked Sendable {
    let lock = NSLock()
    public private(set) var requests: [URLRequest] = []
    let bundleID: String?

    public init(bundleID: String?) { self.bundleID = bundleID }

    func record(_ r: URLRequest) { lock.withLock { requests.append(r) } }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        record(request)
        let path = request.url?.path ?? ""
        var o: [String: Any] = [:]
        switch (request.httpMethod ?? "GET", path) {
        case ("GET", "/v1/apps"): o = ["data": [["type": "apps", "id": "6400000001", "attributes": ["name": "Walk App"]]]]
        case ("GET", "/v1/builds"): o = ["data": [[String: Any]]()]
        case ("POST", "/v1/buildUploads"): o = ["data": ["type": "buildUploads", "id": "WALK-UPLOAD"]]
        case ("POST", "/v1/buildUploadFiles"):
            let size = ((((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any])?["data"] as? [String: Any])?["attributes"]
                as? [String: Any])?["fileSize"] as? Int ?? 1
            o = ["data": ["type": "buildUploadFiles", "id": "WALK-FILE", "attributes": ["uploadOperations": [
                ["method": "PUT", "url": "https://upload.walk.invalid/1", "offset": 0, "length": size, "partNumber": 1, "requestHeaders": [[String: Any]]()],
            ]]]]
        case ("GET", _) where path.hasPrefix("/v1/buildUploads/"):
            o = ["data": ["type": "buildUploads", "id": "WALK-UPLOAD", "attributes": ["state": ["state": "COMPLETE"]]]]
        default: break
        }
        let data = o.isEmpty ? Data() : try JSONSerialization.data(withJSONObject: o)
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

extension DistributionWalkSupport {
    /// A small device-iOS archive (`Walk.xcarchive` in `dir`): an app with a
    /// made-up arm64 executable, a framework and an app extension, unsigned,
    /// as `distribution.md` §2 lays it out. For walks and tests that need an
    /// archive without building one.
    @discardableResult
    public static func syntheticArchive(in dir: URL, name: String = "Walk", bundleID: String = "org.ycode.walk.app", version: String = "1.0",
                                        build: String = "1", created: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let archive = dir.appendingPathComponent("\(name).xcarchive")
        let app = archive.appendingPathComponent("Products/Applications/\(name).app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createDirectory(at: archive.appendingPathComponent("dSYMs"), withIntermediateDirectories: true)
        func info(_ id: String, _ exe: String, _ type: String) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": id, "CFBundleExecutable": exe, "CFBundlePackageType": type, "CFBundleName": exe, "CFBundleVersion": build,
                "CFBundleShortVersionString": version, "CFBundleSupportedPlatforms": ["iPhoneOS"], "DTPlatformName": "iphoneos", "MinimumOSVersion": "27.0",
                "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconName": "AppIcon"]], "UILaunchScreen": [String: Any](),
                "UIRequiredDeviceCapabilities": ["arm64"], "ITSAppUsesNonExemptEncryption": false,
            ] as [String: Any], format: .xml, options: 0)
        }
        try info(bundleID, name, "APPL").write(to: app.appendingPathComponent("Info.plist"))
        try Data(WalkMachO.file()).write(to: app.appendingPathComponent(name))
        try Data("APPL????".utf8).write(to: app.appendingPathComponent("PkgInfo"))
        let kit = app.appendingPathComponent("Frameworks/WalkKit.framework")
        try fm.createDirectory(at: kit, withIntermediateDirectories: true)
        try info(bundleID + ".kit", "WalkKit", "FMWK").write(to: kit.appendingPathComponent("Info.plist"))
        try Data(WalkMachO.file(dylib: true, tag: 1)).write(to: kit.appendingPathComponent("WalkKit"))
        let widget = app.appendingPathComponent("PlugIns/Widget.appex")
        try fm.createDirectory(at: widget, withIntermediateDirectories: true)
        try info(bundleID + ".widget", "Widget", "XPC!").write(to: widget.appendingPathComponent("Info.plist"))
        try Data(WalkMachO.file(tag: 2)).write(to: widget.appendingPathComponent("Widget"))
        for exe in [name, "PlugIns/Widget.appex/Widget"] { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.appendingPathComponent(exe).path) }
        let plist: [String: Any] = [
            "ArchiveVersion": 2, "CreationDate": created, "Name": name, "SchemeName": name,
            "ApplicationProperties": ["ApplicationPath": "Applications/\(name).app", "Architectures": ["arm64"], "CFBundleIdentifier": bundleID,
                                      "CFBundleShortVersionString": version, "CFBundleVersion": build, "SigningIdentity": "", "Team": ""] as [String: Any],
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: archive.appendingPathComponent("Info.plist"))
        return archive
    }
}

/// A minimal arm64 Mach-O (no signature) for the synthetic archive.
enum WalkMachO {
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
