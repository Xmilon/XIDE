// `ycode appleid anisette-check --server <url> [--json] [--fresh]`
// (B7-ANISETTE, docs/APPLE-ACCOUNT-LINUX.md): checks an anisette v3 server
// the way a sign-in uses it, before anyone types a password. It fetches
// the server's client info, runs the provisioning session (the WebSocket
// half talks to the anisette server; Ycode's own transport carries
// GrandSlam's start and finish provisioning requests, exactly as sign-in
// does) and fetches one set of headers. It prints every stage with its
// time and the header names it got, never their values.
//
// Provisioning state: sign-in keeps one provisioning per Ycode user, sealed
// with the account secrets and tagged with its server
// (`AppleIDAccounts.anisetteState`; choosing another server forgets it).
// The check uses that same store when its server is the one Settings ▸
// Accounts has, so a later sign-in reuses the provisioning; otherwise (or
// with --fresh) it uses throwaway state in memory. It says which.
//
// `ycode appleid teams [--account <apple id>]` (B7-F15-APPLEID3) reads a
// signed-in account's teams again with its stored token (`AppleIDCLI.teams`).
import Foundation
import YcodeProvisioning
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The steps of getting anisette data from a v3 server, in order.
public enum AnisetteStage: String, CaseIterable, Codable, Sendable {
    case clientInfo = "client_info"
    case lookup
    case startProvisioning = "start_provisioning"
    case session = "provisioning_session"
    case finishProvisioning = "finish_provisioning"
    case sessionResult = "provisioning_result"
    case getHeaders = "get_headers"

    /// What the step is and who answers it.
    public var summary: String {
        switch self {
        case .clientInfo: "GET /v3/client_info (anisette server)"
        case .lookup: "GrandSlam lookup (Apple, sent by XIDE)"
        case .startProvisioning: "start machine provisioning (Apple, sent by XIDE)"
        case .session: "WebSocket /v3/provisioning_session: identifier and Apple's start data (anisette server)"
        case .finishProvisioning: "finish machine provisioning (Apple, sent by XIDE)"
        case .sessionResult: "WebSocket: Apple's answer in, provisioning data out (anisette server)"
        case .getHeaders: "POST /v3/get_headers (anisette server)"
        }
    }

    var next: AnisetteStage {
        let all = Self.allCases
        let i = all.firstIndex(of: self)!
        return i + 1 < all.count ? all[i + 1] : self
    }

    static let provisioning: [AnisetteStage] = [.lookup, .startProvisioning, .session, .finishProvisioning, .sessionResult]
}

/// What `ycode appleid anisette-check` found. Holds header names only.
public struct AnisetteCheckReport: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable { case ok, failed, skipped }

    public struct Step: Codable, Equatable, Sendable {
        public var stage: AnisetteStage
        public var result: Result
        public var milliseconds: Int
        public var summary: String
    }

    public var server: String
    /// "saved" (where sign-in keeps it) or "memory" (thrown away at exit).
    public var state: String
    public var stateNote: String
    public var steps: [Step] = []
    public var headerNames: [String] = []
    public var error: String?
    public var exitCode: Int32 = AnisetteCheck.ok
    public var totalMilliseconds = 0
    /// With --verbose: each request to Apple, names only.
    public var appleRequests: [AppleRequestLog]?
    /// With --verbose: X-Mme-Device-Id, X-MMe-Client-Info and X-Apple-I-MD-LU
    /// had one value each across the requests to Apple (compared, never printed).
    public var sameDeviceOnEveryRequest: Bool?
    /// With --verbose: X-Mme-Device-Id is the UUID the provisioning session got as its identifier.
    public var deviceIsSessionIdentifier: Bool?
    /// With --verbose: the spim the server got is Apple's (the same bytes).
    public var spimPassedUnchanged: Bool?
    /// With --verbose: the cpim Apple got is the server's (the same bytes), as base64 text in a plist <string>.
    public var cpimPassedUnchanged: Bool?
    /// With --verbose: Accept-Language and X-MMe-Country of the provisioning requests (not secrets).
    public var acceptLanguage: String?
    public var country: String?
    /// --http2 (hidden): libcurl was asked for HTTP/2 over TLS.
    public var http2Requested: Bool?
}

/// One request to Apple as `anisette-check --verbose` shows it: the method,
/// host and path, header names (never values), the request property list's
/// key names, the HTTP status and the answer's `Status` (ec, em).
public struct AppleRequestLog: Codable, Equatable, Sendable {
    public var method: String
    public var host: String
    public var path: String
    /// The headers Ycode set on the request.
    public var headerNames: [String]
    /// What libcurl sent (Linux): the protocol and every header name, its own included.
    public var wireProtocol: String?
    public var wireHeaderNames: [String]?
    /// Top-level keys, with the key names of a dictionary value in braces: `Request{cpim}`.
    public var bodyKeys: [String]?
    public var status: Int?
    public var ec: Int?
    public var em: String?
    public var error: String?
}

/// Records the requests to Apple (and the session's identifier) for --verbose.
final class AnisetteCheckRecorder: AppleIDTransport, AppleIDWebSocketFactory, @unchecked Sendable {
    static let identityHeaders = [AnisetteDeviceInfo.deviceIDKey, AnisetteDeviceInfo.clientInfoKey, AnisetteData.localUserIDKey]
    let inner: any AppleIDTransport & AppleIDWebSocketFactory
    let lock = NSLock()
    var requests: [AppleRequestLog] = []
    /// Identity header values per request, compared and never printed.
    var identities: [[String: String]] = []
    var sessionIdentifier: String?
    /// Apple's spim and the server's cpim as bytes, and what was passed on (compared, never printed).
    var spimFromApple: Data?, spimToServer: Data?, cpimFromServer: Data?, cpimToApple: Data?
    var cpimWasString: Bool?
    var acceptLanguage: String?, country: String?

    static func bytes(_ value: Any?) -> Data? {
        if let d = value as? Data { return d }
        if let s = value as? String { return Data(base64Encoded: s.filter { !$0.isWhitespace }) }
        return nil
    }

    init(_ inner: any AppleIDTransport & AppleIDWebSocketFactory) { self.inner = inner }

    static func value(_ fields: [String: String], _ name: String) -> String? { fields.first { $0.key.lowercased() == name.lowercased() }?.value }

    static func plistKeys(_ body: Data?) -> [String]? {
        guard let body, let root = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any] else { return nil }
        return root.keys.sorted().map { key in
            guard let d = root[key] as? [String: Any] else { return key }
            return "\(key){\(d.keys.sorted().joined(separator: ", "))}"
        }
    }

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard AppleHostsTLS.applies(to: r.url) else { return try await inner.send(r) }
        let fields = r.allHTTPHeaderFields ?? [:]
        var log = AppleRequestLog(method: r.httpMethod ?? "GET", host: r.url?.host ?? "", path: r.url?.path ?? "",
                                  headerNames: fields.keys.sorted(), bodyKeys: Self.plistKeys(r.httpBody))
        var identity: [String: String] = [:]
        for name in Self.identityHeaders { identity[name] = Self.value(fields, name) }
        if r.url?.path.contains("MachineProvisioning") == true {
            lock.withLock {
                acceptLanguage = Self.value(fields, "Accept-Language")
                country = Self.value(fields, "X-MMe-Country")
            }
        }
        if let body = r.httpBody, let root = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
           let cpim = (root["Request"] as? [String: Any])?["cpim"] {
            lock.withLock {
                cpimToApple = Self.bytes(cpim)
                cpimWasString = cpim is String
            }
        }
        let trace = AppleWireTrace()
        defer {
            if !trace.names.isEmpty {
                log.wireProtocol = trace.protocolVersion
                log.wireHeaderNames = trace.names
            }
            lock.withLock {
                requests.append(log)
                identities.append(identity)
            }
        }
        do {
            let (data, response) = try await AppleWireTrace.$current.withValue(trace) { try await inner.send(r) }
            log.status = response.statusCode
            if let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let spim = (root["Response"] as? [String: Any])?["spim"] {
                lock.withLock { spimFromApple = Self.bytes(spim) }
            }
            if let status = GrandSlamPlist.status(data) {
                log.ec = status.code
                log.em = status.message.isEmpty ? nil : AnisetteCheck.redact(status.message)
            }
            return (data, response)
        } catch {
            log.error = AnisetteCheck.redact(AnisetteCheck.message(error))
            throw error
        }
    }

    func open(_ url: URL) async throws -> any AppleIDWebSocket { Socket(inner: try await inner.open(url), recorder: self) }

    final class Socket: AppleIDWebSocket, @unchecked Sendable {
        let inner: any AppleIDWebSocket
        let recorder: AnisetteCheckRecorder
        init(inner: any AppleIDWebSocket, recorder: AnisetteCheckRecorder) {
            self.inner = inner
            self.recorder = recorder
        }

        func send(text: String) async throws {
            if let d = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                recorder.lock.withLock {
                    if let id = d["identifier"] as? String { recorder.sessionIdentifier = id }
                    if let spim = d["spim"] { recorder.spimToServer = AnisetteCheckRecorder.bytes(spim) }
                }
            }
            try await inner.send(text: text)
        }

        func receive() async throws -> Data {
            let data = try await inner.receive()
            if let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let cpim = d["cpim"] {
                recorder.lock.withLock { recorder.cpimFromServer = AnisetteCheckRecorder.bytes(cpim) }
            }
            return data
        }
        func close() { inner.close() }
    }

    func fill(_ report: inout AnisetteCheckReport) {
        lock.withLock {
            report.appleRequests = requests
            if !identities.isEmpty {
                report.sameDeviceOnEveryRequest = Self.identityHeaders.allSatisfy { name in Set(identities.compactMap { $0[name] }).count <= 1 }
            }
            let deviceIDs = Set(identities.compactMap { $0[AnisetteDeviceInfo.deviceIDKey] })
            if let id = sessionIdentifier, let raw = Data(base64Encoded: id), raw.count == 16, deviceIDs.count == 1 {
                let uuid = raw.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                report.deviceIsSessionIdentifier = deviceIDs.first == uuid.uuidString
            }
            if let apple = spimFromApple, let sent = spimToServer { report.spimPassedUnchanged = apple == sent }
            if let server = cpimFromServer, let sent = cpimToApple { report.cpimPassedUnchanged = server == sent && cpimWasString == true }
            report.acceptLanguage = acceptLanguage
            report.country = country
        }
    }
}

/// The check itself, independent of the command line.
public enum AnisetteCheck {
    public static let ok: Int32 = 0
    /// The server is unreachable, not a v3 server, or refused by the gate.
    public static let unreachable: Int32 = 1
    public static let provisioningFailed: Int32 = 2
    public static let headersFailed: Int32 = 3
    public static let usage: Int32 = 64

    /// Why `address` may not be used, through the same gate as sign-in
    /// (`AnisetteSetup.serverAllowed` and `AnisetteServerSetting`: https,
    /// or plain http for this computer only), or nil.
    public static func refusal(_ address: String) -> String? {
        guard AnisetteSetup.serverAllowed else { return AnisetteSetup.unavailable }
        // Running the check is the acknowledgement; the address rules are sign-in's.
        return AnisetteServerSetting(address: address, acknowledged: true).problem
    }

    static func message(_ error: Error) -> String {
        switch error {
        case let e as AnisetteError: e.description
        case let e as GrandSlamError: e.description
        case let e as AppleIDNetworkError: e.description
        case let e as AppleTrustError: e.description
        case let e as WebSocketError: e.description
        default: error.localizedDescription
        }
    }

    /// Server-supplied text with anything that may be a secret replaced: runs of
    /// token-like characters (base64, hex) of 24 or more, or of 16 or more with a
    /// digit in them, and runs of 6 or more digits (a reflected code). Error codes
    /// and statuses (-29003, 503) are 5 digits or fewer and stay.
    static func redact(_ text: String) -> String {
        guard let tokens = try? NSRegularExpression(pattern: "[A-Za-z0-9+/=_-]{16,}"),
              let digits = try? NSRegularExpression(pattern: "[0-9]{6,}") else { return text }
        var out = text
        for m in tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: out) else { continue }
            if out[r].count >= 24 || out[r].contains(where: \.isNumber) { out.replaceSubrange(r, with: "<redacted>") }
        }
        return digits.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<redacted>")
    }

    /// Runs every stage against `server`. Provisioning is skipped (and said
    /// so) when `state` already holds a provisioning for this server. With
    /// `verbose`, the report also lists each request to Apple.
    public static func run(server: URL, network: any AppleIDTransport & AppleIDWebSocketFactory, state: any AnisetteStateStore,
                           saved: Bool, stateNote: String, verbose: Bool = false, http2: Bool = false) async -> AnisetteCheckReport {
        await AppleHostsTLS.$preferHTTP2.withValue(http2) {
            var report: AnisetteCheckReport
            if verbose {
                let recorder = AnisetteCheckRecorder(network)
                report = await stages(server: server, network: recorder, state: state, saved: saved, stateNote: stateNote)
                recorder.fill(&report)
            } else {
                report = await stages(server: server, network: network, state: state, saved: saved, stateNote: stateNote)
            }
            if http2 { report.http2Requested = true }
            return report
        }
    }

    static func stages(server: URL, network: any AppleIDTransport & AppleIDWebSocketFactory, state: any AnisetteStateStore,
                       saved: Bool, stateNote: String) async -> AnisetteCheckReport {
        let provider = RemoteAnisetteProvider(server: server, transport: network, sockets: network, state: state)
        var report = AnisetteCheckReport(server: server.absoluteString, state: saved ? "saved" : "memory", stateNote: stateNote)
        let clock = ContinuousClock()
        let start = clock.now
        var last = start
        func ms(_ d: Duration) -> Int { Int((d / .milliseconds(1)).rounded()) }
        func record(_ stage: AnisetteStage, _ result: AnisetteCheckReport.Result) {
            let now = clock.now
            report.steps.append(.init(stage: stage, result: result, milliseconds: result == .skipped ? 0 : ms(now - last), summary: stage.summary))
            last = now
        }
        func fail(_ stage: AnisetteStage, _ error: Error, _ code: Int32) -> AnisetteCheckReport {
            record(stage, .failed)
            report.error = redact(message(error))
            report.exitCode = code
            report.totalMilliseconds = ms(clock.now - start)
            return report
        }

        do {
            _ = try await provider.client()
            record(.clientInfo, .ok)
        } catch {
            return fail(.clientInfo, error, unreachable)
        }

        var p = provider.provisioning()
        if p.adiPb != nil, p.routingInfo != nil {
            for s in AnisetteStage.provisioning { record(s, .skipped) }
        } else {
            var running = AnisetteStage.lookup
            do {
                p = try await provider.provision(p) { done in
                    record(done, .ok)
                    running = done.next
                }
                state.save(p)
            } catch {
                return fail(running, error, provisioningFailed)
            }
        }

        do {
            let data = try await provider.headers(p)
            record(.getHeaders, .ok)
            report.headerNames = data.headers.keys.sorted()
        } catch {
            return fail(.getHeaders, error, headersFailed)
        }
        report.totalMilliseconds = ms(clock.now - start)
        return report
    }

    /// The report as the command prints it.
    public static func text(_ r: AnisetteCheckReport) -> [String] {
        var lines = ["anisette-check: \(r.server)",
                     "  The server is a third party: it sees the device data of the requests XIDE sends to Apple, never a password or code.",
                     "  provisioning state: \(r.stateNote)"]
        for s in r.steps {
            let result = s.result == .ok ? "ok" : s.result == .failed ? "FAILED" : "skipped"
            let time = s.result == .skipped ? "" : "\(s.milliseconds) ms"
            lines.append("  " + [result.padding(toLength: 8, withPad: " ", startingAt: 0),
                                 s.stage.rawValue.padding(toLength: 21, withPad: " ", startingAt: 0),
                                 String(repeating: " ", count: max(0, 7 - time.count)) + time, " ", s.summary].joined())
        }
        if r.steps.contains(where: { $0.result == .skipped }) {
            lines.append("  (provisioning skipped: this server's provisioning is already saved; --fresh runs it again in memory)")
        }
        if !r.headerNames.isEmpty { lines.append("  header names: " + r.headerNames.joined(separator: ", ")) }
        if let requests = r.appleRequests { lines += verboseLines(r, requests) }
        switch r.exitCode {
        case Self.ok: lines.append("anisette-check: ok in \(r.totalMilliseconds) ms")
        case Self.unreachable: lines.append("anisette-check: the server cannot be used: \(r.error ?? "")")
        case Self.provisioningFailed: lines.append("anisette-check: provisioning failed: \(r.error ?? "")")
        default: lines.append("anisette-check: headers failed: \(r.error ?? "")")
        }
        return lines
    }

    static func verboseLines(_ r: AnisetteCheckReport, _ requests: [AppleRequestLog]) -> [String] {
        var lines = ["  requests to Apple (--verbose; names only, never values):"]
        if requests.isEmpty { lines.append("    none (provisioning was skipped or stopped before Apple)") }
        for (i, q) in requests.enumerated() {
            var answer = q.status.map { "\($0)" } ?? "no answer"
            if let ec = q.ec { answer += ", Status ec \(ec)" + (q.em.map { ", em \"\($0)\"" } ?? "") }
            if let e = q.error, q.status == nil { answer += ": \(e)" }
            lines.append("    \(i + 1). \(q.method) \(q.host)\(q.path) → \(answer)")
            lines.append("       headers set by XIDE: " + q.headerNames.joined(separator: ", "))
            if let wire = q.wireHeaderNames {
                lines.append("       sent by libcurl\(q.wireProtocol.map { " (\($0))" } ?? ""): " + wire.joined(separator: ", "))
            }
            if let keys = q.bodyKeys { lines.append("       body keys: " + (keys.isEmpty ? "none" : keys.joined(separator: ", "))) }
        }
        func yesNo(_ b: Bool?) -> String { b.map { $0 ? "yes" : "NO" } ?? "not known" }
        lines.append("    the same X-Mme-Device-Id, X-MMe-Client-Info and X-Apple-I-MD-LU on every request to Apple: \(yesNo(r.sameDeviceOnEveryRequest))")
        lines.append("    X-Mme-Device-Id is the UUID the provisioning session got as its identifier: \(yesNo(r.deviceIsSessionIdentifier))")
        lines.append("    the spim the server got is Apple's (same bytes): \(yesNo(r.spimPassedUnchanged))")
        lines.append("    the cpim Apple got is the server's (same bytes, base64 text in a <string>): \(yesNo(r.cpimPassedUnchanged))")
        if r.acceptLanguage != nil || r.country != nil {
            lines.append("    provisioning requests' Accept-Language \(r.acceptLanguage ?? "(none)"), X-MMe-Country \(r.country ?? "(none)")")
        }
        if r.http2Requested == true { lines.append("    --http2: libcurl was asked for HTTP/2 over TLS (the \"sent by libcurl\" lines show what Apple chose)") }
        return lines
    }

    public static func json(_ r: AnisetteCheckReport) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(r)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// `ycode appleid …`.
public enum AppleIDCLI {
    public static let usage = """
    usage: ycode appleid anisette-check --server <url> [--json] [--fresh] [--verbose]
      Checks an anisette v3 server as Apple Account sign-in uses it: client info, the provisioning
      session (Apple's requests sent by XIDE), one set of headers. Prints each stage's time and the
      header names, never their values. The address is https://, or http:// on this computer only.
      --fresh   provision again, in memory only, even when this server's provisioning is saved
      --json    the report as JSON
      --verbose each request to Apple: method, path, header names, the request's property-list
                key names, the HTTP status and Apple's Status (ec, em); never a value
      Exit status: 0 ok; 1 unreachable, not a v3 server, or refused; 2 provisioning failed;
      3 headers failed; 64 usage.
    usage: ycode appleid teams [--account <apple id>]
      Reads a signed-in Apple Account's teams again, without signing in: the stored token and the
      saved anisette server. Saves them to the account and the Team pop-up's cache and prints
      "<n> teams", then each team's name and ID (and its status when it is not active).
      --account the account to read (needed when several are signed in)
      The sign-in log (standard error) shows the answer's shape. Exit status: 0 ok (also when Apple
      lists no teams); 1 no such account or the request failed; 64 usage.
    """

    public static func run(_ args: [String]) -> Int32 {
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var code: Int32 = 1 }
        let box = Box()
        Task.detached {
            box.code = await runAsync(args, accounts: { .user() }, network: URLSessionAppleIDTransport(),
                                      out: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
                                      err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
            done.signal()
        }
        done.wait()
        return box.code
    }

    /// The command with its parts passed in (tests pass fakes).
    public static func runAsync(_ args: [String], accounts: () -> AppleIDAccounts, network: any AppleIDTransport & AppleIDWebSocketFactory,
                                teamCache: () -> ProvisioningTeamCache = { .user() },
                                out: (String) -> Void, err: (String) -> Void) async -> Int32 {
        if args.contains("--help") || args.contains("-h") {
            out(usage)
            return AnisetteCheck.ok
        }
        if args.first == "teams" {
            return await teams(Array(args.dropFirst()), accounts: accounts(), teamCache: teamCache(), out: out, err: err)
        }
        guard args.first == "anisette-check" else {
            err(usage)
            return AnisetteCheck.usage
        }
        let rest = Array(args.dropFirst())
        // --http2 is hidden: an experiment for the live check (AppleHostsTLS.preferHTTP2).
        let known: Set = ["--server", "--json", "--fresh", "--verbose", "--http2"]
        guard let i = rest.firstIndex(of: "--server"), i + 1 < rest.count,
              rest.enumerated().allSatisfy({ known.contains($0.element) || $0.offset == i + 1 }) else {
            err(usage)
            return AnisetteCheck.usage
        }
        let address = rest[i + 1]
        let json = rest.contains("--json")
        if let refusal = AnisetteCheck.refusal(address) {
            var r = AnisetteCheckReport(server: address, state: "memory", stateNote: "not used")
            r.error = refusal
            r.exitCode = AnisetteCheck.unreachable
            out(json ? AnisetteCheck.json(r) : "anisette-check: refused: \(refusal)")
            return r.exitCode
        }
        let server = AnisetteServerSetting(address: address, acknowledged: true).url!
        let choice = state(for: server, accounts: accounts(), fresh: rest.contains("--fresh"))
        let r = await AnisetteCheck.run(server: server, network: network, state: choice.store, saved: choice.saved, stateNote: choice.note,
                                        verbose: rest.contains("--verbose"), http2: rest.contains("--http2"))
        if json { out(AnisetteCheck.json(r)) } else { AnisetteCheck.text(r).forEach(out) }
        return r.exitCode
    }

    /// `ycode appleid teams [--account <apple id>]`: reads the stored account's teams
    /// again with its token and the saved anisette server, and saves them.
    static func teams(_ args: [String], accounts: AppleIDAccounts, teamCache: ProvisioningTeamCache,
                      out: (String) -> Void, err: (String) -> Void) async -> Int32 {
        var rest = args
        var named: String?
        if let i = rest.firstIndex(of: "--account") {
            guard i + 1 < rest.count else {
                err(usage)
                return AnisetteCheck.usage
            }
            named = rest[i + 1]
            rest.removeSubrange(i...(i + 1))
        }
        guard rest.isEmpty else {
            err(usage)
            return AnisetteCheck.usage
        }
        let stored = accounts.accounts()
        let appleID: String
        if let named {
            guard let a = accounts.account(named) else {
                err("ycode appleid teams: no Apple Account \(named) is signed in. Sign in in Settings › Accounts.")
                return 1
            }
            appleID = a.appleID
        } else if stored.count == 1 {
            appleID = stored[0].appleID
        } else if stored.isEmpty {
            err("ycode appleid teams: no Apple Account is signed in. Sign in in Settings › Accounts.")
            return 1
        } else {
            err("ycode appleid teams: several Apple Accounts are signed in; name one with --account: "
                + stored.map(\.appleID).joined(separator: ", "))
            return AnisetteCheck.usage
        }
        do {
            let account = try await accounts.refresh(appleID)
            let teams = AppleIDAccountProvider.teams(of: account)
            try? teamCache.set(teams, account: account.appleID)
            if teams.isEmpty {
                out("0 teams: Apple's developer services listed no teams for this account.")
                return 0
            }
            out("\(teams.count) team\(teams.count == 1 ? "" : "s")")
            for (t, d) in zip(teams, account.teams) {
                let status = d.status.isEmpty || d.status.lowercased() == "active" ? "" : "\t(\(d.status))"
                out("\(t.menuTitle)\t\(t.id)\(status)")
            }
            return 0
        } catch {
            err("ycode appleid teams: " + AppleIDErrorText.message(for: error))
            return 1
        }
    }

    /// Where the check keeps the provisioning: sign-in's store when Settings
    /// ▸ Accounts uses this server, else memory.
    static func state(for server: URL, accounts: AppleIDAccounts, fresh: Bool) -> (store: any AnisetteStateStore, saved: Bool, note: String) {
        if fresh { return (MemoryAnisetteState(), false, "in memory only (--fresh); nothing is saved") }
        guard let configured = accounts.anisetteServer?.url else {
            return (MemoryAnisetteState(), false, "in memory only: Settings › Accounts has no anisette server yet, "
                + "and choosing one there starts a new provisioning")
        }
        guard configured.absoluteString == server.absoluteString else {
            return (MemoryAnisetteState(), false, "in memory only: Settings › Accounts uses another anisette server, "
                + "whose saved provisioning stays as it is")
        }
        return (accounts.anisetteState, true, "kept where sign-in keeps it (\(accounts.secrets.name)), for this server")
    }
}
