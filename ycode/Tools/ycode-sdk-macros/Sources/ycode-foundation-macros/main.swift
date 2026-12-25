// ycode-foundation-macros: Foundation's #Predicate and #Expression for iOS
// builds on Linux, through the toolchain's own open-source FoundationMacros
// (see YcodePluginProxy/PluginProxy.swift).
//
//     -load-plugin-executable <path>/ycode-foundation-macros#FoundationMacros
import Foundation
import YcodePluginProxy
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ycode-foundation-macros: \(message)\n".utf8))
    exit(1)
}

#if os(Windows)
/// The first `swift-frontend.exe` in PATH: XIDE starts the compiler with its toolchain there.
let compiler = (ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? "").split(separator: ";")
    .map { "\($0)\\swift-frontend.exe" }.first { FileManager.default.fileExists(atPath: $0) }
let libraryName = "FoundationMacros.dll"
#else
let compiler = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(getppid())/exe")
let libraryName = "libFoundationMacros.so"
#endif
guard let plugins = ToolchainPlugins.locate(library: libraryName, environment: ProcessInfo.processInfo.environment,
                                            compiler: compiler) else {
    fail("can't find the Swift toolchain (set YCODE_SWIFT_PLUGIN_SERVER and YCODE_FOUNDATION_MACROS_LIBRARY)")
}
let server = Process()
server.executableURL = URL(fileURLWithPath: plugins.server)
let toServer = Pipe(), fromServer = Pipe()
server.standardInput = toServer
server.standardOutput = fromServer
do { try server.run() } catch { fail("can't start \(plugins.server): \(error)") }
let serverIn = toServer.fileHandleForWriting, serverOut = fromServer.fileHandleForReading

/// Sends one request to the server and returns its answer.
func ask(_ request: Data) -> Data {
    guard PluginWire.writeMessage(serverIn, request), let answer = PluginWire.readMessage(serverOut) else {
        fail("the plug-in server \(plugins.server) stopped")
    }
    return answer
}

var loaded = false
// On Windows the compiler ends with an empty message.
while let request = PluginWire.readMessage(.standardInput), !request.isEmpty {
    let kind = PluginWire.kind(request)
    if kind == "expandFreestandingMacro" || kind == "expandAttachedMacro", !loaded {
        let load = try JSONSerialization.data(withJSONObject: [
            "loadPluginLibrary": ["libraryPath": plugins.library, "moduleName": "FoundationMacros"],
        ])
        let answer = (try? JSONSerialization.jsonObject(with: ask(load))) as? [String: Any]
        guard (answer?["loadPluginLibraryResult"] as? [String: Any])?["loaded"] as? Bool == true else {
            fail("the plug-in server could not load \(plugins.library)")
        }
        loaded = true
    }
    var answer = ask(request)
    if kind == "getCapability" { answer = ModuleRename.plainCapability(answer) }
    answer = ModuleRename.rewrite(answer, from: "FoundationEssentials", to: "Foundation")
    guard PluginWire.writeMessage(.standardOutput, answer) else { break }
}
toServer.fileHandleForWriting.closeFile()
server.waitUntilExit()
