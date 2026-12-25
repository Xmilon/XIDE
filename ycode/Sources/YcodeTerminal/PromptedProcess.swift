// XIDE: a program that asks its questions in a terminal, answered by XIDE
// instead of on the screen (xtool's sign-in).

import Foundation
import SwiftTerm
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public final class PromptedProcess: LocalProcessDelegate, @unchecked Sendable {
    /// What it writes, until it ends.
    public let output: AsyncStream<[UInt8]>
    private let out: AsyncStream<[UInt8]>.Continuation
    private var process: LocalProcess?
    private let lock = NSLock()
    private var code: Int32?
    #if os(Windows)
    private var text = ConsoleText()
    #endif

    /// Known once `output` ended; nil when it did not end by itself.
    public var exitCode: Int32? { lock.withLock { code } }

    public init(_ command: [String], environment: [String: String]) {
        (output, out) = AsyncStream.makeStream()
        let p = LocalProcess(delegate: self)
        process = p
        p.startProcess(executable: command[0], args: Array(command.dropFirst()), environment: environment.map { "\($0)=\($1)" })
        #if !os(Windows)   // there a program sets its console's echo itself
        // Answers are never echoed, and no character in one is a command to the terminal.
        guard case .success(let primary?) = p.duplicatePrimaryDescriptor() else { return }
        var t = termios()
        if tcgetattr(primary, &t) == 0 {
            t.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
            t.c_iflag &= ~tcflag_t(IXON)
            tcsetattr(primary, TCSANOW, &t)
        }
        close(primary)
        #endif
    }

    /// Types a line and presses Return.
    public func answer(_ line: String) {
        #if os(Windows)
        let end = "\r"
        #else
        let end = "\n"
        #endif
        process?.send(data: Array((line + end).utf8)[...])
    }

    public func stop() { process?.terminate() }

    public func dataReceived(slice: ArraySlice<UInt8>) {
        #if os(Windows)
        if slice.contains(0x1B), String(decoding: slice, as: UTF8.self).contains("\u{1b}[c") { process?.send(data: Array("\u{1b}[?1;2c".utf8)[...]) }   // newer consoles wait for this answer
        out.yield(text.plain(slice))
        #else
        out.yield(Array(slice))
        #endif
    }

    public func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        lock.withLock { code = exitCode }
        out.finish()
    }

    public func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        dataReceived(slice: Array("Error: \(error)".utf8)[...])
        out.finish()
    }

    public func getWindowSize() -> winsize { winsize(ws_row: 50, ws_col: 500, ws_xpixel: 0, ws_ypixel: 0) }
}
