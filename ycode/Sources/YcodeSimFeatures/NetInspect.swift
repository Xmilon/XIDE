// The Network inspector's model (docs/beta7/b7-netinspect.md): where a
// device keeps its capture and mock rules, the records the in-app agent
// writes (SimGuestAgents/netinspect/YcodeNetInspect.m), the mock rules it
// reads, and the HAR export. Shared by ycode-simd (staging), ycrun's `net`
// verbs, the MCP tools and both IDEs' inspectors. Original Ycode code.

import Foundation

// MARK: - Files

/// A device's Network inspector files, all in one directory of its data
/// (`<device>/data/Library/Ycode/net`, the guest's
/// `<data>/Library/Ycode/net`):
///   capture.jsonl   the agent's records (JSON lines, appended)
///   mocks.json      the mock rules (`NetMockSet`), read by the agent when it changes
///   bodies/         mock response bodies, named by rule (`<rule id>.<ext>`)
///   paused          present: the agent records nothing (mocks still apply)
///   settings.json   `NetInspectSettings`, read by ycode-simd when it launches an app
public enum NetInspectFiles {
    public static let libraryName = "libYcodeNetInspect.dylib"
    /// The directory, relative to the device's data directory.
    public static let relativeDirectory = "Library/Ycode/net"
    public static let capture = "capture.jsonl"
    public static let mocks = "mocks.json"
    public static let bodies = "bodies"
    public static let paused = "paused"
    public static let settings = "settings.json"
    /// The app's environment the agent reads.
    public static let directoryVariable = "YCODE_NET_DIR"
    public static let bodyLimitVariable = "YCODE_NET_BODY_LIMIT"
    public static let connectionsVariable = "YCODE_NET_CONNECTIONS"
    /// ycode-simd's switch: `YCODE_NET_INSPECT=0` launches apps without the agent.
    public static let switchVariable = "YCODE_NET_INSPECT"

    /// The directory of a device (its folder, the one holding `data`).
    public static func directory(device: String) -> String { device + "/data/" + relativeDirectory }
}

/// Per-device settings (`settings.json`). A device without the file captures.
public struct NetInspectSettings: Codable, Equatable, Sendable {
    /// Insert the agent into apps launched on this device.
    public var capture: Bool
    /// Record connection-level metadata of sockets (traffic outside URLSession).
    public var connections: Bool
    /// Bytes kept of each body.
    public var bodyLimit: Int

    public static let defaultBodyLimit = 262_144

    public init(capture: Bool = true, connections: Bool = true, bodyLimit: Int = NetInspectSettings.defaultBodyLimit) {
        self.capture = capture
        self.connections = connections
        self.bodyLimit = bodyLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        capture = try c.decodeIfPresent(Bool.self, forKey: .capture) ?? true
        connections = try c.decodeIfPresent(Bool.self, forKey: .connections) ?? true
        bodyLimit = max(0, try c.decodeIfPresent(Int.self, forKey: .bodyLimit) ?? Self.defaultBodyLimit)
    }

    /// The settings in `data` (a missing or unreadable file: the defaults).
    public static func decode(_ data: Data?) -> NetInspectSettings {
        data.flatMap { try? JSONDecoder().decode(NetInspectSettings.self, from: $0) } ?? NetInspectSettings()
    }

    public var encoded: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data("{}".utf8)
    }
}

// MARK: - Records

/// A request's timing phases in milliseconds, HAR's names (-1: not applicable).
public struct NetTiming: Codable, Equatable, Sendable {
    public var blocked: Double = -1
    public var dns: Double = -1
    public var connect: Double = -1
    public var ssl: Double = -1
    public var send: Double = -1
    public var wait: Double = -1
    public var receive: Double = -1
    public var total: Double = 0
    public var reused: Bool?
    public var `protocol`: String?
    public var remote: String?
    public var localPort: Int?
    /// Bytes on the wire (headers and bodies, before decoding).
    public var sent: Int?
    public var received: Int?

    public init() {}

    /// The phases in order, with their titles (only those that happened).
    public var phases: [(name: String, title: String, ms: Double)] {
        [("blocked", "Queued", blocked), ("dns", "DNS Lookup", dns), ("connect", "Connecting", connect), ("ssl", "TLS Handshake", ssl),
         ("send", "Sending", send), ("wait", "Waiting", wait), ("receive", "Receiving", receive)].filter { $0.2 >= 0 }
    }
}

public struct NetRecordError: Codable, Equatable, Sendable {
    public var domain: String
    public var code: Int
    public var message: String
    public init(domain: String, code: Int, message: String) {
        self.domain = domain
        self.code = code
        self.message = message
    }
}

/// One request (HTTP, from URLSession) or one socket (connection-level metadata).
public struct NetRecord: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case http, socket }
    public enum State: String, Sendable { case pending, complete, failed }

    public var id: String
    public var kind: Kind
    public var app: String = ""
    public var pid: Int = 0
    public var start: Date
    public var end: Date?
    public var method: String = ""
    public var url: String = ""
    public var status: Int = 0
    public var requestHeaders: [String: String] = [:]
    public var responseHeaders: [String: String] = [:]
    public var requestBody: Data?
    public var requestBodySize: Int = 0
    public var requestBodyTruncated = false
    public var responseBody: Data?
    public var responseBodySize: Int = 0
    public var responseBodyTruncated = false
    public var mimeType: String?
    public var timing: NetTiming?
    public var error: NetRecordError?
    /// The mock rule that answered it.
    public var mock: String?
    // Sockets.
    public var remote: String?
    public var localPort: Int?
    public var bytesSent: Int = 0
    public var bytesReceived: Int = 0

    public init(id: String, kind: Kind, start: Date) {
        self.id = id
        self.kind = kind
        self.start = start
    }

    public var state: State {
        if end == nil { return .pending }
        return error != nil ? .failed : .complete
    }

    /// Seconds, while pending up to `now`.
    public func duration(now: Date = Date()) -> TimeInterval {
        if let t = timing?.total, end != nil, t > 0, kind == .http { return t / 1000 }
        return max(0, (end ?? now).timeIntervalSince(start))
    }

    public var components: URLComponents? { URLComponents(string: url) }
    /// The host (sockets: the remote address).
    public var host: String {
        kind == .socket ? remote ?? "" : components?.host ?? ""
    }
    /// The path and query.
    public var path: String {
        guard kind == .http, let c = components else { return url }
        let p = c.percentEncodedPath.isEmpty ? "/" : c.percentEncodedPath
        return c.percentEncodedQuery.map { p + "?" + $0 } ?? p
    }
    public var scheme: String { kind == .socket ? "tcp" : components?.scheme ?? "" }

    /// The response's type without parameters ("application/json").
    public var contentType: String {
        let raw = mimeType ?? header("Content-Type", in: responseHeaders) ?? ""
        return raw.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }

    /// A short type for the table ("JSON", "PNG", "HTML", "Text").
    public var typeLabel: String {
        if kind == .socket { return "Socket" }
        let t = contentType
        if t.isEmpty { return state == .pending ? "" : "—" }
        if t.hasSuffix("json") || t.hasSuffix("+json") { return "JSON" }
        if t.hasPrefix("image/") { return t.dropFirst(6).uppercased().replacingOccurrences(of: "SVG+XML", with: "SVG") }
        if t == "text/html" { return "HTML" }
        if t.hasSuffix("xml") { return "XML" }
        if t.hasPrefix("text/") { return "Text" }
        if t.contains("javascript") { return "JS" }
        return t.split(separator: "/").last.map(String.init) ?? t
    }

    public var isJSON: Bool { contentType.hasSuffix("json") }
    public var isImage: Bool { contentType.hasPrefix("image/") }

    /// Bytes for the table: the decoded body (sockets: received).
    public var size: Int { kind == .socket ? bytesReceived : responseBodySize }

    public func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The status for the table: "200", "Pending", or a failure with its URL
    /// error when it is a known one ("Timed Out", "Failed").
    public var statusText: String {
        switch state {
        case .pending: return "Pending"
        case .failed:
            if let e = error, e.domain == "NSURLErrorDomain", let n = NetMockRule.errorNames.first(where: { $0.code == e.code }) { return n.title }
            return "Failed"
        case .complete: return kind == .socket ? "Closed" : String(status)
        }
    }

    /// The status's colour class.
    public enum StatusClass: Sendable { case pending, success, redirect, clientError, serverError, failed, neutral }
    public var statusClass: StatusClass {
        switch state {
        case .pending: return .pending
        case .failed: return .failed
        case .complete:
            if kind == .socket { return .neutral }
            switch status {
            case 200..<300: return .success
            case 300..<400: return .redirect
            case 400..<500: return .clientError
            case 500...: return .serverError
            default: return .neutral
            }
        }
    }
}

// MARK: - Reading the capture

/// The capture file read incrementally: each line is a JSON object; a start
/// and its end (an open and its close) merge into one record by id.
public struct NetCapture: Equatable, Sendable {
    public private(set) var records: [NetRecord] = []
    private var index: [String: Int] = [:]
    private var partial = Data()
    /// Bytes of the file consumed (the next read starts here).
    public private(set) var offset: Int = 0

    public init() {}

    public init(data: Data) { ingest(data) }

    /// Adds bytes read from the file at `offset`. A line cut at the end is
    /// kept until the rest arrives.
    public mutating func ingest(_ data: Data) {
        offset += data.count
        partial.append(data)
        guard let last = partial.lastIndex(of: 0x0A) else { return }
        let complete = partial[partial.startIndex...last]
        partial = Data(partial[partial.index(after: last)...])
        for line in complete.split(separator: 0x0A) where !line.isEmpty {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            apply(o)
        }
    }

    /// Forgets everything (the file was cleared).
    public mutating func reset() { self = NetCapture() }

    mutating func apply(_ o: [String: Any]) {
        guard let id = o["id"] as? String, let event = o["e"] as? String else { return }
        let t = Date(timeIntervalSince1970: (o["t"] as? Double) ?? (o["t"] as? NSNumber)?.doubleValue ?? 0)
        var r: NetRecord
        if let i = index[id] { r = records[i] } else {
            let kind: NetRecord.Kind = (o["kind"] as? String) == "socket" ? .socket : .http
            let start = (o["start"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? t
            r = NetRecord(id: id, kind: kind, start: start)
        }
        if let s = o["app"] as? String, !s.isEmpty { r.app = s }
        if let p = Self.int(o["pid"]) { r.pid = p }
        switch event {
        case "start":
            r.start = t
            r.method = (o["method"] as? String) ?? "GET"
            r.url = (o["url"] as? String) ?? ""
            r.requestHeaders = Self.headers(o["reqHeaders"])
            (r.requestBody, r.requestBodySize, r.requestBodyTruncated) = Self.body(o, "req")
        case "end":
            r.end = t
            r.status = Self.int(o["status"]) ?? 0
            r.responseHeaders = Self.headers(o["resHeaders"])
            if o["reqHeaders"] != nil { r.requestHeaders = Self.headers(o["reqHeaders"]) }
            (r.responseBody, r.responseBodySize, r.responseBodyTruncated) = Self.body(o, "res")
            r.mimeType = o["mime"] as? String
            r.mock = o["mock"] as? String
            if let e = o["error"] as? [String: Any] {
                r.error = NetRecordError(domain: (e["domain"] as? String) ?? "", code: Self.int(e["code"]) ?? 0, message: (e["message"] as? String) ?? "")
            }
            if let tm = o["timing"] as? [String: Any] { r.timing = Self.timing(tm) }
        case "open", "conn":
            r.remote = o["remote"] as? String
            r.localPort = Self.int(o["localPort"])
            r.method = "—"
            r.url = "tcp://" + (r.remote ?? "")
            r.bytesSent = Self.int(o["sent"]) ?? r.bytesSent
            r.bytesReceived = Self.int(o["received"]) ?? r.bytesReceived
            if event == "conn" { r.end = t }
        default:
            return
        }
        if let i = index[id] { records[i] = r } else {
            index[id] = records.count
            records.append(r)
        }
    }

    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        return (v as? NSNumber)?.intValue
    }

    static func headers(_ v: Any?) -> [String: String] {
        guard let d = v as? [String: Any] else { return [:] }
        return d.reduce(into: [:]) { $0[$1.key] = ($1.value as? String) ?? "\($1.value)" }
    }

    static func body(_ o: [String: Any], _ prefix: String) -> (Data?, Int, Bool) {
        let data = (o[prefix + "Body"] as? String).flatMap { Data(base64Encoded: $0) }
        return (data, int(o[prefix + "BodySize"]) ?? data?.count ?? 0, (o[prefix + "BodyTruncated"] as? Bool) ?? false)
    }

    static func timing(_ o: [String: Any]) -> NetTiming {
        var t = NetTiming()
        func d(_ k: String) -> Double { (o[k] as? Double) ?? (o[k] as? NSNumber)?.doubleValue ?? -1 }
        t.blocked = d("blocked"); t.dns = d("dns"); t.connect = d("connect"); t.ssl = d("ssl")
        t.send = d("send"); t.wait = d("wait"); t.receive = d("receive"); t.total = max(0, d("total"))
        t.reused = o["reused"] as? Bool
        t.protocol = o["protocol"] as? String
        t.remote = o["remote"] as? String
        t.localPort = int(o["localPort"])
        t.sent = int(o["sent"])
        t.received = int(o["received"])
        return t
    }

    /// Sockets that carried a recorded URLSession request (same local port):
    /// the request already shows them.
    public var coveredSocketIDs: Set<String> {
        let ports = Set(records.compactMap { $0.kind == .http ? $0.timing?.localPort : nil })
        return Set(records.filter { $0.kind == .socket && $0.localPort.map(ports.contains) == true }.map(\.id))
    }

    /// Bytes per second over the last `window` seconds ending at `now`
    /// (the Debug navigator's Network gauge): requests' wire bytes, or their
    /// bodies, and the other sockets' bytes.
    public func bytesPerSecond(now: Date = Date(), window: TimeInterval = 2) -> Double {
        let covered = coveredSocketIDs
        let from = now.addingTimeInterval(-window)
        var bytes = 0
        for r in records where !covered.contains(r.id) {
            guard let end = r.end, end >= from, end <= now else { continue }
            bytes += r.kind == .socket ? r.bytesSent + r.bytesReceived
                : (r.timing?.sent ?? r.requestBodySize) + (r.timing?.received ?? r.responseBodySize)
        }
        return Double(bytes) / window
    }
}

// MARK: - Mock rules

/// One mock rule. The first enabled rule whose app, method and URL pattern
/// match answers the request in the app (never on the network).
public struct NetMockRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var enabled: Bool
    /// A bundle identifier; nil or empty: every app.
    public var app: String?
    /// An HTTP method, or "*".
    public var method: String
    /// A URL pattern: `*` any characters (slashes too), `?` one character.
    public var url: String
    public var status: Int?
    public var headers: [String: String]?
    /// A text body.
    public var body: String?
    /// A body file, relative to the device's net directory (`bodies/<id>.json`).
    public var bodyFile: String?
    /// Milliseconds before the answer.
    public var delay: Int?
    /// An error instead of a response: a name of `NetMockRule.errorNames` or a URL error code.
    public var fail: String?

    public init(id: String = NetMockRule.newID(), enabled: Bool = true, app: String? = nil, method: String = "*", url: String,
                status: Int? = 200, headers: [String: String]? = nil, body: String? = nil, bodyFile: String? = nil,
                delay: Int? = nil, fail: String? = nil) {
        self.id = id
        self.enabled = enabled
        self.app = app
        self.method = method
        self.url = url
        self.status = status
        self.headers = headers
        self.body = body
        self.bodyFile = bodyFile
        self.delay = delay
        self.fail = fail
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        app = try c.decodeIfPresent(String.self, forKey: .app)
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "*"
        url = try c.decode(String.self, forKey: .url)
        status = try c.decodeIfPresent(Int.self, forKey: .status)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        bodyFile = try c.decodeIfPresent(String.self, forKey: .bodyFile)
        delay = try c.decodeIfPresent(Int.self, forKey: .delay)
        fail = try c.decodeIfPresent(String.self, forKey: .fail)
    }

    /// The error names the agent knows (URLError codes).
    public static let errorNames: [(name: String, code: Int, title: String)] = [
        ("timedOut", -1001, "Timed Out"), ("cannotFindHost", -1003, "Cannot Find Host"),
        ("cannotConnectToHost", -1004, "Cannot Connect to Host"), ("networkConnectionLost", -1005, "Connection Lost"),
        ("dnsLookupFailed", -1006, "DNS Lookup Failed"), ("notConnectedToInternet", -1009, "Not Connected to Internet"),
        ("badServerResponse", -1011, "Bad Server Response"), ("resourceUnavailable", -1008, "Resource Unavailable"),
        ("secureConnectionFailed", -1200, "Secure Connection Failed"), ("cancelled", -999, "Cancelled"),
    ]

    public static func newID() -> String { "m" + UUID().uuidString.prefix(8).lowercased() }

    /// Whether the rule answers this request (the agent's rule, `globMatch`).
    public func matches(method m: String, url u: String, app a: String) -> Bool {
        guard enabled else { return false }
        if let app, !app.isEmpty, app != a { return false }
        let wanted = method.uppercased()
        if !wanted.isEmpty && wanted != "*" && wanted != m.uppercased() { return false }
        return !url.isEmpty && Self.glob(url, u)
    }

    /// `*` any run of characters, `?` one character, others themselves.
    public static func glob(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern.utf8), s = Array(text.utf8)
        var pi = 0, si = 0, star = -1, mark = 0
        while si < s.count {
            if pi < p.count && (p[pi] == UInt8(ascii: "?") || (p[pi] != UInt8(ascii: "*") && p[pi] == s[si])) { pi += 1; si += 1; continue }
            if pi < p.count && p[pi] == UInt8(ascii: "*") { star = pi; pi += 1; mark = si; continue }
            if star >= 0 { pi = star + 1; mark += 1; si = mark; continue }
            return false
        }
        while pi < p.count && p[pi] == UInt8(ascii: "*") { pi += 1 }
        return pi == p.count
    }

    /// One line for lists: "GET https://…/todos* → 503, 200 ms".
    public var summary: String {
        let answer: String
        if let fail { answer = "fail " + fail } else {
            answer = String(status ?? 200) + (bodyFile.map { " " + ($0 as NSString).lastPathComponent } ?? (body.map { " \($0.utf8.count) B" } ?? ""))
        }
        return "\(method.uppercased()) \(url) → \(answer)" + ((delay ?? 0) > 0 ? ", \(delay!) ms" : "") + (enabled ? "" : " (off)")
            + ((app ?? "").isEmpty ? "" : " [\(app!)]")
    }

    /// A rule that answers like `record` did (the inspector's "Mock This Request").
    public static func from(_ record: NetRecord) -> NetMockRule {
        var headers = record.responseHeaders.filter { !["content-length", "content-encoding", "transfer-encoding", "date", "connection"].contains($0.key.lowercased()) }
        if headers.isEmpty, let t = record.mimeType { headers["Content-Type"] = t }
        let text = record.responseBody.flatMap { String(data: $0, encoding: .utf8) }
        let base = record.url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? record.url
        return NetMockRule(app: record.app.isEmpty ? nil : record.app, method: record.method, url: base + (record.url.contains("?") ? "*" : ""),
                           status: record.status == 0 ? 200 : record.status, headers: headers.isEmpty ? nil : headers, body: text)
    }
}

/// The rules of `mocks.json`.
public struct NetMockSet: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var rules: [NetMockRule] = []

    public init(rules: [NetMockRule] = []) { self.rules = rules }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        rules = try c.decodeIfPresent([NetMockRule].self, forKey: .rules) ?? []
    }

    public static func decode(_ data: Data?) -> NetMockSet {
        guard let data, !data.isEmpty else { return NetMockSet() }
        return (try? JSONDecoder().decode(NetMockSet.self, from: data)) ?? NetMockSet()
    }

    public var encoded: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("{\"rules\":[],\"version\":1}".utf8)
    }

    /// The rule that answers a request, as the agent picks it.
    public func rule(method: String, url: String, app: String) -> NetMockRule? {
        rules.first { $0.matches(method: method, url: url, app: app) }
    }
}

// MARK: - Presentation shared by both inspectors

/// Sorting and filtering of the request table (both IDEs).
public enum NetColumn: String, CaseIterable, Sendable {
    case start, method, host, path, status, type, size, duration

    public var title: String {
        switch self {
        case .start: return "Time"
        case .method: return "Method"
        case .host: return "Host"
        case .path: return "Path"
        case .status: return "Status"
        case .type: return "Type"
        case .size: return "Size"
        case .duration: return "Duration"
        }
    }

    /// Column widths in points (both IDEs).
    public var width: Double {
        switch self {
        case .start: return 92
        case .method: return 62
        case .host: return 150
        case .path: return 260
        case .status: return 72
        case .type: return 58
        case .size: return 72
        case .duration: return 76
        }
    }
}

public enum NetPresentation {
    /// Records to show: filtered by `text` (URL, method, status, type, app;
    /// words all match), sockets other than those requests used only when
    /// `showSockets`, sorted by `column`.
    public static func rows(_ capture: NetCapture, filter text: String, showSockets: Bool, sortedBy column: NetColumn,
                            ascending: Bool, now: Date = Date()) -> [NetRecord] {
        let covered = capture.coveredSocketIDs
        let words = text.lowercased().split(separator: " ").map(String.init)
        let list = capture.records.filter { r in
            if r.kind == .socket && (!showSockets || covered.contains(r.id)) { return false }
            guard !words.isEmpty else { return true }
            let hay = [r.url, r.method, r.statusText, r.typeLabel, r.app, r.host].joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        func key(_ a: NetRecord, _ b: NetRecord) -> Bool {
            switch column {
            case .start: return a.start < b.start
            case .method: return a.method < b.method
            case .host: return a.host.lowercased() < b.host.lowercased()
            case .path: return a.path < b.path
            case .status: return a.status != b.status ? a.status < b.status : a.statusText < b.statusText
            case .type: return a.typeLabel < b.typeLabel
            case .size: return a.size < b.size
            case .duration: return a.duration(now: now) < b.duration(now: now)
            }
        }
        let sorted = list.enumerated().sorted { x, y in
            if key(x.element, y.element) { return ascending }
            if key(y.element, x.element) { return !ascending }
            return x.offset < y.offset
        }
        return sorted.map(\.element)
    }

    /// The cell text of a column.
    public static func cell(_ r: NetRecord, _ column: NetColumn, now: Date = Date()) -> String {
        switch column {
        case .start: return time(r.start)
        case .method: return r.kind == .socket ? "—" : r.method
        case .host: return r.host
        case .path: return r.kind == .socket ? "socket" + (r.localPort.map { " (local port \($0))" } ?? "") : r.path
        case .status: return r.mock != nil && r.state == .complete ? "\(r.status) ◆" : r.statusText
        case .type: return r.typeLabel
        case .size: return r.state == .pending && r.size == 0 ? "" : bytes(r.size)
        case .duration: return milliseconds(r.duration(now: now) * 1000)
        }
    }

    static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    public static func time(_ d: Date) -> String { timeFormat.string(from: d) }

    /// "512 B", "1.2 KB", "34 KB", "2.5 MB".
    public static func bytes(_ n: Int) -> String {
        if n < 1000 { return "\(n) B" }
        let units = ["KB", "MB", "GB"]
        var v = Double(n) / 1000
        var i = 0
        while v >= 1000 && i < units.count - 1 { v /= 1000; i += 1 }
        return (v < 10 ? String(format: "%.1f", v) : String(Int(v.rounded()))) + " " + units[i]
    }

    /// "12 ms", "1.24 s".
    public static func milliseconds(_ ms: Double) -> String {
        ms < 1000 ? "\(Int(ms.rounded())) ms" : String(format: "%.2f s", ms / 1000)
    }

    /// Headers sorted by name, "Name: value".
    public static func headerLines(_ h: [String: String]) -> [(String, String)] {
        h.sorted { $0.key.lowercased() < $1.key.lowercased() }.map { ($0.key, $0.value) }
    }

    /// A body as text for the detail: JSON pretty-printed, text as is, else a
    /// summary ("Binary data, 12 KB"). Nil: no body.
    public static func bodyText(_ data: Data?, size: Int, truncated: Bool, contentType: String) -> String? {
        guard let data, size > 0 || !data.isEmpty else { return nil }
        let note = truncated ? "\n\n(Showing the first \(bytes(data.count)) of \(bytes(size)).)" : ""
        if contentType.hasSuffix("json") || data.first == UInt8(ascii: "{") || data.first == UInt8(ascii: "["),
           let o = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let pretty = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: pretty, as: UTF8.self) + note
        }
        if !contentType.hasPrefix("image/"), let s = String(data: data, encoding: .utf8) { return s + note }
        return "Binary data, \(bytes(size))" + (contentType.isEmpty ? "" : " (\(contentType))") + note
    }

    /// The Timing tab's rows: phase title, milliseconds, and the bar's start
    /// and length as fractions of the total.
    public static func timingRows(_ r: NetRecord) -> [(title: String, ms: Double, start: Double, length: Double)] {
        guard let t = r.timing else { return [] }
        let total = max(t.total, t.phases.reduce(0) { $0 + $1.ms }, 0.001)
        var at = 0.0
        return t.phases.map { p in
            defer { at += p.ms }
            return (p.title, p.ms, min(1, at / total), min(1, p.ms / total))
        }
    }

    /// The summary line under the table: "12 requests, 3 mocked, 48 KB".
    public static func summary(_ rows: [NetRecord]) -> String {
        let mocked = rows.filter { $0.mock != nil }.count
        let size = rows.reduce(0) { $0 + $1.size }
        let n = rows.count
        return "\(n) request\(n == 1 ? "" : "s")" + (mocked > 0 ? ", \(mocked) mocked" : "") + ", " + bytes(size)
    }
}

// MARK: - HAR

/// HTTP Archive 1.2 (the public HAR format) of a capture's requests.
public enum NetHAR {
    /// The reason phrase of common statuses (RFC 9110 §15); "" for others.
    public static func reason(_ status: Int) -> String {
        let phrases: [Int: String] = [
            100: "Continue", 101: "Switching Protocols", 200: "OK", 201: "Created", 202: "Accepted", 204: "No Content",
            206: "Partial Content", 301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified",
            307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
            404: "Not Found", 405: "Method Not Allowed", 408: "Request Timeout", 409: "Conflict", 410: "Gone",
            413: "Content Too Large", 415: "Unsupported Media Type", 422: "Unprocessable Content", 429: "Too Many Requests",
            500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout",
        ]
        return phrases[status] ?? ""
    }

    public static func export(_ records: [NetRecord], creator: String = "XIDE", version: String = "1.0") -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func pairs(_ h: [String: String]) -> [[String: Any]] {
            NetPresentation.headerLines(h).map { ["name": $0.0, "value": $0.1] }
        }
        let entries: [[String: Any]] = records.filter { $0.kind == .http }.map { r in
            let query: [[String: Any]] = (r.components?.queryItems ?? []).map { ["name": $0.name, "value": $0.value ?? ""] }
            var request: [String: Any] = ["method": r.method, "url": r.url, "httpVersion": r.timing?.protocol ?? "HTTP/1.1",
                                          "cookies": [] as [Any], "headers": pairs(r.requestHeaders), "queryString": query,
                                          "headersSize": -1, "bodySize": r.requestBodySize]
            if let b = r.requestBody {
                let type = r.header("Content-Type", in: r.requestHeaders) ?? "application/octet-stream"
                request["postData"] = ["mimeType": type, "text": String(data: b, encoding: .utf8) ?? b.base64EncodedString()]
            }
            var content: [String: Any] = ["size": r.responseBodySize, "mimeType": r.mimeType ?? r.contentType]
            if let b = r.responseBody {
                if let s = String(data: b, encoding: .utf8), !r.isImage { content["text"] = s } else {
                    content["text"] = b.base64EncodedString()
                    content["encoding"] = "base64"
                }
            }
            let t = r.timing ?? NetTiming()
            let timings: [String: Any] = ["blocked": t.blocked, "dns": t.dns, "connect": t.connect, "ssl": t.ssl,
                                          "send": max(0, t.send), "wait": max(0, t.wait), "receive": max(0, t.receive)]
            var entry: [String: Any] = [
                "startedDateTime": iso.string(from: r.start), "time": r.duration() * 1000, "request": request,
                "response": ["status": r.status, "statusText": reason(r.status),
                             "httpVersion": t.protocol ?? "HTTP/1.1", "cookies": [] as [Any], "headers": pairs(r.responseHeaders),
                             "content": content, "redirectURL": r.header("Location", in: r.responseHeaders) ?? "",
                             "headersSize": -1, "bodySize": t.received ?? r.responseBodySize] as [String: Any],
                "cache": [:] as [String: Any], "timings": timings, "_app": r.app,
            ]
            if let remote = t.remote { entry["serverIPAddress"] = remote.split(separator: ":").dropLast().joined(separator: ":").trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
            if let m = r.mock { entry["comment"] = "Mocked by rule \(m)" }
            if let e = r.error { entry["_error"] = "\(e.domain) \(e.code): \(e.message)" }
            return entry
        }
        let har: [String: Any] = ["log": ["version": "1.2", "creator": ["name": creator, "version": version], "pages": [] as [Any], "entries": entries]]
        return (try? JSONSerialization.data(withJSONObject: har, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}

// MARK: - JSON for ycrun and MCP

extension NetRecord {
    /// The record as JSON (`ycrun net list -j`, `show`, MCP). Bodies only when `bodies`.
    public func json(bodies: Bool = false) -> [String: Any] {
        var o: [String: Any] = ["id": id, "kind": kind.rawValue, "app": app, "pid": pid, "start": start.timeIntervalSince1970,
                                "state": state.rawValue, "method": method, "url": url, "status": status,
                                "duration": (duration() * 1000).rounded(), "size": size, "type": typeLabel]
        if let end { o["end"] = end.timeIntervalSince1970 }
        if let mock { o["mock"] = mock }
        if let error { o["error"] = ["domain": error.domain, "code": error.code, "message": error.message] }
        if kind == .socket {
            o["remote"] = remote ?? ""
            o["localPort"] = localPort ?? 0
            o["sent"] = bytesSent
            o["received"] = bytesReceived
        }
        guard bodies else { return o }
        o["requestHeaders"] = requestHeaders
        o["responseHeaders"] = responseHeaders
        if let mimeType { o["mimeType"] = mimeType }
        if let b = requestBody { o["requestBody"] = String(data: b, encoding: .utf8) ?? b.base64EncodedString() }
        if let b = responseBody { o["responseBody"] = isImage ? b.base64EncodedString() : String(data: b, encoding: .utf8) ?? b.base64EncodedString() }
        o["requestBodySize"] = requestBodySize
        o["responseBodySize"] = responseBodySize
        if let t = timing {
            var tm: [String: Any] = ["total": t.total]
            for p in t.phases { tm[p.name] = p.ms }
            if let p = t.protocol { tm["protocol"] = p }
            if let r = t.remote { tm["remote"] = r }
            o["timing"] = tm
        }
        return o
    }
}
