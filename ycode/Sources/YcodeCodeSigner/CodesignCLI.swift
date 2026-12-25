import Foundation
import YcodeSigning

/// `ycode codesign …`: Ycode's signer from the command line, on macOS and
/// Linux. The certificate and key come from files the user names; a
/// password is read from a file or `YCODE_P12_PASSWORD`, never from the
/// command line.
public enum CodesignCLI {
    public static let usage = """
    usage: ycode codesign sign <bundle|file> [--p12 <file> [--password-file <file>] | --cert <pem> --key <pem>]
                          [--entitlements <plist>] [--profile <file>] [--options runtime[,…]] [--shallow]
                          (no identity: sign ad hoc)
           ycode codesign verify <bundle|file>     static check: hashes, resource seal, CMS signatures
           ycode codesign display <file|bundle>    identifier, team, flags, cdhash, entitlements
    """

    public static func run(_ args: [String]) -> Int32 {
        // codesign's own arguments (swift-build's signing tasks, CodesignHook).
        if CodesignCompatibility.handles(args) { return CodesignCompatibility.run(args) }
        guard let verb = args.first else { return fail(usage) }
        do {
            switch verb {
            case "sign": return try sign(Array(args.dropFirst()))
            case "verify": return try verify(Array(args.dropFirst()))
            case "display": return try display(Array(args.dropFirst()))
            default: return fail(usage)
            }
        } catch {
            return fail("ycode codesign: \(error)")
        }
    }

    static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }

    static func value(_ args: [String], _ flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    static func target(_ args: [String]) -> String? {
        var skip = false
        for a in args {
            if skip { skip = false; continue }
            if ["--p12", "--password-file", "--cert", "--key", "--entitlements", "--profile", "--options"].contains(a) { skip = true; continue }
            if !a.hasPrefix("--") { return a }
        }
        return nil
    }

    static func identity(_ args: [String]) throws -> CodeSigningIdentity? {
        if let p12 = value(args, "--p12") {
            var password = ProcessInfo.processInfo.environment["YCODE_P12_PASSWORD"] ?? ""
            if let file = value(args, "--password-file") {
                password = try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .newlines)
            }
            return try CodeSigningIdentity.load(pkcs12: URL(fileURLWithPath: p12), password: password)
        }
        if let cert = value(args, "--cert"), let key = value(args, "--key") {
            return try CodeSigningIdentity.load(certificatePEM: String(contentsOfFile: cert, encoding: .utf8), keyPEM: String(contentsOfFile: key, encoding: .utf8))
        }
        return nil
    }

    static func sign(_ args: [String]) throws -> Int32 {
        guard let path = target(args) else { return fail(usage) }
        let url = URL(fileURLWithPath: path)
        let id = try identity(args)
        var entitlements: Entitlements?
        if let file = value(args, "--entitlements") {
            entitlements = try Entitlements.fromPropertyList(Data(contentsOf: URL(fileURLWithPath: file)))
        }
        var profiles: [String: Data] = [:]
        if let file = value(args, "--profile") {
            let data = try Data(contentsOf: URL(fileURLWithPath: file))
            guard let content = CMSSignedData.profileContent(data) else { return fail("ycode codesign: \(file) is not a provisioning profile") }
            let profile = try ProvisioningProfile(propertyList: content, path: file)
            if let id, !profile.certificateHashes.contains(id.certificate.sha1Hex) {
                return fail("ycode codesign: the profile \"\(profile.name)\" does not include the signing certificate")
            }
            profiles[""] = data
            let layout = BundleLayout(url)
            let bundleID = layout.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent
            let platform: SigningPlatform = layout.macStyle ? .macOS : .device("iphoneos")
            let merged = ProfileEntitlements.merge(app: entitlements ?? existingEntitlements(layout) ?? [:], profile: profile,
                                                   bundleIdentifier: bundleID, platform: platform)
            for key in merged.dropped { print("warning: the profile does not allow \(key); it is left out") }
            entitlements = merged.entitlements
        }
        let flags = CodeSignatureFlags(options: (value(args, "--options") ?? "").split(separator: ",").map(String.init))
        let options = BundleSigningOptions(signer: id, entitlements: entitlements.map { ["": $0] } ?? [:], profiles: profiles, flags: flags,
                                           deep: !args.contains("--shallow"), digests: CodeSignerDigests.crypto)
        for item in try BundleSigner.sign(url, options: options) {
            print("signed \(item.path.isEmpty ? url.lastPathComponent : item.path) (\(item.identifier)) cdhash \(item.cdhash.map { String(format: "%02x", $0) }.joined())")
        }
        return 0
    }

    static func existingEntitlements(_ layout: BundleLayout) -> Entitlements? {
        guard let exe = layout.executableURL, let data = FileManager.default.contents(atPath: exe.path) else { return nil }
        return (try? MachOSignatureReader.read([UInt8](data)))?.first?.entitlements
    }

    static func verify(_ args: [String]) throws -> Int32 {
        guard let path = args.first else { return fail(usage) }
        let url = URL(fileURLWithPath: path)
        var check = SignatureVerifier.check(url, digests: CodeSignerDigests.crypto)
        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let files = isDir.boolValue ? NestedCode.signingOrder(bundle: url).compactMap { item -> URL? in
            var d: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: item.path, isDirectory: &d)
            return d.boolValue ? BundleLayout(item).executableURL : item
        } : [url]
        for file in files {
            guard let data = FileManager.default.contents(atPath: file.path), let infos = try? MachOSignatureReader.read([UInt8](data)) else { continue }
            for info in infos where !info.cms.isEmpty {
                do { try CMSSignatureVerifier.verify(cms: info.cms, codeDirectory: info.codeDirectoryBlob) } catch {
                    check.problems.append("\(file.lastPathComponent): \(error)")
                }
            }
        }
        if check.isValid {
            print("\(path): valid on disk (XIDE's static check; trust is not evaluated)")
            return 0
        }
        for p in check.problems { print("\(path): \(p)") }
        return 1
    }

    static func display(_ args: [String]) throws -> Int32 {
        guard let path = args.first else { return fail(usage) }
        var url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue, let exe = BundleLayout(url).executableURL { url = exe }
        let infos = try MachOSignatureReader.read([UInt8](try Data(contentsOf: url)), digests: CodeSignerDigests.crypto)
        for info in infos {
            let cd = info.codeDirectory
            print("Executable=\(url.path)")
            print("Identifier=\(cd.identifier)")
            print("CPUType=0x\(String(info.cpuType, radix: 16))")
            print("Flags=0x\(String(cd.flags.rawValue, radix: 16))\(cd.flags.contains(.adhoc) ? " (adhoc)" : "")\(cd.flags.contains(.runtime) ? " (runtime)" : "")")
            print("CDHash=\(info.cdhash.map { String(format: "%02x", $0) }.joined())")
            print("TeamIdentifier=\(cd.teamIdentifier ?? "not set")")
            if let cms = try? CMSSignedData(der: info.cms), let leaf = cms.certificates.first, let cert = try? CodeSigningCertificate(der: leaf) {
                print("Authority=\(cert.commonName ?? "?")")
            }
            if let e = info.entitlements, let xml = try? e.xmlPropertyList() { print(String(decoding: xml, as: UTF8.self)) }
        }
        return 0
    }
}
