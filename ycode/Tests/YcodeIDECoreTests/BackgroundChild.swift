import Foundation

/// Ends the background child whose process id a test's shell script wrote
/// to `file` (`sleep 60 & echo $! > file`), and removes the file.
func killChild(in file: URL) {
    #if !os(Windows)   // there sh has process numbers of its own, which may be another program's
    if let text = try? String(contentsOf: file, encoding: .utf8),
       let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
        kill(pid, SIGKILL)
    }
    #endif
    try? FileManager.default.removeItem(at: file)
}
