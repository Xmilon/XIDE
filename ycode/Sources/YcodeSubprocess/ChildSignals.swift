import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

extension Process {
    /// `run()`, with no signal blocked in the child.
    ///
    /// A child starts with the signal mask of the thread that spawns it, and
    /// `Process` does not reset it. Dispatch's worker threads (and so Swift
    /// concurrency's on Linux) block nearly every signal, SIGINT and SIGTERM
    /// included, so a child spawned there can be stopped only with SIGKILL:
    /// `interrupt()` and `terminate()` stay pending in it for ever, and a
    /// tool that waits for input then never ends. The mask of this thread is
    /// cleared for the length of the spawn and restored after it.
    public func runWithSignalsUnblocked() throws {
        #if os(Windows)
        try findProgram()
        try run()
        ChildSignals.adopt(self)
        #else
        var none = sigset_t(), saved = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &saved)
        defer { pthread_sigmask(SIG_SETMASK, &saved, nil) }
        try run()
        #endif
    }

    #if os(Windows)
    /// Ycode names tools as on Unix: `/usr/bin/git`, `/bin/sh`, `/usr/bin/env swift`.
    /// Windows has none of these folders, so the tool is searched on the child's
    /// path (`SearchPath`), and what `env` would do is done here.
    func findProgram() throws {
        var env = WindowsEnvironment.forOtherPrograms(environment ?? ProcessInfo.processInfo.environment)
        var words = arguments ?? []
        guard var tool = executableURL?.path else { return }
        if tool.hasSuffix("/usr/bin/env") {
            while let word = words.first {
                words.removeFirst()
                if word == "-C", let folder = words.first {
                    currentDirectoryURL = URL(fileURLWithPath: folder)
                    words.removeFirst()
                } else if let equals = word.firstIndex(of: "=") {
                    env[String(word[..<equals])] = String(word[word.index(after: equals)...])
                } else {
                    tool = word
                    break
                }
            }
        }
        let name = (tool as NSString).lastPathComponent
        if !tool.contains("/") && !tool.contains("\\") || tool.hasSuffix("/bin/" + name) && !FileManager.default.fileExists(atPath: tool),
           let found = SearchPath.find(name, environment: env) {
            tool = found
        }
        // cmd.exe, which runs these, would take such an argument for commands.
        if tool.lowercased().hasSuffix(".cmd") || tool.lowercased().hasSuffix(".bat"), words.contains(where: { $0.contains { "&|<>^%!\r\n".contains($0) } }) {
            throw UnsafeScriptArgument(script: name)
        }
        // Windows names it Path; a child with both names may read either.
        if let path = env.removeValue(forKey: "PATH") { env["Path"] = path }
        (executableURL, arguments, environment) = (URL(fileURLWithPath: tool), words, env)
    }
    #endif
}

#if os(Windows)
struct UnsafeScriptArgument: LocalizedError, CustomStringConvertible {
    var script: String
    var description: String { "\(script) is a command script, and Windows cannot safely pass it text with & | < > ^ % ! or line breaks." }
    var errorDescription: String? { description }
}

/// Windows has no signals between processes: each of these ends the child.
public let SIGKILL: Int32 = 9

/// Ends the child `pid` and what it started.
@discardableResult public func kill(_ pid: Int32, _ signal: Int32) -> Int32 {
    ChildSignals.send(signal, to: pid)
    return 0
}
#endif

/// Signals for a child and the processes it started.
public enum ChildSignals {
    /// Sends `signal` to the child's process group when the child leads one
    /// of its own (`Process` starts every child in a new group), as a
    /// terminal's Control-C does, so a shell's foreground command or a tool's
    /// helpers get it too; otherwise to the child alone. Never to this
    /// process's own group.
    /// On Windows every signal ends the child and what it started at once.
    public static func send(_ signal: Int32, to pid: Int32) {
        guard pid > 0 else { return }
        #if os(Windows)
        // An error status, which `Process` reports as ended by a signal.
        let status = 0xC000_0000 | UINT(signal)
        if let job = lock.withLock({ jobs[pid] }) { TerminateJobObject(job, status); return }
        guard let process = OpenProcess(DWORD(PROCESS_TERMINATE), false, DWORD(pid)) else { return }
        TerminateProcess(process, status)
        CloseHandle(process)
        #else
        let group = getpgid(pid)
        if group == pid && group != getpgrp() {
            kill(-group, signal)
        } else {
            kill(pid, signal)
        }
        #endif
    }

    #if os(Windows)
    private static let lock = NSLock()
    /// The job of each child: it holds the processes the child starts, also after the child has ended.
    nonisolated(unsafe) private static var jobs: [Int32: HANDLE] = [:]

    /// Puts a child that has just started in a job of its own.
    static func adopt(_ child: Process) {
        guard let job = CreateJobObjectW(nil, nil) else { return }
        guard AssignProcessToJobObject(job, child.processHandle) else { CloseHandle(job); return }
        lock.withLock {
            for (pid, job) in jobs {
                var info = JOBOBJECT_BASIC_ACCOUNTING_INFORMATION()
                if QueryInformationJobObject(job, JobObjectBasicAccountingInformation, &info, DWORD(MemoryLayout.size(ofValue: info)), nil), info.ActiveProcesses == 0 {
                    CloseHandle(job)
                    jobs[pid] = nil
                }
            }
            jobs[child.processIdentifier] = job
        }
    }
    #endif
}
