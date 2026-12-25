import Foundation
import Testing
@testable import YcodeAssetCatalog
@testable import YcodeIOSKit

/// The .xip reader and what it keeps, with small archives made here.
struct IPhoneSDKTests {
    static let developer = "./Xcode.app/Contents/Developer/"
    static let sdk = developer + "Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/"
    static let toolchain = developer + "Toolchains/XcodeDefault.xctoolchain/usr/lib/"

    /// `linked`: the entries that are one file with several names.
    static func cpio(_ entries: [(path: String, mode: Int, body: String)], linked: [Int] = []) -> [UInt8] {
        func octal(_ v: Int, _ n: Int) -> String { let s = String(v, radix: 8); return String(repeating: "0", count: n - s.count) + s }
        var out = ""
        for (i, e) in (entries + [("TRAILER!!!", 0, "")]).enumerated() {
            let (file, names) = linked.contains(i) ? (5, linked.count) : (0, 1)
            let sizes = octal(e.path.utf8.count + 1, 6) + octal(e.body.utf8.count, 11)
            out += "070707\(octal(file, 12))\(octal(e.mode, 6))\(octal(0, 12))\(octal(names, 6))\(octal(0, 17))\(sizes)\(e.path)\0\(e.body)"
        }
        return Array(out.utf8)
    }

    static func be(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }

    static func xip(_ cpio: [UInt8], chunk: Int = 100) -> Data {
        var pbzx = Array("pbzx".utf8) + be(chunk, 8)
        for i in stride(from: 0, to: cpio.count, by: chunk) {
            let part = cpio[i..<min(i + chunk, cpio.count)]
            pbzx += be(part.count, 8) + be(part.count, 8) + part
        }
        let toc = """
        <?xml version="1.0"?><xar><toc><checksum style="sha1"><offset>0</offset><size>20</size></checksum>
        <file id="1"><data><length>5</length><offset>20</offset><size>5</size></data><name>Metadata</name></file>
        <file id="2"><data><length>\(pbzx.count)</length><offset>25</offset><size>\(pbzx.count)</size></data><type>file</type><name>Content</name></file></toc></xar>
        """
        let packed = Zlib.compress(Array(toc.utf8))
        return Data(Array("xar!".utf8) + be(28, 2) + be(1, 2) + be(packed.count, 8) + be(toc.utf8.count, 8) + be(1, 4) + packed + [UInt8](repeating: 7, count: 25) + pbzx)
    }

    /// A folder for one test, with a Swift that has only the headers.
    static func folder() throws -> (root: URL, swift: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xide-sdk-\(UUID().uuidString)")
        let headers = root.appendingPathComponent("swift/usr/lib/swift/clang/include")
        try FileManager.default.createDirectory(at: headers, withIntermediateDirectories: true)
        try Data("own".utf8).write(to: headers.appendingPathComponent("stdarg.h"))
        return (root, root.appendingPathComponent("swift/usr/bin/swift").path)
    }

    static let complete: [(path: String, mode: Int, body: String)] = [
        (sdk + "SDKSettings.json", 0o100644, "{\"Version\":\"27.2\"}"), (sdk + "usr/lib/libobjc.tbd", 0o100644, "objc"),
        (toolchain + "swift/iphoneos/layouts-arm64.yaml", 0o100644, "layouts"), (toolchain + "clang/21/lib/darwin/libclang_rt.ios.a", 0o100644, "rt"),
    ]

    @Test func keepsTheIPhonePartOnly() throws {
        let (root, swift) = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let entries = [(".", 0o040755, ""), (Self.sdk + "usr/share/man/a.1", 0o100644, "man"), (Self.developer + "usr/bin/xcodebuild", 0o100755, "no")] + Self.complete + [
            (Self.toolchain + "swift/iphoneos/prebuilt-modules/Swift.swiftmodule", 0o100644, "no"),
            (Self.toolchain + "clang/21/lib/darwin/libclang_rt.osx.a", 0o100644, "no"),
            // Outside the bundle, or a name that Windows cannot have.
            (Self.sdk + "../../../../../../../../../../escaped", 0o100644, "no"), (Self.sdk + "aux.h", 0o100644, "no"), (Self.sdk + "a:b", 0o100644, "no"),
            // A link to a folder that itself has a link, and links that lead nowhere or in a circle.
            (Self.sdk + "B", 0o120755, "./A"), (Self.sdk + "A/file", 0o100644, "text"), (Self.sdk + "A/link", 0o120755, "../usr/lib/libobjc.tbd"),
            (Self.sdk + "up", 0o120755, "../../../../../../../../../../../etc"), (Self.sdk + "root", 0o120755, "/etc"), (Self.sdk + "me", 0o120755, "me"), (Self.sdk + "A/in", 0o120755, "../A"),
        ]
        let xip = root.appendingPathComponent("Xcode.xip")
        try Self.xip(Self.cpio(entries)).write(to: xip)
        let target = IPhoneSDK(bundle: root.appendingPathComponent("out/darwin.artifactbundle"))
        #expect(!target.isInstalled && target.version == nil)
        var said: [String] = []
        try target.install(from: xip, swift: swift) { said.append($0) }

        #expect(target.isInstalled && target.version == "27.2")
        #expect(said.contains { $0.hasPrefix("[Unpacking] ") })
        let base = target.bundle.resolvingSymlinksInPath().path + "/"
        let files = (FileManager.default.enumerator(at: target.bundle, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .map { $0.resolvingSymlinksInPath() }.filter { !$0.hasDirectoryPath }.map { String($0.path.dropFirst(base.count)) }.sorted()
        #expect(files == ["iPhoneOS.sdk/A/file", "iPhoneOS.sdk/A/link", "iPhoneOS.sdk/SDKSettings.json", "iPhoneOS.sdk/usr/lib/libobjc.tbd", "info.json",
                          "swift-sdk.json", "swift/clang/headers-from.txt", "swift/clang/include/stdarg.h", "swift/clang/lib/darwin/libclang_rt.ios.a", "swift/iphoneos/layouts-arm64.yaml"]
                || files.contains("iPhoneOS.sdk/B/file"))
        #expect(try String(contentsOf: target.bundle.appendingPathComponent("iPhoneOS.sdk/A/link"), encoding: .utf8) == "objc")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("out").path) == ["darwin.artifactbundle"])
    }

    @Test func copiesLinkedFoldersCompletely() throws {
        let (root, swift) = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let entries = Self.complete + [(Self.sdk + "B", 0o120755, "A"), (Self.sdk + "A/file", 0o100644, "text"), (Self.sdk + "A/link", 0o120755, "file")]
        let xip = root.appendingPathComponent("Xcode.xip")
        try Self.xip(Self.cpio(entries), chunk: 7).write(to: xip)
        let target = IPhoneSDK(bundle: root.appendingPathComponent("darwin.artifactbundle"))
        // Twice: the second replaces the first.
        for _ in 0..<2 { try target.install(from: xip, swift: swift) { _ in } }
        #expect(try String(contentsOf: target.bundle.appendingPathComponent("iPhoneOS.sdk/B/link"), encoding: .utf8) == "text")
    }

    /// Xcode's archive has the content of a file with several names only at the first, which may be of another platform.
    @Test func aFileWithSeveralNamesKeepsItsContent() throws {
        let (root, swift) = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        func entries(_ filler: String) -> [(path: String, mode: Int, body: String)] {
            [(Self.developer + "Platforms/MacOSX.platform/a.h", 0o100644, "content"), (Self.sdk + "a.h", 0o100644, filler)] + Self.complete + [(Self.sdk + "b.h", 0o100644, filler)]
        }
        let xip = root.appendingPathComponent("Xcode.xip"), target = IPhoneSDK(bundle: root.appendingPathComponent("darwin.artifactbundle"))
        let names = [0, 1, 2 + Self.complete.count]
        try Self.xip(Self.cpio(entries("filler."), linked: names)).write(to: xip)
        try target.install(from: xip, swift: swift) { _ in }
        for name in ["a.h", "b.h"] { #expect(try String(contentsOf: target.bundle.appendingPathComponent("iPhoneOS.sdk/" + name), encoding: .utf8) == "content") }
        try Self.xip(Self.cpio(entries("other size"), linked: names)).write(to: xip)
        #expect(throws: IOSKitError.self) { try target.install(from: xip, swift: swift) { _ in } }
    }

    @Test func damagedFilesLeaveTheOldSDK() throws {
        let (root, swift) = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let xip = root.appendingPathComponent("Xcode.xip"), whole = Self.xip(Self.cpio(Self.complete))
        try whole.write(to: xip)
        let target = IPhoneSDK(bundle: root.appendingPathComponent("darwin.artifactbundle"))
        try target.install(from: xip, swift: swift) { _ in }
        for bad in [whole.dropLast(150), Data("no archive".utf8), Self.xip(Self.cpio([(Self.sdk + "SDKSettings.json", 0o100644, "{}")]))] {
            try Data(bad).write(to: xip)
            #expect(throws: (any Error).self) { try target.install(from: xip, swift: swift) { _ in } }
            #expect(target.version == "27.2")
        }
        #expect(!FileManager.default.fileExists(atPath: target.bundle.path + ".new"))
    }

    @Test func descriptionFollowsTheTools() throws {
        let (root, swift) = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("swift/clang"), withIntermediateDirectories: true)
        try IPhoneSDK(bundle: bundle).describe(swift: swift, linker: "/opt/llvm/bin/ld64.lld")
        let toolset = try JSONSerialization.jsonObject(with: Data(contentsOf: bundle.appendingPathComponent("toolset.json"))) as? [String: Any]
        #expect(toolset?["rootPath"] as? String == "/opt/llvm/bin" || toolset?["rootPath"] as? String == "C:/opt/llvm/bin")
        // The linking clang must not take another SDK from SDKROOT.
        let options = (toolset?["swiftCompiler"] as? [String: [String]])?["extraCLIOptions"] ?? []
        #expect(options.contains("-isysroot") && options.last?.hasSuffix("/b/iPhoneOS.sdk") == true)
    }
}
