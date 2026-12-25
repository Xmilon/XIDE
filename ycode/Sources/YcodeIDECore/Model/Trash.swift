import Foundation
#if os(Windows)
import WinSDK
#endif

/// Moves files to the user's trash, never deleting them outright: the
/// Finder's Trash on macOS, the freedesktop.org trash on Linux
/// (`$XDG_DATA_HOME/Trash`, by default `~/.local/share/Trash`: the file
/// goes to `files/`, a `.trashinfo` record with its original path and the
/// deletion date to `info/`, so desktop file managers can restore it),
/// the Recycle Bin on Windows.
package enum Trash {
    package static func move(_ url: URL) throws { _ = try moveReturningLocation(url) }

    /// Moves `url` to the trash and returns where it went there, so that an
    /// undo can move it back (`restore(_:to:)`).
    @discardableResult
    package static func moveReturningLocation(_ url: URL) throws -> URL {
        #if canImport(Darwin)
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return (result as URL?) ?? url
        #elseif os(Windows)
        return try recycle(url)
        #else
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let data = env["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
        let trash = data.appendingPathComponent("Trash")
        let files = trash.appendingPathComponent("files"), info = trash.appendingPathComponent("info")
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        try fm.createDirectory(at: info, withIntermediateDirectories: true)
        // A free name: "name", then "name 2", "name 3" …
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var name = url.lastPathComponent, n = 1
        while fm.fileExists(atPath: files.appendingPathComponent(name).path)
                || fm.fileExists(atPath: info.appendingPathComponent(name + ".trashinfo").path) {
            n += 1
            name = "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)")
        }
        let date = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                               formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate])
        let path = url.standardizedFileURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
        try "[Trash Info]\nPath=\(path)\nDeletionDate=\(date)\n".write(to: info.appendingPathComponent(name + ".trashinfo"), atomically: true, encoding: .utf8)
        try fm.moveItem(at: url, to: files.appendingPathComponent(name))
        return files.appendingPathComponent(name)
        #endif
    }

    /// Puts an item moved to the trash back at `original` (an undo). On
    /// Linux its `.trashinfo` record goes too, as a file manager's Restore
    /// does; the item itself is moved, never copied or deleted.
    package static func restore(_ trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)
        #if os(Windows)
        try? FileManager.default.removeItem(at: record(of: trashed))
        #elseif !canImport(Darwin)
        let info = trashed.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("info").appendingPathComponent(trashed.lastPathComponent + ".trashinfo")
        if FileManager.default.fileExists(atPath: info.path) { try? FileManager.default.removeItem(at: info) }
        #endif
    }

    #if os(Windows)
    private struct Refused: LocalizedError {
        var name: String, code: Int32
        var errorDescription: String? { "“\(name)” could not be moved to the Recycle Bin (error \(code))." }
    }

    private static func recycle(_ url: URL) throws -> URL {
        let path = url.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\")
        // The list of names ends with an empty one.
        let status: Int32 = (Array(path.utf16) + [0, 0]).withUnsafeBufferPointer { names in
            var operation = SHFILEOPSTRUCTW()
            operation.wFunc = UINT(FO_DELETE)
            operation.pFrom = names.baseAddress
            // It asks before it would delete for good what the bin cannot take (a network drive).
            operation.fFlags = FILEOP_FLAGS(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI | FOF_WANTNUKEWARNING)
            let status = SHFileOperationW(&operation)
            return status == 0 && operation.fAnyOperationsAborted.boolValue ? Int32(ERROR_CANCELLED) : status
        }
        guard status == 0 else { throw Refused(name: url.lastPathComponent, code: status) }
        return location(of: path) ?? url
    }

    /// Where the newest item recycled from `path` is. The bin keeps it as
    /// `$R<id>`, beside a record `$I<id>`: version, size and time (8 bytes
    /// each), the length of the old path (4 bytes), the old path in UTF-16.
    private static func location(of path: String) -> URL? {
        let fm = FileManager.default
        let bin = URL(fileURLWithPath: String(path.prefix(2)) + "/$Recycle.Bin")
        var best: (time: UInt64, url: URL)?
        for user in (try? fm.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)) ?? [] {
            for record in (try? fm.contentsOfDirectory(at: user, includingPropertiesForKeys: nil)) ?? [] where record.lastPathComponent.hasPrefix("$I") {
                guard let data = try? Data(contentsOf: record), data.count > 28 else { continue }
                let units = data.dropFirst(28).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
                guard String(decoding: units.prefix { $0 != 0 }, as: UTF16.self).lowercased() == path.lowercased() else { continue }
                let time = data[16..<24].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                if best == nil || time > best!.time { best = (time, user.appendingPathComponent("$R" + record.lastPathComponent.dropFirst(2))) }
            }
        }
        return best?.url
    }

    private static func record(of trashed: URL) -> URL {
        trashed.deletingLastPathComponent().appendingPathComponent("$I" + trashed.lastPathComponent.dropFirst(2))
    }
    #endif
}
