import Foundation
import Testing
import YcodeCodeSigner
import YcodeProvisioning
import YcodeSigning
@testable import YcodeIOSKit

/// Against an App Store Connect in memory, with a certificate made in the test. Nothing reaches Apple or a key store.
struct AppSignerTests {
    /// A small arm64 program: __TEXT, __LINKEDIT, no signature.
    static func program() -> [UInt8] {
        func le(_ v: UInt64, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }
        func name(_ s: String) -> [UInt8] { Array(s.utf8) + [UInt8](repeating: 0, count: 16 - s.utf8.count) }
        func segment(_ n: String, address: UInt64, size: UInt64, offset: UInt64, fileSize: UInt64, sections: [UInt8] = []) -> [UInt8] {
            var c: [UInt8] = le(0x19, 4) + le(UInt64(72 + sections.count), 4) + name(n)
            c += le(address, 8) + le(size, 8) + le(offset, 8) + le(fileSize, 8)
            c += le(5, 4) + le(5, 4) + le(sections.isEmpty ? 0 : 1, 4) + le(0, 4)
            return c + sections
        }
        var section: [UInt8] = name("__text") + name("__TEXT") + le(0x1_0000_3000, 8) + le(16, 8)
        section += le(0x3000, 4) + le(2, 4) + [UInt8](repeating: 0, count: 24)
        let commands = segment("__TEXT", address: 0x1_0000_0000, size: 0x4000, offset: 0, fileSize: 0x4000, sections: section)
            + segment("__LINKEDIT", address: 0x1_0000_4000, size: 0x4000, offset: 0x4000, fileSize: 0x80)
        var b: [UInt8] = le(0xFEED_FACF, 4) + le(0x0100_000C, 4) + le(0, 4) + le(2, 4)
        b += le(2, 4) + le(UInt64(commands.count), 4) + le(0x85, 4) + le(0, 4) + commands
        return b + [UInt8](repeating: 0, count: 0x4080 - b.count)
    }

    static func app(in folder: URL) throws -> URL {
        let app = folder.appendingPathComponent("Payload/A.app")
        for (path, id) in [("", "com.example.a"), ("PlugIns/W.appex", "com.example.a.w")] {
            let bundle = path.isEmpty ? app : app.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "P", "CFBundlePackageType": path.isEmpty ? "APPL" : "XPC!"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: bundle.appendingPathComponent("Info.plist"))
            try Data(program()).write(to: bundle.appendingPathComponent("P"))
        }
        let memory: Entitlements = ["com.apple.developer.kernel.increased-memory-limit": .bool(true)]
        try BundleSigner.sign(app, options: BundleSigningOptions(entitlements: ["": memory], digests: CodeSignerDigests.crypto))
        return app
    }

    static func signer(_ fake: FakeAppStoreConnect, in folder: URL) -> AppSigner {
        AppSigner(service: AppStoreConnectProvisioning(keyID: "TEST", transport: fake, token: { "test" }), team: "ABCDE12345",
                  keys: YcodeIdentityStore(directory: folder.appendingPathComponent("keys"), keyProvider: .memory()), profiles: folder.appendingPathComponent("profiles"))
    }

    @Test func signsAnAppAndItsExtension() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xide-sign-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try Self.app(in: folder), fake = FakeAppStoreConnect(), signer = Self.signer(fake, in: folder)
        for _ in 1...2 {
            try await signer.sign(app, for: .init(name: "Test", udid: "00008130-0000000000000001")) { _ in }
            #expect(SignatureVerifier.check(app).problems == [])
            for (path, id) in [("", "XTL-ABCDE12345.com.example.a"), ("PlugIns/W.appex", "XTL-ABCDE12345.com.example.a.w")] {
                let bundle = path.isEmpty ? app : app.appendingPathComponent(path)
                #expect(BundleLayout(bundle).bundleIdentifier == id)
                let code = try #require(try MachOSignatureReader.read([UInt8](Data(contentsOf: bundle.appendingPathComponent("P")))).first)
                #expect(code.entitlements?["application-identifier"]?.stringValue == "ABCDE12345.\(id)" && !code.cms.isEmpty)
                #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("embedded.mobileprovision").path))
            }
        }
        let calls = fake.recordedCalls
        // The second time everything is there already, and nothing was ever taken away.
        #expect(calls.filter { $0.method == "POST" && $0.path == "certificates" }.count == 1)
        #expect(calls.filter { $0.method == "POST" && $0.path == "profiles" }.count == 2)
        #expect(calls.contains { $0.body?.contains("INCREASED_MEMORY_LIMIT") == true } && !calls.contains { $0.method == "DELETE" })
    }

    @Test func movesKeychainGroupsToTheTeam() {
        let signer = Self.signer(FakeAppStoreConnect(), in: FileManager.default.temporaryDirectory)
        let old: Entitlements = ["application-identifier": .string("OLDTEAM123.com.example.a"),
                                 "keychain-access-groups": .array(["OLDTEAM123.com.example.a", "OLDTEAM123.shared", "$(AppIdentifierPrefix)x", "com.other"].map { .string($0) })]
        #expect(signer.entitlements(old, id: "com.example.a")["keychain-access-groups"]?.strings
            == ["ABCDE12345.com.example.a", "ABCDE12345.shared", "ABCDE12345.x", "ABCDE12345.com.other"])
        #expect(signer.identifier(signer.identifier("a.b")) == "XTL-ABCDE12345.a.b")
    }
}
