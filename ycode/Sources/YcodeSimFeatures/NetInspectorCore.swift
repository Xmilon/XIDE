// The Network inspector window's state and actions, shared by the macOS
// window (YcodeUI/NetInspector) and the Linux one (ycode-ide,
// ShellNetInspectorModel) so both show and do the same
// (docs/beta7/b7-netinspect.md §UI). Layout values and texts are here too.
// Original Ycode code: Xcode has no network inspector, so every value is a
// Ycode decision following the HIG (OS 26 Liquid Glass).

import Foundation

/// Sizes in points, the same on both IDEs.
public enum NetInspectorLayout {
    public static let windowWidth = 1120.0
    public static let windowHeight = 740.0
    public static let minWidth = 760.0
    public static let minHeight = 480.0
    /// The toolbar's height (glass bar) and its controls.
    public static let toolbarHeight = 52.0
    public static let filterWidth = 220.0
    public static let appMenuWidth = 220.0
    /// The request table's rows and header.
    public static let rowHeight = 22.0
    public static let headerHeight = 24.0
    /// The table's share of the height above the detail (a divider moves it).
    public static let tableFraction = 0.5
    /// The detail's tab bar and the key column of header lists.
    public static let tabBarHeight = 30.0
    public static let keyColumnWidth = 200.0
    /// The status bar under everything.
    public static let statusBarHeight = 24.0
    /// The Mocks pane: the rule list's width, the editor's label column.
    public static let ruleListWidth = 380.0
    public static let editorLabelWidth = 110.0
    /// The Timing tab: the title column, the bar's height.
    public static let timingTitleWidth = 130.0
    public static let timingBarHeight = 10.0
    /// The largest image preview side.
    public static let imagePreviewMax = 320.0
    /// How often the window reads the capture while it is open (seconds).
    public static let refreshInterval = 1.0
}

/// Texts, the same on both IDEs.
public enum NetInspectorTexts {
    public static let windowTitle = "Network"
    public static func title(device: String) -> String { "Network — \(device)" }
    public static let requests = "Requests"
    public static let mocks = "Mocks"
    public static let filterPlaceholder = "Filter"
    public static let allApps = "All Apps"
    public static let showSockets = "Other Traffic"
    public static let showSocketsHelp = "Show connections made outside URLSession (sockets, with their bytes and times)"
    public static let pause = "Pause Capture"
    public static let resume = "Resume Capture"
    public static let clear = "Clear"
    /// The toolbar's symbols (both IDEs; the Linux toolkit draws these).
    public static let pauseSymbol = "pause"
    public static let resumeSymbol = "play"
    public static let clearSymbol = "trash"
    public static let exportSymbol = "square.and.arrow.up"
    public static let filterSymbol = "magnifyingglass"
    public static let exportHAR = "Export HAR…"
    public static let capturing = "Capturing"
    public static let paused = "Paused"
    public static let mockThis = "Mock This Request…"
    public static let copyURL = "Copy URL"
    public static let copyCurl = "Copy as cURL"
    public static let tabs = ["Headers", "Request", "Response", "Timing"]
    public static let noSelection = "No Selection"
    public static let noSelectionDetail = "Select a request to see its headers, bodies and timing."
    public static let noRequests = "No Requests"
    public static let noRequestsDetail = "Requests made with URLSession by apps running on this XIDE simulator appear here."
    public static let noBody = "No Body"
    public static let noTiming = "No timing for this request."
    public static let general = "General"
    public static let requestHeaders = "Request Headers"
    public static let responseHeaders = "Response Headers"
    public static let noRules = "No Mock Rules"
    public static let noRulesDetail = "Add a rule to answer matching requests in the app with a status, headers, a body, a delay, or an error."
    public static let addRule = "Add Rule"
    public static let removeRule = "Remove Rule"
    public static let applyRule = "Apply"
    public static let revertRule = "Revert"
    public static let enabled = "Enabled"
    public static let app = "App"
    public static let appPlaceholder = "Every app"
    public static let method = "Method"
    public static let methods = ["*", "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
    public static func methodTitle(_ m: String) -> String { m == "*" ? "Any" : m }
    public static let urlPattern = "URL"
    public static let urlPatternPlaceholder = "https://api.example.com/items/*"
    public static let urlPatternHelp = "* matches any characters (slashes too), ? one character."
    public static let response = "Response"
    public static let respondKinds = ["Respond", "Fail"]
    public static let status = "Status"
    public static let headers = "Headers"
    public static let headersPlaceholder = "Name: value, one per line"
    public static let body = "Body"
    public static let delay = "Delay"
    public static let delayUnit = "ms"
    public static let error = "Error"
    public static let notYcode = "The Network inspector works with apps running on XIDE's simulator."
    public static let unreachable = "Cannot read the device's capture"
}

/// The window's state and actions, on the main actor; the store's work
/// (ssh or the link may take a while) runs off it.
@MainActor
public final class NetInspectorCore {
    public enum Pane: String, Sendable { case requests, mocks }
    public enum DetailTab: Int, CaseIterable, Sendable { case headers, request, response, timing }

    public let store: NetDeviceStore
    public let deviceName: String
    public private(set) var capture = NetCapture()
    public private(set) var mocks = NetMockSet()
    public private(set) var paused = false
    public private(set) var error: String?

    public var pane: Pane = .requests
    public var tab: DetailTab = .headers
    public var filter = ""
    /// A bundle identifier, or nil for all apps.
    public var app: String?
    public var showSockets = false
    public var sortColumn: NetColumn = .start
    public var ascending = true
    public var selectedID: String?
    public var selectedRuleID: String?
    /// The rule being edited (the Mocks pane's form); nil when no rule is selected.
    public var draft: NetRuleDraft?
    /// Called after every change the window shows.
    public var changed: () -> Void = {}

    public init(store: NetDeviceStore, deviceName: String) {
        self.store = store
        self.deviceName = deviceName
    }

    // MARK: Reading

    /// Reads what is new in the capture, the mocks and the pause (blocking).
    public nonisolated static func fetch(_ store: NetDeviceStore, offset: Int) -> NetFetch {
        do {
            var data = try store.readCapture(from: offset)
            var reset = false
            // The file was emptied (Clear here, or `ycrun net clear`): start over.
            if data.isEmpty, offset > 0, try store.readCapture(from: 0).isEmpty { reset = true; data = Data() }
            return NetFetch(data: data, reset: reset, mocks: try store.mocks(), paused: try store.isPaused(), error: nil)
        } catch {
            return NetFetch(data: Data(), reset: false, mocks: nil, paused: nil, error: "\(error)")
        }
    }

    public func apply(_ f: NetFetch) {
        if f.reset { capture.reset() }
        if !f.data.isEmpty { capture.ingest(f.data) }
        if let m = f.mocks, m != mocks {
            mocks = m
            if let id = selectedRuleID, !m.rules.contains(where: { $0.id == id }), draft?.isNew != true { selectedRuleID = nil; draft = nil }
        }
        if let p = f.paused { paused = p }
        error = f.error
        changed()
    }

    /// Reads (off the main actor) and applies what is new.
    public func refresh() async {
        let store = self.store, offset = capture.offset
        let f = await Task.detached { NetInspectorCore.fetch(store, offset: offset) }.value
        apply(f)
    }

    /// Runs store work off the main actor.
    func work<T: Sendable>(_ body: @escaping @Sendable (NetDeviceStore) throws -> T) async throws -> T {
        let store = self.store
        return try await Task.detached { try body(store) }.value
    }

    // MARK: The table

    public var apps: [String] { Array(Set(capture.records.map(\.app).filter { !$0.isEmpty })).sorted() }

    public var rows: [NetRecord] {
        let all = NetPresentation.rows(capture, filter: filter, showSockets: showSockets, sortedBy: sortColumn, ascending: ascending)
        return app.map { a in all.filter { $0.app == a } } ?? all
    }

    public var selected: NetRecord? { selectedID.flatMap { id in capture.records.first { $0.id == id } } }

    /// A click on a column's header: sort by it, or flip the order.
    public func sort(by column: NetColumn) {
        if sortColumn == column { ascending.toggle() } else { sortColumn = column; ascending = true }
        changed()
    }

    public func select(_ id: String?) {
        selectedID = id
        changed()
    }

    /// Shows the Requests or Mocks pane, or a detail tab.
    public func show(_ p: Pane) { pane = p; changed() }
    public func show(_ t: DetailTab) { tab = t; changed() }

    public var statusText: String {
        NetPresentation.summary(rows) + " · " + (paused ? NetInspectorTexts.paused : NetInspectorTexts.capturing)
    }

    // MARK: The detail

    /// The Headers tab: (section title, [(name, value)]).
    public func headerSections(_ r: NetRecord) -> [(String, [(String, String)])] {
        var general: [(String, String)] = [("URL", r.url), ("Method", r.method), ("Status", r.statusText), ("App", r.app + (r.pid > 0 ? " (\(r.pid))" : ""))]
        if let t = r.timing {
            if let p = t.protocol { general.append(("Protocol", p)) }
            if let a = t.remote { general.append(("Remote Address", a)) }
            if let reused = t.reused { general.append(("Connection", reused ? "Reused" : "New")) }
        }
        if r.kind == .socket {
            general = [("Remote Address", r.remote ?? ""), ("Local Port", r.localPort.map(String.init) ?? ""), ("App", r.app),
                       ("Sent", NetPresentation.bytes(r.bytesSent)), ("Received", NetPresentation.bytes(r.bytesReceived)),
                       ("Duration", NetPresentation.milliseconds(r.duration() * 1000)), ("State", r.state == .pending ? "Open" : "Closed")]
            return [(NetInspectorTexts.general, general)]
        }
        if let m = r.mock { general.append(("Mock Rule", mocks.rules.first { $0.id == m }?.summary ?? m)) }
        if let e = r.error { general.append(("Error", "\(e.message) (\(e.domain) \(e.code))")) }
        return [(NetInspectorTexts.general, general), (NetInspectorTexts.requestHeaders, NetPresentation.headerLines(r.requestHeaders)),
                (NetInspectorTexts.responseHeaders, NetPresentation.headerLines(r.responseHeaders))]
    }

    public func requestBodyText(_ r: NetRecord) -> String? {
        NetPresentation.bodyText(r.requestBody, size: r.requestBodySize, truncated: r.requestBodyTruncated,
                                 contentType: r.header("Content-Type", in: r.requestHeaders) ?? "")
    }

    public func responseBodyText(_ r: NetRecord) -> String? {
        NetPresentation.bodyText(r.responseBody, size: r.responseBodySize, truncated: r.responseBodyTruncated, contentType: r.contentType)
    }

    /// The response's image bytes, when it is an image the window can show.
    public func responseImage(_ r: NetRecord) -> Data? {
        r.isImage && !r.responseBodyTruncated ? r.responseBody : nil
    }

    /// "curl -X POST -H 'Name: value' --data-binary '…' 'https://…'".
    public static func curl(_ r: NetRecord) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var parts = ["curl"]
        if r.method != "GET" { parts += ["-X", r.method] }
        for (k, v) in NetPresentation.headerLines(r.requestHeaders) { parts += ["-H", q("\(k): \(v)")] }
        if let b = r.requestBody, let s = String(data: b, encoding: .utf8), !s.isEmpty { parts += ["--data-binary", q(s)] }
        parts.append(q(r.url))
        return parts.joined(separator: " ")
    }

    // MARK: Actions

    public func setPaused(_ on: Bool) async throws {
        try await work { try $0.setPaused(on) }
        paused = on
        changed()
    }

    public func clear() async throws {
        try await work { try $0.clearCapture() }
        capture.reset()
        selectedID = nil
        changed()
    }

    public func har() -> Data { NetHAR.export(rows) }

    // MARK: Mocks

    public func selectRule(_ id: String?) {
        selectedRuleID = id
        draft = id.flatMap { i in mocks.rules.first { $0.id == i } }.map { NetRuleDraft($0) }
        changed()
    }

    /// A new rule (from the selected request, or empty), selected for editing; not saved until Apply.
    public func newRule(from record: NetRecord? = nil) {
        let rule = record.map(NetMockRule.from) ?? NetMockRule(url: "")
        pane = .mocks
        selectedRuleID = rule.id
        draft = NetRuleDraft(rule)
        draft?.isNew = true
        changed()
    }

    /// Saves the draft. Returns a message for the form when a value is wrong, else nil.
    public func applyDraft() async throws -> String? {
        guard let d = draft else { return nil }
        if let problem = d.problem { return problem }
        let rule = d.built
        let set = try await work { store -> NetMockSet in
            var set = try store.mocks()
            if let i = set.rules.firstIndex(where: { $0.id == rule.id }) { set.rules[i] = rule } else { set.rules.append(rule) }
            try store.saveMocks(set)
            return set
        }
        mocks = set
        if selectedRuleID == rule.id { draft = NetRuleDraft(rule) }
        changed()
        return nil
    }

    public func removeRule(_ id: String) async throws {
        let set = try await work { store -> NetMockSet in
            var set = try store.mocks()
            set.rules.removeAll { $0.id == id }
            try store.saveMocks(set)
            return set
        }
        mocks = set
        if selectedRuleID == id { selectedRuleID = nil; draft = nil }
        changed()
    }

    public func setRule(_ id: String, enabled: Bool) async throws {
        let set = try await work { store -> NetMockSet in
            var set = try store.mocks()
            if let i = set.rules.firstIndex(where: { $0.id == id }) { set.rules[i].enabled = enabled }
            try store.saveMocks(set)
            return set
        }
        mocks = set
        if draft?.rule.id == id { draft?.rule.enabled = enabled }
        changed()
    }
}

/// What one read found.
public struct NetFetch: Sendable {
    public var data: Data
    public var reset: Bool
    public var mocks: NetMockSet?
    public var paused: Bool?
    public var error: String?
}

/// The Mocks pane's form: a rule with its text fields.
public struct NetRuleDraft: Equatable, Sendable {
    public var rule: NetMockRule
    public var isNew = false
    public var fails: Bool
    public var statusText: String
    public var delayText: String
    public var headersText: String
    public var bodyText: String
    /// The body comes from a file stored with the rule (shown, not edited).
    public var bodyIsFile: Bool

    public init(_ rule: NetMockRule) {
        self.rule = rule
        fails = rule.fail != nil
        statusText = String(rule.status ?? 200)
        delayText = rule.delay.map(String.init) ?? ""
        headersText = NetPresentation.headerLines(rule.headers ?? [:]).map { "\($0.0): \($0.1)" }.joined(separator: "\n")
        bodyText = rule.body ?? ""
        bodyIsFile = rule.bodyFile != nil && rule.body == nil
    }

    /// What is wrong with the form, or nil; when nil, `rule` holds the form's values.
    public var problem: String? {
        if rule.url.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter a URL pattern." }
        if !fails, Int(statusText.trimmingCharacters(in: .whitespaces)).map({ (100...599).contains($0) }) != true {
            return "The status is a number from 100 to 599."
        }
        if !delayText.trimmingCharacters(in: .whitespaces).isEmpty, Int(delayText.trimmingCharacters(in: .whitespaces)).map({ $0 >= 0 }) != true {
            return "The delay is a number of milliseconds."
        }
        for line in headersText.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if !line.contains(":") { return "Each header line is “Name: value”." }
        }
        return nil
    }

    /// The rule with the form's values (call when `problem` is nil).
    public var built: NetMockRule {
        var r = rule
        r.url = r.url.trimmingCharacters(in: .whitespaces)
        r.app = (r.app ?? "").trimmingCharacters(in: .whitespaces).isEmpty ? nil : r.app?.trimmingCharacters(in: .whitespaces)
        if fails {
            r.fail = r.fail ?? NetMockRule.errorNames[0].name
            r.status = nil
        } else {
            r.fail = nil
            r.status = Int(statusText.trimmingCharacters(in: .whitespaces)) ?? 200
        }
        let d = delayText.trimmingCharacters(in: .whitespaces)
        r.delay = d.isEmpty ? nil : Int(d)
        var h: [String: String] = [:]
        for line in headersText.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            h[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        r.headers = h.isEmpty ? nil : h
        if !bodyIsFile { r.body = bodyText.isEmpty ? nil : bodyText; r.bodyFile = nil }
        return r
    }
}
