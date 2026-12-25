import Foundation
import Testing
@testable import YcodeAppleID
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// A send to a socket whose peer has closed must fail with EPIPE, not raise SIGPIPE and end
// the whole test process (it did, now and then, when the client's close frame raced the
// fake server's close): MSG_NOSIGNAL on Linux, SO_NOSIGPIPE on each socket on Darwin.
#if canImport(Glibc)
func posixSend(_ fd: Int32, _ p: UnsafeRawPointer?, _ n: Int) -> Int { Glibc.send(fd, p, n, Int32(MSG_NOSIGNAL)) }
func posixClose(_ fd: Int32) { _ = Glibc.close(fd) }
func noSigPipe(_ fd: Int32) {}
#elseif canImport(Darwin)
func posixSend(_ fd: Int32, _ p: UnsafeRawPointer?, _ n: Int) -> Int { Darwin.send(fd, p, n, 0) }
func posixClose(_ fd: Int32) { _ = Darwin.close(fd) }
func noSigPipe(_ fd: Int32) {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
}
#endif

/// Bytes in, bytes out; the incoming ones are handed over a few at a time.
final class MemoryStream: WebSocketByteStream {
    var incoming: [UInt8]
    var written: [UInt8] = []
    let chunk: Int
    var closed = false

    init(_ incoming: [UInt8], chunk: Int = 3) {
        self.incoming = incoming
        self.chunk = chunk
    }

    func write(_ bytes: [UInt8]) throws { written += bytes }

    func read() throws -> [UInt8] {
        guard !incoming.isEmpty else { throw WebSocketError.io("the end of the test stream") }
        let n = min(chunk, incoming.count)
        defer { incoming.removeFirst(n) }
        return Array(incoming[..<n])
    }

    func close() { closed = true }
}

/// The server's side of the framing, written independently of the client's.
enum ServerFrames {
    static func frame(_ opcode: UInt8, _ payload: [UInt8], fin: Bool = true) -> [UInt8] {
        var out: [UInt8] = [(fin ? 0x80 : 0) | opcode]
        if payload.count < 126 {
            out.append(UInt8(payload.count))
        } else if payload.count < 65_536 {
            out += [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
        } else {
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((payload.count >> shift) & 0xFF)) }
        }
        return out + payload
    }

    static func text(_ s: String, fin: Bool = true, opcode: UInt8 = WebSocketFrame.text) -> [UInt8] { frame(opcode, Array(s.utf8), fin: fin) }

    struct ClientFrame {
        var opcode: UInt8
        var fin: Bool
        var masked: Bool
        var payload: [UInt8]
        var size: Int
    }

    /// One client frame at the start of `b`, unmasked, or nil when `b` is incomplete.
    static func parse(_ b: [UInt8]) -> ClientFrame? {
        guard b.count >= 2 else { return nil }
        var length = Int(b[1] & 0x7F)
        var at = 2
        if length == 126 {
            guard b.count >= 4 else { return nil }
            length = Int(b[2]) << 8 | Int(b[3])
            at = 4
        } else if length == 127 {
            guard b.count >= 10 else { return nil }
            length = b[2..<10].reduce(0) { $0 << 8 | Int($1) }
            at = 10
        }
        let masked = b[1] & 0x80 != 0
        let mask = masked ? Array(b.dropFirst(at).prefix(4)) : [0, 0, 0, 0]
        if masked { at += 4 }
        guard b.count >= at + length else { return nil }
        let payload = (0..<length).map { b[at + $0] ^ mask[$0 % 4] }
        return ClientFrame(opcode: b[0] & 0x0F, fin: b[0] & 0x80 != 0, masked: masked, payload: payload, size: at + length)
    }

    static func answer(key: String, accept: String? = nil, status: String = "HTTP/1.1 101 Switching Protocols") -> [UInt8] {
        Array("\(status)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept ?? WebSocketFrame.accept(forKey: key))\r\n\r\n".utf8)
    }
}

@Suite struct WebSocketFramingTests {
    static let key = "dGhlIHNhbXBsZSBub25jZQ=="

    @Test func theAcceptKeyOfRFC6455() {
        #expect(WebSocketFrame.accept(forKey: Self.key) == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func clientFramesAreMaskedWithEveryLength() throws {
        let mask: [UInt8] = [0x11, 0x22, 0x33, 0x44]
        let hello = WebSocketFrame.client(opcode: WebSocketFrame.text, payload: Array("hello".utf8), mask: mask)
        #expect(hello[0] == 0x81 && hello[1] == 0x80 | 5 && Array(hello[2..<6]) == mask)
        #expect(Array(hello[6...]) != Array("hello".utf8), "the payload is masked")
        for (n, header) in [(125, 2), (126, 4), (65_535, 4), (65_536, 10), (70_000, 10)] {
            let payload = (0..<n).map { UInt8($0 % 251) }
            let f = WebSocketFrame.client(opcode: WebSocketFrame.binary, payload: payload, fin: false, mask: mask)
            #expect(f.count == header + 4 + n, "\(n)")
            let parsed = try #require(ServerFrames.parse(f))
            #expect(parsed.masked && !parsed.fin && parsed.opcode == WebSocketFrame.binary && parsed.payload == payload && parsed.size == f.count, "\(n)")
        }
    }

    @Test func handshakeFragmentsPingLongFramesAndClose() throws {
        let long = String(repeating: "x", count: 70_000)
        let incoming = ServerFrames.answer(key: Self.key)
            + ServerFrames.text(#"{"a":"#, fin: false)
            + ServerFrames.frame(WebSocketFrame.ping, Array("p1".utf8))
            + ServerFrames.text("1}", opcode: WebSocketFrame.continuation)
            + ServerFrames.text(long)
            + ServerFrames.frame(WebSocketFrame.close, [0x03, 0xE8] + Array("bye".utf8))
        let stream = MemoryStream(incoming, chunk: 7)
        let c = try WebSocketConnection.handshake(stream: stream, host: "127.0.0.1:6969", path: "/v3/provisioning_session", key: Self.key,
                                                  mask: { [1, 2, 3, 4] })
        let request = String(decoding: stream.written, as: UTF8.self)
        #expect(request.hasPrefix("GET /v3/provisioning_session HTTP/1.1\r\nHost: 127.0.0.1:6969\r\n") && request.hasSuffix("\r\n\r\n"))
        #expect(request.contains("Upgrade: websocket\r\n") && request.contains("Sec-WebSocket-Key: \(Self.key)\r\n") && request.contains("Sec-WebSocket-Version: 13\r\n"))
        stream.written = []

        #expect(try c.receiveMessage() == Data(#"{"a":1}"#.utf8))
        let pong = try #require(ServerFrames.parse(stream.written))
        #expect(pong.opcode == WebSocketFrame.pong && pong.masked && pong.payload == Array("p1".utf8))
        stream.written = []
        try c.sendText("identifier")
        let sent = try #require(ServerFrames.parse(stream.written))
        #expect(sent.opcode == WebSocketFrame.text && sent.fin && sent.masked && sent.payload == Array("identifier".utf8))
        stream.written = []

        #expect(try c.receiveMessage() == Data(long.utf8))
        #expect(throws: WebSocketError.closed(code: 1000, reason: "bye")) { try c.receiveMessage() }
        let reply = try #require(ServerFrames.parse(stream.written))
        #expect(reply.opcode == WebSocketFrame.close && reply.masked && reply.payload == [0x03, 0xE8])
        #expect(throws: WebSocketError.self) { try c.sendText("late") }
        c.close()
        #expect(stream.closed && ServerFrames.parse(stream.written)?.size == stream.written.count, "no second close")
    }

    @Test func refusedHandshakes() {
        func attempt(_ answer: [UInt8]) -> WebSocketError? {
            do {
                _ = try WebSocketConnection.handshake(stream: MemoryStream(answer), host: "h", path: "/", key: Self.key)
                return nil
            } catch { return error as? WebSocketError }
        }
        #expect(attempt(ServerFrames.answer(key: Self.key, status: "HTTP/1.1 404 Not Found")) == .handshake(#"it answered "HTTP/1.1 404 Not Found""#))
        #expect(attempt(ServerFrames.answer(key: Self.key, accept: "wrong")) == .handshake("a wrong Sec-WebSocket-Accept"))
        #expect(attempt(Array("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n\r\n".utf8)) == .handshake("the answer is not a WebSocket upgrade"))
        #expect(attempt(Array("HTTP/1.1 101".utf8)) == .io("the end of the test stream"))
    }

    @Test func protocolErrors() throws {
        func first(_ frames: [UInt8]) throws -> WebSocketError? {
            let c = try WebSocketConnection.handshake(stream: MemoryStream(ServerFrames.answer(key: Self.key) + frames), host: "h", path: "/", key: Self.key)
            do {
                _ = try c.receiveMessage()
                return nil
            } catch { return error as? WebSocketError }
        }
        var masked = ServerFrames.text("hi")
        masked[1] |= 0x80
        #expect(try first(masked + [0, 0, 0, 0]) == .protocolError("a masked frame from the server"))
        #expect(try first(ServerFrames.text("x", opcode: WebSocketFrame.continuation)) == .protocolError("a continuation without a message"))
        #expect(try first(ServerFrames.frame(WebSocketFrame.ping, [], fin: false)) == .protocolError("a fragmented or long control frame"))
        #expect(try first(ServerFrames.text("a", fin: false) + ServerFrames.text("b")) == .protocolError("a new message inside a fragmented one"))
    }

    @Test func targets() {
        let local = AnisetteWebSocket.target(URL(string: "ws://127.0.0.1:6969/v3/provisioning_session")!)
        #expect(local.host == "127.0.0.1:6969" && local.path == "/v3/provisioning_session")
        let remote = AnisetteWebSocket.target(URL(string: "wss://anisette.example.com/v3/provisioning_session")!)
        #expect(remote.host == "anisette.example.com" && remote.path == "/v3/provisioning_session")
        #expect(AnisetteWebSocket.target(URL(string: "ws://[::1]:6969/x")!).host == "[::1]:6969")
    }
}

#if !os(Windows) // a server with POSIX sockets
/// A v3 anisette server's WebSocket half on 127.0.0.1, in process: the
/// provisioning conversation of `FakeAnisetteServer.reply`, with the first
/// message fragmented around a ping and a long (16-bit length) third one.
final class FakeWebSocketAnisette: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    let lock = NSLock()
    var messages: [String] = []
    var pongs: [String] = []
    var allMasked = true
    var closedByClient = false
    var requestLine = ""
    var failure: String?
    var thread: Thread?

    init() throws {
        #if os(Linux)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let s = socket(AF_INET, stream, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) } }
        guard s >= 0, bound == 0, listen(s, 4) == 0 else { throw POSIXError(.EADDRINUSE) }
        var out = sockaddr_in()
        var len = size
        _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        fd = s
        port = UInt16(bigEndian: out.sin_port)
        let t = Thread { [self] in serve() }
        thread = t
        t.start()
    }

    var url: URL { URL(string: "ws://127.0.0.1:\(port)/v3/provisioning_session")! }

    func fail(_ why: String) { lock.withLock { failure = failure ?? why } }

    func serve() {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        // Generous waits: the suites around this one run SRP sign-ins in parallel (debug
        // big-number arithmetic), which can keep the client's next step waiting for seconds.
        guard poll(&p, 1, 60_000) > 0 else { return fail("no client within 60 s") }
        let c = accept(fd, nil, nil)
        if c >= 0 { noSigPipe(c) }
        guard c >= 0 else { return fail("accept failed") }
        defer { posixClose(c) }
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var buffer: [UInt8] = []
        func fill() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = recv(c, &chunk, chunk.count, 0)
            guard n > 0 else { return false }
            buffer += chunk[..<n]
            return true
        }
        func send(_ bytes: [UInt8]) { _ = bytes.withUnsafeBytes { posixSend(c, $0.baseAddress, $0.count) } }
        func frame() -> ServerFrames.ClientFrame? {
            while true {
                if let f = ServerFrames.parse(buffer) {
                    buffer.removeFirst(f.size)
                    lock.withLock { allMasked = allMasked && f.masked }
                    return f
                }
                guard fill() else { return nil }
            }
        }
        // The next text message, after any pongs.
        func message() -> String? {
            while let f = frame() {
                switch f.opcode {
                case WebSocketFrame.pong: lock.withLock { pongs.append(String(decoding: f.payload, as: UTF8.self)) }
                case WebSocketFrame.text: return String(decoding: f.payload, as: UTF8.self)
                default: return nil
                }
            }
            return nil
        }

        // The Upgrade.
        while String(decoding: buffer, as: UTF8.self).range(of: "\r\n\r\n") == nil { guard fill() else { return fail("no request") } }
        let head = String(decoding: buffer, as: UTF8.self).components(separatedBy: "\r\n\r\n")[0]
        buffer.removeFirst(head.utf8.count + 4)
        let lines = head.components(separatedBy: "\r\n")
        lock.withLock { requestLine = lines[0] }
        guard let key = lines.first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") })?.split(separator: ":", maxSplits: 1).last?
            .trimmingCharacters(in: .whitespaces) else { return fail("no key") }
        // The answer and the first message in one write; the first message in two fragments around a ping.
        send(ServerFrames.answer(key: key) + ServerFrames.text(#"{"result":"Give"#, fin: false) + ServerFrames.frame(WebSocketFrame.ping, Array("p1".utf8))
             + ServerFrames.text(#"Identifier"}"#, opcode: WebSocketFrame.continuation))
        let cpim = Data("CPIM".utf8).base64EncodedString(), adiPb = Data("ADI-PB".utf8).base64EncodedString()
        let script = [#"{"result":"GiveStartProvisioningData"}"#,
                      #"{"result":"GiveEndProvisioningData","cpim":"\#(cpim)","padding":"\#(String(repeating: "p", count: 300))"}"#,
                      #"{"result":"ProvisioningSuccess","adi_pb":"\#(adiPb)"}"#]
        for next in script {
            guard let m = message() else { return fail("no message before \(next)") }
            lock.withLock { messages.append(m) }
            send(ServerFrames.text(next))
        }
        // The client closes when it is done.
        if let f = frame(), f.opcode == WebSocketFrame.close { lock.withLock { closedByClient = true } }
    }

    var stopped = false

    func stop() {
        while thread?.isFinished == false { usleep(10_000) }
        guard !stopped else { return }
        stopped = true
        posixClose(fd)
    }
}

/// A plain TCP client stream (the test's own, for the platform-neutral run).
final class SocketStream: WebSocketByteStream {
    let fd: Int32

    init(port: UInt16) throws {
        #if os(Linux)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        fd = socket(AF_INET, stream, 0)
        noSigPipe(fd)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { throw POSIXError(.ECONNREFUSED) }
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { posixSend(fd, $0.baseAddress! + offset, bytes.count - offset) }
            guard n > 0 else { throw WebSocketError.io("send failed") }
            offset += n
        }
    }

    func read() throws -> [UInt8] {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &chunk, chunk.count, 0)
        guard n > 0 else { throw WebSocketError.io("the server ended the connection") }
        return Array(chunk[..<n])
    }

    func close() { posixClose(fd) }
}

/// The provisioning session over a real loopback WebSocket, through `ycode appleid anisette-check`.
@Suite(.serialized) struct AnisetteWebSocketSessionTests {
    func check(_ open: @escaping @Sendable (URL, FakeWebSocketAnisette) async throws -> any AppleIDWebSocket) async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = try FakeWebSocketAnisette()
        defer { server.stop() }
        let net = ScriptedNetwork()
        net.opener = { url in
            #expect(url.absoluteString == "wss://anisette.test/v3/provisioning_session")
            return try await open(url, server)
        }
        let r = await AnisetteCheckTests.run(["anisette-check", "--server", AnisetteCheckTests.server], net, accounts: AnisetteCheckTests.accounts(dir, net))
        #expect(r.code == 0, "\(r.out) \(r.err)")
        server.stop()
        let (messages, pongs, masked, closed, line, failure) = server.lock.withLock {
            (server.messages, server.pongs, server.allMasked, server.closedByClient, server.requestLine, server.failure)
        }
        #expect(failure == nil)
        #expect(line == "GET /v3/provisioning_session HTTP/1.1" && pongs == ["p1"] && masked && closed)
        #expect(messages.count == 3 && messages[0].contains(#""identifier""#) && messages[1].contains(#""spim""#) && messages[2].contains(#""ptm""#))
    }

    @Test func overTheTestsOwnSocket() async throws {
        try await check { _, server in try await AnisetteWebSocket.connect(server.url, over: try SocketStream(port: server.port)) }
    }

    #if os(Linux)
    /// The production path: the transport's open, libcurl CONNECT_ONLY, Ycode's client.
    @Test func throughTheTransportOnLinux() async throws {
        try await check { _, server in try await URLSessionAppleIDTransport().open(server.url) }
    }
    #endif
}
#endif
