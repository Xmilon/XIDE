#if os(Windows)
// XIDE: the setup's downloads on Windows, all through winget, Windows' own package manager.

import Foundation
import WinSDK
import YcodeIOSKit
import YcodeSubprocess

extension SetupTools {
    /// What winget gets for one program, and what to tell the user meanwhile.
    struct Package: Equatable { var arguments: [String], text: String }

    static let llvm = Package(arguments: ["LLVM.LLVM", "--source", "winget"], text: "Installing LLVM. This takes a few minutes.")

    /// Apple's own app or iTunes: either brings the service that talks to iPhones.
    static func hasAppleDevices(_ environment: [String: String]) -> Bool {
        let packages = (try? FileManager.default.contentsOfDirectory(atPath: (environment["LOCALAPPDATA"] ?? "") + "/Packages")) ?? []
        return packages.contains { $0.hasPrefix("AppleInc.AppleDevices_") || $0.hasPrefix("AppleInc.iTunes_") }
            || FileManager.default.fileExists(atPath: (environment["CommonProgramFiles"] ?? "C:/Program Files/Common Files") + "/Apple/Mobile Device Support")
    }

    /// The missing programs that only the administrator can install.
    static func missingForAll(_ environment: [String: String]) -> [Package] {
        var out: [Package] = []
        if WindowsTools.microsoftLinker(environment) == nil {
            // The parts that swift.org names.
            out.append(Package(arguments: ["Microsoft.VisualStudio.2022.BuildTools", "--source", "winget", "--override", "--quiet --wait --norestart --nocache "
                                           + "--add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.Windows11SDK.22621"],
                               text: "Installing Microsoft's C++ build tools. This takes a while."))
        }
        if SearchPath.find("git", environment: environment) == nil { out.append(Package(arguments: ["Git.Git", "--source", "winget"], text: "Installing Git")) }
        if IOSTools.linker(environment) == nil { out.append(llvm) }
        return out
    }

    static func winget(_ environment: [String: String]) -> String { (environment["LOCALAPPDATA"] ?? "") + "/Microsoft/WindowsApps/winget.exe" }

    static func install(_ p: Package) -> [String] {
        ["install", "-e", "--id"] + p.arguments + ["--silent", "--accept-source-agreements", "--accept-package-agreements", "--disable-interactivity"]
    }

    /// cmd.exe's arguments to install `packages` one after the other, up to the first that fails.
    /// (--force: an installed program that lacks a part is no reason to stop.)
    static func command(_ packages: [Package], winget: String) -> String {
        func quoted(_ s: String) -> String { s.contains(" ") ? "\"\(s)\"" : s }
        let each = packages.map { p in "\"\(winget.replacingOccurrences(of: "/", with: "\\"))\" " + (install(p) + ["--force"]).map(quoted).joined(separator: " ") }
        return "/d /s /c \"\(each.joined(separator: " && "))\""
    }

    private static var systemFolder: String {
        var text = [WCHAR](repeating: 0, count: 300)
        _ = GetSystemDirectoryW(&text, UINT(text.count))
        return String(decodingCString: text, as: UTF16.self)
    }

    /// Starts cmd.exe, without a window, as the administrator: Windows asks the user first. Throws when they refuse.
    static func startAsAdministrator(_ arguments: String) throws -> HANDLE {
        try "runas".withCString(encodedAs: UTF16.self) { verb in
            // (With its folder: a cmd.exe elsewhere must not get these rights.)
            try (systemFolder + "\\cmd.exe").withCString(encodedAs: UTF16.self) { file in
                try arguments.withCString(encodedAs: UTF16.self) { parameters in
                    var info = SHELLEXECUTEINFOW()
                    info.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
                    info.fMask = ULONG(SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI)
                    // Windows shows its question in front only for the program in front; else it blinks in the taskbar.
                    info.hwnd = GetForegroundWindow()
                    (info.lpVerb, info.lpFile, info.lpParameters, info.nShow) = (verb, file, parameters, SW_HIDE)
                    guard ShellExecuteExW(&info), let process = info.hProcess else {
                        let e = GetLastError()
                        throw PhoneRun.Failure.message(e == ERROR_CANCELLED ? "You did not allow it, so nothing was installed. Try Again asks once more." : "Windows did not start the installation (\(e)).")
                    }
                    return process
                }
            }
        }
    }
}

extension PhoneSetupRunner {
    /// Installs for this user; Windows asks nothing.
    private func winget(_ package: [String], _ text: String) async throws {
        try await tool([SetupTools.winget(environment)] + SetupTools.install(.init(arguments: package, text: text)), text)
    }

    /// Installs for everybody. Windows asks for permission once, at the start, while the user is still there.
    private func install(_ packages: [SetupTools.Package]) async throws {
        guard let first = packages.first else { return }
        let winget = SetupTools.winget(environment), command = SetupTools.command(packages, winget: winget)
        say("Windows asks for your permission. If you see no question, click the shield in the taskbar.")
        let process = try await Task.detached { UInt(bitPattern: try SetupTools.startAsAdministrator(command)) }.value
        defer { CloseHandle(HANDLE(bitPattern: process)) }
        say(first.text)
        // (Stop ends the waiting, not the installation: that belongs to the administrator.)
        while WaitForSingleObject(HANDLE(bitPattern: process), 0) == WAIT_TIMEOUT { try await Task.sleep(nanoseconds: 500_000_000) }
        var status: DWORD = 0
        GetExitCodeProcess(HANDLE(bitPattern: process), &status)
        guard status != 0 else { return }
        let code = "0x" + String(status, radix: 16)
        let why = await Task.detached { PackageBuildEngine.run([winget, "error", code]) }.value?.split(whereSeparator: \.isNewline).dropFirst().first.map(String.init)
        throw PhoneRun.Failure.message("This step did not work:\n\(why ?? "winget") (\(code))")
    }

    func installSystemPackages() async throws {
        let environment = environment
        try await install(await Task.detached { SetupTools.missingForAll(IOSTools.searchEnvironment(environment)) }.value)
        if !SetupTools.hasAppleDevices(environment) { try await winget(["9NP83LWLPZ9K", "--source", "msstore"], "Installing Apple Devices") }
    }

    func installSwift() async throws {
        try await winget(["Swift.Toolchain", "--source", "winget"], "Downloading Swift")
        // What this window starts from now on has to find it too.
        let now = IOSTools.searchEnvironment(environment)
        for name in ["PATH", "SDKROOT"] { if let v = now[name] { setenv(name, v, 1) } }
    }

    func installXtool() async throws { try await install([SetupTools.llvm]) }

    /// Apple's service for iPhones runs only after the user opened Apple Devices and agreed to its licence.
    func openAppleDevices() async {
        let environment = environment, app = (environment["LOCALAPPDATA"] ?? "") + "/Microsoft/WindowsApps/AppleDevices.exe"
        await Task.detached {
            guard let phone = PhoneRun.phoneTool(environment), PackageBuildEngine.run([phone, "devices"]) == nil else { return }
            _ = try? Process.run(URL(fileURLWithPath: app), arguments: [])
        }.value
    }
}
#endif
