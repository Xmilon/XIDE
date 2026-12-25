import Crypto
import Foundation
import Testing
@testable import YcodeCodeSigner
@testable import YcodeSigning

// B7-SIGNBUILD: signing a built product as a build step, Ycode's identity
// store, and codesign's command line (specs/ide/signing.md §10). Every
// identity is a throwaway made in the test; no keychain is touched.

enum SignBuildFixtures {
    static let team = "YCODETEST1"

    /// A development identity whose name selects as "Apple Development".
    static func identity() throws -> CodeSigningIdentity {
        let (cert, key) = try SelfSignedCertificate.make(commonName: "Apple Development: Ycode Test (\(team))", organizationalUnit: team)
        return try CodeSigningIdentity(certificate: cert, key: key)
    }

    static func store(_ dir: URL) -> YcodeIdentityStore {
        YcodeIdentityStore(directory: dir.appendingPathComponent("store"), keyProvider: .memory())
    }

    /// A development profile (a plain property list, as ProfileStore reads synthetic ones).
    static func profile(in dir: URL, certificate: CodeSigningCertificate, appID: String = "\(team).org.ycode.samples.*") throws -> URL {
        let folder = dir.appendingPathComponent("profiles")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "UUID": "11111111-2222-3333-4444-555555555555", "Name": "Ycode Test Development", "TeamIdentifier": [team],
            "ApplicationIdentifierPrefix": [team], "Platform": ["iOS"], "ExpirationDate": Date().addingTimeInterval(86400),
            "CreationDate": Date(), "ProvisionedDevices": ["00008000-0000000000000000"],
            "DeveloperCertificates": [Data(certificate.der)],
            "Entitlements": ["application-identifier": appID, "get-task-allow": true, "keychain-access-groups": ["\(team).*"],
                             "com.apple.developer.team-identifier": team],
        ]
        let url = folder.appendingPathComponent("dev.mobileprovision")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        return url
    }

    static func environment(store: YcodeIdentityStore, profiles: URL?) -> ProductSigningEnvironment {
        let dirs = profiles.map { [$0.deletingLastPathComponent().path] } ?? []
        return ProductSigningEnvironment(signing: SigningEnvironment(identities: { store.identities() }, profiles: { ProfileStore.load(directories: dirs) }),
                                         loadSigner: { store.contains($0.hash) ? try store.signer(for: $0.hash) : nil })
    }

    static func settings(_ app: URL, sdk: String, extra: [String: String] = [:]) -> [String: String] {
        var s = ["TARGET_NAME": "Sample", "PROJECT_NAME": "Sample", "PROJECT_DIR": app.deletingLastPathComponent().path,
                 "PRODUCT_BUNDLE_IDENTIFIER": "org.ycode.samples.sample", "SDK_NAME": sdk, "CODE_SIGN_IDENTITY": "Apple Development",
                 "CODE_SIGN_STYLE": "Automatic", "PRODUCT_TYPE": "com.apple.product-type.application", "MACH_O_TYPE": "mh_execute"]
        for (k, v) in extra { s[k] = v }
        return s
    }

    static func entitlementsFile(_ dir: URL, _ e: [String: Any]) throws -> String {
        let url = dir.appendingPathComponent("Sample.entitlements")
        try PropertyListSerialization.data(fromPropertyList: e, format: .xml, options: 0).write(to: url)
        return url.lastPathComponent
    }
}

@Suite struct ProductSigningTests {
    typealias F = SignBuildFixtures

    @Test func simulatorBuildIsSignedAdHocWithTheSimulatorSplit() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-sim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try SyntheticBundle.iOSApp(in: dir)
        let file = try F.entitlementsFile(dir, ["keychain-access-groups": ["$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)"],
                                                "com.apple.security.application-groups": ["group.$(PRODUCT_BUNDLE_IDENTIFIER:rfc1034identifier)"]])
        let settings = F.settings(app, sdk: "iphonesimulator27.2", extra: ["CODE_SIGN_ENTITLEMENTS": file, "DEVELOPMENT_TEAM": F.team])
        let signer = ProductSigner(environment: F.environment(store: F.store(dir), profiles: nil))
        let r = signer.sign(ProductSigningRequest(product: app, settings: settings))
        #expect(r.status == .signed)
        #expect(r.identityName == "Sign to Run Locally")
        #expect(r.identityHash == "-")
        #expect(r.signedEntitlements == ["get-task-allow": .bool(true)])
        #expect(r.simulatedEntitlements["application-identifier"] == .string("\(F.team).org.ycode.samples.sample"))
        #expect(r.simulatedEntitlements["keychain-access-groups"] == .array([.string("\(F.team).org.ycode.samples.sample")]))
        #expect(r.simulatedEntitlements["com.apple.security.application-groups"] == .array([.string("group.org.ycode.samples.sample")]))
        #expect(r.simulatedEntitlementsPlist != nil)
        // Nested code first, the app last.
        #expect(r.items.map(\.path) == ["Frameworks/Kit.framework", "PlugIns/Widget.appex", ""])
        // The synthetic executable has no __entitlements section: a warning says so.
        #expect(r.issues.map(\.severity) == [.warning])
        #expect(r.issues.first?.message.contains("__TEXT,__entitlements") == true)
        #expect(r.logLines.first == "CodeSign \(app.path.replacingOccurrences(of: " ", with: "\\ ")) (in target 'Sample' from project 'Sample')")
        #expect(r.logLines.contains("    Signing Identity:     \"Sign to Run Locally\""))
        #expect(SignatureVerifier.check(app, digests: CodeSignerDigests.crypto).problems == [])
        let exe = try #require(MachOSignatureReader.read([UInt8](Data(contentsOf: app.appendingPathComponent("Sample")))).first)
        #expect(exe.codeDirectory.flags.contains(.adhoc))
        #expect(exe.entitlements == ["get-task-allow": .bool(true)])
    }

    @Test func notAllowedOrNoIdentitySkips() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-skip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try SyntheticBundle.iOSApp(in: dir)
        let signer = ProductSigner(environment: F.environment(store: F.store(dir), profiles: nil))
        let r = signer.sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "iphonesimulator27.2", extra: ["CODE_SIGNING_ALLOWED": "NO"])))
        #expect(r.status == .skipped)
        #expect(r.logLines.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: app.appendingPathComponent("_CodeSignature").path))
        let none = signer.sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "macosx27.2", extra: ["CODE_SIGN_IDENTITY": ""])))
        #expect(none.status == .skipped)
        let required = signer.sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "iphoneos27.2",
                                                                                          extra: ["CODE_SIGN_IDENTITY": "", "CODE_SIGNING_REQUIRED": "YES"])))
        #expect(required.status == .failed)
        #expect(required.issues.first?.message.hasPrefix("Code signing is required for product type 'Application' in SDK 'iphoneos27.2'") == true)
    }

    @Test func deviceBuildSignsWithTheIdentityAndEmbedsTheProfile() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-device")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try SyntheticBundle.iOSApp(in: dir)
        let store = F.store(dir)
        let id = try F.identity()
        try store.add(id)
        let profile = try F.profile(in: dir, certificate: id.certificate)
        let settings = F.settings(app, sdk: "iphoneos27.2", extra: ["DEVELOPMENT_TEAM": F.team])
        let r = ProductSigner(environment: F.environment(store: store, profiles: profile)).sign(ProductSigningRequest(product: app, settings: settings))
        #expect(r.issues == [])
        #expect(r.status == .signed)
        #expect(r.identityHash == id.certificate.sha1Hex)
        #expect(r.identityName == "Apple Development: Ycode Test (\(F.team))")
        #expect(r.profile?.name == "Ycode Test Development")
        #expect(r.signedEntitlements["application-identifier"] == .string("\(F.team).org.ycode.samples.sample"))
        #expect(r.signedEntitlements["get-task-allow"] == .bool(true))
        #expect(r.signedEntitlements["keychain-access-groups"] == .array([.string("\(F.team).org.ycode.samples.sample")]))
        #expect(FileManager.default.contents(atPath: app.appendingPathComponent("embedded.mobileprovision").path) == FileManager.default.contents(atPath: profile.path))
        #expect(r.logLines.contains("    Provisioning Profile: \"Ycode Test Development\""))
        #expect(r.logLines.contains("                          (11111111-2222-3333-4444-555555555555)"))
        #expect(SignatureVerifier.check(app, digests: CodeSignerDigests.crypto).problems == [])
        let exe = try #require(MachOSignatureReader.read([UInt8](Data(contentsOf: app.appendingPathComponent("Sample"))), digests: CodeSignerDigests.crypto).first)
        #expect(exe.codeDirectory.teamIdentifier == F.team)
        try CMSSignatureVerifier.verify(cms: exe.cms, codeDirectory: exe.codeDirectoryBlob)
        // Archives are not debuggable: no get-task-allow.
        let archive = ProductSigner(environment: F.environment(store: store, profiles: profile))
            .sign(ProductSigningRequest(product: app, settings: settings, debuggable: false))
        #expect(archive.signedEntitlements["get-task-allow"] == nil || archive.status == .failed)
    }

    @Test func deviceErrorsUseTheSpecTexts() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-errors")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try SyntheticBundle.iOSApp(in: dir)
        let signer = ProductSigner(environment: F.environment(store: F.store(dir), profiles: nil))
        let noTeam = signer.sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "iphoneos27.2")))
        #expect(noTeam.status == .failed)
        #expect(noTeam.issues == [SigningIssue(.error, "Signing for \"Sample\" requires a development team. Select a development team in the Signing & Capabilities editor.")])
        #expect(noTeam.issueLines.first?.hasPrefix("error: Signing for \"Sample\"") == true)
        #expect(noTeam.logLines.first?.hasPrefix("CodeSign ") == true)
        let noCert = signer.sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "iphoneos27.2", extra: ["DEVELOPMENT_TEAM": F.team])))
        #expect(noCert.issues.first?.message.hasPrefix("No signing certificate \"Apple Development\" found") == true)
        let missing = signer.sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "iphonesimulator27.2", extra: ["CODE_SIGN_ENTITLEMENTS": "Nope.entitlements"])))
        #expect(missing.status == .failed)
        #expect(missing.issues.first?.message.contains("Nope.entitlements") == true)
    }

    @Test func otherCodeSignFlagsAndExpansion() {
        let (flags, issues) = ProductSigningStep.flags(otherFlags: "--timestamp -o runtime,library --deep --frobnicate", hardenedRuntime: false)
        #expect(flags.contains(.runtime) && flags.contains(.libraryValidation))
        #expect(issues == [SigningIssue(.warning, "OTHER_CODE_SIGN_FLAGS: XIDE's signer ignores \"--frobnicate\".")])
        #expect(ProductSigningStep.flags(otherFlags: "", hardenedRuntime: true).0 == [.runtime])
        let s = ["PRODUCT_BUNDLE_IDENTIFIER": "org.ycode.My App", "TARGET_NAME": "Demo"]
        #expect(ProductSigningStep.expand("$(PRODUCT_BUNDLE_IDENTIFIER:rfc1034identifier).${TARGET_NAME:lower}.$(AppIdentifierPrefix)", s)
                == "org.ycode.My-App.demo.$(AppIdentifierPrefix)")
    }

    @Test func nestedCodeKeepsItsEntitlements() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-nested")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try SyntheticBundle.iOSApp(in: dir)
        // The extension's own target signed it first, with its entitlements.
        let appex = app.appendingPathComponent("PlugIns/Widget.appex")
        try BundleSigner.sign(appex, options: BundleSigningOptions(entitlements: ["": ["com.apple.security.application-groups": .array([.string("group.w")])]]))
        let r = ProductSigner(environment: F.environment(store: F.store(dir), profiles: nil))
            .sign(ProductSigningRequest(product: app, settings: F.settings(app, sdk: "macosx27.2", extra: ["CODE_SIGN_IDENTITY": "-"])))
        #expect(r.status == .signed)
        let w = try #require(MachOSignatureReader.read([UInt8](Data(contentsOf: appex.appendingPathComponent("Widget")))).first)
        #expect(w.entitlements?["com.apple.security.application-groups"] == .array([.string("group.w")]))
    }

    @Test func machOSectionFinder() throws {
        #expect(!MachOSections.hasSection(SyntheticMachO.file(), segment: "__TEXT", section: "__entitlements"))
        // A section header named __entitlements in __TEXT.
        var section = SyntheticMachO.name16("__entitlements") + SyntheticMachO.name16("__TEXT")
        section += [UInt8](repeating: 0, count: 80 - section.count)
        let seg = SyntheticMachO.segment("__TEXT", vmaddr: 0, vmsize: 0x4000, fileoff: 0, filesize: 0x4000, prot: 5, sections: [section])
        var header = SyntheticMachO.le32(0xFEED_FACF) + SyntheticMachO.le32(0x0100_000C) + SyntheticMachO.le32(0) + SyntheticMachO.le32(2)
        header += SyntheticMachO.le32(1) + SyntheticMachO.le32(UInt32(seg.count)) + SyntheticMachO.le32(0) + SyntheticMachO.le32(0)
        #expect(MachOSections.hasSection(header + seg, segment: "__TEXT", section: "__entitlements"))
    }
}

@Suite struct IdentityStoreTests {
    typealias F = SignBuildFixtures

    @Test func importListSignAndRemove() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-store")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = F.store(dir)
        #expect(store.identities() == [])
        let id = try F.identity()
        let added = try store.add(id)
        #expect(added.hash == id.certificate.sha1Hex)
        #expect(store.identities() == [id.certificate.signingIdentity])
        // The index is public; the key file is sealed (no PEM, no DER of the key in it).
        let sealed = try Data(contentsOf: store.directory.appendingPathComponent("\(added.hash).sealed"))
        #expect(sealed.range(of: Data(id.key.derRepresentation)) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        let back = try store.signer(for: added.hash)
        #expect(back.certificate == id.certificate)
        #expect(back.key.subjectPublicKeyInfo == id.key.subjectPublicKeyInfo)
        // The resolver's environment on Linux reads the same index (Foundation only).
        #expect(IdentityIndex.identities(in: store.directory).map(\.hash) == [added.hash])
        // Another store key cannot open it.
        let other = YcodeIdentityStore(directory: store.directory, keyProvider: .memory())
        _ = try other.keyProvider.key(create: true)
        #expect(throws: YcodeIdentityStore.StoreError.damaged("\(added.hash).sealed")) { try other.signer(for: added.hash) }
        try store.remove(added.hash)
        #expect(store.identities() == [])
        #expect(!FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("\(added.hash).sealed").path))
    }

    @Test func pkcs12ImportAndKeyFile() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-p12")
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let data = try CodeSignerTests.p12(dir, options: [], password: "s3cret") else { return }
        let keyFile = dir.appendingPathComponent("store/store.key")
        let store = YcodeIdentityStore(directory: dir.appendingPathComponent("store"), keyProvider: .keyFile(keyFile))
        #expect(throws: PKCS12Error.wrongPassword) { try store.importPKCS12(data, password: "nope") }
        #expect(store.identities() == [])
        let id = try store.importPKCS12(data, password: "s3cret")
        #expect(id.name == "Ycode P12 Test")
        #expect(id.team == "YCODEP12T1")
        let mode = try FileManager.default.attributesOfItem(atPath: keyFile.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // Nothing in the store holds the password.
        for name in try FileManager.default.contentsOfDirectory(atPath: store.directory.path) {
            let bytes = try Data(contentsOf: store.directory.appendingPathComponent(name))
            #expect(bytes.range(of: Data("s3cret".utf8)) == nil)
        }
        #expect(try store.signer(for: id.hash).certificate.commonName == "Ycode P12 Test")
    }
}

@Suite struct CodesignCompatibilityTests {
    typealias F = SignBuildFixtures

    @Test func parsesCodesignArguments() {
        let a = CodesignCompatibility.parse(["--force", "--sign", "-", "--entitlements", "/x.xcent", "--timestamp=none",
                                             "--generate-entitlement-der", "-o", "runtime", "/p/A.app"])
        #expect(a.values["--sign"] == "-")
        #expect(a.values["--entitlements"] == "/x.xcent")
        #expect(a.values["--timestamp"] == "none")
        #expect(a.values["-o"] == "runtime")
        #expect(a.flags == ["--force", "--generate-entitlement-der"])
        #expect(a.paths == ["/p/A.app"])
        #expect(CodesignCompatibility.handles(["--force"]))
        #expect(!CodesignCompatibility.handles(["sign", "x"]))
    }

    /// swift-build's order: each nested item when copied, then the product.
    @Test func signsLikeSwiftBuildsTasks() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-compat")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try SyntheticBundle.iOSApp(in: dir)
        let store = F.store(dir)
        let xcent = dir.appendingPathComponent("Sample.app.xcent")
        try PropertyListSerialization.data(fromPropertyList: ["get-task-allow": true], format: .xml, options: 0).write(to: xcent)
        let framework = app.appendingPathComponent("Frameworks/Kit.framework").path
        let appex = app.appendingPathComponent("PlugIns/Widget.appex").path
        #expect(CodesignCompatibility.run(["--force", "--sign", "-", "--preserve-metadata=identifier,entitlements", "--timestamp=none", framework], store: store) == 0)
        #expect(CodesignCompatibility.run(["--force", "--sign", "-", "--timestamp=none", "--generate-entitlement-der", appex], store: store) == 0)
        #expect(CodesignCompatibility.run(["--force", "--sign", "-", "--entitlements", xcent.path, "--timestamp=none",
                                           "--generate-entitlement-der", app.path], store: store) == 0)
        #expect(SignatureVerifier.check(app, digests: CodeSignerDigests.crypto).problems == [])
        let exe = try #require(MachOSignatureReader.read([UInt8](Data(contentsOf: app.appendingPathComponent("Sample")))).first)
        #expect(exe.entitlements == ["get-task-allow": .bool(true)])
        // An identity from the store, by hash.
        let id = try F.identity()
        try store.add(id)
        #expect(CodesignCompatibility.run(["--force", "--sign", id.certificate.sha1Hex, app.path], store: store) == 0)
        let signed = try #require(MachOSignatureReader.read([UInt8](Data(contentsOf: app.appendingPathComponent("Sample"))), digests: CodeSignerDigests.crypto).first)
        #expect(signed.codeDirectory.teamIdentifier == F.team)
        // An unknown identity is an error swift-build reports.
        #expect(CodesignCompatibility.run(["--force", "--sign", String(repeating: "A", count: 40), app.path], store: store) == 1)
    }
}

/// Apple's codesign checks what the build step signed (Mac only; run as a tool, never to sign).
@Suite struct ProductSigningCodesignTests {
    typealias F = SignBuildFixtures

    @Test(.enabled(if: CodesignVerificationTests.codesign != nil))
    func codesignAcceptsTheStepsOutput() throws {
        let dir = try SyntheticBundle.temporaryDirectory("signbuild-codesign")
        defer { try? FileManager.default.removeItem(at: dir) }
        // Simulator app, ad hoc.
        let sim = try SyntheticBundle.iOSApp(in: dir, name: "SimApp")
        let simResult = ProductSigner(environment: F.environment(store: F.store(dir), profiles: nil))
            .sign(ProductSigningRequest(product: sim, settings: F.settings(sim, sdk: "iphonesimulator27.2")))
        #expect(simResult.status == .signed)
        let r1 = CodesignVerificationTests.verify(sim)
        #expect(r1.status == 0, "\(r1.output)")
        // Device app, identity and profile.
        let dev = try SyntheticBundle.iOSApp(in: dir, name: "DevApp")
        let store = F.store(dir)
        let id = try F.identity()
        try store.add(id)
        let profile = try F.profile(in: dir, certificate: id.certificate)
        let devResult = ProductSigner(environment: F.environment(store: store, profiles: profile))
            .sign(ProductSigningRequest(product: dev, settings: F.settings(dev, sdk: "iphoneos27.2", extra: ["DEVELOPMENT_TEAM": F.team,
                                                                                                          "PRODUCT_BUNDLE_IDENTIFIER": "org.ycode.samples.devapp"])))
        #expect(devResult.issues == [])
        let r2 = CodesignVerificationTests.verify(dev)
        #expect(r2.status == 0, "\(r2.output)")
        let shown = run(CodesignVerificationTests.codesign!, ["-d", "--entitlements", "-", "--xml", dev.path])
        #expect(shown.output.contains("application-identifier"))
    }
}
