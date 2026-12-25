// The simulator tools for coding agents (docs/beta7/b7-simagent.md §5): one
// table that `ycrun mcp` (SimAgentMCPServer.swift) serves as it is and
// `ycode mcp` adapts into its own tools (YcodeMCP/YcodeTools+SimAgent.swift).
// Schemas and arguments are plain JSON, so the table needs no MCP library.

import Foundation
import YcodeSimFeatures

/// What a tool answers: text for the model, the structured result, a picture.
public struct SimAgentToolOutput: Sendable {
    public var text: String
    /// JSON object (the AXActionResult or the command's answer).
    public var structured: Data?
    public var png: Data?
    public var isError: Bool

    public init(text: String, structured: Data? = nil, png: Data? = nil, isError: Bool = false) {
        self.text = text
        self.structured = structured
        self.png = png
        self.isError = isError
    }
}

public struct SimAgentTool: Sendable {
    public var name: String
    public var title: String
    public var description: String
    /// JSON Schema of the arguments (a JSON object).
    public var inputSchema: Data
    public var readOnly: Bool
    public var destructive: Bool
    public var run: @Sendable (_ arguments: [String: Any], _ client: SimAgentClient) throws -> SimAgentToolOutput
}

public enum SimAgentTools {
    public static let instructions = """
    XIDE simulator tools: the screen of the app on an XIDE simulator device as text, and a tester's hands. \
    Start with ui_snapshot (or device_launch_app, which opens an app with XIDE's UI agent and returns its screen). \
    Each element has a reference like @e12 that stays while the element does; actions take a reference, a label, \
    a query (identifier, role, contains, match) or x/y points, and return what they did and the next screen. \
    Use ui_wait for things that take time and ui_expect to check. Text an app draws as pixels without an \
    accessibility element is not in the snapshot; device_screenshot shows the pixels.
    """

    // MARK: Schema helpers

    typealias Props = [String: Any]
    static func str(_ d: String, _ values: [String]? = nil) -> Any {
        var o: Props = ["type": "string", "description": d]
        if let values { o["enum"] = values }
        return o
    }
    static func num(_ d: String) -> Any { ["type": "number", "description": d] }
    static func int(_ d: String) -> Any { ["type": "integer", "description": d] }
    static func bool(_ d: String) -> Any { ["type": "boolean", "description": d] }
    static var deviceProp: Props { ["device": str("The device: a UDID or a name; default the first booted one.")] }

    static var targetProps: Props { [
        "target": str("@e12 (a reference from the last snapshot), or a label (exact, case ignored)."),
        "x": num("x in points (with y: a point instead of an element)."),
        "y": num("y in points."),
        "identifier": str("The accessibility identifier."),
        "role": str("The role (button, cell, textField, searchField, switch, …)."),
        "contains": str("Text the label contains (case ignored)."),
        "match": str("A regular expression over label, value and placeholder."),
        "index": int("The n-th match (0 first) when several match."),
    ] }

    static func schema(_ props: Props, required: [String] = [], target: Bool = false) -> Data {
        var all = deviceProp.merging(props) { a, _ in a }
        if target { all.merge(targetProps) { a, _ in a } }
        let o: Props = ["type": "object", "properties": all, "required": required, "additionalProperties": false]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    // MARK: Arguments

    static func string(_ a: [String: Any], _ k: String) -> String? { a[k] as? String }
    static func double(_ a: [String: Any], _ k: String) -> Double? { (a[k] as? NSNumber)?.doubleValue }
    static func integer(_ a: [String: Any], _ k: String) -> Int? { (a[k] as? NSNumber)?.intValue }
    static func flag(_ a: [String: Any], _ k: String) -> Bool { (a[k] as? NSNumber)?.boolValue ?? false }

    /// A query from the target arguments; nil when none is given.
    public static func query(_ a: [String: Any], prefix: String = "") -> AXQuery? {
        var q = AXQuery()
        if let t = string(a, prefix + "target") {
            if t.hasPrefix("@"), let r = AXRef(t) { q.ref = r } else { q.label = t }
        }
        q.identifier = string(a, prefix + "identifier")
        q.role = string(a, prefix + "role").map { AXRole($0) }
        q.labelContains = string(a, prefix + "contains")
        q.pattern = string(a, prefix + "match")
        q.index = integer(a, prefix + "index")
        return q.isEmpty ? nil : q
    }

    static func target(_ a: [String: Any], required: Bool = true) throws -> AXTarget? {
        if let x = double(a, "x"), let y = double(a, "y") { return .point(x: x, y: y) }
        if let q = query(a) { return .element(q) }
        if required { throw YcrunError.usage("name a target: target (@e12 or a label), identifier, role, contains, match, or x and y") }
        return nil
    }

    static func condition(_ a: [String: Any], _ q: AXQuery) throws -> AXCondition {
        let kind = string(a, "condition") ?? (string(a, "text") != nil ? "text" : "exists")
        guard let k = AXCondition.Kind(rawValue: kind) else { throw YcrunError.usage("unknown condition \(kind)") }
        return AXCondition(k, q, text: string(a, "text"), exact: flag(a, "exact"), count: integer(a, "count"))
    }

    // MARK: Output

    static func json(_ o: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    /// An action's result: the message, then the screen as text; the JSON as structured content.
    public static func output(_ r: AXActionResult) -> SimAgentToolOutput {
        var text = "\(r.message) · \(Int(r.milliseconds.rounded())) ms"
        if let s = r.snapshot { text += "\n" + AXText.render(s) }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try? e.encode(r)
        return SimAgentToolOutput(text: text, structured: data, isError: !r.ok)
    }

    static func act(_ c: SimAgentClient, _ action: AXAction) throws -> SimAgentToolOutput { output(try c.act(action)) }

    static func object(_ d: [String: Any], _ text: String) -> SimAgentToolOutput {
        SimAgentToolOutput(text: text, structured: json(d))
    }

    // MARK: The table

    public static let all: [SimAgentTool] = uiTools + deviceTools

    static var conditionProps: Props { [
        "condition": str("What must hold (default: exists; text when text is given).",
                         AXCondition.Kind.allCases.map(\.rawValue)),
        "text": str("For text: a regular expression the element's value or label must match (or the exact text with exact)."),
        "exact": bool("text is the exact text, not a regular expression."),
        "count": int("For count: how many elements must match."),
    ] }

    static let uiTools: [SimAgentTool] = [
        SimAgentTool(name: "ui_snapshot", title: "Screen as text",
                     description: "The screen of the frontmost app as accessibility elements: role, label, value, identifier, frame (points), state, with references like @e12 for the other ui_ tools.",
                     inputSchema: schema(["all": bool("Include elements off screen.")]), readOnly: true, destructive: false) { a, c in
            let r = try c.act(.snapshot)
            var o = output(r)
            if flag(a, "all"), let s = r.snapshot {
                var opts = AXText.Options()
                opts.offScreen = true
                o.text = "\(r.message) · \(Int(r.milliseconds.rounded())) ms\n" + AXText.render(s, options: opts)
            }
            return o
        },
        SimAgentTool(name: "ui_find", title: "Find elements",
                     description: "The elements a query matches (on and off screen), one line each.",
                     inputSchema: schema([:], target: true), readOnly: true, destructive: false) { a, c in
            guard var q = query(a) else { throw YcrunError.usage("give target, identifier, role, contains or match") }
            q.onScreenOnly = false
            let r = try c.act(.snapshot)
            guard let s = r.snapshot else { throw YcrunError(r.message) }
            let found = q.all(in: s)
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return SimAgentToolOutput(text: found.isEmpty ? "no element matches \(q)" : found.map { AXText.line($0) }.joined(separator: "\n"),
                                      structured: try? e.encode(["elements": found]), isError: found.isEmpty)
        },
        SimAgentTool(name: "ui_tap", title: "Tap",
                     description: "Taps an element (at the centre of its visible part) or a point; returns the next screen.",
                     inputSchema: schema(["count": int("Taps (2: a double tap).")], target: true), readOnly: false, destructive: false) { a, c in
            try act(c, .tap(try target(a)!, count: max(1, integer(a, "count") ?? 1)))
        },
        SimAgentTool(name: "ui_long_press", title: "Long press",
                     description: "Touches and holds an element or a point; returns the next screen.",
                     inputSchema: schema(["seconds": num("How long (default 1).")], target: true), readOnly: false, destructive: false) { a, c in
            try act(c, .longPress(try target(a)!, seconds: double(a, "seconds") ?? 1))
        },
        SimAgentTool(name: "ui_type", title: "Type text",
                     description: "Types text on the keyboard into the focused field, or into the target (tapped first when not focused); returns the next screen.",
                     inputSchema: schema(["text": str("The text."), "replace": bool("Select all first, replacing the field's text."),
                                          "submit": bool("Press Return after.")], required: ["text"], target: true),
                     readOnly: false, destructive: false) { a, c in
            guard let text = string(a, "text") else { throw YcrunError.usage("text is required") }
            return try act(c, .type(text, into: try target(a, required: false), replace: flag(a, "replace"), submit: flag(a, "submit")))
        },
        SimAgentTool(name: "ui_swipe", title: "Swipe",
                     description: "A finger moves from one point to another (points); returns the next screen.",
                     inputSchema: schema(["fromX": num("Start x."), "fromY": num("Start y."), "toX": num("End x."), "toY": num("End y."),
                                          "seconds": num("How long (default 0.3).")], required: ["fromX", "fromY", "toX", "toY"]),
                     readOnly: false, destructive: false) { a, c in
            guard let x1 = double(a, "fromX"), let y1 = double(a, "fromY"), let x2 = double(a, "toX"), let y2 = double(a, "toY") else {
                throw YcrunError.usage("fromX, fromY, toX and toY are required")
            }
            return try act(c, .swipe(from: .point(x: x1, y: y1), to: .point(x: x2, y: y2), seconds: double(a, "seconds") ?? 0.3))
        },
        SimAgentTool(name: "ui_scroll", title: "Scroll",
                     description: "Scrolls the screen or the target (down shows what is below); returns the next screen.",
                     inputSchema: schema(["direction": str("Which way the content moves into view.", AXDirection.allCases.map(\.rawValue)),
                                          "pages": num("How far, in fractions of the area (default 0.6).")], required: ["direction"], target: true),
                     readOnly: false, destructive: false) { a, c in
            guard let d = string(a, "direction").flatMap(AXDirection.init(rawValue:)) else { throw YcrunError.usage("direction is up, down, left or right") }
            return try act(c, .scroll(d, in: try target(a, required: false), pages: double(a, "pages") ?? 0.6))
        },
        SimAgentTool(name: "ui_scroll_to", title: "Scroll to",
                     description: "Scrolls until the element is on screen; returns the next screen.",
                     inputSchema: schema(["direction": str("Which way to scroll (default down).", AXDirection.allCases.map(\.rawValue)),
                                          "maxSwipes": int("Give up after this many (default 10).")], target: true),
                     readOnly: false, destructive: false) { a, c in
            guard var q = query(a) else { throw YcrunError.usage("give target, identifier, role, contains or match") }
            q.onScreenOnly = false
            let d = string(a, "direction").flatMap(AXDirection.init(rawValue:)) ?? .down
            return try act(c, .scrollTo(q, direction: d, maxSwipes: integer(a, "maxSwipes") ?? 10))
        },
        SimAgentTool(name: "ui_press", title: "Press a button",
                     description: "Presses a hardware button (home, lock, volume, side, action); returns the next screen.",
                     inputSchema: schema(["button": str("The button.", AXButton.allCases.map(\.rawValue)),
                                          "seconds": num("How long (default 0.1).")], required: ["button"]),
                     readOnly: false, destructive: false) { a, c in
            guard let b = string(a, "button").flatMap(AXButton.init(rawValue:)) else { throw YcrunError.usage("unknown button") }
            return try act(c, .press(b, seconds: double(a, "seconds") ?? 0.1))
        },
        SimAgentTool(name: "ui_perform", title: "Accessibility action",
                     description: "Runs an element's accessibility action (activate, increment, decrement, custom:<name>); returns the next screen.",
                     inputSchema: schema(["action": str("The action, as the element's actions list names it.")], required: ["action"], target: true),
                     readOnly: false, destructive: false) { a, c in
            guard let name = string(a, "action"), let q = query(a) else { throw YcrunError.usage("action and a target are required") }
            return try act(c, .perform(name, on: q))
        },
        SimAgentTool(name: "ui_wait", title: "Wait for",
                     description: "Waits until a condition on the target holds (exists, gone, text, enabled, …) or the timeout passes; returns the screen.",
                     inputSchema: schema(conditionProps.merging(["timeout": num("Seconds (default 10).")]) { a, _ in a }, target: true),
                     readOnly: true, destructive: false) { a, c in
            guard let q = query(a) else { throw YcrunError.usage("give target, identifier, role, contains or match") }
            return try act(c, .wait(try condition(a, q), timeout: double(a, "timeout") ?? 10))
        },
        SimAgentTool(name: "ui_expect", title: "Check",
                     description: "Checks now that a condition on the target holds; an error result when it does not.",
                     inputSchema: schema(conditionProps, target: true), readOnly: true, destructive: false) { a, c in
            guard let q = query(a) else { throw YcrunError.usage("give target, identifier, role, contains or match") }
            return try act(c, .expect(try condition(a, q)))
        },
    ]

    static let deviceTools: [SimAgentTool] = [
        SimAgentTool(name: "device_launch_app", title: "Launch app",
                     description: "Opens an app (a system app such as com.apple.Preferences, or an installed one) with XIDE's UI agent, relaunching it; returns its first screen.",
                     inputSchema: schema(["bundleID": str("The app's bundle identifier."), "url": str("A URL for the app to open.")], required: ["bundleID"]),
                     readOnly: false, destructive: false) { a, c in
            guard let id = string(a, "bundleID") else { throw YcrunError.usage("bundleID is required") }
            let d = try c.launch(id, url: string(a, "url"))
            guard d["agent"] as? Bool ?? false else { return object(d, "\(id) is running (pid \(d["pid"] ?? "?")) without the UI agent: \(d["note"] ?? "")") }
            var o = output(try c.act(.snapshot))
            o.text = "\(id) launched (pid \(d["pid"] ?? "?"), agent after \(d["milliseconds"] ?? "?") ms)\n" + o.text
            return o
        },
        SimAgentTool(name: "device_terminate_app", title: "Terminate app",
                     description: "Ends an app.", inputSchema: schema(["bundleID": str("The app's bundle identifier.")], required: ["bundleID"]),
                     readOnly: false, destructive: true) { a, c in
            guard let id = string(a, "bundleID") else { throw YcrunError.usage("bundleID is required") }
            let d = try c.terminate(id)
            return object(d, "\(id): \(d["result"] ?? "ended")")
        },
        SimAgentTool(name: "device_open_url", title: "Open URL",
                     description: "Opens a URL in the frontmost app with the UI agent (a deep link or a web address).",
                     inputSchema: schema(["url": str("The URL.")], required: ["url"]), readOnly: false, destructive: false) { a, c in
            guard let u = string(a, "url") else { throw YcrunError.usage("url is required") }
            return object(try c.openURL(u), "opened \(u)")
        },
        SimAgentTool(name: "device_push", title: "Push notification",
                     description: "Delivers a push notification payload (an object with aps) to a running app with the UI agent.",
                     inputSchema: schema(["bundleID": str("The app."), "payload": ["type": "object", "description": "The payload, e.g. {\"aps\":{\"alert\":\"Hi\"}}."]],
                                         required: ["bundleID", "payload"]), readOnly: false, destructive: false) { a, c in
            guard let id = string(a, "bundleID"), let p = a["payload"] as? [String: Any] else { throw YcrunError.usage("bundleID and payload are required") }
            return object(try c.push(id, payload: json(p)), "delivered to \(id)")
        },
        SimAgentTool(name: "device_logs", title: "Logs",
                     description: "The last lines of the apps' output (stdout and stderr of apps launched with the UI agent), or the device's run log.",
                     inputSchema: schema(["bundleID": str("Only this app."), "device_log": bool("The device's run log instead."),
                                          "lines": int("How many lines (default 100).")]), readOnly: true, destructive: false) { a, c in
            let lines = integer(a, "lines") ?? 100
            if flag(a, "device_log") { return SimAgentToolOutput(text: try c.tail([try c.runLog().1], lines: lines)) }
            let all = (try c.logFiles())["app"] as? [String] ?? []
            let paths = string(a, "bundleID").map { id in all.filter { $0.contains("ycode-ui-" + id + ".") } } ?? all
            guard !paths.isEmpty else { return SimAgentToolOutput(text: "no app output yet") }
            return SimAgentToolOutput(text: try c.tail(paths, lines: lines))
        },
        SimAgentTool(name: "device_crash_reports", title: "Crash reports",
                     description: "The crash reports in the device; with name, one report's text.",
                     inputSchema: schema(["name": str("A report's file name.")]), readOnly: true, destructive: false) { a, c in
            let files = (try c.logFiles())["crashes"] as? [String] ?? []
            if let n = string(a, "name") {
                guard let p = files.first(where: { $0.hasSuffix("/" + n) || $0 == n }) else { throw YcrunError("no crash report \(n)") }
                return SimAgentToolOutput(text: try c.read(p))
            }
            return object(["crashes": files], files.isEmpty ? "no crash reports" : files.joined(separator: "\n"))
        },
        SimAgentTool(name: "device_set_location", title: "Set location",
                     description: "Sets the device's simulated location.",
                     inputSchema: schema(["latitude": num("Degrees."), "longitude": num("Degrees.")], required: ["latitude", "longitude"]),
                     readOnly: false, destructive: false) { a, c in
            guard let la = double(a, "latitude"), let lo = double(a, "longitude") else { throw YcrunError.usage("latitude and longitude are required") }
            return SimAgentToolOutput(text: try c.settings("location", ["set", "\(la),\(lo)"]))
        },
        SimAgentTool(name: "device_set_appearance", title: "Set appearance",
                     description: "Light or dark appearance.",
                     inputSchema: schema(["appearance": str("The appearance.", ["light", "dark"])], required: ["appearance"]),
                     readOnly: false, destructive: false) { a, c in
            guard let v = string(a, "appearance"), ["light", "dark"].contains(v) else { throw YcrunError.usage("appearance is light or dark") }
            return SimAgentToolOutput(text: try c.settings("ui", ["appearance", v]))
        },
        SimAgentTool(name: "device_screenshot", title: "Screenshot",
                     description: "The screen as a PNG picture (pixels, for what the text snapshot cannot show).",
                     inputSchema: schema([:]), readOnly: true, destructive: false) { _, c in
            let png = try c.screenshot()
            return SimAgentToolOutput(text: "screenshot, \(png.count) bytes", png: png)
        },
    ]

    /// Runs a tool by name: failures become error results the model can read.
    public static func call(_ name: String, arguments: [String: Any], env: YcrunEnvironment,
                            request: SimPlacementRequest = SimPlacementRequest()) -> SimAgentToolOutput {
        guard let tool = all.first(where: { $0.name == name }) else { return SimAgentToolOutput(text: "unknown tool \(name)", isError: true) }
        let client = SimAgentClient(env: env, request: request, device: string(arguments, "device") ?? "booted")
        do {
            return try tool.run(arguments, client)
        } catch {
            return SimAgentToolOutput(text: "\(error)", isError: true)
        }
    }
}
