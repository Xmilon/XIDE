// The network layer of the Apple Account sign-in: an HTTP request/answer
// protocol and a WebSocket protocol (for an anisette server's v3
// provisioning session). The live versions use URLSession; every test
// passes a mock, so no test sends anything to Apple or to a server.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends one HTTP request.
public protocol AppleIDTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// A WebSocket the anisette server's provisioning session runs over.
public protocol AppleIDWebSocket: Sendable {
    func send(text: String) async throws
    func receive() async throws -> Data
    func close()
}

/// Opens WebSockets.
public protocol AppleIDWebSocketFactory: Sendable {
    func open(_ url: URL) async throws -> any AppleIDWebSocket
}

public enum AppleIDNetworkError: Error, Equatable, CustomStringConvertible {
    case badResponse
    case http(status: Int, url: String)
    case webSocketUnavailable

    public var description: String {
        switch self {
        case .badResponse: "The server sent an unexpected response."
        case .http(let status, let url): "\(url) answered \(status)."
        case .webSocketUnavailable: "This system's networking library cannot open a WebSocket."
        }
    }
}

/// URLSession, with a fresh connection per request: GrandSlam does not
/// take reused (keep-alive) connections (xtool's note in
/// `GrandSlamClient.swift`). Nothing is cached or stored in cookies.
public struct URLSessionAppleIDTransport: AppleIDTransport, AppleIDWebSocketFactory {
    public init() {}

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: c)
    }

    /// The request as it is sent: `Connection: close` for URLSession (one session per
    /// request); none on Linux's libcurl route to Apple, which uses one handle per
    /// request and, like xtool's clients, sends no Connection header.
    static func outgoing(_ request: URLRequest) -> URLRequest {
        var r = request
        #if os(Linux) || os(Windows)
        if AppleHostsTLS.applies(to: r.url) { return r }
        #endif
        r.setValue("close", forHTTPHeaderField: "Connection")
        return r
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let r = Self.outgoing(request)
        #if os(Linux) || os(Windows)
        // Apple's account hosts chain to Apple's root, which Linux and Windows do not trust (AppleHostsTLS.swift).
        if AppleHostsTLS.applies(to: r.url) { return try await AppleHostsTLS.send(r, caFile: try await AppleRootTrust.user.caBundle()) }
        #endif
        let s = Self.session()
        defer { s.finishTasksAndInvalidate() }
        let (data, response) = try await s.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw AppleIDNetworkError.badResponse }
        return (data, http)
    }

    public func open(_ url: URL) async throws -> any AppleIDWebSocket {
        #if os(Linux) || os(Windows)
        // Linux libcurl builds often lack WebSockets, and Foundation on Windows loses the last message of a
        // server that closes right after it: Ycode's own client (AnisetteWebSocket.swift).
        return try await AnisetteWebSocket.open(url)
        #else
        let s = Self.session()
        let task = s.webSocketTask(with: url)
        task.resume()
        return Socket(task: task, session: s)
        #endif
    }

    final class Socket: AppleIDWebSocket, @unchecked Sendable {
        let task: URLSessionWebSocketTask
        let session: URLSession
        init(task: URLSessionWebSocketTask, session: URLSession) {
            self.task = task
            self.session = session
        }
        func send(text: String) async throws { try await task.send(.string(text)) }
        func receive() async throws -> Data {
            switch try await task.receive() {
            case .data(let d): return d
            case .string(let s): return Data(s.utf8)
            @unknown default: throw AppleIDNetworkError.badResponse
            }
        }
        func close() {
            task.cancel(with: .normalClosure, reason: nil)
            session.finishTasksAndInvalidate()
        }
    }
}

extension HTTPURLResponse {
    var isSuccess: Bool { (200..<300).contains(statusCode) }
}
