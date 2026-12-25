import Foundation

/// The folders of `PATH` and the programs in them.
public enum SearchPath {
    #if os(Windows)
    public static let separator = ";"
    static let suffixes = [".exe", ".cmd", ".bat"]
    #else
    public static let separator = ":"
    #endif

    /// The folders of `environment`'s search path, in order. On Windows with `/`, which its files take too.
    public static func folders(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        #if os(Windows)
        (environment["PATH"] ?? environment["Path"] ?? "").replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "/")
            .split(separator: ";").map { $0.count > 3 && $0.hasSuffix("/") ? String($0.dropLast()) : String($0) }
        #else
        (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        #endif
    }

    /// The program `name` in `folder`: on Windows also with the ending that makes it one.
    public static func program(_ name: String, in folder: String) -> String? {
        #if os(Windows)
        let known = suffixes.contains { name.lowercased().hasSuffix($0) }
        return (known ? [""] : suffixes).map { "\(folder)/\(name)\($0)" }.first { FileManager.default.fileExists(atPath: $0) }
        #else
        let path = "\(folder)/\(name)"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        #endif
    }

    /// The first program `name` on the search path.
    public static func find(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for folder in folders(environment) {
            #if os(Windows)
            if name == "bash", folder.lowercased().hasSuffix("/system32") { continue }   // starts WSL
            #endif
            if let p = program(name, in: folder) { return p }
        }
        #if os(Windows)
        // Swift needs Git for Windows, which brings sh and the usual Unix tools but puts only git on the path.
        guard name != "git", let git = find("git", environment: environment) else { return nil }
        let root = (((git as NSString).deletingLastPathComponent) as NSString).deletingLastPathComponent
        return program(name, in: root + (name == "sh" || name == "bash" ? "/bin" : "/usr/bin"))
        #else
        return nil
        #endif
    }
}
