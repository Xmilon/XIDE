import Foundation
import Testing
import YcodeSubprocess

/// A run waits for its child without running the caller's run loop. A
/// `waitUntilExit()` on the main thread could leave a queued block that
/// stopped the test runner's main loop later, and the whole run then ended
/// with status 0 and no summary.
@Suite struct ProcessExitTests {
    /// Runs `body` on a thread of its own with a block queued on that
    /// thread's run loop; true when the block ran during `body`.
    private func runLoopRan(during body: @escaping @Sendable () -> Void) -> Bool {
        final class Flag: @unchecked Sendable { var ran = false }
        let flag = Flag(), done = DispatchSemaphore(value: 0)
        let thread = Thread {
            RunLoop.current.perform { flag.ran = true }
            body()
            done.signal()
        }
        thread.start()
        done.wait()
        return flag.ran
    }

    /// The child closes its output at once and lives on, so the run waits
    /// for its exit, not for its pipes.
    private static let closesOutputThenSleeps = ["-c", "exec >&- 2>&-; sleep 0.3"]

    @Test func subprocessWaitDoesNotRunTheRunLoop() {
        let ran = runLoopRan { _ = try? Subprocess.run("/bin/sh", Self.closesOutputThenSleeps) }
        #expect(!ran)
    }

    @Test func streamingWaitStillEndsTheStream() async throws {
        var lines: [String] = []
        for try await line in StreamingSubprocess.lines(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo one; exec >&-; sleep 0.2"]) {
            lines.append(line)
        }
        #expect(lines == ["one"])
    }

    @Test func waitReportsTheExitStatus() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "exit 7"]
        let exited = ProcessExit(of: p)
        try p.runWithSignalsUnblocked()
        let ran = runLoopRan { exited.wait() }
        #expect(!ran)
        #expect(p.terminationStatus == 7)
        exited.wait() // a second wait returns at once
    }

    @Test func keepsAnEarlierTerminationHandler() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "exit 0"]
        let called = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in called.signal() }
        let exited = ProcessExit(of: p)
        try p.runWithSignalsUnblocked()
        #expect(exited.wait(timeout: 20))
        #expect(called.wait(timeout: .now()) == .success)
    }

    @Test func timedWaitGivesUpWhileTheChildRuns() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 5"]
        let exited = ProcessExit(of: p)
        try p.runWithSignalsUnblocked()
        #expect(!exited.wait(timeout: 0.1))
        p.terminate()
        #expect(exited.wait(timeout: 20))
    }
}
