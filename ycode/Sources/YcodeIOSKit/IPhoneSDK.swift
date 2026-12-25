// The part of Xcode that building iPhone apps needs, taken from the .xip the
// user downloaded, as a Swift SDK for this computer's own Swift. Folder names
// are short: Windows programs may refuse paths over 260 characters.
//
// Links become copies, because Windows makes links only in developer mode.

import Foundation
import YcodeSubprocess

public struct IPhoneSDK: Sendable {
    /// The Swift SDK bundle.
    public var bundle: URL
    public static let triple = "arm64-apple-ios"

    public init(bundle: URL) { self.bundle = bundle }

    /// Where XIDE keeps it: %LOCALAPPDATA%/XIDE/ios, elsewhere ~/.local/share/xide/ios.
    public static func standard(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> IPhoneSDK {
        #if os(Windows)
        let base = URL(fileURLWithPath: environment["LOCALAPPDATA"] ?? NSHomeDirectory() + "/AppData/Local").appendingPathComponent("XIDE")
        #else
        let base = URL(fileURLWithPath: environment["XDG_DATA_HOME"] ?? NSHomeDirectory() + "/.local/share").appendingPathComponent("xide")
        #endif
        return IPhoneSDK(bundle: base.appendingPathComponent("ios/darwin.artifactbundle"))
    }

    /// The iOS version of the SDK; nil when there is none.
    public var version: String? {
        guard let d = try? Data(contentsOf: bundle.appendingPathComponent("iPhoneOS.sdk/SDKSettings.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o["Version"] as? String
    }

    /// What a complete SDK has; a missing one means the .xip had no iPhone part.
    static let needed = ["iPhoneOS.sdk/SDKSettings.json", "iPhoneOS.sdk/usr/lib", "swift/iphoneos", "swift/clang/lib/darwin/libclang_rt.ios.a"]

    public var isInstalled: Bool { Self.needed.allSatisfy { FileManager.default.fileExists(atPath: bundle.appendingPathComponent($0).path) } }

    // MARK: From the .xip

    private static let toolchain = "Toolchains/XcodeDefault.xctoolchain/usr/lib/"
    private static let taken = [("Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk", "iPhoneOS.sdk"), ("Platforms/iPhoneOS.platform/Developer/usr/lib", "lib"),
                                (toolchain + "swift/iphoneos", "swift/iphoneos"), (toolchain + "swift/apinotes", "swift/apinotes"),
                                (toolchain + "swift/shims", "swift/shims")]
    /// Manual pages, and modules that only Xcode's own compiler reads.
    private static let left = ["iPhoneOS.sdk/usr/share", "swift/iphoneos/prebuilt-modules"]

    /// The path inside Xcode's Developer folder.
    static func developerPath(_ path: String) -> String? {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true)[...]
        if parts.first == "." { parts = parts.dropFirst() }
        guard parts.count > 3, parts.first!.hasSuffix(".app"), parts.dropFirst().starts(with: ["Contents", "Developer"]) else { return nil }
        return parts.dropFirst(3).joined(separator: "/")
    }

    /// Where an item of the Developer folder goes in the bundle; nil when it is not needed.
    static func place(_ path: String) -> String? {
        if path.wholeMatch(of: /Toolchains\/XcodeDefault\.xctoolchain\/usr\/lib\/clang\/[^\/]+\/lib\/darwin\/libclang_rt\.ios\.a/) != nil {
            return "swift/clang/lib/darwin/libclang_rt.ios.a"
        }
        for (from, to) in taken where path == from || path.hasPrefix(from + "/") {
            let place = to + path.dropFirst(from.count)
            guard !left.contains(where: { place == $0 || place.hasPrefix($0 + "/") }), place.split(separator: "/").allSatisfy(isUsable) else { return nil }
            return place
        }
        return nil
    }

    /// A name that every system takes and that stays in its folder.
    static func isUsable(_ name: Substring) -> Bool {
        guard name != "..", !name.hasSuffix("."), !name.hasSuffix(" "),
              !name.unicodeScalars.contains(where: { $0.value < 32 || "<>:\"|?*\\".unicodeScalars.contains($0) }) else { return false }
        let stem = name.prefix { $0 != "." }.uppercased()
        return !["CON", "PRN", "AUX", "NUL"].contains(stem) && stem.wholeMatch(of: /(COM|LPT)[0-9]/) == nil
    }

    /// Where a link in the Developer folder leads, as a path in that folder.
    static func target(of link: String, _ to: String) -> String? {
        guard !to.hasPrefix("/") else { return nil }
        var parts = link.split(separator: "/").dropLast().map(String.init)
        for p in to.split(separator: "/") where p != "." {
            if p == ".." {
                guard parts.popLast() != nil else { return nil }
            } else { parts.append(String(p)) }
        }
        return parts.joined(separator: "/")
    }

    /// Unpacks the iPhone part of `xip` and puts it in place of an older one in one step.
    /// `swift` is the swift program whose compiler headers it gets.
    public func install(from xip: URL, swift: String, say: (String) -> Void) throws {
        let fm = FileManager.default
        let new = bundle.appendingPathExtension("new"), old = bundle.appendingPathExtension("old")
        try? fm.removeItem(at: new)
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: new) }

        let archive = try XcodeArchive(xip)
        var links: [(link: String, target: String)] = [], folders: Set<String> = [], percent = -1
        while let e = try archive.next() {
            if Int(archive.progress * 100) != percent {
                percent = Int(archive.progress * 100)
                say("[Unpacking] \(percent)%")
            }
            guard let path = Self.developerPath(e.path), let place = Self.place(path) else { continue }
            if e.isLink {
                if let t = Self.target(of: path, String(decoding: try archive.body(), as: UTF8.self)) { links.append((path, t)) }
            } else if e.isFile {
                let url = new.appendingPathComponent(place), folder = (place as NSString).deletingLastPathComponent
                if folders.insert(folder).inserted { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
                // Two names that differ only in case are one file on Windows: the first stays.
                guard !fm.fileExists(atPath: url.path) else { continue }
                try Data(try archive.body()).write(to: url)
            }
        }
        try Self.copyLinks(links, in: new)
        guard IPhoneSDK(bundle: new).isInstalled else {
            throw IOSKitError("This .xip has no iPhone SDK that XIDE can use. Download Xcode itself, not its command line tools.")
        }
        try IPhoneSDK(bundle: new).describe(swift: swift, linker: nil)

        say("[Finishing]")
        try? fm.removeItem(at: old)
        if fm.fileExists(atPath: bundle.path) { try fm.moveItem(at: bundle, to: old) }
        do { try fm.moveItem(at: new, to: bundle) } catch {
            if fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: bundle) }
            throw error
        }
        try? fm.removeItem(at: old)
    }

    /// Copies what each link leads to, those first that others wait for. Links to nothing that was taken are left out.
    static func copyLinks(_ links: [(link: String, target: String)], in folder: URL) throws {
        let fm = FileManager.default
        var waiting = links, moved = true
        while moved, !waiting.isEmpty {
            moved = false
            for (i, l) in waiting.enumerated().reversed() {
                guard let from = place(l.target), let to = place(l.link), !l.link.hasPrefix(l.target + "/"),
                      !waiting.contains(where: { $0.link.hasPrefix(l.target + "/") }) else { continue }
                let source = folder.appendingPathComponent(from), copy = folder.appendingPathComponent(to)
                guard fm.fileExists(atPath: source.path) else { continue }
                waiting.remove(at: i)
                moved = true
                guard !fm.fileExists(atPath: copy.path) else { continue }
                try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: copy)
            }
        }
    }

    // MARK: Its description for SwiftPM

    /// Writes the files that tell SwiftPM how to use the SDK, and gives it the headers of `swift`'s own
    /// clang. Called before each build too, because Swift or the linker may be newer than the SDK. Nothing is written twice.
    public func describe(swift: String, linker: String?) throws {
        let fm = FileManager.default
        func put(_ name: String, _ object: [String: Any]) throws {
            let d = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            let url = bundle.appendingPathComponent(name)
            if (try? Data(contentsOf: url)) != d { try d.write(to: url, options: .atomic) }
        }
        #if os(Windows)
        let host = "x86_64-unknown-windows-msvc"
        #elseif arch(arm64)
        let host = "aarch64-unknown-linux-gnu"
        #else
        let host = "x86_64-unknown-linux-gnu"
        #endif
        try put("info.json", ["schemaVersion": "1.0", "artifacts": ["darwin": ["type": "swiftSDK", "version": "0.0.1",
                                                                              "variants": [["path": ".", "supportedTriples": [host]]]]]])
        try put("swift-sdk.json", ["schemaVersion": "4.0", "targetTriples": [Self.triple: [
            "sdkRootPath": "iPhoneOS.sdk", "includeSearchPaths": ["lib"], "librarySearchPaths": ["lib"], "toolsetPaths": ["toolset.json"],
            "swiftResourcesPath": "swift", "swiftStaticResourcesPath": "swift"]]])
        if let linker {
            let bin = URL(fileURLWithPath: linker).deletingLastPathComponent()
            let suffix = linker.hasSuffix(".exe") ? ".exe" : ""
            try put("toolset.json", ["schemaVersion": "1.0", "rootPath": bin.path, "linker": ["path": "ld64.lld" + suffix], "librarian": ["path": "llvm-ar" + suffix],
                                     // Without its own -isysroot the linking clang takes SDKROOT, on Windows that of Windows, and the app would say that it was built with an old SDK.
                                     "swiftCompiler": ["extraCLIOptions": ["-Xfrontend", "-enable-cross-import-overlays", "-use-ld=lld", "-Xclang-linker", "-isysroot",
                                                                           "-Xclang-linker", bundle.appendingPathComponent("iPhoneOS.sdk").path]]])
        }

        let headers = URL(fileURLWithPath: swift).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lib/swift/clang/include").resolvingSymlinksInPath()
        let mark = bundle.appendingPathComponent("swift/clang/headers-from.txt"), copy = bundle.appendingPathComponent("swift/clang/include")
        guard (try? String(contentsOf: mark, encoding: .utf8)) != headers.path else { return }
        guard fm.fileExists(atPath: headers.path) else { throw IOSKitError("Swift's own headers were not found in \(headers.path). Install Swift again.") }
        try? fm.removeItem(at: copy)
        // Not copyItem: it keeps the owner, and only the administrator can do that for a Swift that belongs to the system.
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        for name in try fm.subpathsOfDirectory(atPath: headers.path) {
            let from = headers.appendingPathComponent(name), to = copy.appendingPathComponent(name)
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: from.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue { try fm.createDirectory(at: to, withIntermediateDirectories: true) } else { try Data(contentsOf: from).write(to: to) }
        }
        try Data(headers.path.utf8).write(to: mark)
    }
}
