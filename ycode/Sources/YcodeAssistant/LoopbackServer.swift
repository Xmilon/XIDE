import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

#if os(Windows)
private typealias Socket = SOCKET
private let startSockets: Void = { var data = WSADATA(); _ = WSAStartup(0x0202, &data) }()

private func openSocket(_ family: Int32 = AF_INET) -> Socket? {
    startSockets
    let s = WSASocketW(family, SOCK_STREAM, 0, nil, 0, DWORD(WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT))
    return s == INVALID_SOCKET ? nil : s
}
private func close(_ s: Socket) { closesocket(s) }
private func receive(_ s: Socket, _ buffer: inout [UInt8]) -> Int {
    buffer.withUnsafeMutableBytes { Int(recv(s, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count), 0)) }
}
#else
private typealias Socket = Int32

/// Close-on-exec, so that a child process never holds the listener
/// or a connection open after this server has closed it.
private func openSocket() -> Socket? {
    #if canImport(Glibc)
    let s = socket(AF_INET, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
    #else
    let s = socket(AF_INET, SOCK_STREAM, 0)
    if s >= 0 { _ = fcntl(s, F_SETFD, FD_CLOEXEC) }
    #endif
    return s < 0 ? nil : s
}
private func receive(_ s: Socket, _ buffer: inout [UInt8]) -> Int { recv(s, &buffer, buffer.count, 0) }
#endif

private func loopback(_ port: UInt16) -> sockaddr_in {
    var addr = sockaddr_in()
    addr.sin_family = .init(AF_INET)
    addr.sin_port = port.bigEndian
    #if os(Windows)
    addr.sin_addr.S_un.S_addr = inet_addr("127.0.0.1")
    #else
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    #endif
    return addr
}

/// A tiny HTTP/1.1 server on 127.0.0.1 for the OAuth redirect (RFC 8252
/// §7.3 loopback redirect). One request per connection; the handler gets
/// the request and returns the response. Tests also use it as a stand-in
/// for model servers and token endpoints.
public final class LoopbackServer: @unchecked Sendable {
    public struct Request: Sendable {
        public var method: String
        /// The request target, e.g. `/auth/callback?code=…`.
        public var target: String
        public var headers: [String: String]
        public var body: Data
        public var path: String { String(target.split(separator: "?", maxSplits: 1).first ?? "") }
        public var query: [String: String] {
            guard let q = URLComponents(string: "http://h" + target)?.queryItems else { return [:] }
            var out: [String: String] = [:]
            for i in q { out[i.name] = i.value ?? "" }
            return out
        }
        /// The fields of a form-encoded body.
        public var form: [String: String] {
            guard let q = URLComponents(string: "http://h/?" + String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: "%20"))?.queryItems
            else { return [:] }
            var out: [String: String] = [:]
            for i in q { out[i.name] = i.value ?? "" }
            return out
        }
        public func header(_ name: String) -> String? { headers[name.lowercased()] }
    }

    public struct Response: Sendable {
        public var status: Int
        public var headers: [String: String]
        /// Body parts, written one after another (with `delay` seconds
        /// between them) so tests can stream.
        public var chunks: [Data]
        public var delay: TimeInterval
        /// A body written while it is produced (server-sent events): called
        /// on the connection's thread after the head and the chunks; `write`
        /// returns false once the client has gone.
        public var stream: (@Sendable (_ write: @escaping @Sendable (Data) -> Bool) -> Void)?
        public init(status: Int = 200, contentType: String = "text/plain; charset=utf-8", body: Data = Data(), chunks: [Data]? = nil,
                    delay: TimeInterval = 0, headers: [String: String] = [:]) {
            self.status = status
            var h = headers
            h["Content-Type"] = contentType
            self.headers = h
            self.chunks = chunks ?? [body]
            self.delay = delay
        }
        public static func json(_ object: Any, status: Int = 200) -> Response {
            Response(status: status, contentType: "application/json",
                     body: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data())
        }
        public static func text(_ s: String, status: Int = 200, contentType: String = "text/plain; charset=utf-8") -> Response {
            Response(status: status, contentType: contentType, body: Data(s.utf8))
        }
    }

    public typealias Handler = @Sendable (Request) -> Response

    public let port: UInt16
    private let listener: Listener

    /// Binds 127.0.0.1:`port` (0 = any free port) and starts accepting.
    public init(port: UInt16 = 0, handler: @escaping Handler) throws {
        guard let s = openSocket() else { throw AssistantError.signIn("Cannot open a local socket.") }
        #if !os(Windows)   // there it would let another program take the port
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var addr = loopback(port)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(s, 16) == 0 else {
            close(s)
            throw AssistantError.signIn("Cannot listen on 127.0.0.1:\(port).")
        }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        self.port = UInt16(bigEndian: got.sin_port)
        listener = Listener(fd: s, port: self.port, handler: handler)
        // The accept thread holds the listener, not this server, so a server
        // nobody holds any more is released, and its `deinit` stops it.
        let listener = listener
        Thread.detachNewThread { listener.acceptLoop() }
    }

    deinit { stop() }

    /// `http://127.0.0.1:<port>`.
    public var baseURL: String { "http://127.0.0.1:\(port)" }

    public func stop() { listener.stop() }
}

#if os(Windows)
extension LoopbackServer {
    /// Whether a program listens at `url` on this computer. Foundation on Windows does not notice
    /// a refused connection: a request to a model server that is not running would wait for its whole time limit.
    /// shortcut: true for other computers, whose requests still wait, until Foundation reports the refusal itself.
    static func answers(_ url: URL?) async -> Bool {
        guard let url, let host = url.host, ["localhost", "127.0.0.1", "::1"].contains(host) else { return true }
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {   // Windows takes 2 seconds to refuse
                startSockets
                var addresses: UnsafeMutablePointer<addrinfo>?, found = false
                getaddrinfo(host, "\(url.port ?? (url.scheme == "https" ? 443 : 80))", nil, &addresses)
                defer { freeaddrinfo(addresses) }
                var next = addresses
                while !found, let a = next?.pointee {   // localhost has two
                    if let s = openSocket(a.ai_family) {
                        found = connect(s, a.ai_addr, Int32(a.ai_addrlen)) == 0
                        close(s)
                    }
                    next = a.ai_next
                }
                done.resume(returning: found)
            }
        }
    }
}
#endif

/// The socket and its threads.
private final class Listener: @unchecked Sendable {
    private let fd: Socket
    private let port: UInt16
    private let handler: LoopbackServer.Handler
    private let lock = NSLock()
    private var stopped = false

    init(fd: Socket, port: UInt16, handler: @escaping LoopbackServer.Handler) {
        self.fd = fd
        self.port = port
        self.handler = handler
    }

    func stop() {
        lock.lock()
        let was = stopped
        stopped = true
        lock.unlock()
        guard !was else { return }
        shutdown(fd, 2)   // both ways
        // Wake a blocked accept() (close alone does not on every system).
        if let w = openSocket() {
            var addr = loopback(port)
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(w, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            close(w)
        }
        close(fd)
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func acceptLoop() {
        while !isStopped {
            let c = accept(fd, nil, nil)
            #if os(Windows)
            if c == INVALID_SOCKET { return }
            SetHandleInformation(HANDLE(bitPattern: UInt(c)), DWORD(HANDLE_FLAG_INHERIT), 0)
            #else
            if c < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(c, F_SETFD, FD_CLOEXEC)
            #endif
            #if canImport(Darwin)
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #endif
            Thread.detachNewThread { [self] in serve(c) }
        }
    }

    private func serve(_ c: Socket) {
        defer { close(c) }
        guard let request = readRequest(c) else { return }
        let r = handler(request)
        let reason = [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 405: "Method Not Allowed", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 429: "Too Many Requests", 500: "Internal Server Error", 503: "Service Unavailable"][r.status] ?? "Status"
        var head = "HTTP/1.1 \(r.status) \(reason)\r\nConnection: close\r\n"
        for (k, v) in r.headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        guard sendAll(c, Data(head.utf8)) else { return }
        for (i, chunk) in r.chunks.enumerated() {
            if i > 0 && r.delay > 0 { Thread.sleep(forTimeInterval: r.delay) }
            if isStopped || !sendAll(c, chunk) { return }
        }
        if let stream = r.stream {
            stream { [self] data in !isStopped && sendAll(c, data) }
        }
    }

    private func sendAll(_ c: Socket, _ d: Data) -> Bool {
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                #if os(Windows)
                let n = Int(send(c, p.assumingMemoryBound(to: CChar.self), Int32(clamping: left), 0))
                #elseif canImport(Glibc)
                let n = send(c, p, left, Int32(MSG_NOSIGNAL))
                #else
                let n = send(c, p, left, 0)
                #endif
                #if !os(Windows)   // Winsock does not set errno
                if n < 0, errno == EINTR { continue }
                #endif
                if n < 0 { return false }
                left -= n
                p += n
            }
            return true
        }
    }

    private func readRequest(_ c: Socket) -> LoopbackServer.Request? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            let n = receive(c, &buf)
            if n <= 0 { return nil }
            data.append(contentsOf: buf[0..<n])
            headerEnd = data.range(of: Data("\r\n\r\n".utf8))
            if data.count > 1 << 20 { return nil }
        }
        guard let end = headerEnd else { return nil }
        let headText = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = headText.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            guard let colon = l.firstIndex(of: ":") else { continue }
            headers[l[..<colon].lowercased()] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(data[end.upperBound...])
        let length = Int(headers["content-length"] ?? "") ?? 0
        while body.count < length {
            let n = receive(c, &buf)
            if n <= 0 { break }
            body.append(contentsOf: buf[0..<n])
        }
        return LoopbackServer.Request(method: String(first[0]), target: String(first[1]), headers: headers, body: body)
    }
}
