// `ycrun share start|link|list|revoke|stop` (docs/beta7/b7-share.md): share a
// running device by link. `start` runs the device's share server on this
// machine (`ycrun share serve`, in the background) and makes the first
// link; the server reads the device's display socket here, or on the
// simulator host through an ssh forward, or over Ycode's link. `-j`/`--json`
// prints JSON (what the IDEs and the MCP tool read).

import Foundation
import YcodeIDECore
import YcodeSimShare
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public struct ShareCommands {
    public var env: YcrunEnvironment
    public var request: SimPlacementRequest
    /// How long `start` waits for the server to come up.
    public var startTimeout: TimeInterval = 15

    public init(env: YcrunEnvironment, request: SimPlacementRequest = SimPlacementRequest()) {
        self.env = env
        self.request = request
    }

    public static let usage = """
        usage: ycrun share start <device> [--mode watch|control] [--expires 1h] [--bind localhost|all|<address>|<interface>]
                                          [--port N] [--tls] [--advertise <host>] [-j]
               ycrun share link <device> [--mode watch|control] [--expires 1h] [-j]     another link to a shared device
               ycrun share list [<device>] [-j]                                         shared devices, links and viewers
               ycrun share revoke <device> <link id>|all [-j]                           end a link (its viewers are disconnected)
               ycrun share stop <device>|all [-j]                                       stop sharing

        A link opens XIDE's web viewer in any browser: the device's screen live, and with --mode control
        its touches, keys and buttons. Links expire (default 1 hour, at most 7 days). The server listens on
        this machine only (http://127.0.0.1) unless --bind names a network; then it uses TLS with a
        self-signed certificate: compare the SHA-256 fingerprint ycrun prints with the browser's.
        <device> is `booted`, a UDID or a name (`ycrun simctl list`).
        """

    public func run(_ arguments: [String]) -> Int32 {
        guard let verb = arguments.first else { env.out(Self.usage); return YcrunExit.usage }
        var a = Array(arguments.dropFirst())
        if verb == "serve" { return ShareDaemon.run(a) }
        let json = a.contains("-j") || a.contains("--json")
        a.removeAll { $0 == "-j" || $0 == "--json" }
        do {
            switch verb {
            case "start": try start(a, json: json)
            case "link": try link(a, json: json)
            case "list": try list(a, json: json)
            case "revoke": try revoke(a, json: json)
            case "stop": try stop(a, json: json)
            case "help", "-h", "--help": env.out(Self.usage)
            default: throw YcrunError.usage("unknown verb `\(verb)`\n" + Self.usage)
            }
            return YcrunExit.ok
        } catch let e as YcrunError {
            if json { env.out(ShareJSON.line(Failure(error: e.description))) }
            env.err("ycrun share \(verb): \(e.description)")
            return e.status
        } catch {
            if json { env.out(ShareJSON.line(Failure(error: "\(error)"))) }
            env.err("ycrun share \(verb): \(error)")
            return YcrunExit.failure
        }
    }

    struct Failure: Encodable {
        var ok = false
        var error: String
    }

    // MARK: Options

    struct Options {
        var positional: [String] = []
        var values: [String: String] = [:]
        var tls = false

        init(_ a: [String], valued: Set<String>) throws {
            var i = 0
            while i < a.count {
                let x = a[i]
                if x == "--tls" { tls = true; i += 1; continue }
                if x.hasPrefix("--") {
                    let k = String(x.dropFirst(2))
                    guard valued.contains(k) else { throw YcrunError.usage("unknown option \(x)") }
                    guard i + 1 < a.count else { throw YcrunError.usage("\(x) needs a value") }
                    values[k] = a[i + 1]
                    i += 2
                    continue
                }
                positional.append(x)
                i += 1
            }
        }

        func mode() throws -> ShareMode {
            guard let m = values["mode"] else { return .watch }
            switch m {
            case "watch", "view", "view-only": return .watch
            case "control", "full": return .control
            default: throw YcrunError.usage("--mode watch|control")
            }
        }

        func expires() throws -> TimeInterval {
            guard let e = values["expires"] else { return ShareDuration.defaultSeconds }
            guard let s = ShareDuration.parse(e) else { throw YcrunError.usage("--expires: a duration up to 7 days (90s, 30m, 1h, 2d)") }
            return s
        }
    }

    // MARK: Finding a shared device

    var folders: [(folder: URL, info: ShareServerInfo)] { ShareControlClient.servers(environment: env.environment) }

    /// The running share of a device argument (UDID, name, or the only one).
    func shared(_ arg: String?) throws -> (folder: URL, info: ShareServerInfo) {
        let all = folders
        guard let arg else {
            if all.count == 1 { return all[0] }
            throw YcrunError.usage(all.isEmpty ? "no device is shared" : "name the device: " + all.map(\.info.deviceName).joined(separator: ", "))
        }
        if let s = all.first(where: { $0.info.device.caseInsensitiveCompare(arg) == .orderedSame })
            ?? all.first(where: { $0.info.deviceName == arg }) { return s }
        if arg == "booted", all.count == 1 { return all[0] }
        throw YcrunError("\(arg) is not shared (`ycrun share list` shows what is)")
    }

    func control(_ r: ShareControlRequest, _ folder: URL) throws -> ShareControlResponse {
        let answer: ShareControlResponse
        do { answer = try ShareControlClient.request(r, folder: folder) } catch { throw YcrunError("\(error)") }
        guard answer.ok else { throw YcrunError(answer.error ?? "the share server refused") }
        return answer
    }

    // MARK: start

    /// What `start` shares: given outright (the IDEs) or a device of the placement.
    func target(_ o: Options) throws -> (udid: String, name: String, upstream: ShareUpstream) {
        if let socket = o.values["socket"] {
            return (o.values["udid"] ?? ShareFolders.safe(socket), o.values["name"] ?? "Device", .socket(path: socket))
        }
        if let ssh = o.values["ssh"], let remote = o.values["remote-socket"] {
            return (o.values["udid"] ?? ShareFolders.safe(ssh + remote), o.values["name"] ?? "Device", .ssh(destination: ssh, socket: remote))
        }
        if let host = o.values["link-host"], let dev = o.values["link-device"] {
            return (o.values["udid"] ?? ShareFolders.safe(host + "-" + dev), o.values["name"] ?? dev, .link(host: host, device: dev))
        }
        guard let arg = o.positional.first else { throw YcrunError.usage("start <device>\n" + Self.usage) }
        let ctx = try env.context(env.decide(request).placement)
        let list = ctx.withStates()
        let d: SimDevice
        switch SimHostContext.find(arg, in: list) {
        case .found(let x): d = x
        case .invalid(let why): throw YcrunError(why)
        }
        guard d.state == .booted else { throw YcrunError("\(d.name) is not booted: `ycrun simctl boot \(arg)` first") }
        let socket = ctx.remote(d).displaySocketPath
        return (d.udid, d.name, ctx.entry.isLocal ? .socket(path: socket) : .ssh(destination: ctx.settings.destination, socket: socket))
    }

    func start(_ a: [String], json: Bool) throws {
        let o = try Options(a, valued: ["mode", "expires", "bind", "port", "advertise", "socket", "ssh", "remote-socket", "link-host", "link-device",
                                        "udid", "name", "idle-exit", "test-report", "video-qp"])
        let mode = try o.mode(), expires = try o.expires()
        let t = try target(o)
        let folder = ShareFolders.device(t.udid, environment: env.environment)
        let bind = o.values["bind"] ?? "localhost"
        guard let resolved = ShareAddresses.resolveBind(bind) else {
            throw YcrunError.usage("--bind: no interface or address named \(bind) (this machine has \(ShareAddresses.interfaces().map { "\($0.name) \($0.address)" }.joined(separator: ", ")))")
        }
        var info: ShareServerInfo
        if let running = ShareControlClient.server(in: folder) {
            guard running.bind == resolved || o.values["bind"] == nil else {
                throw YcrunError("\(running.deviceName) is already shared on \(running.bind); `ycrun share stop \(t.udid)` first to share it on \(resolved)")
            }
            info = running
        } else {
            info = try launch(t, folder: folder, o: o)
        }
        let answer = try control(ShareControlRequest(op: "link", mode: mode, expiresIn: expires), folder)
        guard let link = answer.link else { throw YcrunError("the share server made no link") }
        if let l = try? control(ShareControlRequest(op: "list"), folder).listing { info = l.server }
        report(info, link: link, json: json)
    }

    /// Starts `ycrun share serve` for a device and waits for its server.json.
    /// The server outlives this ycrun, so it must not keep what ycrun got
    /// from its own parent: an IDE's Foundation `Process` hands its child a
    /// socket whose end marks the child's exit, and a server holding a copy
    /// kept the IDE waiting for `share start` until the server stopped.
    static func markInheritedCloseOnExec() {
        #if os(Linux)
        let fds = (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd"))?.compactMap { Int32($0) } ?? []
        #else
        let fds = Array(Int32(3)..<Int32(min(getdtablesize(), 4096)))
        #endif
        for fd in fds where fd > 2 {
            let flags = fcntl(fd, F_GETFD)
            if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
        }
    }

    func launch(_ t: (udid: String, name: String, upstream: ShareUpstream), folder: URL, o: Options) throws -> ShareServerInfo {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: folder.appendingPathComponent(ShareFolders.serverFile))
        var argv = [selfPath, "share", "serve", "--udid", t.udid, "--name", t.name, "--state", folder.path]
        switch t.upstream {
        case .socket(let p): argv += ["--socket", p]
        case .ssh(let d, let s): argv += ["--ssh", d, "--remote-socket", s]
        case .link(let h, let d): argv += ["--link-host", h, "--link-device", d]
        }
        for k in ["bind", "port", "advertise", "idle-exit", "test-report", "video-qp"] { if let v = o.values[k] { argv += ["--\(k)", v] } }
        if o.tls { argv.append("--tls") }
        let logPath = folder.appendingPathComponent(ShareFolders.logFile).path
        let logFD = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)   // dup2 gives the child its own copy
        guard logFD >= 0 else { throw YcrunError("cannot write \(logPath)") }
        defer { close(logFD) }
        let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        defer { if null >= 0 { close(null) } }
        Self.markInheritedCloseOnExec()
        let pid: pid_t
        switch PosixSpawn.spawn(argv, stdin: null, stdout: logFD, stderr: logFD, environment: env.environment) {
        case .success(let p): pid = p
        case .failure(let e): throw YcrunError("cannot start the share server: \(e)")
        }
        var waited = 0.0
        while waited < startTimeout {
            if let info = ShareControlClient.server(in: folder), info.pid == pid { return info }
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid {
                let tail = (try? String(contentsOfFile: logPath, encoding: .utf8))?.split(separator: "\n").suffix(3).joined(separator: "\n") ?? ""
                throw YcrunError("the share server stopped: \(tail)")
            }
            Thread.sleep(forTimeInterval: 0.1)
            waited += 0.1
        }
        kill(pid, SIGTERM)
        throw YcrunError("the share server did not start in \(Int(startTimeout)) s (see \(logPath))")
    }

    /// This program's path (the server is `ycrun share serve`).
    var selfPath: String {
        if let v = env.environment["YCODE_YCRUN"], !v.isEmpty { return v }
        let p = env.executable
        if p.hasPrefix("/") { return URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        return Bundle.main.executableURL?.path ?? ProcessCommandRunner.resolve(p)
    }

    func report(_ info: ShareServerInfo, link: ShareLinkInfo, json: Bool) {
        if json {
            struct Out: Encodable { var ok = true; var server: ShareServerInfo; var link: ShareLinkInfo }
            env.out(ShareJSON.line(Out(server: info, link: link)))
            return
        }
        env.out("Sharing \(info.deviceName) (\(info.upstream)) at \(info.baseURL)")
        env.out("Link \(link.id), \(link.mode.title), expires \(Self.time(link.expires)):")
        env.out("  \(link.url ?? "")")
        if let f = info.fingerprint {
            env.out("Certificate SHA-256 (the browser warns about a self-signed certificate; check it matches):")
            env.out("  \(f)")
        } else {
            env.out("Only this machine can open it; `--bind all` shares it on your network (with TLS).")
        }
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "at " + f.string(from: d) + " (in " + ShareDuration.describe((d.timeIntervalSinceNow / 60).rounded() * 60) + ")"
    }

    // MARK: link, list, revoke, stop

    func link(_ a: [String], json: Bool) throws {
        let o = try Options(a, valued: ["mode", "expires"])
        let s = try shared(o.positional.first)
        let answer = try control(ShareControlRequest(op: "link", mode: try o.mode(), expiresIn: try o.expires()), s.folder)
        guard let link = answer.link else { throw YcrunError("the share server made no link") }
        report(s.info, link: link, json: json)
    }

    func list(_ a: [String], json: Bool) throws {
        let o = try Options(a, valued: [])
        let targets = o.positional.isEmpty ? folders : [try shared(o.positional.first)]
        var listings: [ShareListing] = []
        for t in targets { if let l = try? control(ShareControlRequest(op: "list"), t.folder).listing { listings.append(l) } }
        if json {
            struct Out: Encodable { var ok = true; var shares: [ShareListing] }
            env.out(ShareJSON.line(Out(shares: listings)))
            return
        }
        if listings.isEmpty { env.out("No device is shared."); return }
        for l in listings {
            env.out("\(l.server.deviceName) (\(l.server.device)) — \(l.server.baseURL) — stream \(l.stream)")
            if let f = l.server.fingerprint { env.out("  certificate SHA-256 \(f)") }
            for k in l.links {
                env.out("  link \(k.id)  \(k.mode.title.padding(toLength: 12, withPad: " ", startingAt: 0))  \(k.state.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))  "
                    + "expires \(Self.time(k.expires))  \(k.viewers) connected")
            }
            for v in l.viewers { env.out("  viewer \(v.id)  \(v.client) from \(v.address) (\(v.mode.title), link \(v.link))") }
        }
    }

    func revoke(_ a: [String], json: Bool) throws {
        let o = try Options(a, valued: [])
        guard o.positional.count == 2 else { throw YcrunError.usage("revoke <device> <link id>|all") }
        let s = try shared(o.positional[0])
        let answer = try control(ShareControlRequest(op: "revoke", id: o.positional[1]), s.folder)
        if json {
            struct Out: Encodable { var ok = true; var revoked: [String] }
            env.out(ShareJSON.line(Out(revoked: answer.revoked ?? [])))
        } else {
            env.out((answer.revoked ?? []).isEmpty ? "No active link to revoke." : "Revoked \((answer.revoked ?? []).joined(separator: ", ")).")
        }
    }

    func stop(_ a: [String], json: Bool) throws {
        let o = try Options(a, valued: [])
        let targets = o.positional.first == "all" ? folders : [try shared(o.positional.first)]
        var stopped: [String] = []
        for t in targets {
            _ = try? ShareControlClient.request(ShareControlRequest(op: "stop"), folder: t.folder)
            var waited = 0.0
            while ShareControlClient.server(in: t.folder) != nil && waited < 5 { Thread.sleep(forTimeInterval: 0.1); waited += 0.1 }
            if ShareControlClient.server(in: t.folder) != nil { kill(t.info.pid, SIGTERM) }
            stopped.append(t.info.device)
        }
        if json {
            struct Out: Encodable { var ok = true; var stopped: [String] }
            env.out(ShareJSON.line(Out(stopped: stopped)))
        } else {
            env.out(stopped.isEmpty ? "No device is shared." : "Stopped sharing \(targets.map(\.info.deviceName).joined(separator: ", ")).")
        }
    }
}
