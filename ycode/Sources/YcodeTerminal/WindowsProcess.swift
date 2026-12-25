// XIDE: a program in a Windows console, through ConPTY. SwiftTerm has its
// `LocalProcess` only for Unix; this has the parts of it that XIDE uses.
#if os(Windows)
import Foundation
import WinSDK

public struct winsize: Sendable {
    public var ws_row, ws_col, ws_xpixel, ws_ypixel: UInt16
}

public struct LocalProcessError: Error, CustomStringConvertible {
    public let description: String
}

public protocol LocalProcessDelegate: AnyObject {
    func dataReceived(slice: ArraySlice<UInt8>)
    /// `exitCode`: nil when it was stopped.
    func processTerminated(_ source: LocalProcess, exitCode: Int32?)
    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError)
    func getWindowSize() -> winsize
}

public final class LocalProcess: @unchecked Sendable {
    private weak var delegate: LocalProcessDelegate?
    private let lock = NSLock()
    private let writing = DispatchQueue(label: "xide.terminal.input")
    /// All nil once the program has ended.
    private var console: HPCON?, input: HANDLE?, job: HANDLE?
    private var isStopped = false

    public init(delegate: LocalProcessDelegate) { self.delegate = delegate }

    public func startProcess(executable: String, args: [String], environment: [String], currentDirectory: String? = nil) {
        do { try start([executable] + args, environment, currentDirectory) } catch {
            delegate?.processFailedToStart(self, error: error)
        }
    }

    private func start(_ command: [String], _ environment: [String], _ folder: String?) throws(LocalProcessError) {
        func failure(_ what: String, _ code: DWORD = GetLastError()) -> LocalProcessError { LocalProcessError(description: "\(what) (Windows error \(code)).") }
        var childInput: HANDLE?, input: HANDLE?, output: HANDLE?, childOutput: HANDLE?
        guard CreatePipe(&childInput, &input, nil, 0), CreatePipe(&output, &childOutput, nil, 0), let childInput, let input, let output, let childOutput else {
            throw failure("No pipe for the terminal")
        }
        var console: HPCON?
        let made = CreatePseudoConsole(Self.size(delegate?.getWindowSize() ?? winsize(ws_row: 25, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)), childInput, childOutput, 0, &console)
        CloseHandle(childInput)
        CloseHandle(childOutput)
        guard made >= 0, let console else {
            CloseHandle(input)
            CloseHandle(output)
            throw failure("Windows made no console", DWORD(bitPattern: made))
        }
        guard let child = Self.create(command, environment, folder, console) else {
            let e = failure("Cannot start \(command[0])")
            ClosePseudoConsole(console)
            CloseHandle(input)
            CloseHandle(output)
            throw e
        }
        let job = CreateJobObjectW(nil, nil)
        if let job { AssignProcessToJobObject(job, child.hProcess) }
        ResumeThread(child.hThread)
        CloseHandle(child.hThread)
        lock.withLock { (self.console, self.input, self.job) = (console, input, job) }

        nonisolated(unsafe) let process = child.hProcess!, reading = output
        let ended = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in   // the console stays open after its program: closing it ends the reader
            WaitForSingleObject(process, INFINITE)
            lock.lock()
            nonisolated(unsafe) let (console, input) = (self.console, self.input)
            (self.console, self.input) = (nil, nil)
            lock.unlock()
            if let console { ClosePseudoConsole(console) }
            writing.async { if let input { CloseHandle(input) } }
            ended.signal()
        }
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 65536), count: DWORD = 0
            while ReadFile(reading, &buffer, DWORD(buffer.count), &count, nil), count > 0 { delegate?.dataReceived(slice: buffer[..<Int(count)]) }
            CloseHandle(reading)
            ended.wait()
            var code: DWORD = 0
            GetExitCodeProcess(process, &code)
            CloseHandle(process)
            let stopped = lock.withLock {
                if let job = self.job { CloseHandle(job) }
                self.job = nil
                return isStopped
            }
            delegate?.processTerminated(self, exitCode: stopped ? nil : Int32(bitPattern: UInt32(code)))
        }
    }

    /// The program, not running yet.
    private static func create(_ command: [String], _ environment: [String], _ folder: String?, _ console: HPCON) -> PROCESS_INFORMATION? {
        var bytes: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, 1, 0, &bytes)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: 16)
        defer { memory.deallocate() }
        let list = LPPROC_THREAD_ATTRIBUTE_LIST(memory)
        guard InitializeProcThreadAttributeList(list, 1, 0, &bytes) else { return nil }
        defer { DeleteProcThreadAttributeList(list) }
        // PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, a macro Swift does not import.
        guard UpdateProcThreadAttribute(list, 0, 0x0002_0016, console, SIZE_T(MemoryLayout<HPCON>.size), nil, nil) else { return nil }
        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)   // none, or it would get XIDE's own in place of the console
        startup.lpAttributeList = list
        var child = PROCESS_INFORMATION()
        let flags = DWORD(EXTENDED_STARTUPINFO_PRESENT) | DWORD(CREATE_UNICODE_ENVIRONMENT) | DWORD(CREATE_SUSPENDED)
        var line = Array(command.map(quoted).joined(separator: " ").utf16) + [0]
        var block = Array((environment.joined(separator: "\0") + "\0").utf16) + [0]
        let folder = folder.map { Array($0.replacingOccurrences(of: "/", with: "\\").utf16) + [0] }
        let started = withUnsafeMutablePointer(to: &startup) { s in
            s.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { s in
                block.withUnsafeMutableBytes { block in
                    if let folder { CreateProcessW(nil, &line, nil, nil, false, flags, block.baseAddress, folder, s, &child) } else { CreateProcessW(nil, &line, nil, nil, false, flags, block.baseAddress, nil, s, &child) }
                }
            }
        }
        return started ? child : nil
    }

    /// One word of a command line, as the C runtime takes it apart again.
    static func quoted(_ word: String) -> String {
        guard word.isEmpty || word.contains(where: { " \t\n\"".contains($0) }) else { return word }
        var out = "\"", slashes = 0
        for c in word {
            if c == "\\" { slashes += 1; continue }
            out += String(repeating: "\\", count: c == "\"" ? slashes * 2 + 1 : slashes)
            slashes = 0
            out.append(c)
        }
        return out + String(repeating: "\\", count: slashes * 2) + "\""
    }

    private static func size(_ s: winsize) -> COORD { COORD(X: SHORT(clamping: s.ws_col), Y: SHORT(clamping: s.ws_row)) }

    public func send(data: ArraySlice<UInt8>) {
        writing.async { [self] in
            guard let input = lock.withLock({ input }) else { return }
            var bytes = Array(data), written: DWORD = 0
            while !bytes.isEmpty, WriteFile(input, bytes, DWORD(bytes.count), &written, nil), written > 0 { bytes.removeFirst(Int(written)) }
        }
    }

    @discardableResult public func updateWindowSize(_ size: inout winsize) -> Bool {
        lock.withLock { console.map { ResizePseudoConsole($0, Self.size(size)) >= 0 } ?? false }
    }

    /// Ends the program and what it started.
    public func terminate() {
        lock.withLock {
            guard let job else { return }
            isStopped = true
            TerminateJobObject(job, 1)
        }
    }

    /// A Windows console has no control characters to ask for.
    public func terminalControlBytesForPaste() -> Set<UInt8>? { nil }
}
#endif
