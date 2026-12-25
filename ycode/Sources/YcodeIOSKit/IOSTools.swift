// The programs that build iPhone apps: this computer's Swift, the Mach-O
// linker of the official LLVM and XIDE's own macro plug-ins.

import Foundation
import YcodeBuild
import YcodeSubprocess
#if os(Windows)
import WinSDK
#endif

public struct IOSTools: Sendable {
    public var swift: String
    /// ld64.lld. The one in Swift's own toolchain cannot link for iOS.
    public var linker: String
    /// The flags for the macros of SwiftUI, SwiftData, previews and #Predicate.
    public var macros: [String]
    public var environment: [String: String]

    public init(swift: String, linker: String, macros: [String], environment: [String: String]) {
        self.swift = swift
        self.linker = linker
        self.macros = macros
        self.environment = environment
    }

    public static func find(_ start: [String: String] = ProcessInfo.processInfo.environment, beside program: URL? = Bundle.main.executableURL) throws -> IOSTools {
        #if os(Windows)
        let environment = try WindowsTools.buildEnvironment(start)
        #else
        let environment = start
        #endif
        guard let swift = SearchPath.find("swift", environment: environment) else { throw IOSKitError("Swift was not found. Choose Set Up in the iPhone panel to install it.") }
        guard let linker = linker(environment) else { throw IOSKitError("The LLVM linker was not found. Choose Set Up in the iPhone panel to install it.") }
        return IOSTools(swift: swift, linker: linker, macros: macros(environment, beside: program), environment: environment)
    }

    /// The environment to look for programs in: on Windows also what was installed since this program started.
    public static func searchEnvironment(_ start: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        #if os(Windows)
        WindowsTools.freshEnvironment(start)
        #else
        start
        #endif
    }

    public static func linker(_ environment: [String: String]) -> String? {
        #if os(Windows)
        for base in [environment["ProgramFiles"], environment["LOCALAPPDATA"].map { $0 + "/XIDE" }].compactMap({ $0 }) {
            if let p = SearchPath.program("ld64.lld", in: base.replacingOccurrences(of: "\\", with: "/") + "/LLVM/bin") { return p }
        }
        return nil
        #else
        return SearchPath.find("ld64.lld", environment: environment)
        #endif
    }

    /// The plug-ins beside this program, or beside the one that YCODE_SDK_MACROS names.
    public static func macros(_ environment: [String: String] = ProcessInfo.processInfo.environment, beside program: URL? = Bundle.main.executableURL) -> [String] {
        let folder = environment["YCODE_SDK_MACROS"].map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? program?.deletingLastPathComponent()
        guard let folder else { return [] }
        return [("ycode-sdk-macros", UserSDKRecipe.macroPluginModules.joined(separator: ",")), ("ycode-foundation-macros", "FoundationMacros")].flatMap { name, modules in
            SearchPath.program(name, in: folder.path).map { ["-load-plugin-executable", "\($0)#\(modules)"] } ?? []
        }
    }

    /// Runs a program to its end; `line` gets each line of its output and errors, in order.
    func run(_ program: String, _ arguments: [String], in folder: URL, line: (String) -> Void) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = arguments
        p.environment = environment
        p.currentDirectoryURL = folder
        let out = try SpawnPipe(childReads: false)
        p.standardOutput = out.childEnd
        p.standardError = out.childEnd
        p.standardInput = FileHandle.nullDevice
        let exited = ProcessExit(of: p)
        do { try p.runWithSignalsUnblocked() } catch { out.closeChildEnd(); throw error }
        out.closeChildEnd()
        var rest = Data()
        while case let d = out.parentEnd.availableData, !d.isEmpty {
            rest += d
            while let end = rest.firstIndex(of: 10) {
                var l = rest[rest.startIndex..<end]
                if l.last == 13 { l.removeLast() }
                line(String(decoding: l, as: UTF8.self))
                rest = Data(rest[rest.index(after: end)...])
            }
        }
        if !rest.isEmpty { line(String(decoding: rest, as: UTF8.self)) }
        exited.wait()
        return p.terminationStatus
    }
}

#if os(Windows)
public enum WindowsTools {
    static func registry(_ root: HKEY, _ key: String, _ name: String) -> String? {
        key.withCString(encodedAs: UTF16.self) { k in
            name.withCString(encodedAs: UTF16.self) { n in
                var size: DWORD = 0
                guard RegGetValueW(root, k, n, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS, size > 0 else { return nil }
                var text = [WCHAR](repeating: 0, count: Int(size) / 2 + 1)
                guard RegGetValueW(root, k, n, DWORD(RRF_RT_REG_SZ), nil, &text, &size) == ERROR_SUCCESS else { return nil }
                return String(decodingCString: text, as: UTF16.self)
            }
        }
    }

    /// The user's Downloads folder, which Windows lets them move.
    public static var downloads: String? {
        registry(HKEY_CURRENT_USER, "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders", "{374DE290-123F-4565-9164-39C4925E467B}")?
            .replacingOccurrences(of: "\\", with: "/")
    }

    /// An environment variable as a new program would get it: what was installed since this one started counts.
    static func current(_ name: String) -> [String] {
        [registry(HKEY_LOCAL_MACHINE, "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment", name),
         registry(HKEY_CURRENT_USER, "Environment", name)].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// `environment` with the search path of a new program and Swift's Windows SDK.
    public static func freshEnvironment(_ environment: [String: String]) -> [String: String] {
        var e = WindowsEnvironment.forOtherPrograms(environment)
        let path = (current("Path") + [e["PATH"] ?? e["Path"] ?? ""]).joined(separator: ";")
        e["Path"] = nil
        e["PATH"] = path
        if (e["SDKROOT"] ?? "").isEmpty { e["SDKROOT"] = current("SDKROOT").last }
        return e
    }

    /// The folder of Microsoft's linker, which Swift needs for the package's own manifest.
    public static func microsoftLinker(_ environment: [String: String]) -> String? {
        let base = (environment["ProgramFiles(x86)"] ?? "C:/Program Files (x86)") + "/Microsoft Visual Studio/Installer/vswhere.exe"
        guard FileManager.default.fileExists(atPath: base),
              let out = try? Subprocess.run(base, ["-latest", "-products", "*", "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
                                                   "-property", "installationPath", "-utf8"], timeout: 30) else { return nil }
        let root = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty, let version = try? String(contentsOfFile: root + "/VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt", encoding: .utf8) else { return nil }
        let folder = root + "/VC/Tools/MSVC/" + version.trimmingCharacters(in: .whitespacesAndNewlines) + "/bin/Hostx64/x64"
        return FileManager.default.fileExists(atPath: folder + "/link.exe") ? folder : nil
    }

    static func buildEnvironment(_ start: [String: String]) throws -> [String: String] {
        var e = freshEnvironment(start)
        guard let microsoft = microsoftLinker(e) else {
            throw IOSKitError("Microsoft's C++ build tools were not found. Choose Set Up in the iPhone panel to install them.")
        }
        e["PATH"] = microsoft + ";" + (e["PATH"] ?? "")
        return e
    }
}
#endif
