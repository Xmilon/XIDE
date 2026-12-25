// XIDE: the iPhone's live picture from `xide-phone serve`: H.264 over a
// WebSocket on 127.0.0.1, decoded by `xide-phone decode` at the size the panel shows, so a decoder crash cannot
// take XIDE down and no large picture is copied or scaled here.

import Foundation
import YcodeAppleID
import YcodeSubprocess
#if os(Windows)
import WinSDK
#endif

/// H.264 as the server sends it (AVCC) turned into what the decoder reads (Annex B).
enum PhoneVideo {
    static let start: [UInt8] = [0, 0, 0, 1]
    /// An access unit delimiter: ends the frame; the decoder goes by it.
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
    /// What ended first.
    enum End: Sendable { case decoder, connection }

    private let lock = NSLock()
    private let decoder = Process()
    private let input = Pipe(), output = Pipe()
    private var socket: AnisetteWebSocket?
    private var stopped = false
    private var latest: DeviceScreenPicture?

    /// `onPicture` says that `take()` has a new picture; `onEnd` comes once, unless stopped.
    func start(server: URL, tool: String, info: PhoneInfo, width: Int, height: Int,
               onPicture: @escaping @Sendable () -> Void, onEnd: @escaping @Sendable (End) -> Void) throws {
        #if !os(Windows)
        signal(SIGPIPE, SIG_IGN)   // a decoder that ended must be an error here, not the end of XIDE
        #endif
        decoder.executableURL = URL(fileURLWithPath: tool)
        // The video has rows below the screen: the decoder leaves them out.
        decoder.arguments = ["decode"] + [info.width, info.height, width, height].map(String.init)
        decoder.standardInput = input
        decoder.standardOutput = output
        decoder.standardError = FileHandle.nullDevice
        try decoder.runWithSignalsUnblocked()   // `terminate` must reach it
        let reader = output.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            let size = width * height * 4
            #if !os(Windows)
            let fd = reader.fileDescriptor
            #endif
            while true {
                // Read straight into the picture's own memory: megabytes a frame.
                let frame = [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
                    while count < size {
                        #if os(Windows)
                        var n: DWORD = 0
                        guard ReadFile(reader._handle, buffer.baseAddress! + count, DWORD(size - count), &n, nil), n > 0 else { break }
                        count += Int(n)
                        #else
                        let n = read(fd, buffer.baseAddress! + count, size - count)
                        if n < 0, errno == EINTR { continue }
                        if n <= 0 { break }
                        count += n
                        #endif
                    }
                }
                guard frame.count == size, let self else { break }
                self.lock.withLock { self.latest = DeviceScreenPicture(width: width, height: height, rgba: frame) }
                onPicture()
            }
            if self?.stop() == true { onEnd(.decoder) }
        }
        Task.detached { [self] in
            do {
                var parts = URLComponents(url: server, resolvingAgainstBaseURL: false)!
                parts.scheme = "ws"
                parts.path = "/screen"
                let s = try await AnisetteWebSocket.open(parts.url!)
                guard lock.withLock({ if !stopped { socket = s }; return !stopped }) else { s.close(); return }
                let writer = input.fileHandleForWriting
                func decode(_ bytes: [UInt8]) {
                    do { try writer.write(contentsOf: Data(bytes)) } catch { if stop() { onEnd(.decoder) } }
                }
                while !lock.withLock({ stopped }) {
                    let m = [UInt8](try await s.receive())
                    guard m.count > 9 else { continue }
                    let body = Array(m[9...])
                    switch m[0] {
                    case 1: if let p = PhoneVideo.parameterSets(avcC: body) { decode(p) }
                    case 2, 4: if let f = PhoneVideo.annexB(avcc: body) { decode(f) }
                    default: break
                    }
                }
            } catch { if stop() { onEnd(.connection) } }
        }
    }

    /// The newest picture, once.
    func take() -> DeviceScreenPicture? { lock.withLock { defer { latest = nil }; return latest } }

    /// False when it had stopped already.
    @discardableResult
    func stop() -> Bool {
        let (isFirst, s): (Bool, AnisetteWebSocket?) = lock.withLock {
            defer { stopped = true; socket = nil }
            return (!stopped, socket)
        }
        guard isFirst else { return false }
        s?.close()
        try? input.fileHandleForWriting.close()
        if decoder.isRunning { decoder.terminate() }
        return true
    }
}
