// `ycrun net …` (docs/beta7/b7-netinspect.md): the Network inspector from a
// terminal, a script or an agent. A device's capture and mock rules are
// files in its data (YcodeSimFeatures/NetInspect.swift), read and written
// where the device lives through the host's shell (this machine or ssh),
// so the verbs work on any host ycrun reaches.

import Foundation
import YcodeSimFeatures

/// A device's net directory through the shell of the host it lives on
/// (this machine, or ssh with a key).
public struct ShellNetAccess: NetDeviceAccess {
    public var shell: SimShell
    /// The device's folder on its host.
    public var devicePath: String

    public init(shell: SimShell, devicePath: String) {
        self.shell = shell
        self.devicePath = devicePath
    }

    public var title: String { shell.title }
    public var directory: String { NetInspectFiles.directory(device: devicePath) }

    func path(_ name: String) throws -> String {
        guard NetLinkFiles.isAllowed(name) else { throw YcrunError("not a Network inspector file: \(name)") }
        return directory + "/" + name
    }

    func checked(_ r: SimCommandResult, _ what: String) throws -> SimCommandResult {
        if r.status == 255 { throw YcrunError("cannot reach \(shell.title) with ssh: \(r.errorText.trimmingCharacters(in: .whitespacesAndNewlines))") }
        guard r.ok else { throw YcrunError("\(what) failed on \(shell.title): \(r.errorText.trimmingCharacters(in: .whitespacesAndNewlines))") }
        return r
    }

    public func read(_ name: String, from offset: Int) throws -> Data {
        let f = shq(try path(name))
        return try checked(shell.run("[ -f \(f) ] && tail -c +\(max(0, offset) + 1) \(f) || true", timeout: 60), "reading \(name)").output
    }

    public func write(_ name: String, _ data: Data) throws {
        let target = try path(name)
        let dir = shq((target as NSString).deletingLastPathComponent)
        // The agent appends to the capture through an open descriptor: it is emptied in place, never replaced.
        let command = name == NetInspectFiles.capture
            ? "mkdir -p \(dir) && cat > \(shq(target))"
            : "mkdir -p \(dir) && cat > \(shq(target + ".tmp")) && mv -f \(shq(target + ".tmp")) \(shq(target))"
        _ = try checked(shell.run(command, input: data, timeout: 60), "writing \(name)")
    }

    public func remove(_ name: String) throws {
        _ = try checked(shell.run("rm -f \(shq(try path(name)))", timeout: 30), "removing \(name)")
    }

    public func exists(_ name: String) throws -> Bool {
        try checked(shell.run("[ -e \(shq(try path(name))) ] && echo 1 || echo 0", timeout: 30), "reading \(name)").text
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }
}

/// `ycrun net <verb>`.
public struct NetCommands {
    public var env: YcrunEnvironment
    public var request: SimPlacementRequest

    public init(env: YcrunEnvironment, request: SimPlacementRequest = SimPlacementRequest()) {
        self.env = env
        self.request = request
    }

    public static let usage = """
        usage: ycrun net capture <device> [status | on | off | pause | resume] [--connections on|off] [--body-limit <bytes>] [-j]
               ycrun net list <device> [--filter <text>] [--app <bundle id>] [--sockets] [--since <id>] [-j]
               ycrun net show <device> <request id> [-j]
               ycrun net clear <device>                       empties the capture
               ycrun net har <device> [-o <file.har>]         the capture as an HTTP Archive (HAR 1.2)
               ycrun net mock add <device> --url <pattern> [--method <M>] [--app <bundle id>] [--status <code>]
                                  [--header 'Name: value']... [--body <text> | --body-file <file>] [--delay <ms>]
                                  [--fail <error>] [--disabled] [-j]
               ycrun net mock list <device> [-j]
               ycrun net mock remove|enable|disable <device> <rule id>
               ycrun net mock clear <device>

        Apps launched on an XIDE simulator carry the Network inspector's agent: their URLSession requests are recorded
        (method, URL, status, headers, bodies up to the body limit, timing) with connection-level metadata of their
        other sockets, and mock rules answer matching requests in the app. A pattern's `*` matches any characters,
        `?` one. Errors for --fail: \(NetMockRule.errorNames.map(\.name).joined(separator: ", ")), or a URL error code.
        `capture on|off` applies from the app's next launch; pause, resume and mocks apply at once.
        """

    public func run(_ arguments: [String]) -> Int32 {
        guard let verb = arguments.first, !["-h", "--help", "help"].contains(verb) else {
            env.out(Self.usage)
            return arguments.isEmpty ? YcrunExit.usage : YcrunExit.ok
        }
        do {
            try dispatch(verb, Array(arguments.dropFirst()))
            return YcrunExit.ok
        } catch let e as YcrunError {
            env.err("ycrun net \(verb): \(e.description)")
            return e.status
        } catch {
            env.err("ycrun net \(verb): \(error)")
            return YcrunExit.failure
        }
    }

    func dispatch(_ verb: String, _ a: [String]) throws {
        switch verb {
        case "capture": try capture(a)
        case "list": try list(a)
        case "show": try show(a)
        case "clear": try clear(a)
        case "har": try har(a)
        case "mock": try mock(a)
        default: throw YcrunError.usage("unknown verb `\(verb)`\n" + Self.usage)
        }
    }

    // MARK: Arguments

    struct Parsed {
        var positional: [String] = []
        var options: [String: [String]] = [:]
        var flags: Set<String> = []
        func last(_ k: String) -> String? { options[k]?.last }
    }

    static let valueOptions: Set<String> = ["--filter", "--app", "--since", "-o", "--url", "--method", "--status", "--header", "--body",
                                            "--body-file", "--delay", "--fail", "--connections", "--body-limit"]

    static func parse(_ a: [String]) throws -> Parsed {
        var p = Parsed()
        var i = 0
        while i < a.count {
            let x = a[i]
            if valueOptions.contains(x) {
                guard i + 1 < a.count else { throw YcrunError.usage("\(x) needs a value") }
                p.options[x, default: []].append(a[i + 1])
                i += 2
                continue
            }
            if x == "-j" || x == "--json" { p.flags.insert("-j") } else if x.hasPrefix("--"), x.count > 2 { p.flags.insert(x) } else { p.positional.append(x) }
            i += 1
        }
        return p
    }

    /// The device's store (and the device's name for messages).
    func store(_ arg: String?) throws -> (NetDeviceStore, String) {
        guard let arg else { throw YcrunError.usage("a device is needed (booted, a name or a UDID)\n" + Self.usage) }
        let simctl = Simctl(env: env, request: request)
        let ctx = try simctl.context()
        let d = try simctl.device(arg, in: ctx)
        return (NetDeviceStore(access: ShellNetAccess(shell: ctx.shell, devicePath: d.path)), d.name)
    }

    func json(_ o: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        env.out(String(decoding: d, as: UTF8.self))
    }

    // MARK: capture

    func capture(_ a: [String]) throws {
        let p = try Self.parse(a)
        let (s, name) = try store(p.positional.first)
        var settings = try s.settings()
        let action = p.positional.dropFirst().first ?? "status"
        var changed = false
        switch action {
        case "status": break
        case "on", "off": settings.capture = action == "on"; changed = true
        case "pause", "resume": try s.setPaused(action == "pause")
        default: throw YcrunError.usage("capture <device> [status | on | off | pause | resume]")
        }
        if let c = p.last("--connections") {
            guard c == "on" || c == "off" else { throw YcrunError.usage("--connections on|off") }
            settings.connections = c == "on"
            changed = true
        }
        if let l = p.last("--body-limit") {
            guard let n = Int(l), n >= 0 else { throw YcrunError.usage("--body-limit <bytes>") }
            settings.bodyLimit = n
            changed = true
        }
        if changed { try s.saveSettings(settings) }
        let capture = try s.capture()
        let paused = try s.isPaused()
        let mocks = try s.mocks()
        if p.flags.contains("-j") {
            json(["device": name, "capture": settings.capture, "paused": paused, "connections": settings.connections,
                  "bodyLimit": settings.bodyLimit, "records": capture.records.count, "mocks": mocks.rules.count])
        } else {
            env.out("\(name): capture \(settings.capture ? "on" : "off")\(paused ? ", paused" : ""), connections \(settings.connections ? "on" : "off"), "
                    + "body limit \(NetPresentation.bytes(settings.bodyLimit)); \(capture.records.count) records, \(mocks.rules.count) mock rule(s)")
            if changed { env.out("Capture settings apply from the app's next launch.") }
        }
    }

    // MARK: list, show, clear, har

    func list(_ a: [String]) throws {
        let p = try Self.parse(a)
        let (s, _) = try store(p.positional.first)
        let capture = try s.capture()
        var rows = NetPresentation.rows(capture, filter: p.last("--filter") ?? "", showSockets: p.flags.contains("--sockets"), sortedBy: .start, ascending: true)
        if let app = p.last("--app") { rows = rows.filter { $0.app == app } }
        if let since = p.last("--since"), let i = rows.firstIndex(where: { $0.id == since }) { rows = Array(rows[(i + 1)...]) }
        if p.flags.contains("-j") {
            json(["records": rows.map { $0.json() }])
            return
        }
        if rows.isEmpty { env.out("No requests recorded."); return }
        for r in rows {
            let cols: [NetColumn] = [.start, .method, .status, .duration, .size]
            env.out(r.id.padding(toLength: 12, withPad: " ", startingAt: 0) + " " + cols.map { NetPresentation.cell(r, $0) }.joined(separator: "  ")
                    + "  " + (r.kind == .socket ? r.url : r.url) + (r.mock.map { "  (mock \($0))" } ?? ""))
        }
        env.out(NetPresentation.summary(rows))
    }

    func show(_ a: [String]) throws {
        let p = try Self.parse(a)
        guard p.positional.count >= 2 else { throw YcrunError.usage("show <device> <request id>") }
        let (s, _) = try store(p.positional[0])
        guard let r = try s.capture().records.first(where: { $0.id == p.positional[1] }) else {
            throw YcrunError("no request \(p.positional[1]); `ycrun net list \(p.positional[0])` lists them")
        }
        if p.flags.contains("-j") { json(r.json(bodies: true)); return }
        env.out("\(r.method) \(r.url)")
        env.out("Status: \(r.statusText)\(r.mock.map { " (mock rule \($0))" } ?? "")  App: \(r.app) (pid \(r.pid))  Duration: \(NetPresentation.milliseconds(r.duration() * 1000))")
        if let e = r.error { env.out("Error: \(e.domain) \(e.code): \(e.message)") }
        env.out("\nRequest headers:")
        for (k, v) in NetPresentation.headerLines(r.requestHeaders) { env.out("  \(k): \(v)") }
        if let b = NetPresentation.bodyText(r.requestBody, size: r.requestBodySize, truncated: r.requestBodyTruncated,
                                            contentType: r.header("Content-Type", in: r.requestHeaders) ?? "") {
            env.out("\nRequest body:\n" + b)
        }
        env.out("\nResponse headers:")
        for (k, v) in NetPresentation.headerLines(r.responseHeaders) { env.out("  \(k): \(v)") }
        if let b = NetPresentation.bodyText(r.responseBody, size: r.responseBodySize, truncated: r.responseBodyTruncated, contentType: r.contentType) {
            env.out("\nResponse body:\n" + b)
        }
        let timing = NetPresentation.timingRows(r)
        if !timing.isEmpty {
            env.out("\nTiming:")
            for t in timing { env.out("  " + t.title.padding(toLength: 14, withPad: " ", startingAt: 0) + NetPresentation.milliseconds(t.ms)) }
        }
    }

    func clear(_ a: [String]) throws {
        let p = try Self.parse(a)
        let (s, name) = try store(p.positional.first)
        try s.clearCapture()
        env.out("Cleared the capture of \(name).")
    }

    func har(_ a: [String]) throws {
        let p = try Self.parse(a)
        let (s, _) = try store(p.positional.first)
        let data = NetHAR.export(try s.capture().records)
        if let out = p.last("-o") {
            try env.writeFile(out, data)
            env.out("Wrote \(out)")
        } else {
            env.outData(data)
        }
    }

    // MARK: mock

    func mock(_ a: [String]) throws {
        guard let verb = a.first else { throw YcrunError.usage(Self.usage) }
        let p = try Self.parse(Array(a.dropFirst()))
        let (s, name) = try store(p.positional.first)
        var set = try s.mocks()
        switch verb {
        case "add":
            guard let url = p.last("--url"), !url.isEmpty else { throw YcrunError.usage("mock add <device> --url <pattern> …") }
            var rule = NetMockRule(enabled: !p.flags.contains("--disabled"), app: p.last("--app"), method: (p.last("--method") ?? "*").uppercased(), url: url)
            if let st = p.last("--status") {
                guard let n = Int(st), (100...599).contains(n) else { throw YcrunError.usage("--status <100…599>") }
                rule.status = n
            }
            var headers: [String: String] = [:]
            for h in p.options["--header"] ?? [] {
                let parts = h.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { throw YcrunError.usage("--header 'Name: value'") }
                headers[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
            }
            rule.headers = headers.isEmpty ? nil : headers
            if let d = p.last("--delay") {
                guard let n = Int(d), n >= 0 else { throw YcrunError.usage("--delay <milliseconds>") }
                rule.delay = n
            }
            if let f = p.last("--fail") {
                guard NetMockRule.errorNames.contains(where: { $0.name == f }) || Int(f) != nil else {
                    throw YcrunError.usage("--fail: one of \(NetMockRule.errorNames.map(\.name).joined(separator: ", ")), or a URL error code")
                }
                rule.fail = f
                rule.status = nil
            }
            rule.body = p.last("--body")
            if let path = p.last("--body-file") {
                guard let data = FileManager.default.contents(atPath: path) else { throw YcrunError("cannot read \(path)") }
                rule.bodyFile = try s.storeBody(data, ruleID: rule.id, extension: (path as NSString).pathExtension)
            }
            set.rules.append(rule)
            try s.saveMocks(set)
            if p.flags.contains("-j") { json(["rule": Self.ruleJSON(rule), "device": name]) } else { env.out("\(rule.id)  \(rule.summary)") }
        case "list":
            if p.flags.contains("-j") { json(["rules": set.rules.map(Self.ruleJSON)]); return }
            if set.rules.isEmpty { env.out("No mock rules on \(name).") }
            for r in set.rules { env.out("\(r.id)  \(r.summary)") }
        case "remove", "enable", "disable":
            guard p.positional.count >= 2, let i = set.rules.firstIndex(where: { $0.id == p.positional[1] }) else {
                throw YcrunError.usage("mock \(verb) <device> <rule id> (`ycrun net mock list <device>` lists them)")
            }
            if verb == "remove" { set.rules.remove(at: i) } else { set.rules[i].enabled = verb == "enable" }
            try s.saveMocks(set)
            env.out(verb == "remove" ? "Removed \(p.positional[1])." : "\(set.rules[i].id)  \(set.rules[i].summary)")
        case "clear":
            try s.saveMocks(NetMockSet())
            env.out("Removed every mock rule of \(name).")
        default:
            throw YcrunError.usage("mock add|list|remove|enable|disable|clear")
        }
    }

    static func ruleJSON(_ r: NetMockRule) -> Any {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? JSONSerialization.jsonObject(with: e.encode(r))) ?? [:]
    }
}
