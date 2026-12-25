// Builds a Swift package with an xtool.yml into an iPhone app, with this
// computer's own Swift: Windows has no xtool. What goes where in the app
// follows xtool's PackLib (https://github.com/xtool-org/xtool, Copyright (c)
// 2024 Kabir Oberai, MIT License; see THIRD_PARTY_NOTICES.md).

import Foundation
import YcodeMachO
import YcodeSigning
import YcodeSubprocess

public struct AppBuilder {
    /// The package's folder, with its xtool.yml.
    public var folder: URL
    public var release: Bool
    public var sdk: IPhoneSDK
    public var tools: IOSTools

    public init(folder: URL, release: Bool, sdk: IPhoneSDK, tools: IOSTools) {
        self.folder = folder
        self.release = release
        self.sdk = sdk
        self.tools = tools
    }

    /// An app, or an extension in it.
    struct Product {
        var name: String
        var isExtension: Bool
        var info: [String: Any]
        var icon: String?
        var resources: [String]
        var entitlements: String?

        var target: String { name + (isExtension ? "-Extension" : "-App") }
        /// Its folder in the app.
        var place: String { isExtension ? "PlugIns/\(name).appex" : "" }
    }

    struct PackageDescription: Decodable {
        struct Platform: Decodable { var name: String, version: String }
        struct Product: Decodable {
            struct Kind: Decodable { var library: [String]? }
            var name: String
            var type: Kind
        }
        struct Dependency: Decodable {}
        var platforms: [Platform]?
        var products: [Product]?
        var dependencies: [Dependency]?
    }

    /// Builds; `say` gets the compiler's lines and the stages. Returns the app: xtool/<name>.app in the folder.
    public func build(say: (String) -> Void) throws -> URL {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("xtool.yml"), encoding: .utf8) else {
            throw IOSKitError("There is no xtool.yml in \(folder.path).")
        }
        let manifest = try AppManifest(text)
        guard sdk.isInstalled else { throw IOSKitError("The iPhone SDK is not installed. Choose Set Up in the iPhone panel.") }
        try sdk.describe(swift: tools.swift, linker: tools.linker)

        say("[Planning]")
        // (Only its standard output is the description; SwiftPM reports downloads on the other.)
        let described = try Subprocess.run(tools.swift, ["package", "--package-path", folder.path, "describe", "--type", "json"], environment: tools.environment)
        guard described.status == 0, let start = described.stdout.firstIndex(of: UInt8(ascii: "{")) else {
            String(decoding: described.stderr, as: UTF8.self).split(whereSeparator: \.isNewline).forEach { say(String($0)) }
            throw IOSKitError("The package could not be read.")
        }
        let package = try JSONDecoder().decode(PackageDescription.self, from: described.stdout[start...])
        let products = try Self.products(manifest, package) { try Data(contentsOf: folder.appendingPathComponent($0)) }

        let wrapper = folder.appendingPathComponent("xtool/.xtool-tmp")
        try writeWrapper(products, at: wrapper)
        if package.dependencies?.isEmpty == false {
            say("[Resolving]")
            guard try tools.run(tools.swift, ["package", "--package-path", folder.path, "resolve"], in: folder, line: say) == 0 else { throw IOSKitError("The packages that this one uses could not be fetched.") }
        }
        // The versions that the package itself uses.
        let pins = "Package.resolved"
        try? FileManager.default.removeItem(at: wrapper.appendingPathComponent(pins))
        if let own = try? Data(contentsOf: folder.appendingPathComponent(pins)) { try own.write(to: wrapper.appendingPathComponent(pins)) }
        let configuration = release ? "release" : "debug"
        let arguments = ["build", "--configuration", configuration, "--build-system", "native", "--package-path", wrapper.path,
                         "--scratch-path", folder.appendingPathComponent(".build").path, "--swift-sdks-path", sdk.bundle.deletingLastPathComponent().path,
                         "--swift-sdk", IPhoneSDK.triple,
                         // The wrapper needs less than the package itself: resolving again would drop the rest of its pins.
                         "--disable-automatic-resolution"] + tools.macros.flatMap { ["-Xswiftc", $0] }
        say("[Building]")
        let status = try tools.run(tools.swift, arguments, in: folder) { if !$0.contains("--build-system native") { say($0) } }
        guard status == 0 else { throw IOSKitError("The build failed.") }

        say("[Packing]")
        let built = folder.appendingPathComponent(".build/\(IPhoneSDK.triple)/\(configuration)")
        let plan = (try? String(contentsOf: folder.appendingPathComponent(".build/\(configuration).yaml"), encoding: .utf8)) ?? ""
        return try assemble(products, from: built, plan: plan, libraries: Self.libraries)
    }

    /// The app and its extensions, with their Info.plist. `read` reads a file of the project.
    static func products(_ m: AppManifest, _ package: PackageDescription, read: (String) throws -> Data) throws -> [Product] {
        let libraries = (package.products ?? []).filter { $0.type.library == ["automatic"] }.map(\.name)
        func library(_ name: String?) throws -> String {
            if let name {
                guard libraries.contains(name) else { throw IOSKitError("xtool.yml names the product \u{201C}\(name)\u{201D}, but Package.swift has no such library.") }
                return name
            }
            guard libraries.count == 1 else {
                throw IOSKitError(libraries.isEmpty ? "Package.swift has no library product: the app must be one."
                                  : "Package.swift has more than one library. Name the app's with \u{201C}product:\u{201D} in xtool.yml.")
            }
            return libraries[0]
        }
        let minimum = package.platforms?.first { $0.name == "ios" }?.version ?? "13.0"
        func info(_ name: String, _ id: String, _ file: String?, _ more: [String: Any]) throws -> [String: Any] {
            var i: [String: Any] = ["CFBundleInfoDictionaryVersion": "6.0", "CFBundleDevelopmentRegion": "en", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0.0",
                                    "MinimumOSVersion": minimum, "CFBundleIdentifier": id, "CFBundleName": name, "CFBundleExecutable": name, "CFBundleDisplayName": name]
            i.merge(more) { $1 }
            if let file {
                guard let own = try PropertyListSerialization.propertyList(from: read(file), format: nil) as? [String: Any] else { throw IOSKitError("\(file) is not a property list with keys.") }
                i.merge(own) { $1 }
            }
            return i
        }

        let app = try library(m.product), id = m.bundleID ?? "\(m.orgID!).\(app)"
        let portrait = "UIInterfaceOrientationPortrait"
        var main = try info(app, id, m.infoPath, [
            "CFBundlePackageType": "APPL", "UIDeviceFamily": [1, 2], "UILaunchScreen": [String: Any](), "UISupportedInterfaceOrientations": [portrait],
            "UISupportedInterfaceOrientations~ipad": [portrait, portrait + "UpsideDown", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]])
        main["UIRequiredDeviceCapabilities"] = ["arm64"]
        main["LSRequiresIPhoneOS"] = true
        main["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
        if let icon = m.iconPath { main["CFBundleIconFile"] = ((icon as NSString).lastPathComponent as NSString).deletingPathExtension }
        return try [Product(name: app, isExtension: false, info: main, icon: m.iconPath, resources: m.resources, entitlements: m.entitlementsPath)] + m.extensions.map { e in
            let name = try library(e.product)
            return Product(name: name, isExtension: true,
                           info: try info(name, e.bundleID ?? "\(id).\(name)", e.infoPath, ["CFBundlePackageType": "XPC!", "NSExtension": [String: Any]()]),
                           icon: nil, resources: e.resources, entitlements: e.entitlementsPath)
        }
    }

    /// SwiftPM links programs, not iPhone apps: a second package turns each library into one.
    static func wrapper(_ products: [Product]) -> String {
        let minimum = products[0].info["MinimumOSVersion"] as? String ?? "13.0"
        let targets = products.map { p in
            // iOS keeps Swift's own libraries in /usr/lib/swift.
            var flags = ["-rpath", "/usr/lib/swift", "-rpath", "@executable_path/Frameworks"]
            if p.isExtension { flags += ["-e", "_NSExtensionMain", "-rpath", "@executable_path/../../Frameworks"] }
            let list = flags.flatMap { ["-Xlinker", $0] }.map { "\"\($0)\"" }.joined(separator: ", ")
            return """
                    .executableTarget(name: "\(p.target)", dependencies: [.product(name: "\(p.name)", package: "RootPackage")],
                                      linkerSettings: [\(p.isExtension ? ".linkedFramework(\"Foundation\"), " : "").unsafeFlags([\(list)])]),
            """
        }
        return """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(
            name: "\(products[0].name)-Builder",
            platforms: [.iOS("\(minimum)")],
            dependencies: [.package(name: "RootPackage", path: "../..")],
            targets: [
        \(targets.joined(separator: "\n"))
            ]
        )

        """
    }

    private func writeWrapper(_ products: [Product], at wrapper: URL) throws {
        let fm = FileManager.default
        // (Written only when it changes: SwiftPM reads a new manifest again.)
        func put(_ path: String, _ text: String) throws {
            let url = wrapper.appendingPathComponent(path)
            if (try? Data(contentsOf: url)) == Data(text.utf8) { return }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let sources = wrapper.appendingPathComponent("Sources"), targets = products.map(\.target)
        for old in (try? fm.contentsOfDirectory(atPath: sources.path)) ?? [] where !targets.contains(old) { try fm.removeItem(at: sources.appendingPathComponent(old)) }
        for t in targets { try put("Sources/\(t)/stub.c", "") }
        try put("Package.swift", Self.wrapper(products))
    }

    /// What a Mach-O file loads from the app: "libX.dylib", "X.framework".
    static func libraries(_ file: URL) throws -> [String] {
        let f = try MachOFile(contentsOf: file)
        return try Set(f.slices.flatMap { try MachOImage(f.reader, at: $0.offset).dylibs.map(\.path) }).filter { $0.hasPrefix("@rpath/") }
            .map { String($0.dropFirst(7).prefix { $0 != "/" }) }.sorted()
    }

    /// Puts the app together from what SwiftPM built. `plan` is SwiftPM's build plan: a resource bundle that is not in it is left over from an older build.
    func assemble(_ products: [Product], from built: URL, plan: String, libraries: (URL) throws -> [String]) throws -> URL {
        let fm = FileManager.default
        let app = folder.appendingPathComponent("xtool/\(products[0].name).app"), new = folder.appendingPathComponent("xtool/.\(products[0].name).new")
        try? fm.removeItem(at: new)
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: new) }

        let bundles = try fm.contentsOfDirectory(atPath: built.path).filter { $0.hasSuffix(".bundle") && plan.contains($0) }.sorted()
        var wanted: [String] = [], entitlements: [String: Entitlements] = [:]
        for p in products {
            let place = p.isExtension ? new.appendingPathComponent(p.place) : new
            try fm.createDirectory(at: place, withIntermediateDirectories: true)
            let program = built.appendingPathComponent(p.target)
            try fm.copyItem(at: program, to: place.appendingPathComponent(p.name))
            wanted += try libraries(program)
            // shortcut: an extension gets every bundle, not only its own; read the package graph when size matters.
            for b in bundles { try fm.copyItem(at: built.appendingPathComponent(b), to: place.appendingPathComponent(b)) }
            for r in p.resources + [p.icon].compactMap({ $0 }) {
                let source = folder.appendingPathComponent(r)
                guard fm.fileExists(atPath: source.path) else { throw IOSKitError("xtool.yml names \(r), which is not in the project.") }
                try fm.copyItem(at: source, to: place.appendingPathComponent(source.lastPathComponent))
            }
            try PropertyListSerialization.data(fromPropertyList: p.info, format: .xml, options: 0).write(to: place.appendingPathComponent("Info.plist"))
            if let e = p.entitlements { entitlements[p.place] = try Entitlements.fromPropertyList(Data(contentsOf: folder.appendingPathComponent(e))) }
        }

        // The app's libraries, and what those load. (One that SwiftPM did not build is iOS's own.)
        var done: Set<String> = []
        while let name = wanted.popLast() {
            let source = built.appendingPathComponent(name)
            guard done.insert(name).inserted, fm.fileExists(atPath: source.path) else { continue }
            let copy = new.appendingPathComponent("Frameworks/\(name)")
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: copy)
            wanted += try libraries(name.hasSuffix(".framework") ? source.appendingPathComponent(String(name.dropLast(10))) : source)
        }
        // Signed for nobody, so that the entitlements are in the app when it is signed to install it.
        if !entitlements.isEmpty { try BundleSigner.sign(new, options: BundleSigningOptions(entitlements: entitlements)) }

        try? fm.removeItem(at: app)
        try fm.moveItem(at: new, to: app)
        return app
    }
}
