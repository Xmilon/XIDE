#if os(Windows)
import Foundation
import Testing
import WinSDK
@testable import YcodeSubprocess

/// Files replaced while other programs hold them (a virus scanner, a child process).
@Suite struct WindowsFileTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-file-\(UUID().uuidString)")
    var file: String { folder.appendingPathComponent("a.txt").path }
    var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
    func text() -> String? { FileManager.default.contents(atPath: file).map { String(decoding: $0, as: UTF8.self) } }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// Opens the file as a scanner does: others may read it, not replace it.
    func hold() throws -> HANDLE {
        let h = file.withCString(encodedAs: UTF16.self) { CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil) }
        return try #require(h != INVALID_HANDLE_VALUE ? h : nil)
    }

    @Test func aFileHeldForAMomentIsReplaced() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try WindowsFile.replace(file, with: Data("old".utf8))
        nonisolated(unsafe) let held = try hold()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { CloseHandle(held) }
        try WindowsFile.replace(file, with: Data("new".utf8))
        #expect(text() == "new" && names == ["a.txt"])
    }

    @Test func aFileThatStaysHeldKeepsItsTextAndSaysWhy() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try WindowsFile.replace(file, with: Data("old".utf8))
        let held = try hold(), start = Date()
        defer { CloseHandle(held) }
        let error = #expect(throws: WindowsFile.Failure.self) { try WindowsFile.replace(file, with: Data("new".utf8)) }
        #expect(error?.code == DWORD(ERROR_SHARING_VIOLATION) && error?.localizedDescription.hasPrefix("Could not write a.txt: ") == true)
        #expect(Date().timeIntervalSince(start) < 3 && text() == "old" && names == ["a.txt"])
    }

    @Test func aReadOnlyFileFailsAtOnce() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try WindowsFile.replace(file, with: Data("old".utf8))
        func mark(_ a: Int32) { _ = file.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(a)) } }
        mark(FILE_ATTRIBUTE_READONLY)
        defer { mark(FILE_ATTRIBUTE_NORMAL) }
        let start = Date()
        #expect(throws: WindowsFile.Failure.self) { try WindowsFile.replace(file, with: Data("new".utf8)) }
        #expect(Date().timeIntervalSince(start) < 0.5 && text() == "old" && names == ["a.txt"])
    }

    /// The reason for `WindowsFile`: files are written while programs start and keep running.
    @Test func aChildStartedMeanwhileDoesNotHoldTheFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        nonisolated(unsafe) var children: [Process] = []
        let started = DispatchGroup()
        DispatchQueue.global().async(group: started) {
            for _ in 0..<10 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "C:/Windows/System32/ping.exe")
                p.arguments = ["-n", "30", "127.0.0.1"]
                p.standardOutput = FileHandle.nullDevice
                if (try? p.runWithSignalsUnblocked()) != nil { children.append(p) }
            }
        }
        for i in 0..<300 { try WindowsFile.replace(file, with: Data("\(i)".utf8)) }
        started.wait()
        #expect(children.count == 10 && text() == "299" && names == ["a.txt"])
        for p in children { p.terminate() }
    }
}
#endif
