import Foundation
import Testing
import YcodeSigning
@testable import YcodeIOSKit

struct AppBuilderTests {
    @Test func readsTheManifest() throws {
        #expect(try AppManifest("version: 1\nbundleID: com.example.App\n").bundleID == "com.example.App")
        let m = try AppManifest("""
        # XIDE
        version: 1
        orgID: "com.example"   # quoted
        product: 'My App'
        iconPath: art/icon.png
        resources:
        - a#1.txt
        - "b c"
        extensions:
          - product: Widget
            infoPath: Widget/Info.plist
            resources: [x, y]
          - infoPath: Share.plist
            product: Share
            bundleID: com.example.app.share
        """)
        #expect(m.orgID == "com.example" && m.product == "My App" && m.iconPath == "art/icon.png" && m.resources == ["a#1.txt", "b c"])
        #expect(m.extensions == [.init(product: "Widget", infoPath: "Widget/Info.plist", resources: ["x", "y"]),
                                 .init(product: "Share", bundleID: "com.example.app.share", infoPath: "Share.plist")])
    }

    @Test(arguments: ["", "version: 2\nbundleID: a.b", "version: 1", "version: 1\nbundleID: &a b", "version: 1\nbundleID: a\n  b: c", "version: 1\nbundleID: a\nbundleID: b",
                      "version: 1\nbundleID: a\niconPath: x.jpg", "version: 1\nbundleID: a\nresources: x"])
    func refusesWhatItCannotRead(_ text: String) { #expect(throws: IOSKitError.self) { try AppManifest(text) } }

    static let package = try! JSONDecoder().decode(AppBuilder.PackageDescription.self, from: Data("""
        {"name":"P","platforms":[{"name":"ios","version":"17.0"}],"products":[{"name":"App","targets":["App"],"type":{"library":["automatic"]}},
        {"name":"Widget","targets":["W"],"type":{"library":["automatic"]}},{"name":"tool","targets":["t"],"type":{"executable":null}}]}
        """.utf8))

    @Test func namesTheAppAndItsExtensions() throws {
        let own = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "7", "NSExtension": ["NSExtensionPointIdentifier": "w"]], format: .xml, options: 0)
        let m = try AppManifest("version: 1\norgID: com.example\nproduct: App\niconPath: a/Icon.png\nextensions:\n- product: Widget\n  infoPath: w.plist")
        let p = try AppBuilder.products(m, Self.package) { #expect($0 == "w.plist"); return own }
        #expect(p.map(\.target) == ["App-App", "Widget-Extension"] && p[1].place == "PlugIns/Widget.appex")
        #expect(p[0].info["CFBundleIdentifier"] as? String == "com.example.App" && p[0].info["CFBundleIconFile"] as? String == "Icon" && p[0].info["MinimumOSVersion"] as? String == "17.0")
        #expect(p[1].info["CFBundleIdentifier"] as? String == "com.example.App.Widget" && p[1].info["CFBundleVersion"] as? String == "7" && p[1].info["CFBundlePackageType"] as? String == "XPC!")
        #expect(AppBuilder.wrapper(p).contains("\"_NSExtensionMain\""))
        #expect(throws: IOSKitError.self) { try AppBuilder.products(AppManifest("version: 1\nbundleID: a.b"), Self.package) { _ in own } }   // two libraries, none named
        #expect(throws: IOSKitError.self) { try AppBuilder.products(AppManifest("version: 1\nbundleID: a.b\nproduct: tool"), Self.package) { _ in own } }
    }

    @Test func packsWhatTheAppLoads() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("xide-app-\(UUID().uuidString)"), built = root.appendingPathComponent("built")
        defer { try? fm.removeItem(at: root) }
        func put(_ path: String) throws {
            let u = root.appendingPathComponent(path)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: u)
        }
        for f in ["built/App-App", "built/Widget-Extension", "built/P_App.bundle/a.txt", "built/Old_Old.bundle/b.txt", "built/libUsed.dylib", "built/libDeep.dylib", "built/libUnused.dylib",
                  "built/Kit.framework/Kit", "art/Icon.png", "xtool/App.app/stale"] { try put(f) }
        let loads = ["App-App": ["libUsed.dylib", "libswiftCore.dylib"], "Widget-Extension": ["Kit.framework"], "libUsed.dylib": ["libDeep.dylib", "libUsed.dylib"]]
        let m = try AppManifest("version: 1\nbundleID: a.b\nproduct: App\niconPath: art/Icon.png\nextensions: \n- product: Widget\n  infoPath: w")
        let products = try AppBuilder.products(m, Self.package) { _ in try PropertyListSerialization.data(fromPropertyList: [String: String](), format: .xml, options: 0) }
        let builder = AppBuilder(folder: root, release: false, sdk: IPhoneSDK(bundle: root), tools: IOSTools(swift: "", linker: "", macros: [], environment: [:]))
        let app = try builder.assemble(products, from: built, plan: "x/P_App.bundle/a.txt") { loads[$0.lastPathComponent] ?? [] }
        let files = (fm.enumerator(atPath: app.path)?.allObjects as? [String] ?? []).filter { var d: ObjCBool = false; return fm.fileExists(atPath: app.path + "/" + $0, isDirectory: &d) && !d.boolValue }
        #expect(files.map { $0.replacingOccurrences(of: "\\", with: "/") }.sorted() == ["App", "Frameworks/Kit.framework/Kit", "Frameworks/libDeep.dylib", "Frameworks/libUsed.dylib", "Icon.png", "Info.plist", "P_App.bundle/a.txt",
                                   "PlugIns/Widget.appex/Info.plist", "PlugIns/Widget.appex/P_App.bundle/a.txt", "PlugIns/Widget.appex/Widget"])
        #expect(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("xtool").path) == ["App.app"])
    }
}
