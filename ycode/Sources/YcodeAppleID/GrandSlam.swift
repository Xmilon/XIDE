// GrandSlam, Apple's account sign-in service, as Xcode's developer tools
// reach it. Adapted from xtool (https://github.com/xtool-org/xtool) at
// a6373094: Sources/XKit/GrandSlam/GrandSlamClient.swift,
// Lookup/GrandSlamLookupManager.swift, Lookup/GrandSlamEndpoints.swift,
// Requests/GrandSlamOperationRequest.swift, Requests/GrandSlamTwoFactorRequest.swift
// (the lookup of the service's URLs; property-list operations with a
// "Header"/"Request" body, the client data "cpd" with the anisette fields,
// and the "Status" answer with "ec"/"em"; the two-factor requests' headers).
// Copyright (c) 2024 Kabir Oberai, MIT License; see THIRD_PARTY_NOTICES.md.
// Ycode's changes: property lists as dictionaries instead of Codable
// requests, an injectable transport and clock, and no logging of bodies
// (they carry proofs and tokens).
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the client says it is in the headers Apple's services read. The
/// values are the ones xtool sends (an Xcode version string and Xcode's
/// app-token name); interop facts, not Apple code.
public enum AppleIDClientIdentity {
    public static let xcodeVersionHeader = "X-Xcode-Version"
    public static let xcodeVersion = "26.5 (17F42)"
    /// The app token developer services accept.
    public static let xcodeAppToken = "com.apple.gs.xcode.auth"
}

/// The service URLs GrandSlam's lookup lists.
public struct GrandSlamEndpoints: Codable, Equatable, Sendable {
    public var gsService: String
    public var secondaryAuth: String
    public var trustedDeviceSecondaryAuth: String
    public var validateCode: String
    public var midStartProvisioning: String
    public var midFinishProvisioning: String

    public init(gsService: String, secondaryAuth: String, trustedDeviceSecondaryAuth: String, validateCode: String,
                midStartProvisioning: String, midFinishProvisioning: String) {
        self.gsService = gsService
        self.secondaryAuth = secondaryAuth
        self.trustedDeviceSecondaryAuth = trustedDeviceSecondaryAuth
        self.validateCode = validateCode
        self.midStartProvisioning = midStartProvisioning
        self.midFinishProvisioning = midFinishProvisioning
    }
}

public enum GrandSlamError: Error, Equatable, CustomStringConvertible {
    /// The service refused the operation ("Status" with a non-zero "ec").
    case refused(code: Int, message: String)
    case badAnswer(String)
    case incorrectCode
    case secondFactorFailed
    case noAppToken
    /// Apple refused a two-factor step; Apple's reason, already short.
    case notAccepted(String)
    /// The code was accepted, but the password exchange after it still asked for a
    /// second factor (the decrypted answer's "url", for the log).
    case stillNeedsSecondFactor(String)

    /// GrandSlam's code for a wrong password or Apple Account (-22406).
    public static let wrongPasswordCode = -22406
    /// The code for a wrong verification code (-21669, xtool).
    public static let wrongVerificationCode = -21669

    public var description: String {
        switch self {
        case .refused(let code, let message) where code == Self.wrongPasswordCode:
            "Your Apple Account or password was incorrect. (\(message.isEmpty ? "\(code)" : message))"
        case .refused(let code, let message): message.isEmpty ? "Apple's sign-in service refused the request (\(code))." : "\(message) (\(code))"
        case .badAnswer(let what): "Apple's sign-in service sent an answer XIDE cannot read (\(what))."
        case .incorrectCode: "The verification code is incorrect."
        case .secondFactorFailed: "Two-factor authentication could not be completed."
        case .noAppToken: "Apple's sign-in service did not send a developer-services token."
        case .notAccepted(let why): why
        case .stillNeedsSecondFactor: "Apple accepted the code, then asked for two-factor authentication again."
        }
    }
}

enum GrandSlamPlist {
    static func encode(_ object: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }

    static func dictionary(_ data: Data) throws -> [String: Any] {
        guard let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw GrandSlamError.badAnswer("not a property list")
        }
        return d
    }

    /// The "Status" of an answer (under "Response", or at the top), if it has one.
    static func status(_ data: Data) -> (code: Int, message: String)? {
        statusFields(data).map { ($0.code, $0.message) }
    }

    /// A property-list answer's "Status": `ec`, `em` and `au` (the action Apple asks
    /// for next, e.g. "trustedDeviceSecondaryAuth"); none of them is secret.
    static func statusFields(_ data: Data) -> (code: Int, message: String, action: String?)? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        guard let status = ((root["Response"] as? [String: Any])?["Status"] ?? root["Status"]) as? [String: Any] else { return nil }
        let code = (status["ec"] as? Int) ?? Int(status["ec"] as? String ?? "") ?? 0
        return (code, status["em"] as? String ?? "", status["au"] as? String)
    }

    /// The "Response" of an operation answer, after checking its "Status".
    static func operationResponse(_ data: Data) throws -> [String: Any] {
        let root = try dictionary(data)
        guard let response = root["Response"] as? [String: Any] else { throw GrandSlamError.badAnswer("no Response") }
        if let status = response["Status"] as? [String: Any] {
            let code = (status["ec"] as? Int) ?? Int(status["ec"] as? String ?? "0") ?? 0
            if code != 0 { throw GrandSlamError.refused(code: code, message: status["em"] as? String ?? "") }
        }
        return response
    }

    static func data(_ d: [String: Any], _ key: String) throws -> Data {
        if let v = d[key] as? Data { return v }
        if let s = d[key] as? String, let v = Data(base64Encoded: s) { return v }
        throw GrandSlamError.badAnswer("no \(key)")
    }

    static func string(_ d: [String: Any], _ key: String) throws -> String {
        if let v = d[key] as? String { return v }
        if let n = d[key] as? NSNumber { return n.stringValue }
        throw GrandSlamError.badAnswer("no \(key)")
    }

    static func int(_ d: [String: Any], _ key: String) throws -> Int {
        if let v = d[key] as? Int { return v }
        if let s = d[key] as? String, let v = Int(s) { return v }
        throw GrandSlamError.badAnswer("no \(key)")
    }
}

/// Finds GrandSlam's service URLs once per client.
actor GrandSlamLookup {
    static let url = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!
    let transport: any AppleIDTransport
    var cached: GrandSlamEndpoints?

    init(transport: any AppleIDTransport, endpoints: GrandSlamEndpoints? = nil) {
        self.transport = transport
        cached = endpoints
    }

    func endpoints(device: AnisetteDeviceInfo) async throws -> GrandSlamEndpoints {
        if let cached { return cached }
        var r = URLRequest(url: Self.url, timeoutInterval: GrandSlamClient.requestTimeout)
        r.httpMethod = "GET"
        r.setValue(device.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(AppleLocale.identifier, forHTTPHeaderField: AnisetteData.iLocaleKey)
        r.setValue(TimeZone.current.identifier, forHTTPHeaderField: AnisetteData.timeZoneKey)
        r.setValue("\(TimeZone.current.secondsFromGMT())", forHTTPHeaderField: "X-Apple-I-TimeZone-Offset")
        r.setValue(AppleLocale.region, forHTTPHeaderField: "X-MMe-Country")
        for (k, v) in device.headers { r.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await transport.send(r)
        guard response.isSuccess else { throw AppleIDNetworkError.http(status: response.statusCode, url: Self.url.absoluteString) }
        let root = try GrandSlamPlist.dictionary(data)
        guard let urls = root["urls"] as? [String: Any] else { throw GrandSlamError.badAnswer("no urls") }
        let e = GrandSlamEndpoints(gsService: try GrandSlamPlist.string(urls, "gsService"),
                                   secondaryAuth: try GrandSlamPlist.string(urls, "secondaryAuth"),
                                   trustedDeviceSecondaryAuth: try GrandSlamPlist.string(urls, "trustedDeviceSecondaryAuth"),
                                   validateCode: try GrandSlamPlist.string(urls, "validateCode"),
                                   midStartProvisioning: try GrandSlamPlist.string(urls, "midStartProvisioning"),
                                   midFinishProvisioning: try GrandSlamPlist.string(urls, "midFinishProvisioning"))
        cached = e
        return e
    }
}

/// What the password exchange returns: the account's directory ID, the
/// identity token and the session key the app tokens are sealed with.
/// Held in memory only, for the rest of one sign-in.
struct GrandSlamLoginData: Sendable {
    var adsid: String
    var idmsToken: String
    var sk: Data
    var cookie: Data

    /// `X-Apple-Identity-Token`: base64 of "adsid:token".
    var identityToken: String { Data("\(adsid):\(idmsToken)".utf8).base64EncodedString() }
}

/// Sends GrandSlam's requests with fresh anisette data each time.
public struct GrandSlamClient: Sendable {
    public let transport: any AppleIDTransport
    public let anisette: any AnisetteProvider
    let lookup: GrandSlamLookup

    public init(transport: any AppleIDTransport, anisette: any AnisetteProvider, endpoints: GrandSlamEndpoints? = nil) {
        self.transport = transport
        self.anisette = anisette
        lookup = GrandSlamLookup(transport: transport, endpoints: endpoints)
    }

    func endpoints() async throws -> GrandSlamEndpoints { try await lookup.endpoints(device: try await anisette.deviceInfo()) }

    /// How long one request to GrandSlam may take (Ycode's choice: Apple answers in
    /// well under a second; a stalled connection fails in this time, once, not 60 s).
    public static let requestTimeout: TimeInterval = 30

    /// One operation ("init", "complete", "apptokens") on the gsService URL. The
    /// anisette data is fetched last, just before the request goes out.
    func operation(_ name: String, user: String, parameters: [String: Any],
                   seen: (@Sendable (AnisetteData) -> Void)? = nil) async throws -> [String: Any] {
        let url = URL(string: try await endpoints().gsService)!
        let a = try await anisette.anisette()
        seen?(a)
        var cpd: [String: Any] = ["bootstrap": true, "icscrec": true, "pbe": false, "prkgen": true, "svct": "iCloud", "loc": AppleLocale.identifier]
        cpd.merge(a.headers) { _, b in b }
        var request: [String: Any] = ["o": name, "u": user, "cpd": cpd]
        request.merge(parameters) { _, b in b }
        var r = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        r.httpMethod = "POST"
        r.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        r.setValue(a.device.clientInfo, forHTTPHeaderField: AnisetteDeviceInfo.clientInfoKey)
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        r.setValue(a.device.userAgent, forHTTPHeaderField: "User-Agent")
        r.httpBody = try GrandSlamPlist.encode(["Header": ["Version": "1.0.1"], "Request": request])
        let (data, response) = try await AppleIDLog.$operation.withValue(name) { try await transport.send(r) }
        guard response.isSuccess else { throw AppleIDNetworkError.http(status: response.statusCode, url: url.absoluteString) }
        return try GrandSlamPlist.operationResponse(data)
    }

    /// A two-factor request (`GET` the trusted-device or validate URL, or the SMS JSON calls).
    func secondFactor(_ url: URL, method: String = "GET", login: GrandSlamLoginData, headers extra: [String: String] = [:],
                      json: [String: Any]? = nil) async throws -> (Data, HTTPURLResponse) {
        let a = try await anisette.anisette()
        var r = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        r.httpMethod = method
        r.setValue(a.device.clientInfo, forHTTPHeaderField: AnisetteDeviceInfo.clientInfoKey)
        r.setValue("application/x-buddyml", forHTTPHeaderField: "Accept")
        r.setValue("application/x-plist", forHTTPHeaderField: "Content-Type")
        r.setValue(a.device.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(AppleIDClientIdentity.xcodeAppToken, forHTTPHeaderField: "X-Apple-App-Info")
        r.setValue(AppleIDClientIdentity.xcodeVersion, forHTTPHeaderField: AppleIDClientIdentity.xcodeVersionHeader)
        r.setValue(login.identityToken, forHTTPHeaderField: "X-Apple-Identity-Token")
        for (k, v) in a.headers { r.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in extra { r.setValue(v, forHTTPHeaderField: k) }
        if let json { r.httpBody = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) }
        return try await transport.send(r)
    }
}
