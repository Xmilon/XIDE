// XIDE: the iPhone's live picture from XLauncher's `tools/phone serve`
// (its docs/device-protocol.md): H.264 over a WebSocket on 127.0.0.1, decoded
// by an ffmpeg process at the size the panel shows, so a decoder crash cannot
// take XIDE down and no large picture is copied or scaled here.

import Foundation
import YcodeAppleID

/// H.264 as the server sends it (AVCC) turned into what ffmpeg reads (Annex B).
enum PhoneVideo {
    static let start: [UInt8] = [0, 0, 0, 1]
    /// An access unit delimiter: ends the frame, so the decoder need not wait for the next one.
    static let delimiter: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0]

    /// The SPS and PPS of an avcC record; nil when it is damaged.
    static func parameterSets(avcC d: [UInt8]) -> [UInt8]? {
        guard d.count > 6, d[0] == 1 else { return nil }
        var out: [UInt8] = [], i = 5
        for mask in [UInt8(0x1F), 0xFF] {
            guard i < d.count else { return nil }
            let count = Int(d[i] & mask)
            i += 1
            for _ in 0..<count {
                guard i + 2 <= d.count else { return nil }
                let n = Int(d[i]) << 8 | Int(d[i + 1])
                i += 2
                guard i + n <= d.count else { return nil }
                out += start + d[i..<i + n]
                i += n
            }
        }
        return out.isEmpty ? nil : out
    }

    /// A frame's NAL units with start codes; nil when a length runs past the end.
    static func annexB(avcc d: [UInt8]) -> [UInt8]? {
        var out: [UInt8] = [], i = 0
        out.reserveCapacity(d.count + 16)
        while i < d.count {
            guard i + 4 <= d.count else { return nil }
            let n = Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
            i += 4
            guard n > 0, i + n <= d.count else { return nil }
            out += start + d[i..<i + n]
            i += n
        }
        return out.isEmpty ? nil : out + delimiter
    }
}

/// What the server says about the iPhone (`GET /`).
public struct PhoneInfo: Equatable, Sendable, Decodable {
    public var device: String?
    public var model: String?
    public var width: Int
    public var height: Int
}

/// One connection to the stream and its decoder; a new size needs a new one.
final class PhoneStream: @unchecked Sendable {
    private let lock = NSLock()
    private let decoder = Process()
    private let input = Pipe(), output = Pipe()
    private var socket: AnisetteWebSocket?
    private var stopped = false
    private var latest: DeviceScreenPicture?

    /// `onPicture` says that `take()` has a new picture; `onEnd` comes once, unless stopped.
    func start(server: URL, ffmpeg: String, info: PhoneInfo, width: Int, height: Int,
               onPicture: @escaping @Sendable () -> Void, onEnd: @escaping @Sendable (String) -> Void) throws {
        signal(SIGPIPE, SIG_IGN)   // a decoder that ended must be an error here, not the end of XIDE
        decoder.executableURL = URL(fileURLWithPath: ffmpeg)
        // One thread: more of them hold frames back. The video has rows below the screen: cropped.
        decoder.arguments = ["-hide_banner", "-loglevel", "error", "-probesize", "32", "-analyzeduration", "0", "-fflags", "nobuffer", "-flags", "low_delay",
                             "-threads", "1", "-f", "h264", "-i", "pipe:0",
                             "-vf", "crop=\(info.width):\(info.height):0:0,scale=\(width):\(height):flags=area",
                             "-fps_mode", "passthrough", "-pix_fmt", "rgba", "-f", "rawvideo", "pipe:1"]
        decoder.standardInput = input
        decoder.standardOutput = output
        decoder.standardError = FileHandle.nullDevice
        try decoder.run()
        let reader = output.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            let size = width * height * 4, fd = reader.fileDescriptor
            while true {
                // Read straight into the picture's own memory: megabytes a frame.
                let frame = [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
                    while count < size {
                        let n = read(fd, buffer.baseAddress! + count, size - count)
                        if n < 0, errno == EINTR { continue }
                        if n <= 0 { break }
                        count += n
                    }
                }
                guard frame.count == size, let self else { break }
                self.lock.withLock { self.latest = DeviceScreenPicture(width: width, height: height, rgba: frame) }
                onPicture()
            }
        }
        Task.detached { [self] in
            do {
                var parts = URLComponents(url: server, resolvingAgainstBaseURL: false)!
                parts.scheme = "ws"
                parts.path = "/screen"
                let s = try await AnisetteWebSocket.open(parts.url!)
                guard lock.withLock({ if !stopped { socket = s }; return !stopped }) else { s.close(); return }
                let writer = input.fileHandleForWriting
                while !lock.withLock({ stopped }) {
                    let m = [UInt8](try await s.receive())
                    guard m.count > 9 else { continue }
                    let body = Array(m[9...])
                    switch m[0] {
                    case 1: if let p = PhoneVideo.parameterSets(avcC: body) { try writer.write(contentsOf: Data(p)) }
                    case 2, 4: if let f = PhoneVideo.annexB(avcc: body) { try writer.write(contentsOf: Data(f)) }
                    default: break
                    }
                }
            } catch {
                if !lock.withLock({ stopped }) { onEnd("\(error)") }
            }
            stop()
        }
    }

    /// The newest picture, once.
    func take() -> DeviceScreenPicture? { lock.withLock { defer { latest = nil }; return latest } }

    func stop() {
        let s: AnisetteWebSocket? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            defer { socket = nil }
            return socket
        }
        s?.close()
        try? input.fileHandleForWriting.close()
        if decoder.isRunning { decoder.terminate() }
    }
}
