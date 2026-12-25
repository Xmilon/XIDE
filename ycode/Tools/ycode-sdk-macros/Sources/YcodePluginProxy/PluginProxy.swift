// A relay between the Swift compiler and the toolchain's plug-in server, for
// macro modules whose open-source implementation ships with the Swift
// toolchain for Linux but writes Linux module names into its expansions.
//
// Foundation's `#Predicate` and `#Expression` (module FoundationMacros, open
// source in swift-foundation) expand on Linux to code that names
// `FoundationEssentials`, the Linux home of `Predicate`; the same macros in
// Apple's SDK name `Foundation`, which is where an iOS app finds them. The
// relay loads the toolchain's `libFoundationMacros.so` into
// `swift-plugin-server`, forwards the compiler's requests and renames the
// module in the answers.
//
// Wire format (swift-syntax's SwiftCompilerPluginMessageHandling, open
// source): each message is an 8-byte little-endian length and that many
// bytes of JSON, `{"<case>": {<arguments>}}`.
import Foundation

public enum PluginWire {
    /// Reads exactly `count` bytes from `file`, or nil at its end.
    public static func read(_ file: FileHandle, count: Int) -> Data? {
        var bytes = Data()
        while bytes.count < count {
            guard let more = try? file.read(upToCount: count - bytes.count), !more.isEmpty else { return nil }
            bytes += more
        }
        return bytes
    }

    /// One message's JSON from `file`, or nil at its end.
    public static func readMessage(_ file: FileHandle) -> Data? {
        guard let header = read(file, count: 8) else { return nil }
        let count = header.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        guard count < 1 << 31 else { return nil }
        if count == 0 { return Data() }
        return read(file, count: Int(count))
    }

    /// Writes one message; false when the other end has gone.
    @discardableResult
    public static func writeMessage(_ file: FileHandle, _ json: Data) -> Bool {
        let length = withUnsafeBytes(of: UInt64(json.count).littleEndian) { Data($0) }
        return (try? file.write(contentsOf: length + json)) != nil
    }

    /// The message's case name (`getCapability`, `expandMacroResult`, …).
    public static func kind(_ json: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any])?.keys.first
    }
}

public enum ModuleRename {
    /// The answer with `from` renamed to `to` in every expanded source
    /// (`expandMacroResult`, and the older per-role results).
    public static func rewrite(_ json: Data, from: String, to: String) -> Data {
        guard var message = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let kind = message.keys.first, var body = message[kind] as? [String: Any] else { return json }
        func rename(_ source: String) -> String { source.replacingOccurrences(of: from, with: to) }
        switch kind {
        case "expandMacroResult", "expandFreestandingMacroResult":
            if let source = body["expandedSource"] as? String { body["expandedSource"] = rename(source) }
        case "expandAttachedMacroResult":
            if let sources = body["expandedSources"] as? [String] { body["expandedSources"] = sources.map(rename) }
        default:
            return json
        }
        message[kind] = body
        return (try? JSONSerialization.data(withJSONObject: message)) ?? json
    }

    /// The capability answer without optional features (the relay serves
    /// one module and loads no other library).
    public static func plainCapability(_ json: Data) -> Data {
        guard var message = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              var body = message["getCapabilityResult"] as? [String: Any],
              var capability = body["capability"] as? [String: Any] else { return json }
        capability.removeValue(forKey: "features")
        body["capability"] = capability
        message["getCapabilityResult"] = body
        return (try? JSONSerialization.data(withJSONObject: message)) ?? json
    }
}

/// Where the toolchain's plug-in server and a macro library are.
public struct ToolchainPlugins: Equatable {
    public var server: String
    public var library: String

    public init(server: String, library: String) {
        self.server = server
        self.library = library
    }

    /// From the environment (`YCODE_SWIFT_PLUGIN_SERVER`,
    /// `YCODE_FOUNDATION_MACROS_LIBRARY`), else next to the compiler that
    /// started this process (`<toolchain>/bin/swift-frontend`: the server in
    /// `bin/`, the library in `lib/swift/host/plugins/`; on Windows both are in `bin\`).
    public static func locate(library name: String, environment: [String: String], compiler: String?) -> ToolchainPlugins? {
        if let server = environment["YCODE_SWIFT_PLUGIN_SERVER"], let library = environment["YCODE_FOUNDATION_MACROS_LIBRARY"] {
            return ToolchainPlugins(server: server, library: library)
        }
        guard let compiler else { return nil }
        let bin = (compiler as NSString).deletingLastPathComponent
        #if os(Windows)
        let server = bin + "\\swift-plugin-server.exe", plugins = bin + "\\"
        #else
        let server = bin + "/swift-plugin-server", plugins = (bin as NSString).deletingLastPathComponent + "/lib/swift/host/plugins/"
        #endif
        return ToolchainPlugins(server: environment["YCODE_SWIFT_PLUGIN_SERVER"] ?? server,
                                library: environment["YCODE_FOUNDATION_MACROS_LIBRARY"] ?? plugins + name)
    }
}
