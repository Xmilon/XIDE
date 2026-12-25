// Where a share server's display stream comes from: the device's display
// socket on this machine, the same socket on a simulator host through an
// ssh forward (keys only), or a host paired over Ycode's link.

import Foundation
import YcodeDisplayStream
import YcodeSimLink
import YcodeSubprocess

public enum ShareUpstream: Codable, Equatable, Sendable, CustomStringConvertible {
    /// `ycode-simd --display-server unix:<path>` on this machine.
    case socket(path: String)
    /// The display socket on a simulator host, forwarded with `ssh -L`.
    case ssh(destination: String, socket: String)
    /// A device of a host paired over Ycode's link (`sim-link.md`).
    case link(host: String, device: String)

    public var description: String {
        switch self {
        case .socket: "this machine"
        case .ssh(let d, _): "\(d.split(separator: "@").last.map(String.init) ?? d) over ssh"
        case .link(let h, _): "\(h) over XIDE’s link"
        }
    }

    /// Whether frame times are on this machine's monotonic clock (the viewer's
    /// frame-age measurement is only meaningful then).
    public var sameClock: Bool { if case .socket = self { return true } else { return false } }
}

/// Opens connections to an upstream, keeping an ssh forward while needed.
final class ShareUpstreamOpener: @unchecked Sendable {
    let upstream: ShareUpstream
    let stateFolder: URL
    private let lock = NSLock()
    private var forward: Process?
    private var forwardSocket: String?

    init(_ upstream: ShareUpstream, stateFolder: URL) {
        self.upstream = upstream
        self.stateFolder = stateFolder
    }

    func open() throws -> DisplayTransport {
        switch upstream {
        case .socket(let path):
            return try DisplayConnection.connect(to: .unix(path))
        case .ssh(let destination, let remote):
            let local = try ensureForward(destination: destination, remote: remote)
            return try DisplayConnection.connect(to: .unix(local))
        case .link(let host, let device):
            let client = try LinkClient()
            return try client.display(try client.host(named: host), device: device, media: false)
        }
    }

    private func ensureForward(destination: String, remote: String) throws -> String {
        try lock.withLock {
            if let p = forward, p.isRunning, let s = forwardSocket { return s }
            let local = stateFolder.appendingPathComponent("upstream.sock").path
            unlink(local)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: HostTool.path("ssh"))
            p.arguments = ["-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=15", "-N",
                           "-L", "\(local):\(remote)", destination]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            var waited = 0.0
            while !FileManager.default.fileExists(atPath: local) && waited < 15 && p.isRunning {
                Thread.sleep(forTimeInterval: 0.1)
                waited += 0.1
            }
            guard FileManager.default.fileExists(atPath: local) else {
                if p.isRunning { p.terminate() }
                throw DisplaySocketError(message: "the ssh forward to \(destination) did not start (is its key authorized?)")
            }
            forward = p
            forwardSocket = local
            return local
        }
    }

    func close() {
        lock.withLock {
            if let p = forward, p.isRunning { p.terminate(); p.waitUntilExit() }
            if let s = forwardSocket { unlink(s) }
            forward = nil
            forwardSocket = nil
        }
    }
}
