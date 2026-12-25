// The App Store Connect API key (Apple's public App Store Connect REST API,
// "Generating Tokens for API Requests"): a JSON Web Token signed with the
// key's P-256 private key, and a small client for the provisioning
// resources (certificates, profiles, devices, bundle IDs).
//
// The token is adapted from xtool (https://github.com/xtool-org/xtool),
// Sources/XKit/DeveloperServices/OpenAPI/ASCKey.swift (ES256 header with
// `kid`; payload `iss`, `iat`, `exp`, `aud` "appstoreconnect-v1"; a
// 15-minute lifetime to allow for clock drift under App Store Connect's
// 20-minute limit; a token reused until 2 minutes before it expires).
// Copyright (c) 2024 Kabir Oberai, MIT License; see THIRD_PARTY_NOTICES.md.
// Ycode reads the `.p8` file the user chose when it needs it (nothing is
// copied or stored), uses a lock instead of an actor, and takes the clock
// and the HTTP layer as parameters so tests never contact Apple.
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An App Store Connect API key: its ID, the issuer (team) ID, and the
/// `.p8` file where the user keeps the private key.
public struct AppStoreConnectKey: Equatable, Sendable {
    public var keyID: String
    public var issuerID: String
    public var keyFile: URL

    public init(keyID: String, issuerID: String, keyFile: URL) {
        self.keyID = keyID
        self.issuerID = issuerID
        self.keyFile = keyFile
    }

    public enum KeyError: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        case notAP256Key
        case badKeyID, badIssuerID

        public var description: String {
            switch self {
            case .unreadable(let file): "XIDE cannot read the key file \(file)."
            case .notAP256Key: "The file is not an App Store Connect API key (a P-256 private key in a .p8 file)."
            case .badKeyID: "A key ID is 10 letters and digits, as App Store Connect shows it."
            case .badIssuerID: "An issuer ID is a UUID, as App Store Connect shows it."
            }
        }
    }

    /// Checks the IDs' shapes and that the file holds a P-256 private key.
    public func validate() throws {
        guard keyID.count == 10, keyID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw KeyError.badKeyID }
        guard UUID(uuidString: issuerID) != nil else { throw KeyError.badIssuerID }
        _ = try privateKey()
    }

    /// The private key, read from the file now.
    func privateKey() throws -> P256.Signing.PrivateKey {
        guard let pem = try? String(contentsOf: keyFile, encoding: .utf8) else { throw KeyError.unreadable(keyFile.lastPathComponent) }
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { throw KeyError.notAP256Key }
        return key
    }
}

/// Makes the bearer tokens App Store Connect requests carry.
public final class AppStoreConnectTokenGenerator: @unchecked Sendable {
    /// How long a token is valid; App Store Connect allows at most 20 minutes.
    public static let lifetime: TimeInterval = 15 * 60
    /// A token is reused while at least this much of it is left.
    public static let tolerance: TimeInterval = 2 * 60

    public let key: AppStoreConnectKey
    let now: @Sendable () -> Date
    let lock = NSLock()
    var last: (token: String, renewAt: Date)?

    public init(key: AppStoreConnectKey, now: @escaping @Sendable () -> Date = { Date() }) {
        self.key = key
        self.now = now
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// A token valid now (a new one when the last is about to expire).
    public func token() throws -> String {
        lock.lock()
        defer { lock.unlock() }
        let issued = now()
        if let last, last.renewAt > issued { return last.token }
        let header = try Self.json(["alg": "ES256", "typ": "JWT", "kid": key.keyID])
        let expiry = issued.addingTimeInterval(Self.lifetime)
        let payload = try Self.json(["aud": "appstoreconnect-v1", "iss": key.issuerID,
                                     "iat": Int(issued.timeIntervalSince1970), "exp": Int(expiry.timeIntervalSince1970)])
        let body = Self.base64URL(header) + "." + Self.base64URL(payload)
        let signature = try key.privateKey().signature(for: Data(body.utf8)).rawRepresentation
        let token = body + "." + Self.base64URL(signature)
        last = (token, expiry.addingTimeInterval(-Self.tolerance))
        return token
    }
}

/// Sends an HTTP request. The live transport uses URLSession; tests pass
/// a mock, so they never send anything to Apple.
public protocol AppStoreConnectTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: AppStoreConnectTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppStoreConnectError.badResponse }
        return (data, http)
    }
}

public enum AppStoreConnectError: Error, Equatable, CustomStringConvertible {
    case badResponse
    case http(status: Int, detail: String)
    case decoding(String)

    public var description: String {
        switch self {
        case .badResponse: "App Store Connect sent an unexpected response."
        case .http(let status, let detail): "App Store Connect answered \(status)\(detail.isEmpty ? "" : ": " + detail)."
        case .decoding(let what): "App Store Connect's answer could not be read (\(what))."
        }
    }
}

/// One resource of a JSON:API answer (`data[]`): its type, ID and attributes.
public struct AppStoreConnectResource: Equatable, Sendable {
    public var type: String
    public var id: String
    public var attributes: [String: String]
}

/// A client for the provisioning resources of the App Store Connect API.
public struct AppStoreConnectClient: Sendable {
    public static let baseURL = URL(string: "https://api.appstoreconnect.apple.com/v1/")!
    public let tokens: AppStoreConnectTokenGenerator
    public let transport: any AppStoreConnectTransport

    public init(key: AppStoreConnectKey, transport: any AppStoreConnectTransport = URLSessionTransport(), now: @escaping @Sendable () -> Date = { Date() }) {
        tokens = AppStoreConnectTokenGenerator(key: key, now: now)
        self.transport = transport
    }

    /// The request for a path under `/v1/` with query items, signed with a token.
    public func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var r = URLRequest(url: components.url!)
        r.httpMethod = "GET"
        r.setValue("Bearer " + (try tokens.token()), forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    /// The resources a collection endpoint lists (`certificates`, `profiles`, `devices`, `bundleIds`).
    public func list(_ collection: String, query: [URLQueryItem] = []) async throws -> [AppStoreConnectResource] {
        let (data, response) = try await transport.send(request(collection, query: query))
        guard (200..<300).contains(response.statusCode) else {
            let errors = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let detail = ((errors?["errors"] as? [[String: Any]])?.first?["detail"] as? String) ?? ""
            throw AppStoreConnectError.http(status: response.statusCode, detail: detail)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = object["data"] as? [[String: Any]] else {
            throw AppStoreConnectError.decoding("no data array")
        }
        return items.compactMap { item in
            guard let type = item["type"] as? String, let id = item["id"] as? String else { return nil }
            var attributes: [String: String] = [:]
            for (k, v) in (item["attributes"] as? [String: Any]) ?? [:] {
                if let s = v as? String { attributes[k] = s } else if let n = v as? NSNumber { attributes[k] = n.stringValue }
            }
            return AppStoreConnectResource(type: type, id: id, attributes: attributes)
        }
    }

    /// Checks the key by listing one certificate (Settings ▸ Accounts).
    public func checkKey() async throws {
        _ = try await list("certificates", query: [URLQueryItem(name: "limit", value: "1")])
    }

    /// The team's profiles, active only, with their content.
    public func profiles() async throws -> [AppStoreConnectResource] {
        try await list("profiles", query: [URLQueryItem(name: "filter[profileState]", value: "ACTIVE"), URLQueryItem(name: "limit", value: "200")])
    }

    /// Writes a profile resource's content (`profileContent`, base64) into
    /// a profiles folder as `<UUID>.mobileprovision` (`.provisionprofile`
    /// for macOS profiles), where `ProfileStore` finds it.
    public static func install(_ profile: AppStoreConnectResource, into directory: URL) throws -> URL {
        guard let content = profile.attributes["profileContent"], let data = Data(base64Encoded: content) else {
            throw AppStoreConnectError.decoding("the profile has no content")
        }
        let uuid = profile.attributes["uuid"] ?? profile.id
        let ext = ["MAC_APP_DEVELOPMENT", "MAC_APP_STORE", "MAC_APP_DIRECT", "MAC_CATALYST_APP_DEVELOPMENT", "MAC_CATALYST_APP_STORE",
                   "MAC_CATALYST_APP_DIRECT"].contains(profile.attributes["profileType"] ?? "") ? "provisionprofile" : "mobileprovision"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(uuid).\(ext)")
        try data.write(to: url)
        return url
    }
}
