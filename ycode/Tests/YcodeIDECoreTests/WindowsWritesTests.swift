#if os(Windows)
import Foundation
import Testing
import WinSDK
import YcodeWorkspace
@testable import YcodeIDECore

/// The modules' own writes go through `WindowsFile`: it waits for a virus scanner, Foundation's fails at once.
@Suite struct WindowsWritesTests {
    private func whileHeld(_ write: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-held-\(UUID().uuidString)")
        try Data("old".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let h = url.path.withCString(encodedAs: UTF16.self) { CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil) }
        nonisolated(unsafe) let held = try #require(h != INVALID_HANDLE_VALUE ? h : nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { CloseHandle(held) }
        try write(url)
        #expect(try Data(contentsOf: url) != Data("old".utf8))
    }

    @Test func dataAndTextWaitForAHeldFile() throws {
        let theme = try #require(EditorTheme.more.first)
        try whileHeld { try theme.write(to: $0) }
        let scheme = try Scheme(parsing: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Scheme version = \"1.7\">\n</Scheme>\n", name: "N")
        try whileHeld { try scheme.save(to: $0) }
        #expect(throws: (any Error).self) { try whileHeld { try Data("new".utf8).write(to: $0, options: .atomic) } }   // Foundation's own
    }
}
#endif
