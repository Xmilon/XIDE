// XIDE: a file replaced in one step on Windows, in place of Foundation's `.atomic`.
// Every child process started while Foundation writes its temporary file inherits that file and keeps
// it open, so it can no longer be renamed (Windows error 32) until the child ends. No child gets this one.
#if os(Windows)
import Foundation
import WinSDK

public enum WindowsFile {
    public struct Failure: LocalizedError, CustomStringConvertible {
        public var path: String, code: DWORD
        /// Where the new text is, when Windows removed the old file and did not put the new one in its place.
        public var kept: String?
        /// Windows' words for the error.
        public var reason: String {
            var buffer = [WCHAR](repeating: 0, count: 512)
            let n = FormatMessageW(DWORD(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS), nil, code, 0, &buffer, DWORD(buffer.count), nil)
            let words = n == 0 ? "error \(code)" : String(decoding: buffer[..<Int(n)], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return kept.map { "\(words) The new text is in \($0)." } ?? words
        }
        public var description: String { "Could not write \((path as NSString).lastPathComponent): \(reason)" }
        public var errorDescription: String? { description }
    }

    /// What a module's `Data.write(to:options:)` calls in place of Foundation's.
    public static func write(_ data: Data, to url: URL, _ options: Data.WritingOptions) throws {
        if options.contains(.atomic) { try replace(url.path, with: data) } else { try data.write(to: url, options: options) }
    }

    /// A temporary file beside the old one, flushed and read back, takes its place in one step.
    /// The old file's access rights carry over. When this throws, the old file is whole.
    public static func replace(_ path: String, with data: Data) throws {
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let folder = (target as NSString).deletingLastPathComponent
        let temp = folder + (folder.hasSuffix("/") ? "" : "/") + ".\((target as NSString).lastPathComponent).ycode-\(UUID().uuidString.prefix(8))"
        func attributes() -> DWORD { longPath(target) { GetFileAttributesW($0) } }
        let missing = INVALID_FILE_ATTRIBUTES
        let isNew = attributes() == missing
        try create(temp, data, for: path)
        var code: DWORD = 0
        // A virus scanner or an indexer may hold either file for a moment: about a second in all.
        for wait in [0, 20, 50, 100, 200, 300, 400] as [DWORD] {
            Sleep(wait)
            let now = attributes()
            let done = longPath(target) { to in
                longPath(temp) { from in
                    now != missing ? ReplaceFileW(to, from, nil, DWORD(REPLACEFILE_IGNORE_MERGE_ERRORS), nil, nil) : MoveFileExW(from, to, DWORD(MOVEFILE_WRITE_THROUGH))
                }
            }
            if done { return }
            code = GetLastError()
            if now != missing, now & DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY) != 0 { break }
            guard [ERROR_SHARING_VIOLATION, ERROR_ACCESS_DENIED, ERROR_LOCK_VIOLATION, ERROR_UNABLE_TO_REMOVE_REPLACED, ERROR_UNABLE_TO_MOVE_REPLACEMENT]
                .contains(where: { DWORD($0) == code }) else { break }
        }
        // ReplaceFileW can fail after it has removed the old file: then the new one is all there is.
        if !isNew, attributes() == missing { throw Failure(path: path, code: code, kept: temp) }
        _ = longPath(temp) { DeleteFileW($0) }
        throw Failure(path: path, code: code)
    }

    private static func create(_ temp: String, _ data: Data, for path: String) throws {
        let file = longPath(temp) { CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ), nil, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil) }
        guard let file, file != INVALID_HANDLE_VALUE else { throw Failure(path: path, code: GetLastError()) }
        let isWritten = data.withUnsafeBytes { all in
            var rest = all[...]
            while !rest.isEmpty {
                var count: DWORD = 0
                guard WriteFile(file, UnsafeRawBufferPointer(rebasing: rest).baseAddress, DWORD(min(rest.count, 1 << 30)), &count, nil), count > 0 else { return false }
                rest = rest.dropFirst(Int(count))
            }
            return FlushFileBuffers(file)
        }
        let code = GetLastError()
        CloseHandle(file)
        if isWritten, FileManager.default.contents(atPath: temp) == data { return }
        _ = longPath(temp) { DeleteFileW($0) }
        throw Failure(path: path, code: isWritten ? DWORD(ERROR_WRITE_FAULT) : code)
    }

    /// The form Windows takes without the 260 character limit.
    private static func longPath<R>(_ path: String, _ body: (UnsafePointer<WCHAR>) -> R) -> R {
        let native = path.replacingOccurrences(of: "/", with: "\\")
        return (native.hasPrefix("\\\\") ? native : "\\\\?\\" + native).withCString(encodedAs: UTF16.self, body)
    }
}

/// Closer to `String` than Foundation's own, so every module that has this one takes these.
/// `Data`'s cannot be told apart from Foundation's: the modules that need it have it in WindowsWrites.swift.
extension String {
    public func write(to url: URL, atomically: Bool, encoding: Encoding) throws {
        guard let data = data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        try WindowsFile.write(data, to: url, atomically ? .atomic : [])
    }

    public func write(toFile path: String, atomically: Bool, encoding: Encoding) throws {
        try write(to: URL(fileURLWithPath: path), atomically: atomically, encoding: encoding)
    }
}
#endif
