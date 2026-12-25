#if os(Windows)
import Foundation
import WinSDK

/// Swift needs Git for Windows, which also brings libraries that Windows lacks.
public enum GitForWindows {
    /// Where its libraries and their data are: one folder per processor and compiler.
    private static let folders: [String] = {
        // <Git>/cmd/git.exe or <Git>/bin/git.exe. One installed after this program started is not on its path yet.
        let found = SearchPath.find("git").map { (($0 as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent }
        let usual = (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:/Program Files") + "/Git"
        return [found, usual].compactMap { $0 }.flatMap { root in ["ucrt64", "mingw64", "clangarm64"].map { "\(root)/\($0)" } }
    }()

    /// A file, as "etc/ssl/certs/ca-bundle.crt".
    public static func file(_ path: String) -> String? { folders.lazy.map { $0 + "/" + path }.first { FileManager.default.fileExists(atPath: $0) } }

    /// Loads one of its libraries, which finds its own ones only beside it and in Windows.
    public static func library(_ name: String) -> HMODULE? {
        guard let path = file("bin/" + name)?.replacingOccurrences(of: "/", with: "\\") else { return nil }
        let flags = DWORD(LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR) | DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)
        return path.withCString(encodedAs: UTF16.self) { LoadLibraryExW($0, nil, flags) }
    }
}
#endif
