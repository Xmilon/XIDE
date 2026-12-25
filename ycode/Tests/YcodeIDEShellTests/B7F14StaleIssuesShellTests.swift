import Foundation
import Testing
import YcodeBuild
import YcodeDebug
import YcodeEditorKit
import YcodeIDECore
import YcodeLanguage
@testable import YcodeIDEShell

/// A language server in memory that records the versions it was sent and
/// publishes the diagnostics a test asks for.
final class B7F14FakeServer: DAPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var receiving: (@Sendable (Data?) -> Void)?
    private var decoder = DAPFraming.Decoder()
    private var versions: [String: Int] = [:]

    func start(receiving: @escaping @Sendable (Data?) -> Void) throws { lock.withLock { self.receiving = receiving } }

    var isClosed: Bool { lock.withLock { receiving == nil } }

    func version(_ path: String) -> Int { lock.withLock { versions[URL(fileURLWithPath: path).absoluteString] ?? 0 } }

    func send(_ data: Data) {
        let bodies = lock.withLock { decoder.append(data) }
        for body in bodies {
            guard let msg = try? JSON.decode(body) else { continue }
            if let doc = msg["params"]?["textDocument"], let uri = doc["uri"]?.string, let v = doc["version"]?.int {
                lock.withLock { versions[uri] = v }
            }
            guard let id = msg["id"], let method = msg["method"]?.string else { continue }
            let result: JSON = method == "initialize" ? ["capabilities": [:]] : .null
            deliver(["jsonrpc": "2.0", "id": id, "result": result])
        }
    }

    /// `textDocument/publishDiagnostics` for `path`: errors at 0-based lines.
    func publish(_ path: String, errorsAt lines: [Int], version: Int?) {
        var params: JSON = ["uri": .string(URL(fileURLWithPath: path).absoluteString), "diagnostics": .array(lines.map { l in
            ["range": ["start": ["line": .number(Double(l)), "character": 0], "end": ["line": .number(Double(l)), "character": 3]],
             "severity": 1, "message": "cannot find 'oops' in scope"]
        })]
        if let version { params = ["uri": params["uri"]!, "diagnostics": params["diagnostics"]!, "version": .number(Double(version))] }
        deliver(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": params])
    }

    private func deliver(_ m: JSON) {
        let r = lock.withLock { receiving }
        r?(DAPFraming.frame(m.encoded()))
    }

    func close() {
        let r = lock.withLock { () -> (@Sendable (Data?) -> Void)? in
            defer { receiving = nil }
            return receiving
        }
        r?(nil)
    }
}

/// B7-F14-TESTS, bug 5, in the Linux IDE: no stale diagnostics. A file
/// changed on disk and reloaded loses the issues of its old text at once
/// (the inline band and the Issue navigator row), live and from the build;
/// a build error fixed by an edit goes after the next check.
@MainActor
@Suite(.serialized) struct B7F14StaleIssuesShellTests {
    func poll(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    func rewrite(_ path: String, _ text: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: path)
    }

    /// An error introduced on disk (the live check marks it), then the
    /// file reverted on disk: no band, no row, at once; and a late answer
    /// for the old text does not bring it back.
    @Test func liveErrorGoesWhenTheFileIsRevertedOnDisk() async throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let main = pkg.path("Sources/Demo/main.swift")
        let m = try WorkspaceShellModel(url: pkg.url, engine: ScriptedEngine(lines: [], issues: []))
        m.recovery = EditorRecovery(directory: pkg.url.path + "/.recovery-test")
        let server = B7F14FakeServer()
        await m.session.startLanguageService(transport: server)
        m.open(main)
        let original = try String(contentsOfFile: main, encoding: .utf8)
        try await Task.sleep(nanoseconds: 50_000_000)
        // "git checkout" brings an error in.
        try rewrite(main, original + "oops()\n")
        m.checkOpenFilesOnDisk()
        #expect(await poll { server.version(main) >= 2 })
        let broken = server.version(main)
        server.publish(main, errorsAt: [2], version: broken)
        #expect(await poll { m.editorIssues.keys.sorted() == [3] })
        #expect(m.allIssues.contains { $0.file == main && $0.line == 3 })

        // "git checkout ." reverts it.
        try rewrite(main, original)
        m.checkOpenFilesOnDisk()
        #expect(m.editor?.buffer.text == original)
        #expect(m.editorIssues.isEmpty)
        #expect(!m.allIssues.contains { $0.file == main }, "\(m.allIssues.map(\.message))")
        // The server's late answer for the broken text is ignored.
        server.publish(main, errorsAt: [2], version: broken)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(m.editorIssues.isEmpty)
        #expect(!m.allIssues.contains { $0.file == main })
        // Its answer for the reverted text: nothing.
        server.publish(main, errorsAt: [], version: server.version(main))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(m.editorIssues.isEmpty && !m.allIssues.contains { $0.file == main })
    }

    /// A build's error for a file that then reverts on disk: its row and
    /// band go with the reload.
    @Test func buildErrorGoesWhenTheFileIsRevertedOnDisk() async throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let main = pkg.path("Sources/Demo/main.swift")
        let error = Diagnostic(severity: .error, message: "cannot find 'oops' in scope", location: .init(file: main, line: 2, column: 1))
        let m = try WorkspaceShellModel(url: pkg.url, engine: ScriptedEngine(lines: [], issues: [error]))
        m.recovery = EditorRecovery(directory: pkg.url.path + "/.recovery-test")
        m.open(main)
        _ = await m.build()
        #expect(m.editorIssues.keys.sorted() == [2])
        #expect(m.allIssues.contains { $0.file == main })
        try await Task.sleep(nanoseconds: 50_000_000)
        try rewrite(main, "print(\"reverted\")\n")
        m.checkOpenFilesOnDisk()
        #expect(m.editorIssues.isEmpty)
        #expect(!m.allIssues.contains { $0.file == main }, "\(m.allIssues.map(\.message))")
    }

    /// An error from the build, fixed by an edit: once the server has
    /// checked the edited text (no errors), the build's row and band go.
    @Test func buildErrorFixedByAnEditGoesAfterTheNextCheck() async throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let main = pkg.path("Sources/Demo/main.swift")
        let error = Diagnostic(severity: .error, message: "cannot find 'oops' in scope", location: .init(file: main, line: 2, column: 1))
        let m = try WorkspaceShellModel(url: pkg.url, engine: ScriptedEngine(lines: [], issues: [error]))
        m.recovery = EditorRecovery(directory: pkg.url.path + "/.recovery-test")
        let server = B7F14FakeServer()
        await m.session.startLanguageService(transport: server)
        m.open(main)
        _ = await m.build()
        #expect(m.allIssues.contains { $0.file == main })
        let opened = server.version(main)
        let b = try #require(m.editor?.buffer)
        b.setCaret(b.length)
        b.insertText("// fixed\n")
        #expect(await poll { server.version(main) > opened })
        // Before the check: the build's error still stands.
        #expect(m.allIssues.contains { $0.file == main })
        server.publish(main, errorsAt: [], version: server.version(main))
        #expect(await poll { !m.allIssues.contains { $0.file == main } }, "\(m.allIssues.map(\.message))")
        #expect(m.editorIssues.isEmpty)
    }

    /// After ordinary edits (v2, v3), a late answer for v2 is dropped: it neither
    /// shows its error nor marks the file checked; v3's answer is taken.
    @Test func aLateAnswerForAnEditedTextIsDropped() async throws {
        let pkg = try TempPackage()
        defer { pkg.remove() }
        let main = URL(fileURLWithPath: pkg.path("Sources/Demo/main.swift"))
        let other = URL(fileURLWithPath: pkg.path("Sources/Demo/other.swift"))
        let server = B7F14FakeServer()
        let service = try await LanguageService(transport: server, root: pkg.url)
        service.open(main, text: "print(1)\n")
        service.open(other, text: "print(2)\n")
        service.change(main, text: "print(1)\noops()\n")
        service.change(main, text: "print(1)\n")
        #expect(await poll { server.version(main.path) == 3 })
        server.publish(main.path, errorsAt: [1], version: 2)
        // An answer without a version for another file, after it: once it is in, v2's was read.
        server.publish(other.path, errorsAt: [], version: nil)
        #expect(await poll { service.checkedPaths.contains(other.standardizedFileURL.path) })
        let path = main.standardizedFileURL.path
        #expect(service.liveDiagnostics[path] == nil && !service.checkedPaths.contains(path))
        server.publish(main.path, errorsAt: [], version: 3)
        #expect(await poll { service.checkedPaths.contains(path) })
        #expect(service.liveDiagnostics[path]?.isEmpty == true)
        await service.stop()
    }
}
