// `ycrun ui …`: a device's screen as text and a tester's hands, for scripts
// and coding agents (docs/beta7/b7-simagent.md §4). Every action prints what
// it did and the screen after it; `--json` prints the AXActionResult.

import Foundation
import YcodeSimFeatures

public struct YcrunUI {
    public var env: YcrunEnvironment
    public var request: SimPlacementRequest

    public init(env: YcrunEnvironment, request: SimPlacementRequest = SimPlacementRequest()) {
        self.env = env
        self.request = request
    }

    public static let help = """
        usage: ycrun ui [--device <device>] [--json] [--quiet] <verb> [arguments]

        The screen of the app on an XIDE simulator device as text, and a tester's hands.
        Apps launched by XIDE (and `ycrun ui launch`) carry XIDE's UI agent, which
        reads their accessibility elements. Each element has a reference (@e12) that
        stays while the element does. Every action prints what it did and the screen
        after it settled; --json prints the result as JSON, --quiet only the first line.

          snapshot [--all] [--no-frames]       the screen (--all: elements off screen too)
          find <target>                        the elements a target matches
          tap <target> [--count N]             a tap at the element's centre, or at x y
          long-press <target> [--seconds S]
          type <text> [--into <target>] [--replace] [--submit]
                                               types on the keyboard (focusing the field first)
          swipe <x1> <y1> <x2> <y2> [--seconds S]
          scroll up|down|left|right [--in <target>] [--pages P]
          scroll-to <target> [--direction up|down|left|right] [--max N]
          press home|lock|volumeUp|volumeDown|side|action [--seconds S]
          perform activate|increment|decrement|custom:<name> <target>
          wait <target> [--gone|--text RE|--exact TEXT|--enabled|--disabled|--selected|--focused|--count N]
               [--timeout S]                   until it holds (default: the target exists; 10 s)
          expect <target> [same conditions]    checks it now; exit 1 when it does not hold
          launch <bundle id> [--url URL]       opens an app (system or installed) with the UI agent
          terminate <bundle id>                ends an app
          openurl <url>                        the frontmost app opens a URL
          push <bundle id> <payload.json|->    a notification payload for the app
          apps                                 the apps whose UI agent is connected
          logs [--app <bundle id>|--device] [--lines N] [--follow]
                                               app output, or the device's run log
          crashes [<file>]                     crash reports in the device

        A target is @e12, x y (points), a label (a bare word), or --label L, --contains T,
        --id IDENTIFIER, --role ROLE, --value V, --match REGEX, --index N.
        The device is `booted` by default (--device takes a UDID or a name).
        """

    struct Options {
        var device = "booted"
        var json = false
        var quiet = false
    }

    public func run(_ arguments: [String]) -> Int32 {
        var a = arguments
        var o = Options()
        do {
            while let f = a.first, f.hasPrefix("-") {
                a.removeFirst()
                switch f {
                case "--device", "-d":
                    guard let v = a.first else { throw YcrunError.usage("--device needs a device") }
                    o.device = v
                    a.removeFirst()
                case "--json", "-j": o.json = true
                case "--quiet", "-q": o.quiet = true
                case "-h", "--help": env.out(Self.help); return YcrunExit.ok
                default: throw YcrunError.usage("unknown option \(f)\n" + Self.help)
                }
            }
            guard let verb = a.first else { env.out(Self.help); return YcrunExit.usage }
            a.removeFirst()
            let client = SimAgentClient(env: env, request: request, device: o.device)
            return try dispatch(verb, a, o, client)
        } catch let e as YcrunError {
            env.err("ycrun ui: \(e.description)")
            return e.status
        } catch {
            env.err("ycrun ui: \(error)")
            return YcrunExit.failure
        }
    }

    // MARK: Arguments

    /// Pulls `--flag value` out of `a`.
    static func take(_ flag: String, _ a: inout [String]) throws -> String? {
        guard let i = a.firstIndex(of: flag) else { return nil }
        guard i + 1 < a.count else { throw YcrunError.usage("\(flag) needs a value") }
        let v = a[i + 1]
        a.removeSubrange(i...(i + 1))
        return v
    }

    static func flag(_ flag: String, _ a: inout [String]) -> Bool {
        guard let i = a.firstIndex(of: flag) else { return false }
        a.remove(at: i)
        return true
    }

    static func number(_ s: String?, _ what: String) throws -> Double? {
        guard let s else { return nil }
        guard let v = Double(s), v.isFinite else { throw YcrunError.usage("\(what) must be a number") }
        return v
    }

    /// A target from the arguments (consumed): flags, @eN, x y, or a label.
    public static func target(_ a: inout [String], required: Bool = true) throws -> AXTarget? {
        var q = AXQuery()
        if let v = try take("--label", &a) { q.label = v }
        if let v = try take("--contains", &a) { q.labelContains = v }
        if let v = try take("--id", &a) { q.identifier = v }
        if let v = try take("--role", &a) { q.role = AXRole(v) }
        if let v = try take("--value", &a) { q.value = v }
        if let v = try take("--match", &a) { q.pattern = v }
        if let v = try take("--index", &a) {
            guard let n = Int(v), n >= 0 else { throw YcrunError.usage("--index must be 0 or more") }
            q.index = n
        }
        if flag("--offscreen", &a) { q.onScreenOnly = false }
        if let first = a.first, !first.hasPrefix("--") {
            if let r = AXRef(first), first.hasPrefix("@") || first.hasPrefix("e") {
                q.ref = r
                a.removeFirst()
            } else if a.count >= 2, let x = Double(first), let y = Double(a[1]), q.isEmpty {
                a.removeFirst(2)
                return .point(x: x, y: y)
            } else if q.isEmpty {
                q.label = first
                a.removeFirst()
            }
        }
        if q.isEmpty {
            if required { throw YcrunError.usage("name a target: @e12, x y, a label, or --label/--id/--role/--contains/--match") }
            return nil
        }
        return .element(q)
    }

    /// A condition from the arguments (consumed); default: the target exists.
    static func condition(_ query: AXQuery, _ a: inout [String]) throws -> AXCondition {
        if flag("--gone", &a) { return AXCondition(.gone, query) }
        if let t = try take("--text", &a) { return AXCondition(.text, query, text: t) }
        if let t = try take("--exact", &a) { return AXCondition(.text, query, text: t, exact: true) }
        if let n = try take("--count", &a) {
            guard let c = Int(n), c >= 0 else { throw YcrunError.usage("--count must be 0 or more") }
            return AXCondition(.count, query, count: c)
        }
        for k in [AXCondition.Kind.enabled, .disabled, .selected, .focused] where flag("--" + k.rawValue, &a) {
            return AXCondition(k, query)
        }
        _ = flag("--exists", &a)
        return AXCondition(.exists, query)
    }

    static func noMore(_ a: [String], _ verb: String) throws {
        if !a.isEmpty { throw YcrunError.usage("\(verb): unexpected \(a.joined(separator: " "))") }
    }

    // MARK: Verbs

    func dispatch(_ verb: String, _ args: [String], _ o: Options, _ client: SimAgentClient) throws -> Int32 {
        var a = args
        switch verb {
        case "snapshot", "screen":
            var text = AXText.Options()
            text.offScreen = Self.flag("--all", &a)
            text.frames = !Self.flag("--no-frames", &a)
            try Self.noMore(a, verb)
            return show(try client.act(.snapshot), o, text: text)
        case "find":
            guard case .element(var q)? = try Self.target(&a) else { throw YcrunError.usage("find needs an element target") }
            try Self.noMore(a, verb)
            if q.onScreenOnly == nil { q.onScreenOnly = false }
            let r = try client.act(.snapshot)
            guard let s = r.snapshot else { throw YcrunError(r.message) }
            let found = q.all(in: s)
            if o.json {
                let e = JSONEncoder()
                e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                env.out(String(decoding: (try? e.encode(found)) ?? Data("[]".utf8), as: UTF8.self))
            } else {
                env.out(found.isEmpty ? "no element matches \(q)" : found.map { AXText.line($0) }.joined(separator: "\n"))
            }
            return found.isEmpty ? YcrunExit.failure : YcrunExit.ok
        case "tap":
            let count = try Self.take("--count", &a).map { Int($0) ?? 1 } ?? 1
            let t = try Self.target(&a)!
            try Self.noMore(a, verb)
            return show(try client.act(.tap(t, count: max(1, count))), o)
        case "long-press", "longpress":
            let s = try Self.number(try Self.take("--seconds", &a), "--seconds") ?? 1
            let t = try Self.target(&a)!
            try Self.noMore(a, verb)
            return show(try client.act(.longPress(t, seconds: s)), o)
        case "type":
            var into: AXTarget?
            if let i = a.firstIndex(of: "--into") {
                var rest = Array(a[(i + 1)...])
                a.removeSubrange(i...)
                into = try Self.target(&rest)
                a += rest
            }
            let replace = Self.flag("--replace", &a), submit = Self.flag("--submit", &a)
            guard a.count == 1 else { throw YcrunError.usage("type <text> [--into <target>] [--replace] [--submit] (quote the text)") }
            return show(try client.act(.type(a[0], into: into, replace: replace, submit: submit)), o)
        case "swipe":
            let s = try Self.number(try Self.take("--seconds", &a), "--seconds") ?? 0.3
            if a.count == 1, let d = AXDirection(rawValue: a[0]) {
                return show(try client.act(.scroll(d.opposite, in: nil, pages: 0.6)), o)
            }
            guard a.count == 4, let x1 = Double(a[0]), let y1 = Double(a[1]), let x2 = Double(a[2]), let y2 = Double(a[3]) else {
                throw YcrunError.usage("swipe <x1> <y1> <x2> <y2> [--seconds S]")
            }
            return show(try client.act(.swipe(from: .point(x: x1, y: y1), to: .point(x: x2, y: y2), seconds: s)), o)
        case "scroll":
            let pages = try Self.number(try Self.take("--pages", &a), "--pages") ?? 0.6
            var inside: AXTarget?
            if let i = a.firstIndex(of: "--in") {
                var rest = Array(a[(i + 1)...])
                a.removeSubrange(i...)
                inside = try Self.target(&rest)
                a += rest
            }
            guard a.count == 1, let d = AXDirection(rawValue: a[0]) else { throw YcrunError.usage("scroll up|down|left|right [--in <target>] [--pages P]") }
            return show(try client.act(.scroll(d, in: inside, pages: pages)), o)
        case "scroll-to":
            let d = try Self.take("--direction", &a).map { s -> AXDirection in
                guard let d = AXDirection(rawValue: s) else { throw YcrunError.usage("--direction up|down|left|right") }
                return d
            } ?? .down
            let max = try Self.take("--max", &a).map { Int($0) ?? 10 } ?? 10
            guard case .element(var q)? = try Self.target(&a) else { throw YcrunError.usage("scroll-to needs an element target") }
            q.onScreenOnly = false
            try Self.noMore(a, verb)
            return show(try client.act(.scrollTo(q, direction: d, maxSwipes: max)), o)
        case "press":
            let s = try Self.number(try Self.take("--seconds", &a), "--seconds") ?? 0.1
            guard a.count == 1, let b = AXButton(rawValue: a[0]) else {
                throw YcrunError.usage("press " + AXButton.allCases.map(\.rawValue).joined(separator: "|") + " [--seconds S]")
            }
            return show(try client.act(.press(b, seconds: s)), o)
        case "perform":
            guard let name = a.first else { throw YcrunError.usage("perform <action> <target>") }
            a.removeFirst()
            guard case .element(let q)? = try Self.target(&a) else { throw YcrunError.usage("perform needs an element target") }
            try Self.noMore(a, verb)
            return show(try client.act(.perform(name, on: q)), o)
        case "wait", "expect":
            let timeout = try Self.number(try Self.take("--timeout", &a), "--timeout") ?? 10
            let t = try Self.target(&a)!
            guard case .element(let q) = t else { throw YcrunError.usage("\(verb) needs an element target") }
            let c = try Self.condition(q, &a)
            try Self.noMore(a, verb)
            return show(try client.act(verb == "wait" ? .wait(c, timeout: timeout) : .expect(c)), o)
        case "launch":
            let url = try Self.take("--url", &a)
            guard a.count == 1 else { throw YcrunError.usage("launch <bundle id> [--url URL]") }
            return showObject(try client.launch(a[0], url: url), o) { d in
                (d["agent"] as? Bool ?? false) ? "\(a[0]): \(d["pid"] ?? "?") (UI agent connected after \(d["milliseconds"] ?? "?") ms)"
                    : "\(a[0]): \(d["pid"] ?? "?") (\(d["note"] ?? "no UI agent"))"
            }
        case "terminate":
            guard a.count == 1 else { throw YcrunError.usage("terminate <bundle id>") }
            return showObject(try client.terminate(a[0]), o) { d in "\(d["result"] ?? "")" }
        case "openurl", "open-url":
            guard a.count == 1 else { throw YcrunError.usage("openurl <url>") }
            return showObject(try client.openURL(a[0]), o) { _ in "opened \(a[0])" }
        case "push":
            guard a.count == 2 else { throw YcrunError.usage("push <bundle id> <payload.json or ->") }
            let data: Data
            if a[1] == "-" { data = FileHandle.standardInput.readDataToEndOfFile() } else {
                guard let d = FileManager.default.contents(atPath: a[1]) else { throw YcrunError("cannot read \(a[1])") }
                data = d
            }
            return showObject(try client.push(a[0], payload: data), o) { d in "delivered to \(a[0]): \(d["delivered"] ?? "")" }
        case "apps":
            try Self.noMore(a, verb)
            return showObject(try client.apps(), o) { d in
                let apps = d["apps"] as? [[String: Any]] ?? []
                return apps.isEmpty ? "no app with XIDE's UI agent is running"
                    : apps.map { "\($0["bundleID"] ?? "?") pid \($0["pid"] ?? "?") \($0["state"] ?? "")" }.joined(separator: "\n")
            }
        case "logs":
            return try logs(&a, o, client)
        case "crashes":
            let files = (try client.logFiles())["crashes"] as? [String] ?? []
            if let name = a.first {
                guard let path = files.first(where: { $0.hasSuffix("/" + name) || $0 == name }) else { throw YcrunError("no crash report \(name)") }
                env.out(try client.read(path))
                return YcrunExit.ok
            }
            if o.json { env.out(Self.json(["crashes": files])) } else { env.out(files.isEmpty ? "no crash reports" : files.joined(separator: "\n")) }
            return YcrunExit.ok
        default:
            throw YcrunError.usage("unknown verb `\(verb)`\n" + Self.help)
        }
    }

    func logs(_ a: inout [String], _ o: Options, _ client: SimAgentClient) throws -> Int32 {
        let lines = try Self.take("--lines", &a).map { Int($0) ?? 100 } ?? 100
        let follow = Self.flag("--follow", &a) || Self.flag("-f", &a)
        let deviceLog = Self.flag("--device", &a) || Self.flag("--system", &a)
        let app = try Self.take("--app", &a)
        try Self.noMore(a, "logs")
        var paths: [String]
        let (ctx, runLog) = try client.runLog()
        if deviceLog {
            paths = [runLog]
        } else {
            let all = (try client.logFiles())["app"] as? [String] ?? []
            paths = app.map { id in all.filter { $0.contains("ycode-ui-" + id + ".") } } ?? all
            if paths.isEmpty { paths = all }
        }
        guard !paths.isEmpty else { throw YcrunError("no logs yet") }
        if follow {
            // tail -F on the device's host, in the foreground until interrupted.
            let cmd = "exec tail -n \(lines) -F " + paths.map(shq).joined(separator: " ")
            return env.foreground(ctx.shell.argv(cmd), [:])
        }
        env.out(try client.tail(paths, lines: lines))
        return YcrunExit.ok
    }

    // MARK: Output

    static func json(_ o: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func showObject(_ d: [String: Any], _ o: Options, _ text: ([String: Any]) -> String) -> Int32 {
        env.out(o.json ? Self.json(d) : text(d))
        return YcrunExit.ok
    }

    /// Prints a result: the message (with the time), then the screen.
    func show(_ r: AXActionResult, _ o: Options, text: AXText.Options = AXText.Options()) -> Int32 {
        if o.json {
            env.out(r.jsonString())
        } else {
            let line = "\(r.message) · \(Int(r.milliseconds.rounded())) ms"
            if r.ok { env.out(line) } else { env.err("ycrun ui: " + line) }
            if !o.quiet, let s = r.snapshot { env.out(AXText.render(s, options: text)) }
        }
        return r.ok ? YcrunExit.ok : YcrunExit.failure
    }
}
