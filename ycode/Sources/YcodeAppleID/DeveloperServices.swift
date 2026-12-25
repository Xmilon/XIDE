// Apple's developer services as an Apple Account reaches them (the
// account's teams, App IDs and their capabilities, certificates, devices
// and provisioning profiles). Adapted from xtool
// (https://github.com/xtool-org/xtool) at a6373094:
// Sources/XKit/DeveloperServices/DeveloperServicesClient.swift,
// DeveloperServicesAPIVersion.swift (the "QH65B2" property-list protocol:
// `<action>.action?clientId=XABBG36SBA`, the request ID, protocol version
// and locale in the body, "resultCode"/"userString" in the answer),
// Teams/*.swift (listTeams, viewDeveloper, a free team as one with no
// "Apple Developer Program" membership), and
// OpenAPI/DeveloperServices+OpenAPI.swift (DeveloperAPIXcodeAuthMiddleware:
// the App Store Connect API's /v1 resources served under
// developerservices2.apple.com/services; GET and DELETE sent as POST with
// X-HTTP-Method-Override and the query, with teamId, in
// "urlEncodedQueryParams"; POST and PATCH carrying data.attributes.teamId;
// the X-Apple-GS-Token, X-Apple-I-Identity-Id and X-Apple-App-Info
// headers). Copyright (c) 2024 Kabir Oberai, MIT License; see
// THIRD_PARTY_NOTICES.md. The /v1 resources and their attributes are the
// App Store Connect API's, from Apple's public documentation.
//
// Ycode's changes: JSON:API resources read as dictionaries (no generated
// client), pagination through `links.next`, an injectable transport.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A development team the account belongs to.
public struct DeveloperTeam: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var status: String
    /// The team's program memberships (e.g. "Apple Developer Program" on "ios").
    public var memberships: [String]

    public init(id: String, name: String, status: String = "active", memberships: [String] = []) {
        self.id = id
        self.name = name
        self.status = status
        self.memberships = memberships
    }

    /// A free ("Personal Team") account: no paid program membership.
    public var isPersonal: Bool { !memberships.contains { $0.contains("Apple Developer Program") } }

    /// The Accounts pane's role column.
    public var roleText: String { isPersonal ? "Personal Team" : "Apple Developer Program" }

    /// One `listTeams` entry, or nil without a team ID. xtool's
    /// `DeveloperServicesTeam` (Sources/XKit/DeveloperServices/Teams/, at
    /// 27c3022a) decodes `teamId`, `name`, `status` (strings) and
    /// `memberships` (each a `name` and a `platform`), all required. Ycode
    /// keeps an entry whenever it has a team ID: a number is taken as its
    /// text, a missing name becomes the ID, a missing status or memberships
    /// stay empty (Ycode's own leniency, so no team the account has is
    /// dropped; the status is kept as Apple sends it).
    static func read(_ t: [String: Any]) -> DeveloperTeam? {
        let id: String
        if let s = t["teamId"] as? String, !s.isEmpty {
            id = s
        } else if let v = t["teamId"], AnswerShape.type(v) == "Int", let n = v as? NSNumber {
            id = n.stringValue
        } else { return nil }
        let name = (t["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
        let memberships = ((t["memberships"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        return DeveloperTeam(id: id, name: name, status: t["status"] as? String ?? "", memberships: memberships)
    }
}

/// The shape of an answer for the sign-in log: key names and value types,
/// never values (B7-F15-APPLEID3).
enum AnswerShape {
    /// Status words that identify nobody; any other status shows only its type.
    static let statusWords: Set = ["active", "inactive", "expired", "suspended", "pending", "disabled", "cancelled", "canceled",
                                   "terminated", "lapsed", "revoked", "closed", "invited", "unknown"]

    static func type(_ v: Any) -> String {
        if v is String { return "String" }
        if v is Date { return "Date" }
        if v is Data { return "Data" }
        if let a = v as? [Any] { return "Array(\(a.count))" }
        if let d = v as? [String: Any] { return "Dict(\(d.count))" }
        if v is Bool, !(v is NSNumber) { return "Bool" }
        if let n = v as? NSNumber {
            switch String(cString: n.objCType) {
            case "c", "B": return "Bool"
            case "f", "d": return "Real"
            default: return "Int"
            }
        }
        return "Other"
    }

    /// `name:Type` for each key, sorted.
    static func keys(_ d: [String: Any]) -> String {
        d.keys.sorted().map { "\($0):\(type(d[$0]!))" }.joined(separator: ", ")
    }

    /// A team's status: the word when it is a known one, else its type.
    static func status(_ v: Any?) -> String {
        guard let v else { return "none" }
        if let s = v as? String, statusWords.contains(s.lowercased()) { return s.lowercased() }
        return type(v)
    }

    /// What an answer that is not a property list looks like: its format by its first bytes,
    /// its size and the parser's message (tag names, characters and line numbers only).
    static func unreadable(_ data: Data) -> String {
        var bytes = Array(data.prefix(64))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        while let b = bytes.first, b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { bytes.removeFirst() }
        let head = String(decoding: bytes, as: UTF8.self).lowercased()
        let kind: String
        if data.starts(with: [0x1F, 0x8B]) { kind = "gzip" } else if head.hasPrefix("bplist") { kind = "binary plist" }
        else if head.hasPrefix("<?xml") || head.hasPrefix("<!doctype plist") || head.hasPrefix("<plist") { kind = "XML" }
        else if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") { kind = "HTML" }
        else if head.hasPrefix("{") || head.hasPrefix("[") { kind = "JSON" } else if data.isEmpty { kind = "empty" } else { kind = "other" }
        var text = "\(kind), \(data.count) bytes"
        do { _ = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) } catch {
            let ns = error as NSError
            let message = (ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ns.localizedDescription
            let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 <>/().,:-")
            text += message.count <= 160 && message.allSatisfy(allowed.contains) ? ", parser: \(message)" : ", parser message withheld"
        }
        return text
    }
}

/// The account holder as developer services know them.
public struct DeveloperProfile: Codable, Equatable, Sendable {
    public var email: String
    public var firstName: String
    public var lastName: String

    public var fullName: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }
}

/// One resource of a JSON:API answer.
public struct DeveloperResource: Equatable, Sendable {
    public var type: String
    public var id: String
    /// Text, number and boolean attributes as text.
    public var attributes: [String: String]
    /// Related resource IDs by relationship name (when the answer includes them).
    public var relationships: [String: [String]]

    public init(type: String, id: String, attributes: [String: String] = [:], relationships: [String: [String]] = [:]) {
        self.type = type
        self.id = id
        self.attributes = attributes
        self.relationships = relationships
    }

    static func read(_ item: [String: Any]) -> DeveloperResource? {
        guard let type = item["type"] as? String, let id = item["id"] as? String else { return nil }
        var attributes: [String: String] = [:]
        for (k, v) in (item["attributes"] as? [String: Any]) ?? [:] {
            if let s = v as? String { attributes[k] = s } else if let n = v as? NSNumber { attributes[k] = n.stringValue }
        }
        var relationships: [String: [String]] = [:]
        for (k, v) in (item["relationships"] as? [String: Any]) ?? [:] {
            let data = (v as? [String: Any])?["data"]
            if let list = data as? [[String: Any]] { relationships[k] = list.compactMap { $0["id"] as? String } }
            if let one = data as? [String: Any], let id = one["id"] as? String { relationships[k] = [id] }
        }
        return DeveloperResource(type: type, id: id, attributes: attributes, relationships: relationships)
    }
}

public enum DeveloperServicesError: Error, Equatable, CustomStringConvertible {
    case refused(code: Int, reason: String)
    case http(status: Int, detail: String)
    case conflict(String)
    case badAnswer(String)
    case sessionExpired

    public var description: String {
        switch self {
        case .refused(let code, let reason): reason.isEmpty ? "Apple's developer services refused the request (\(code))." : "\(reason) (\(code))"
        case .http(let status, let detail): "Apple's developer services answered \(status)\(detail.isEmpty ? "" : ": " + detail)."
        case .conflict(let detail): detail
        case .badAnswer(let what): "Apple's developer services sent an answer XIDE cannot read (\(what))."
        case .sessionExpired: "The Apple Account's session has expired. Sign in again in Settings ▸ Accounts."
        }
    }
}

/// Requests to developer services with an Apple Account's token.
public struct DeveloperServicesClient: Sendable {
    public static let legacyBase = "https://developerservices2.apple.com/services/QH65B2/"
    public static let clientID = "XABBG36SBA"
    public static let base = URL(string: "https://developerservices2.apple.com/services/")!

    public let credentials: AppleIDCredentials
    /// The team /v1 requests act for (nil for team-less calls like listTeams).
    public var teamID: String?
    let transport: any AppleIDTransport
    let anisette: any AnisetteProvider
    let now: @Sendable () -> Date

    public init(credentials: AppleIDCredentials, teamID: String? = nil, transport: any AppleIDTransport, anisette: any AnisetteProvider,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.credentials = credentials
        self.teamID = teamID
        self.transport = transport
        self.anisette = anisette
        self.now = now
    }

    /// The same client acting for a team.
    public func team(_ id: String) -> DeveloperServicesClient {
        var c = self
        c.teamID = id
        return c
    }

    func authorize(_ r: inout URLRequest) async throws {
        guard !credentials.isExpired(at: now()) else { throw DeveloperServicesError.sessionExpired }
        let a = try await anisette.anisette()
        r.setValue(Locale.preferredLanguages.joined(separator: ", "), forHTTPHeaderField: "Accept-Language")
        r.setValue("Xcode", forHTTPHeaderField: "User-Agent")
        r.setValue(AppleIDClientIdentity.xcodeVersion, forHTTPHeaderField: AppleIDClientIdentity.xcodeVersionHeader)
        r.setValue(AppleIDClientIdentity.xcodeAppToken, forHTTPHeaderField: "X-Apple-App-Info")
        r.setValue(credentials.adsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
        r.setValue(credentials.token, forHTTPHeaderField: "X-Apple-GS-Token")
        for (k, v) in a.headers { r.setValue(v, forHTTPHeaderField: k) }
    }

    // MARK: The property-list protocol

    /// One legacy action; returns the answer's dictionary. `inspect` sees the answer
    /// before its result code is checked (listTeams logs its shape).
    func legacy(_ action: String, parameters: [String: Any] = [:], inspect: (([String: Any]) -> Void)? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "\(Self.legacyBase)\(action).action?clientId=\(Self.clientID)")!)
        r.httpMethod = "POST"
        try await authorize(&r)
        r.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
        r.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        var body = parameters
        body["requestId"] = UUID().uuidString
        body["clientId"] = Self.clientID
        body["protocolVersion"] = "QH65B2"
        body["userLocale"] = [Locale.current.identifier]
        r.httpBody = try GrandSlamPlist.encode(body)
        let (data, response) = try await transport.send(r)
        if response.statusCode == 401 { throw DeveloperServicesError.sessionExpired }
        guard response.isSuccess else { throw DeveloperServicesError.http(status: response.statusCode, detail: "") }
        guard let root = try? GrandSlamPlist.dictionary(data) else {
            AppleIDLog.line("\(action) answer is not a property list: \(AnswerShape.unreadable(data))")
            throw DeveloperServicesError.badAnswer(action)
        }
        inspect?(root)
        let code = (root["resultCode"] as? Int) ?? Int(root["resultCode"] as? String ?? "") ?? -1
        guard code == 0 else { throw DeveloperServicesError.refused(code: code, reason: (root["userString"] ?? root["resultString"]) as? String ?? "") }
        return root
    }

    /// The account's teams, every entry Apple sends with its status. The sign-in log gets
    /// the answer's shape (key names, value types, known status words), never a value.
    public func teams() async throws -> [DeveloperTeam] {
        let root = try await legacy("listTeams") { AppleIDLog.line("listTeams answer: \(AnswerShape.keys($0))") }
        guard let list = root["teams"] as? [Any] else {
            AppleIDLog.line("listTeams answer has no teams array")
            throw DeveloperServicesError.badAnswer("no teams")
        }
        var kept: [DeveloperTeam] = []
        for (i, entry) in list.enumerated() {
            guard let t = entry as? [String: Any] else {
                AppleIDLog.line("listTeams entry \(i + 1) dropped: a \(AnswerShape.type(entry)), not a dictionary")
                continue
            }
            guard let team = DeveloperTeam.read(t) else {
                AppleIDLog.line("listTeams entry \(i + 1) dropped (no team ID): \(AnswerShape.keys(t))")
                continue
            }
            AppleIDLog.line("listTeams entry \(i + 1) kept: status \(AnswerShape.status(t["status"])), \(team.memberships.count) memberships, "
                + (team.isPersonal ? "no Apple Developer Program membership" : "Apple Developer Program membership") + "; \(AnswerShape.keys(t))")
            kept.append(team)
        }
        AppleIDLog.line("listTeams: \(list.count) entries, \(kept.count) kept")
        if !list.isEmpty && kept.isEmpty { throw DeveloperServicesError.badAnswer("no readable team") }
        return kept
    }

    /// The account holder's name and email.
    public func developer() async throws -> DeveloperProfile {
        let root = try await legacy("viewDeveloper")
        guard let d = root["developer"] as? [String: Any] else { throw DeveloperServicesError.badAnswer("no developer") }
        return DeveloperProfile(email: d["email"] as? String ?? credentials.appleID, firstName: d["firstName"] as? String ?? "",
                                lastName: d["lastName"] as? String ?? "")
    }

    // MARK: The /v1 resources

    /// A /v1 request rewritten as developer services take it (see the header).
    public func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) throws -> URLRequest {
        let url = Self.base.appendingPathComponent("v1").appendingPathComponent(path)
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        r.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
        switch method {
        case "GET", "DELETE":
            r.setValue(method, forHTTPHeaderField: "X-HTTP-Method-Override")
            var c = URLComponents()
            c.queryItems = query.filter { $0.name != "teamId" } + [URLQueryItem(name: "teamId", value: teamID ?? "")]
            r.httpBody = try JSONSerialization.data(withJSONObject: ["urlEncodedQueryParams": c.percentEncodedQuery ?? ""], options: [.sortedKeys])
        default:
            var b = body ?? [:]
            var data = (b["data"] as? [String: Any]) ?? [:]
            var attributes = (data["attributes"] as? [String: Any]) ?? [:]
            attributes["teamId"] = teamID ?? ""
            data["attributes"] = attributes
            b["data"] = data
            if method != "POST" { r.setValue(method, forHTTPHeaderField: "X-HTTP-Method-Override") }
            r.httpBody = try JSONSerialization.data(withJSONObject: b, options: [.sortedKeys])
        }
        return r
    }

    /// Sends a /v1 request; returns the JSON object (empty for 204).
    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = try request(method, path, query: query, body: body)
        try await authorize(&r)
        let (data, response) = try await transport.send(r)
        if response.statusCode == 401 { throw DeveloperServicesError.sessionExpired }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard response.isSuccess else {
            let first = (object["errors"] as? [[String: Any]])?.first
            let detail = (first?["detail"] as? String) ?? (first?["title"] as? String) ?? ""
            if response.statusCode == 409 { throw DeveloperServicesError.conflict(detail) }
            throw DeveloperServicesError.http(status: response.statusCode, detail: detail)
        }
        return object
    }

    /// Every resource of a collection, following `links.next`.
    public func list(_ path: String, query: [URLQueryItem] = []) async throws -> [DeveloperResource] {
        var out: [DeveloperResource] = []
        var q = query
        for _ in 0..<50 {
            let object = try await send("GET", path, query: q)
            guard let items = object["data"] as? [[String: Any]] else { throw DeveloperServicesError.badAnswer("no data array in \(path)") }
            out += items.compactMap(DeveloperResource.read)
            guard let next = (object["links"] as? [String: Any])?["next"] as? String, let c = URLComponents(string: next),
                  let cursor = c.queryItems?.first(where: { $0.name == "cursor" }) else { break }
            let limit = c.queryItems?.first(where: { $0.name == "limit" })
            q = q.filter { $0.name != "cursor" && $0.name != "limit" } + [cursor] + (limit.map { [$0] } ?? [])
        }
        return out
    }

    /// Creates a resource; returns it.
    public func create(_ path: String, type: String, attributes: [String: Any], relationships: [String: Any] = [:]) async throws -> DeveloperResource {
        var data: [String: Any] = ["type": type, "attributes": attributes]
        if !relationships.isEmpty { data["relationships"] = relationships }
        let object = try await send("POST", path, body: ["data": data])
        guard let item = object["data"] as? [String: Any], let r = DeveloperResource.read(item) else { throw DeveloperServicesError.badAnswer("no created \(type)") }
        return r
    }

    public func delete(_ path: String) async throws {
        _ = try await send("DELETE", path)
    }

    /// `{"data": {"type": …, "id": …}}` or a list of them.
    public static func link(_ type: String, _ ids: [String]) -> [String: Any] { ["data": ids.map { ["type": type, "id": $0] }] }
    public static func link(_ type: String, _ id: String) -> [String: Any] { ["data": ["type": type, "id": id]] }
}
