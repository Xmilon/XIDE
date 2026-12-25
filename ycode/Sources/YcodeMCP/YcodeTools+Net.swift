// The Network inspector's MCP tools (docs/beta7/b7-netinspect.md): an agent
// reads the requests an app made on a Ycode simulator and sets mock rules,
// as `ycrun net` does. The device's files are read and written over the
// simulator host's shell (YcodeSimControl's ShellNetAccess).

import Foundation
import YcodeAssistant
import YcodeIDECore
import YcodeSimControl
import YcodeSimFeatures

extension YcodeMCPHost {
    var netTools: [MCPTool] {
        let simulatorArg = Schema.string("The XIDE Simulator destination's name or id (default: the first; see simulator_list).")
        let write = MCPToolAnnotations(readOnly: false)
        return [
            tool("network_requests", "Network requests",
                 "The HTTP(S) requests apps made on an XIDE Simulator device (URLSession, recorded in the app, HTTPS readable): id, method, URL, status, duration, size, mock rule. Use network_request for headers, bodies and timing.",
                 input: Schema.object(["simulator": simulatorArg, "filter": Schema.string("Only requests whose URL, method, status or type contain these words."),
                                       "app": Schema.string("Only this app's requests (bundle identifier)."),
                                       "sockets": Schema.boolean("Also connections made outside URLSession (connection-level metadata)."),
                                       "since": Schema.string("Only requests recorded after this request id."),
                                       "limit": Schema.integer("At most this many, the latest (default 200).", minimum: 1)]),
                 output: Schema.output(["requests": Schema.anyArray])) { h, call in
                try h.networkRequests(call)
            },
            tool("network_request", "Network request",
                 "One recorded request: headers, request and response bodies (JSON as text, images as base64), timing phases and the error or mock rule.",
                 input: Schema.object(["simulator": simulatorArg, "id": Schema.string("The request's id (network_requests).")], required: ["id"]),
                 output: Schema.output(["request": Schema.anyObject])) { h, call in
                try h.networkRequest(call)
            },
            tool("network_capture", "Network capture",
                 "The device's capture: status, pause, resume, clear (empties the list), on or off (applies from the app's next launch).",
                 input: Schema.object(["simulator": simulatorArg,
                                       "action": Schema.string("What to do (default status).", oneOf: ["status", "pause", "resume", "clear", "on", "off"])]),
                 output: Schema.output(["capture": Schema.bool, "paused": Schema.bool, "requests": Schema.int, "mocks": Schema.int]), annotations: write) { h, call in
                try h.networkCapture(call)
            },
            tool("network_mock_add", "Add network mock",
                 "Adds a mock rule: requests whose method and URL match are answered in the app with this status, headers and body (after the delay), or fail with an error; nothing goes to the network. Applies at once.",
                 input: Schema.object(["simulator": simulatorArg,
                                       "url": Schema.string("A URL pattern: * matches any characters, ? one (https://api.example.com/items/*)."),
                                       "method": Schema.string("An HTTP method, or * (default)."), "app": Schema.string("Only this app (bundle identifier)."),
                                       "status": Schema.integer("The response's status (default 200).", minimum: 100),
                                       "headers": ["type": "object", "description": "The response headers, as header name to value."], "body": Schema.string("The response body (text, e.g. JSON)."),
                                       "delayMs": Schema.integer("Milliseconds before the answer.", minimum: 0),
                                       "fail": Schema.string("An error instead of a response.", oneOf: NetMockRule.errorNames.map(\.name))],
                                      required: ["url"]),
                 output: Schema.output(["rule": Schema.anyObject]), annotations: write) { h, call in
                try h.networkMockAdd(call)
            },
            tool("network_mocks", "Network mocks", "The device's mock rules, in the order they are tried.",
                 input: Schema.object(["simulator": simulatorArg]), output: Schema.output(["rules": Schema.anyArray])) { h, call in
                let s = try h.netStore(call)
                return try Self.netResult(["rules": try s.mocks().rules.map(Self.netRuleJSON)], summary: try s.mocks().rules.map(\.summary).joined(separator: "\n"))
            },
            tool("network_mock_remove", "Remove network mock", "Removes one mock rule (id), or every rule (all: true).",
                 input: Schema.object(["simulator": simulatorArg, "id": Schema.string("The rule's id (network_mocks)."), "all": Schema.boolean("Remove every rule.")]),
                 output: Schema.output(["rules": Schema.anyArray]), annotations: write) { h, call in
                let s = try h.netStore(call)
                var set = try s.mocks()
                if call.bool("all") == true { set.rules = [] } else {
                    guard let id = call.string("id"), set.rules.contains(where: { $0.id == id }) else { throw MCPToolError("no mock rule with that id; see network_mocks") }
                    set.rules.removeAll { $0.id == id }
                }
                try s.saveMocks(set)
                return try Self.netResult(["rules": set.rules.map(Self.netRuleJSON)], summary: "\(set.rules.count) rule(s) left")
            },
            tool("network_har", "Network HAR", "The recorded requests as an HTTP Archive (HAR 1.2) document.",
                 input: Schema.object(["simulator": simulatorArg]), output: nil) { h, call in
                .text(String(decoding: NetHAR.export(try h.netStore(call).capture().records), as: UTF8.self))
            },
        ]
    }

    /// The device's Network inspector files on the simulator host.
    func netStore(_ call: MCPToolCall) throws -> NetDeviceStore {
        let r = try remote(named: call.string("simulator"))
        let dest = r.settings.destination
        let location: SimShell.Location = dest.isEmpty || dest == "localhost" ? .local : .ssh(destination: dest)
        return NetDeviceStore(access: ShellNetAccess(shell: SimShell(location: location, ssh: r.settings.ssh), devicePath: r.remoteDevicePath))
    }

    static func netJSON(_ o: Any) throws -> AnyJSON {
        try AnyJSON.parse(JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]))
    }

    static func netResult(_ o: [String: Any], summary: String) throws -> MCPToolResult {
        .structured(try netJSON(o), summary: summary.isEmpty ? nil : summary)
    }

    static func netRuleJSON(_ r: NetMockRule) -> Any {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? JSONSerialization.jsonObject(with: e.encode(r))) ?? [:]
    }

    func networkRequests(_ call: MCPToolCall) throws -> MCPToolResult {
        let limit = call.int("limit") ?? 200
        guard limit >= 1 else { throw MCPToolError("limit must be at least 1") }
        let capture = try netStore(call).capture()
        var rows = NetPresentation.rows(capture, filter: call.string("filter") ?? "", showSockets: call.bool("sockets") == true, sortedBy: .start, ascending: true)
        if let app = call.string("app") { rows = rows.filter { $0.app == app } }
        if let since = call.string("since"), let i = rows.firstIndex(where: { $0.id == since }) { rows = Array(rows[(i + 1)...]) }
        rows = Array(rows.suffix(limit))
        let summary = rows.map { "\($0.id)  \($0.method) \($0.url) → \($0.statusText)" }.joined(separator: "\n")
        return try Self.netResult(["requests": rows.map { $0.json() }], summary: rows.isEmpty ? "No requests recorded." : summary)
    }

    func networkRequest(_ call: MCPToolCall) throws -> MCPToolResult {
        guard let id = call.string("id") else { throw MCPToolError("id is required") }
        guard let r = try netStore(call).capture().records.first(where: { $0.id == id }) else { throw MCPToolError("no request \(id); see network_requests") }
        return try Self.netResult(["request": r.json(bodies: true)], summary: "\(r.method) \(r.url) → \(r.statusText)")
    }

    func networkCapture(_ call: MCPToolCall) throws -> MCPToolResult {
        let s = try netStore(call)
        var settings = try s.settings()
        switch call.string("action") ?? "status" {
        case "pause": try s.setPaused(true)
        case "resume": try s.setPaused(false)
        case "clear": try s.clearCapture()
        case "on", "off":
            settings.capture = call.string("action") == "on"
            try s.saveSettings(settings)
        default: break
        }
        let paused = try s.isPaused(), n = try s.capture().records.count, m = try s.mocks().rules.count
        return try Self.netResult(["capture": settings.capture, "paused": paused, "requests": n, "mocks": m],
                                  summary: "capture \(settings.capture ? "on" : "off")\(paused ? ", paused" : ""); \(n) records, \(m) mock rule(s)")
    }

    func networkMockAdd(_ call: MCPToolCall) throws -> MCPToolResult {
        guard let url = call.string("url") else { throw MCPToolError("url is required") }
        var rule = NetMockRule(app: call.string("app"), method: (call.string("method") ?? "*").uppercased(), url: url, status: call.int("status") ?? 200,
                               body: call.string("body"), delay: call.int("delayMs"), fail: call.string("fail"))
        if rule.fail != nil { rule.status = nil }
        if let h = call.arguments["headers"]?.object {
            rule.headers = h.reduce(into: [String: String]()) { $0[$1.key] = $1.value.string ?? $1.value.text }
        }
        let s = try netStore(call)
        var set = try s.mocks()
        set.rules.append(rule)
        try s.saveMocks(set)
        return try Self.netResult(["rule": Self.netRuleJSON(rule)], summary: "\(rule.id)  \(rule.summary)")
    }
}
