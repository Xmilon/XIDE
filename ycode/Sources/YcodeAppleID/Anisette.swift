// Anisette data: the device headers ("X-Apple-I-MD", "X-Apple-I-MD-M", the
// routing info and the local user ID) Apple's sign-in and developer
// services expect with every request. Adapted from xtool
// (https://github.com/xtool-org/xtool) at a6373094:
// Sources/XKit/GrandSlam/Anisette/AnisetteData.swift, DeviceInfo.swift,
// ADIDataProvider.swift and OmnisetteADIProvider.swift (the header names
// and formats; the local user ID as SHA-256 of a random UUID; provisioning
// through GrandSlam's midStartProvisioning/midFinishProvisioning with an
// anisette server's v3 WebSocket session in between; one-time passwords
// from the server's /v3/get_headers). Copyright (c) 2024 Kabir Oberai,
// MIT License; see THIRD_PARTY_NOTICES.md.
//
// Ycode's rules (docs/beta7/b7-appleid.md §3): the server is one the user
// types in, off by default, and the sign-in sheet says it is a third party
// that sees each request's device headers (never the password, which only
// Apple's sign-in service sees, and only as an SRP proof). Ycode ships no
// default server and no Apple library that computes the data. Where no
// permitted source exists (macOS today) sign-in says so and points to an
// App Store Connect API key.
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The device part of the anisette headers.
public struct AnisetteDeviceInfo: Codable, Equatable, Sendable {
    public static let clientInfoKey = "X-MMe-Client-Info"
    public static let deviceIDKey = "X-Mme-Device-Id"

    public var deviceID: String
    public var clientInfo: String
    /// The User-Agent GrandSlam requests carry.
    public var userAgent: String

    public init(deviceID: String, clientInfo: String, userAgent: String) {
        self.deviceID = deviceID
        self.clientInfo = clientInfo
        self.userAgent = userAgent
    }

    public var headers: [String: String] { [Self.clientInfoKey: clientInfo, Self.deviceIDKey: deviceID] }
}

/// One request's anisette headers.
public struct AnisetteData: Sendable {
    static let iLocaleKey = "X-Apple-I-Locale"
    static let localeKey = "X-Apple-Locale"
    static let timeZoneKey = "X-Apple-I-TimeZone"
    static let clientTimeKey = "X-Apple-I-Client-Time"
    static let routingInfoKey = "X-Apple-I-MD-RINFO"
    static let machineIDKey = "X-Apple-I-MD-M"
    static let localUserIDKey = "X-Apple-I-MD-LU"
    static let oneTimePasswordKey = "X-Apple-I-MD"

    public var clientTime: Date
    public var routingInfo: UInt64
    public var machineID: String
    public var localUserID: String
    public var oneTimePassword: String
    public var device: AnisetteDeviceInfo
    public var timeZone: TimeZone = .current

    public init(clientTime: Date, routingInfo: UInt64, machineID: String, localUserID: String, oneTimePassword: String, device: AnisetteDeviceInfo) {
        self.clientTime = clientTime
        self.routingInfo = routingInfo
        self.machineID = machineID
        self.localUserID = localUserID
        self.oneTimePassword = oneTimePassword
        self.device = device
    }

    /// GrandSlam takes "en_US", not "en_US@rg=…" (xtool's note); AppleLocale.swift.
    var localeIdentifier: String { AppleLocale.identifier }

    static func clientTimeText(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    public var headers: [String: String] {
        [Self.localeKey: localeIdentifier, Self.timeZoneKey: timeZone.abbreviation() ?? "UTC", Self.clientTimeKey: Self.clientTimeText(clientTime),
         Self.routingInfoKey: "\(routingInfo)", Self.machineIDKey: machineID, Self.localUserIDKey: localUserID,
         Self.oneTimePasswordKey: oneTimePassword].merging(device.headers) { _, b in b }
    }
}

/// Where a sign-in gets its anisette data.
public protocol AnisetteProvider: Sendable {
    /// Shown in the sheet: "the anisette server https://…".
    var summary: String { get }
    func deviceInfo() async throws -> AnisetteDeviceInfo
    func anisette() async throws -> AnisetteData
    /// Forgets the provisioned device (the next sign-in asks for a code again).
    func reset() async
}

public enum AnisetteError: Error, Equatable, CustomStringConvertible {
    case unavailable(String)
    case server(String)
    case provisioning(String)

    public var description: String {
        switch self {
        case .unavailable(let why): why
        case .server(let what): "The anisette server answered with an error: \(what)"
        case .provisioning(let what): "Provisioning with the anisette server failed: \(what)"
        }
    }
}

/// A provisioned device for the v3 protocol: the local user's UUID, the
/// routing info and the provisioning blob the server returns. Kept with
/// the account secrets (sealed), never in plain files.
public struct AnisetteProvisioning: Codable, Equatable, Sendable {
    public var localUserUID: UUID
    public var routingInfo: UInt64?
    public var adiPb: Data?
    public var server: String

    public init(localUserUID: UUID = UUID(), routingInfo: UInt64? = nil, adiPb: Data? = nil, server: String) {
        self.localUserUID = localUserUID
        self.routingInfo = routingInfo
        self.adiPb = adiPb
        self.server = server
    }

    /// X-Apple-I-MD-LU: SHA-256 of the UUID's text, upper-case hex.
    public var localUserID: String { SHA256.hash(data: Data(localUserUID.uuidString.utf8)).map { String(format: "%02X", $0) }.joined() }

    var rawUUID: Data { withUnsafeBytes(of: localUserUID.uuid) { Data($0) } }
}

/// Keeps the provisioning state between sign-ins.
public protocol AnisetteStateStore: Sendable {
    func load() -> AnisetteProvisioning?
    func save(_ state: AnisetteProvisioning?)
}

/// State in memory only (tests).
public final class MemoryAnisetteState: AnisetteStateStore, @unchecked Sendable {
    let lock = NSLock()
    var value: AnisetteProvisioning?
    public init(_ value: AnisetteProvisioning? = nil) { self.value = value }
    public func load() -> AnisetteProvisioning? { lock.lock(); defer { lock.unlock() }; return value }
    public func save(_ state: AnisetteProvisioning?) { lock.lock(); value = state; lock.unlock() }
}

/// No permitted source on this platform or configuration.
public struct UnavailableAnisette: AnisetteProvider {
    public var reason: String
    public init(reason: String) { self.reason = reason }
    public var summary: String { "none" }
    public func deviceInfo() async throws -> AnisetteDeviceInfo { throw AnisetteError.unavailable(reason) }
    public func anisette() async throws -> AnisetteData { throw AnisetteError.unavailable(reason) }
    public func reset() async {}
}

/// An anisette server the user chose, spoken to with the v3 protocol
/// (SideStore's omnisette-server, which xtool uses): `GET /v3/client_info`,
/// the `wss://…/v3/provisioning_session` WebSocket during provisioning and
/// `POST /v3/get_headers` for each request's one-time password.
public final class RemoteAnisetteProvider: AnisetteProvider, @unchecked Sendable {
    public let server: URL
    let transport: any AppleIDTransport
    let sockets: any AppleIDWebSocketFactory
    let state: any AnisetteStateStore
    let lookup: GrandSlamLookup
    let now: @Sendable () -> Date
    let lock = NSLock()
    var cachedClient: (clientInfo: String, userAgent: String)?
    /// The provisioning state, read from `state` once: on Linux each read of the
    /// sealed store can start `secret-tool`, and every request needs the state two
    /// or three times (B7-F15-APPLEID).
    var cachedState: AnisetteProvisioning?

    public init(server: URL, transport: any AppleIDTransport, sockets: any AppleIDWebSocketFactory, state: any AnisetteStateStore,
                endpoints: GrandSlamEndpoints? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server
        self.transport = transport
        self.sockets = sockets
        self.state = state
        lookup = GrandSlamLookup(transport: transport, endpoints: endpoints)
        self.now = now
    }

    public var summary: String { "the anisette server \(server.absoluteString)" }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func url(_ path: String) -> URL { server.appendingPathComponent(path) }

    /// The provisioning state for this server (a new local user when the server changed).
    func provisioning() -> AnisetteProvisioning {
        if let s = lock.withLock({ cachedState }), s.server == server.absoluteString { return s }
        let s: AnisetteProvisioning
        if let loaded = state.load(), loaded.server == server.absoluteString {
            s = loaded
        } else {
            s = AnisetteProvisioning(server: server.absoluteString)
            state.save(s)
        }
        lock.withLock { cachedState = s }
        return s
    }

    func keep(_ s: AnisetteProvisioning) {
        state.save(s)
        lock.withLock { cachedState = s }
    }

    func client() async throws -> (clientInfo: String, userAgent: String) {
        if let c = lock.withLock({ cachedClient }) { return c }
        var r = URLRequest(url: url("v3/client_info"))
        r.httpMethod = "GET"
        let (data, response) = try await transport.send(r)
        guard response.isSuccess else { throw AnisetteError.server("client_info answered \(response.statusCode)") }
        struct Info: Decodable {
            var clientInfo: String
            var userAgent: String
        }
        guard let info = try? Self.decoder.decode(Info.self, from: data) else { throw AnisetteError.server("client_info could not be read") }
        let c = (info.clientInfo, info.userAgent)
        lock.withLock { cachedClient = c }
        return c
    }

    public func deviceInfo() async throws -> AnisetteDeviceInfo {
        let c = try await client()
        return AnisetteDeviceInfo(deviceID: provisioning().localUserUID.uuidString, clientInfo: c.clientInfo, userAgent: c.userAgent)
    }

    public func reset() async {
        state.save(nil)
        lock.withLock { cachedState = nil }
    }

    public func anisette() async throws -> AnisetteData {
        var p = provisioning()
        if p.adiPb == nil || p.routingInfo == nil {
            p = try await provision(p)
            keep(p)
        }
        return try await headers(p)
    }

    /// POST /v3/get_headers → the machine ID and one-time password.
    func headers(_ p: AnisetteProvisioning) async throws -> AnisetteData {
        let device = try await deviceInfo()
        let requested = now()
        var r = URLRequest(url: url("v3/get_headers"), timeoutInterval: GrandSlamClient.requestTimeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["identifier": p.rawUUID.base64EncodedString(),
                                                                 "adi_pb": (p.adiPb ?? Data()).base64EncodedString()], options: [.sortedKeys])
        let (data, response) = try await transport.send(r)
        guard response.isSuccess, let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AnisetteError.server("get_headers answered \(response.statusCode)")
        }
        if let result = d["result"] as? String, result != "Headers" { throw AnisetteError.server((d["message"] as? String) ?? result) }
        guard let mid = d[AnisetteData.machineIDKey] as? String, let otp = d[AnisetteData.oneTimePasswordKey] as? String,
              Data(base64Encoded: mid) != nil, Data(base64Encoded: otp) != nil else {
            throw AnisetteError.server("get_headers had no machine ID or one-time password")
        }
        var rinfo = p.routingInfo ?? 0
        if let s = d[AnisetteData.routingInfoKey] as? String, let v = UInt64(s) { rinfo = v }
        return AnisetteData(clientTime: requested, routingInfo: rinfo, machineID: mid, localUserID: p.localUserID, oneTimePassword: otp,
                            device: device)
    }

    /// A GrandSlam provisioning request (midStartProvisioning, midFinishProvisioning):
    /// POST of a `Header`/`Request` XML property list to the URL from the lookup,
    /// with xtool's headers (Content-Type, Accept-Language, X-Apple-I-MD-LU,
    /// X-MMe-Country, X-MMe-Client-Info, X-Mme-Device-Id). Both requests carry
    /// the same device, the one whose UUID the provisioning session got as its
    /// identifier. Ycode also names the akd User-Agent from the server's client
    /// info and Accept, which xtool's HTTP clients always send and libcurl
    /// (Ycode's Linux route to Apple) would leave out or choose itself.
    func gsaRequest(_ url: URL, request: [String: Any], p: AnisetteProvisioning) async throws -> URLRequest {
        let device = try await deviceInfo()
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        r.setValue("en_US", forHTTPHeaderField: "Accept-Language")
        r.setValue(device.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(p.localUserID, forHTTPHeaderField: AnisetteData.localUserIDKey)
        r.setValue(AppleLocale.region, forHTTPHeaderField: "X-MMe-Country")
        for (k, v) in device.headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try GrandSlamPlist.encode(["Header": [String: Any](), "Request": request])
        return r
    }

    func gsa(_ urlString: String, request: [String: Any], p: AnisetteProvisioning) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw AnisetteError.provisioning("a bad provisioning URL") }
        let (data, response) = try await transport.send(try await gsaRequest(url, request: request, p: p))
        guard response.isSuccess else {
            // Apple's refusals may still carry a Status (ec, em); a token-like run in em is not shown.
            let status = GrandSlamPlist.status(data).map { " (\($0.code)\($0.message.isEmpty ? "" : ": \(AnisetteCheck.redact($0.message))"))" } ?? ""
            throw AnisetteError.provisioning("\(url.host ?? "") answered \(response.statusCode)\(status)")
        }
        return try GrandSlamPlist.operationResponse(data)
    }

    /// Base64 text (or plist data) as standard base64 of the same bytes: no line
    /// breaks or other characters a sender may have added; nil when not base64.
    static func base64Text(_ value: Any?) -> String? {
        let bytes: Data?
        switch value {
        case let d as Data: bytes = d
        case let s as String: bytes = Data(base64Encoded: s.filter { !$0.isWhitespace })
        default: bytes = nil
        }
        guard let bytes, !bytes.isEmpty else { return nil }
        return bytes.base64EncodedString()
    }

    /// Provisions a new local device: Apple's start data goes to the
    /// server, the server's answer back to Apple, Apple's to the server,
    /// which returns the provisioning blob. `finished` hears each step as
    /// it ends (`ycode appleid anisette-check` times them).
    func provision(_ p: AnisetteProvisioning, finished: (AnisetteStage) -> Void = { _ in }) async throws -> AnisetteProvisioning {
        let endpoints = try await lookup.endpoints(device: try await deviceInfo())
        finished(.lookup)
        let start = try await gsa(endpoints.midStartProvisioning, request: [:], p: p)
        // As xtool: Apple's spim and the server's cpim are read as bytes and passed on as
        // standard base64 text (a plist <string>, a JSON string), never re-wrapped or as <data>.
        guard let spim = Self.base64Text(start["spim"]) else { throw AnisetteError.provisioning("no start data") }
        finished(.startProvisioning)
        var ws = URLComponents(url: url("v3/provisioning_session"), resolvingAgainstBaseURL: false)!
        ws.scheme = ws.scheme == "http" ? "ws" : "wss"
        let socket = try await sockets.open(ws.url!)
        defer { socket.close() }
        func receive(_ expected: String) async throws -> [String: Any] {
            let data = try await socket.receive()
            guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let result = d["result"] as? String else {
                throw AnisetteError.provisioning("an unreadable message")
            }
            guard result == expected else {
                // The server's error results carry its reason (or Apple's) in "message".
                let message = (d["message"] as? String).map { ": \($0)" } ?? ""
                throw AnisetteError.provisioning("the server answered \(result)\(message) (expected \(expected))")
            }
            return d
        }
        func send(_ object: [String: String]) async throws {
            try await socket.send(text: String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self))
        }
        _ = try await receive("GiveIdentifier")
        try await send(["identifier": p.rawUUID.base64EncodedString()])
        _ = try await receive("GiveStartProvisioningData")
        try await send(["spim": spim])
        guard let cpim = Self.base64Text(try await receive("GiveEndProvisioningData")["cpim"]) else { throw AnisetteError.provisioning("no cpim") }
        finished(.session)
        let end = try await gsa(endpoints.midFinishProvisioning, request: ["cpim": cpim], p: p)
        guard let ptm = end["ptm"] as? String, let tk = end["tk"] as? String,
              let rinfo = UInt64((end[AnisetteData.routingInfoKey] as? String) ?? (end[AnisetteData.routingInfoKey] as? NSNumber)?.stringValue ?? "") else {
            throw AnisetteError.provisioning("Apple's provisioning answer was incomplete")
        }
        finished(.finishProvisioning)
        try await send(["ptm": ptm, "tk": tk])
        guard let pb = try await receive("ProvisioningSuccess")["adi_pb"] as? String, let adiPb = Data(base64Encoded: pb) else {
            throw AnisetteError.provisioning("no provisioning data")
        }
        finished(.sessionResult)
        var out = p
        out.routingInfo = rinfo
        out.adiPb = adiPb
        return out
    }
}

/// Picks the anisette source for this platform and the user's settings.
public enum AnisetteSetup {
    /// Whether a user-chosen server may be used: on macOS and Linux alike
    /// (orchestrator's decision of 2026-12-11, docs/beta7/b7-appleid.md).
    /// The one place to turn the route off.
    public static var serverAllowed: Bool { true }

    /// Why sign-in cannot work here (only when `serverAllowed` is off).
    public static let unavailable = "XIDE cannot sign in to an Apple Account here: it has no way to get the device data "
        + "(anisette data) Apple's sign-in requires. Add an App Store Connect API key instead."
    /// Why sign-in cannot work until a server is set up.
    public static let needsServer = "Signing in requires an anisette server, which you choose below. "
        + "Without one, add an App Store Connect API key instead."

    /// The provider for the settings, or an unavailable one with the reason.
    public static func provider(server: AnisetteServerSetting?, state: any AnisetteStateStore,
                                transport: any AppleIDTransport & AppleIDWebSocketFactory = URLSessionAppleIDTransport()) -> any AnisetteProvider {
        guard serverAllowed else { return UnavailableAnisette(reason: unavailable) }
        guard let server, server.isUsable, let url = server.url else { return UnavailableAnisette(reason: needsServer) }
        return RemoteAnisetteProvider(server: url, transport: transport, sockets: transport, state: state)
    }
}

/// The user's anisette server: a URL and their acknowledgement that it is
/// a third party. Off (nil) by default.
public struct AnisetteServerSetting: Codable, Equatable, Sendable {
    public var address: String
    public var acknowledged: Bool

    public init(address: String, acknowledged: Bool) {
        self.address = address
        self.acknowledged = acknowledged
    }

    public var url: URL? {
        let t = address.trimmingCharacters(in: .whitespaces)
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), ["https", "http"].contains(scheme), u.host?.isEmpty == false else { return nil }
        return u
    }

    /// Why the setting cannot be used, or nil.
    public var problem: String? {
        if address.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the anisette server's address." }
        guard let u = url else { return "The anisette server's address must be an https:// URL." }
        if u.scheme?.lowercased() != "https", !Self.isLocal(u) { return "Use https:// for a server on another computer." }
        if !acknowledged { return "Confirm that you understand the anisette server is a third party." }
        return nil
    }

    public var isUsable: Bool { problem == nil }

    static func isLocal(_ u: URL) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(u.host?.lowercased() ?? "") }
}
