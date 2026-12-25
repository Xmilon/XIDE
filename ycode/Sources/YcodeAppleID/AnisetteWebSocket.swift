// The anisette server's provisioning session on Linux and Windows (B7-ANISETTE): a
// minimal WebSocket client (RFC 6455) of Ycode's own. Linux distributions
// often build libcurl without WebSockets (Ubuntu 24.04's 8.5 is one), and
// Foundation's URLSessionWebSocketTask on Linux needs them ("WebSockets not
// supported by libcurl"). On Windows it reports the lost connection (-1005) in
// place of the last message when the server closes right after it, as this one
// does. macOS keeps URLSessionWebSocketTask.
//
// The connection comes from libcurl in CONNECT_ONLY mode (`CYcodeCurl`):
// plain TCP for a loopback ws:// server, TCP and TLS (the system's trust) for
// wss://. On it Ycode does the HTTP/1.1 Upgrade handshake (checking
// Sec-WebSocket-Accept), sends masked text frames, reassembles fragmented
// messages, answers ping with pong and close with close. That is all the v3
// provisioning session needs: text messages one at a time.
import Crypto
import Foundation
#if os(Linux)
import CYcodeCurl
import Glibc
#elseif os(Windows)
import CYcodeCurl
import WinSDK
#endif

/// A blocking byte stream under the WebSocket client.
public protocol WebSocketByteStream: AnyObject {
    func write(_ bytes: [UInt8]) throws
    /// At least one byte; throws at the end of the stream or on a timeout.
    func read() throws -> [UInt8]
    func close()
}

public enum WebSocketError: Error, Equatable, CustomStringConvertible {
    case handshake(String)
    case protocolError(String)
    case closed(code: Int?, reason: String)
    case io(String)

    public var description: String {
        switch self {
        case .handshake(let what): "The anisette server refused the WebSocket: \(what)"
        case .protocolError(let what): "The anisette server's WebSocket broke the protocol: \(what)"
        case .closed(let code, let reason):
            "The anisette server closed the WebSocket" + (code.map { " (\($0))" } ?? "") + (reason.isEmpty ? "." : ": \(reason)")
        case .io(let what): "The WebSocket to the anisette server failed: \(what)"
        }
    }
}

/// RFC 6455 framing, client side.
public enum WebSocketFrame {
    public static let continuation: UInt8 = 0x0, text: UInt8 = 0x1, binary: UInt8 = 0x2, close: UInt8 = 0x8, ping: UInt8 = 0x9, pong: UInt8 = 0xA
    static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /// The Sec-WebSocket-Accept a server must answer for `key`.
    public static func accept(forKey key: String) -> String { Data(Insecure.SHA1.hash(data: Data((key + guid).utf8))).base64EncodedString() }

    /// A client frame: always masked with `mask` (four bytes).
    public static func client(opcode: UInt8, payload: [UInt8], fin: Bool = true, mask: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [(fin ? 0x80 : 0) | (opcode & 0x0F)]
        let n = payload.count
        if n < 126 {
            out.append(0x80 | UInt8(n))
        } else if n <= 0xFFFF {
            out += [0x80 | 126, UInt8(n >> 8), UInt8(n & 0xFF)]
        } else {
            out.append(0x80 | 127)
            out += (0..<8).reversed().map { UInt8((UInt64(n) >> (8 * UInt64($0))) & 0xFF) }
        }
        out += mask
        out += payload.enumerated().map { $0.element ^ mask[$0.offset % 4] }
        return out
    }

    public static func randomBytes(_ n: Int) -> [UInt8] { (0..<n).map { _ in UInt8.random(in: 0...255) } }
}

/// The client half of a WebSocket over a byte stream (blocking; one caller at a time).
public final class WebSocketConnection {
    public static let maxMessage = 16 << 20
    let stream: any WebSocketByteStream
    let mask: () -> [UInt8]
    var buffer: [UInt8] = []
    var closed = false

    init(stream: any WebSocketByteStream, leftover: [UInt8], mask: @escaping () -> [UInt8]) {
        self.stream = stream
        buffer = leftover
        self.mask = mask
    }

    /// Sends the Upgrade request and checks the answer. Bytes after the
    /// answer's headers are the first frames.
    public static func handshake(stream: any WebSocketByteStream, host: String, path: String,
                                 key: String = Data(WebSocketFrame.randomBytes(16)).base64EncodedString(),
                                 mask: @escaping () -> [UInt8] = { WebSocketFrame.randomBytes(4) }) throws -> WebSocketConnection {
        let request = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        try stream.write(Array(request.utf8))
        var bytes: [UInt8] = []
        let end: [UInt8] = [13, 10, 13, 10]
        var headerEnd: Int?
        while headerEnd == nil {
            bytes += try stream.read()
            headerEnd = bytes.count >= 4 ? (0...(bytes.count - 4)).first { Array(bytes[$0..<$0 + 4]) == end } : nil
            if headerEnd == nil, bytes.count > 16_384 { throw WebSocketError.handshake("an answer without an end of headers") }
        }
        let head = String(decoding: bytes[..<headerEnd!], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let status = lines.first ?? ""
        let parts = status.split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."), parts[1] == "101" else { throw WebSocketError.handshake("it answered \"\(status)\"") }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["upgrade"]?.lowercased() == "websocket",
              fields["connection"]?.lowercased().split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "upgrade" }) == true else {
            throw WebSocketError.handshake("the answer is not a WebSocket upgrade")
        }
        guard fields["sec-websocket-accept"] == WebSocketFrame.accept(forKey: key) else { throw WebSocketError.handshake("a wrong Sec-WebSocket-Accept") }
        return WebSocketConnection(stream: stream, leftover: Array(bytes[(headerEnd! + 4)...]), mask: mask)
    }

    func need(_ n: Int) throws {
        while buffer.count < n { buffer += try stream.read() }
    }

    func send(_ opcode: UInt8, _ payload: [UInt8]) throws {
        try stream.write(WebSocketFrame.client(opcode: opcode, payload: payload, mask: mask()))
    }

    public func sendText(_ text: String) throws {
        guard !closed else { throw WebSocketError.closed(code: nil, reason: "") }
        try send(WebSocketFrame.text, Array(text.utf8))
    }

    /// The next text or binary message, whole. Pings are answered; a close is answered and thrown.
    public func receiveMessage() throws -> Data {
        var message: [UInt8] = []
        var inMessage = false
        while true {
            try need(2)
            let b0 = buffer[0], b1 = buffer[1]
            let fin = b0 & 0x80 != 0, opcode = b0 & 0x0F
            guard b0 & 0x70 == 0 else { throw WebSocketError.protocolError("reserved bits set") }
            guard b1 & 0x80 == 0 else { throw WebSocketError.protocolError("a masked frame from the server") }
            var length = Int(b1 & 0x7F)
            var header = 2
            if length == 126 {
                try need(4)
                length = Int(buffer[2]) << 8 | Int(buffer[3])
                header = 4
            } else if length == 127 {
                try need(10)
                let v = buffer[2..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard v <= UInt64(Self.maxMessage) else { throw WebSocketError.protocolError("a frame of \(v) bytes") }
                length = Int(v)
                header = 10
            }
            if opcode >= 0x8, !fin || length > 125 { throw WebSocketError.protocolError("a fragmented or long control frame") }
            try need(header + length)
            let payload = Array(buffer[header..<header + length])
            buffer.removeFirst(header + length)
            switch opcode {
            case WebSocketFrame.close:
                let code = payload.count >= 2 ? Int(payload[0]) << 8 | Int(payload[1]) : nil
                if !closed {
                    closed = true
                    try? send(WebSocketFrame.close, Array(payload.prefix(2)))
                }
                throw WebSocketError.closed(code: code, reason: String(decoding: payload.dropFirst(2), as: UTF8.self))
            case WebSocketFrame.ping:
                try send(WebSocketFrame.pong, payload)
            case WebSocketFrame.pong:
                continue
            case WebSocketFrame.text, WebSocketFrame.binary:
                guard !inMessage else { throw WebSocketError.protocolError("a new message inside a fragmented one") }
                if fin { return Data(payload) }
                inMessage = true
                message = payload
            case WebSocketFrame.continuation:
                guard inMessage else { throw WebSocketError.protocolError("a continuation without a message") }
                message += payload
                guard message.count <= Self.maxMessage else { throw WebSocketError.protocolError("a message over \(Self.maxMessage) bytes") }
                if fin { return Data(message) }
            default:
                throw WebSocketError.protocolError("opcode \(opcode)")
            }
        }
    }

    /// Sends a close (1000) unless one was exchanged, and ends the stream.
    public func close() {
        if !closed {
            closed = true
            try? send(WebSocketFrame.close, [0x03, 0xE8])
        }
        stream.close()
    }
}

/// `AppleIDWebSocket` on Ycode's client: each call runs on one serial queue.
public final class AnisetteWebSocket: AppleIDWebSocket, @unchecked Sendable {
    let connection: WebSocketConnection
    let queue = DispatchQueue(label: "ycode.anisette.websocket")

    public init(connection: WebSocketConnection) { self.connection = connection }

    func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try body() }) } }
    }

    public func send(text: String) async throws { try await run { try self.connection.sendText(text) } }
    public func receive() async throws -> Data { try await run { try self.connection.receiveMessage() } }
    public func close() { queue.async { self.connection.close() } }

    /// Host header and request path of a ws:// or wss:// URL.
    static func target(_ url: URL) -> (host: String, path: String) {
        let host = url.host ?? ""
        let shown = host.contains(":") ? "[\(host)]" : host
        let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")
        return (url.port.map { "\(shown):\($0)" } ?? shown, path)
    }

    /// Connects `stream` and does the handshake for `url`.
    public static func connect(_ url: URL, over stream: any WebSocketByteStream) async throws -> AnisetteWebSocket {
        let socket = UncheckedStream(stream)
        return try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let t = target(url)
                c.resume(with: Result { AnisetteWebSocket(connection: try WebSocketConnection.handshake(stream: socket.stream, host: t.host, path: t.path)) })
            }
        }
    }

    final class UncheckedStream: @unchecked Sendable {
        let stream: any WebSocketByteStream
        init(_ stream: any WebSocketByteStream) { self.stream = stream }
    }

    #if os(Linux) || os(Windows)
    /// Opens `url` (ws:// on this computer, or wss://) through libcurl.
    public static func open(_ url: URL, timeout: Int32 = 30_000) async throws -> AnisetteWebSocket {
        let caFile = AppleRootTrust.systemBundles.first { FileManager.default.fileExists(atPath: $0) }
        let stream = try await withCheckedThrowingContinuation { (c: CheckedContinuation<UncheckedStream, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(with: Result { UncheckedStream(try CurlByteStream(url: url, caFile: caFile, timeout: timeout)) })
            }
        }
        return try await connect(url, over: stream.stream)
    }
    #endif
}

#if os(Linux) || os(Windows)
/// A libcurl CONNECT_ONLY connection: TCP, and TLS for wss://.
final class CurlByteStream: WebSocketByteStream {
    static let optURL: Int32 = 10002, optErrorBuffer: Int32 = 10010, optCAInfo: Int32 = 10065, optHTTPVersion: Int32 = 84
    static let optNoSignal: Int32 = 99, optConnectOnly: Int32 = 141, optConnectTimeoutMS: Int32 = 156, optNoProxy: Int32 = 10177
    static let optProtocols: Int32 = 181, infoActiveSocket: Int32 = 0x50002C, again: Int32 = 81
    let handle: UnsafeMutableRawPointer
    let errorBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: 256)
    var socket = -1
    let timeout: Int32
    var open = true

    init(url: URL, caFile: String?, timeout: Int32) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw WebSocketError.io("not a ws:// or wss:// address")
        }
        parts.scheme = scheme == "ws" ? "http" : "https"
        #if os(Windows)
        _ = AppleHostsTLS.library
        #endif
        guard let h = ycc_easy_init() else { throw WebSocketError.io("Ycode cannot use libcurl: \(String(cString: ycc_load_error()))") }
        handle = h
        self.timeout = timeout
        errorBuffer.initialize(repeating: 0, count: 256)
        func string(_ option: Int32, _ value: String) { _ = value.withCString { ycc_setopt_ptr(h, option, $0) } }
        string(Self.optURL, parts.url?.absoluteString ?? "")
        ycc_setopt_long(h, Self.optConnectOnly, 1)
        ycc_setopt_long(h, Self.optProtocols, 3)       // http and https
        ycc_setopt_long(h, Self.optHTTPVersion, 2)     // HTTP/1.1 in ALPN: the Upgrade is HTTP/1.1
        ycc_setopt_long(h, Self.optNoSignal, 1)
        ycc_setopt_long(h, Self.optConnectTimeoutMS, Int(timeout))
        ycc_setopt_ptr(h, Self.optErrorBuffer, errorBuffer)
        if let caFile { string(Self.optCAInfo, caFile) }
        // A proxy would get the raw Upgrade request for plain ws:// (loopback only).
        if scheme == "ws" { string(Self.optNoProxy, "*") }
        let rc = ycc_perform(h)
        guard rc == 0 else {
            let message = errorBuffer.pointee == 0 ? String(cString: ycc_strerror(rc)) : String(cString: errorBuffer)
            close()
            throw WebSocketError.io("\(url.host ?? ""): \(message)")
        }
        ycc_getinfo_socket(h, Self.infoActiveSocket, &socket)
    }

    #if os(Windows)
    static let canRead = Int16(POLLRDNORM), canWrite = Int16(POLLWRNORM)

    func wait(_ events: Int16) throws {
        var p = WSAPOLLFD(fd: SOCKET(truncatingIfNeeded: socket), events: events, revents: 0)
        let r = WSAPoll(&p, 1, timeout)
        if r == 0 { throw WebSocketError.io("no answer within \(timeout / 1000) s") }
        if r < 0 { throw WebSocketError.io("poll failed (\(WSAGetLastError()))") }
    }
    #else
    static let canRead = Int16(POLLIN), canWrite = Int16(POLLOUT)

    func wait(_ events: Int16) throws {
        var p = pollfd(fd: Int32(socket), events: events, revents: 0)
        while true {
            let r = poll(&p, 1, timeout)
            if r > 0 { return }
            if r == 0 { throw WebSocketError.io("no answer within \(timeout / 1000) s") }
            if errno != EINTR { throw WebSocketError.io("poll failed (\(errno))") }
        }
    }
    #endif

    func failure(_ rc: Int32) -> WebSocketError {
        .io(errorBuffer.pointee == 0 ? String(cString: ycc_strerror(rc)) : String(cString: errorBuffer))
    }

    func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            var sent = 0
            let rc = bytes.withUnsafeBytes { ycc_send(handle, $0.baseAddress! + offset, bytes.count - offset, &sent) }
            if rc == Self.again {
                try wait(Self.canWrite)
                continue
            }
            guard rc == 0 else { throw failure(rc) }
            offset += sent
        }
    }

    func read() throws -> [UInt8] {
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            var n = 0
            let rc = chunk.withUnsafeMutableBytes { ycc_recv(handle, $0.baseAddress, $0.count, &n) }
            if rc == Self.again {
                try wait(Self.canRead)
                continue
            }
            guard rc == 0 else { throw failure(rc) }
            guard n > 0 else { throw WebSocketError.io("the server ended the connection") }
            return Array(chunk[..<n])
        }
    }

    func close() {
        guard open else { return }
        open = false
        ycc_easy_cleanup(handle)
    }

    deinit {
        close()
        errorBuffer.deallocate()
    }
}
#endif
