import Foundation
#if os(Windows)
import WinSDK
#endif

extension StringProtocol {
    /// Whether this path starts at the root: `/…`, on Windows also `C:/…` and `\\server\…`.
    public var isAbsolutePath: Bool {
        #if os(Windows)
        let start = Array(unicodeScalars.prefix(3))
        if start.count > 1, start[0] == "\\", start[1] == "\\" { return true }
        if start.count > 2, start[0].properties.isAlphabetic, start[1] == ":", start[2] == "/" || start[2] == "\\" { return true }
        #endif
        return hasPrefix("/")
    }

    /// Whether this path, which came from outside (an archive, an agent), stays below the folder it is relative to.
    public var staysBelowItsFolder: Bool {
        #if os(Windows)
        // A colon names a drive or a hidden stream of a file.
        if contains(":") { return false }
        let parts = split { $0 == "/" || $0 == "\\" }
        return !hasPrefix("/") && !hasPrefix("\\") && !parts.contains("..")
        #else
        return !hasPrefix("/") && !split(separator: "/").contains("..")
        #endif
    }
}

extension URL {
    /// Whether a walk up from this folder ends here: `/`, on Windows `C:/` or `//server/share`.
    public var isRootFolder: Bool {
        #if os(Windows)
        let parts = path.split { $0 == "/" || $0 == "\\" }.count
        return parts <= (path.hasPrefix("//") || path.hasPrefix("\\\\") ? 2 : 1)
        #else
        return path == "/"
        #endif
    }
}

#if os(Windows)
@discardableResult public func setenv(_ name: String, _ value: String, _ overwrite: Int32) -> Int32 {
    if overwrite == 0, ProcessInfo.processInfo.environment[name] != nil { return 0 }
    // Also sets the process's own block, which children and Foundation read.
    return name.withCString(encodedAs: UTF16.self) { n in value.withCString(encodedAs: UTF16.self) { _wputenv_s(n, $0) } }
}

@discardableResult public func unsetenv(_ name: String) -> Int32 { setenv(name, "", 1) }

/// Gives Ycode the environment it reads on Unix: `PATH` by that name, and the
/// folders for settings, data, state and caches, in `%LOCALAPPDATA%\XIDE`.
public enum WindowsEnvironment {
    nonisolated(unsafe) private static var folders: [String: String] = [:]

    /// Call first in `main`: it changes the environment, which other threads read.
    public static func adopt() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["Path"] ?? env["PATH"] {
            unsetenv("Path")
            // The tools beside this program come last: its copies of Swift's libraries must not serve the user's Swift.
            setenv("PATH", path + (Bundle.main.executableURL.map { ";" + $0.deletingLastPathComponent().path } ?? ""), 1)
        }
        let local = env["LOCALAPPDATA"].flatMap { $0.isEmpty ? nil : $0.replacingOccurrences(of: "\\", with: "/") } ?? NSHomeDirectory() + "/AppData/Local"
        for (name, folder) in ["XDG_CONFIG_HOME": "config", "XDG_DATA_HOME": "data", "XDG_STATE_HOME": "state", "XDG_CACHE_HOME": "cache"]
        where (env[name] ?? "").isEmpty {
            folders[name] = "\(local)/XIDE/\(folder)"
            setenv(name, folders[name]!, 1)
        }
    }

    /// `environment` without the folders set above: a git or an editor started
    /// from Ycode must look for its settings where it always does. The search
    /// path gets its Windows name back: a child with both names may read either.
    public static func forOtherPrograms(_ environment: [String: String]) -> [String: String] {
        var env = environment.filter { folders[$0.key] == nil || folders[$0.key] != $0.value }
        if let path = env.removeValue(forKey: "PATH") { env["Path"] = path }
        return env
    }

    /// Starts `commandLine` in a console window of its own; it lives on when Ycode ends.
    public static func openConsole(_ commandLine: String, in folder: String? = nil) -> Bool {
        let environment = forOtherPrograms(ProcessInfo.processInfo.environment).sorted { $0.key.uppercased() < $1.key.uppercased() }
        var block = Array((environment.map { "\($0.key)=\($0.value)\0" }.joined() + "\0").utf16)
        var line = Array(commandLine.utf16) + [0], folder = (folder ?? NSHomeDirectory()).utf16 + [0]
        var startup = STARTUPINFOW(), child = PROCESS_INFORMATION()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        guard CreateProcessW(nil, &line, nil, nil, false, DWORD(CREATE_NEW_CONSOLE | CREATE_UNICODE_ENVIRONMENT), &block, &folder, &startup, &child) else { return false }
        CloseHandle(child.hThread)
        CloseHandle(child.hProcess)
        return true
    }

    /// Gives a program that was started without streams, as from the Start menu, empty ones. Foundation ends the
    /// program at the first text for a stream that is not there, and the tools it starts would end the same way.
    /// Call before anything uses `FileHandle.standardError`, which keeps what it finds the first time.
    public static func fillStreams() {
        for (stream, mode) in [(stdin, "r"), (stdout, "w"), (stderr, "w")] where _fileno(stream) < 0 {
            var file: UnsafeMutablePointer<FILE>?
            freopen_s(&file, "NUL", mode, stream)
        }
    }

    /// Gives a program with windows, which has no console, a hidden one: each tool
    /// it starts would open a console window of its own otherwise.
    public static func hideConsole() {
        guard GetConsoleCP() == 0 else { return }
        // A console without a window exists only for a child, and lives on while we are attached to it.
        var startup = STARTUPINFOW(), child = PROCESS_INFORMATION()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var line = Array("cmd.exe /d /c pause".utf16) + [0]
        guard CreateProcessW(nil, &line, nil, nil, false, DWORD(CREATE_NO_WINDOW), nil, nil, &startup, &child) else { return }
        for _ in 0..<100 where !AttachConsole(child.dwProcessId) { Sleep(10) }   // it is not there at once
        TerminateProcess(child.hProcess, 0)
        CloseHandle(child.hThread)
        CloseHandle(child.hProcess)
    }
}
#endif
