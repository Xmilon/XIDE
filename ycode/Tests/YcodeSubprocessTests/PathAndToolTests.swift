import Foundation
import Testing
@testable import YcodeSubprocess

/// Paths and tools as each system names them.
@Suite struct PathAndToolTests {
    @Test func absolutePaths() {
        #expect("/usr/bin".isAbsolutePath)
        for relative in ["", "a/b", "../a", "~", "C"] { #expect(!relative.isAbsolutePath) }
        #if os(Windows)
        for path in ["C:/a", "c:\\a", "\\\\server\\share"] { #expect(path.isAbsolutePath) }
        #else
        #expect(!"C:/a".isAbsolutePath)
        #endif
    }

    @Test func pathsFromOutsideStayInTheirFolder() {
        for good in ["a", "a/b.swift", "a..b/c"] { #expect(good.staysBelowItsFolder) }
        for bad in ["/etc/passwd", "../a", "a/../../b"] { #expect(!bad.staysBelowItsFolder) }
        #if os(Windows)
        for bad in ["C:/a", "C:a", "\\a", "..\\a", "a\\..\\..\\b", "a.txt:hidden"] { #expect(!bad.staysBelowItsFolder) }
        #endif
    }

    @Test func walksUpEndAtTheRoot() {
        for start in ["/usr/share/doc", FileManager.default.temporaryDirectory.path] {
            var folder = URL(fileURLWithPath: start), steps = 0
            while !folder.isRootFolder, steps < 50 { folder.deleteLastPathComponent(); steps += 1 }
            #expect(steps > 0 && steps < 50)
        }
    }

    @Test func toolsAreFoundOnTheSearchPath() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(Windows)
        let program = folder.appendingPathComponent("tool.exe")
        #else
        let program = folder.appendingPathComponent("tool")
        #endif
        try Data().write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let path = ["PATH": ["/nowhere", folder.path].joined(separator: SearchPath.separator)]
        #expect(SearchPath.find("tool", environment: path).map { ($0 as NSString).lastPathComponent } == program.lastPathComponent)
        #expect(SearchPath.find("no-such-tool", environment: path) == nil)
    }

    /// Git for Windows brings `sh`; `env` is done by `runWithSignalsUnblocked`.
    @Test func unixNamesRunEverywhere() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["XIDE_TEST=a b", "sh", "-c", "printf %s \"$XIDE_TEST\""]
        let out = Pipe()
        p.standardOutput = out
        try p.runWithSignalsUnblocked()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "a b")
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    #if os(Windows)
    @Test func scriptsAreNotGivenCommands() {
        #expect(throws: UnsafeScriptArgument.self) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "C:/a/tool.cmd")
            p.arguments = ["a & calc"]
            try p.findProgram()
        }
    }

    /// The end of a tool also ends what it started.
    @Test(.timeLimit(.minutes(1))) func theWholeTreeEnds() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "ping -n 60 127.0.0.1 & echo started; wait"]
        let out = Pipe()
        p.standardOutput = out
        try p.runWithSignalsUnblocked()
        _ = out.fileHandleForReading.availableData
        ChildSignals.send(SIGKILL, to: p.processIdentifier)
        _ = out.fileHandleForReading.readDataToEndOfFile()   // ends only when the last holder of the pipe has ended
        p.waitUntilExit()
        #expect(p.terminationStatus != 0)
    }
    #endif
}
