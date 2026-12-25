// XIDE: the WebSocket to xide-phone on Windows, over a plain socket: on Linux
// libcurl carries it. Only for ws:// on this computer.
#if os(Windows)
import Foundation
import WinSDK
import YcodeAppleID

extension AnisetteWebSocket {
    static func open(_ url: URL) async throws -> AnisetteWebSocket {
        try await connect(url, over: LoopbackStream(port: UInt16(url.port ?? 80)))
    }
}

private final class LoopbackStream: WebSocketByteStream {
    private static let started: Void = { var data = WSADATA(); _ = WSAStartup(0x0202, &data) }()
    private let socket: SOCKET

    init(port: UInt16) throws {
        _ = Self.started
        socket = WSASocketW(AF_INET, SOCK_STREAM, 0, nil, 0, DWORD(WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT))
        guard socket != INVALID_SOCKET else { throw Self.failure() }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        let size = Int32(MemoryLayout<sockaddr_in>.size)
        guard withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.connect(socket, $0, size) } }) == 0 else {
            let e = Self.failure()
            closesocket(socket)
            throw e
        }
        var on: Int32 = 1, limit: DWORD = 30_000   // as long as on Linux
        setsockopt(socket, Int32(IPPROTO_TCP.rawValue), TCP_NODELAY, &on, 4)   // a finger's moves are small
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, 4)
    }

    private static func failure() -> WebSocketError { .io("Windows error \(WSAGetLastError())") }

    func write(_ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { all in
            var sent = 0
            while sent < all.count {
                let n = send(socket, all.baseAddress!.advanced(by: sent).assumingMemoryBound(to: CChar.self), Int32(all.count - sent), 0)
                guard n > 0 else { throw Self.failure() }
                sent += Int(n)
            }
        }
    }

    func read() throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let n = buffer.withUnsafeMutableBytes { recv(socket, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count), 0) }
        guard n > 0 else { throw n == 0 ? WebSocketError.closed(code: nil, reason: "") : Self.failure() }
        return Array(buffer.prefix(Int(n)))
    }

    func close() { closesocket(socket) }
}
#endif
