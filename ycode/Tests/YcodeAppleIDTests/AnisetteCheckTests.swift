import Foundation
import Testing
@testable import YcodeAppleID
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The fakes of `Fakes.swift`, with answers a test can replace (nothing reaches the network).
final class ScriptedNetwork: AppleIDTransport, AppleIDWebSocketFactory, @unchecked Sendable {
    let base = FakeNetwork()
    /// An answer for a request, or nil to let the fakes answer; may throw (an unreachable server).
    var answer: (@Sendable (URLRequest) throws -> (Int, Data)?)?
    /// The provisioning session's messages, when the anisette fake's own script is replaced.
    var socketReplies: [String]?
    /// Opens a real WebSocket instead (AnisetteWebSocketTests' loopback server).
    var opener: (@Sendable (URL) async throws -> any AppleIDWebSocket)?

    init() {
        base.grandSlam = FakeGrandSlam(appleID: "dev@example.com", password: "unused")
        base.anisetteServer = FakeAnisetteServer()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let answer, let (status, body) = try answer(request) {
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!)
        }
        return try await base.send(request)
    }

    func open(_ url: URL) async throws -> any AppleIDWebSocket {
        if let opener { return try await opener(url) }
        if let socketReplies { return ScriptedSocket(socketReplies) }
        return try await base.open(url)
    }
}

final class ScriptedSocket: AppleIDWebSocket, @unchecked Sendable {
    let replies: [String]
    var sent = 0
    init(_ replies: [String]) { self.replies = replies }
    func send(text: String) async throws { sent += 1 }
    func receive() async throws -> Data { Data((sent < replies.count ? replies[sent] : "{}").utf8) }
    func close() {}
}

/// `ycode appleid anisette-check` against the fake anisette and GrandSlam servers.
@Suite(.serialized) struct AnisetteCheckTests {
    static let server = "https://anisette.test"

    struct Run {
        var code: Int32
        var out: [String]
        var err: [String]
        var text: String { out.joined(separator: "\n") }
    }

    static func run(_ args: [String], _ net: any AppleIDTransport & AppleIDWebSocketFactory, accounts: AppleIDAccounts) async -> Run {
        var out: [String] = []
        var err: [String] = []
        let code = await AppleIDCLI.runAsync(args, accounts: { accounts }, network: net, out: { out.append($0) }, err: { err.append($0) })
        return Run(code: code, out: out, err: err)
    }

    static func accounts(_ dir: URL, _ net: any AppleIDTransport & AppleIDWebSocketFactory) -> AppleIDAccounts {
        AppleIDAccounts(directory: dir, secrets: MemorySecretStore(), transport: net)
    }

    /// Values the fakes hand out; none may appear in the output.
    static let secretValues = [Data("MID".utf8).base64EncodedString(), Data("OTP1".utf8).base64EncodedString(), "17106176",
                               "iMac20,2", "akd/1.0", Data("ADI-PB".utf8).base64EncodedString()]

    func line(_ r: Run, _ stage: AnisetteStage) -> String? { r.out.first { $0.contains(" \(stage.rawValue) ") } }

    @Test func everyStageWithTimesAndHeaderNamesOnly() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        let r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        // YCODE_ANISETTE_CHECK_PRINT=1 shows the output (docs/APPLE-ACCOUNT-LINUX.md quotes it).
        if ProcessInfo.processInfo.environment["YCODE_ANISETTE_CHECK_PRINT"] == "1" { print(r.text) }
        #expect(r.code == 0)
        for stage in AnisetteStage.allCases {
            let l = try #require(line(r, stage), "a line for \(stage.rawValue)")
            #expect(l.trimmingCharacters(in: .whitespaces).hasPrefix("ok") && l.contains(" ms "), "\(l)")
        }
        let names = try #require(r.out.first { $0.contains("header names:") })
        for name in ["X-Apple-I-MD", "X-Apple-I-MD-M", "X-Apple-I-MD-RINFO", "X-Apple-I-MD-LU", "X-Apple-I-Client-Time", "X-Mme-Device-Id"] {
            #expect(names.contains(name), "\(name)")
        }
        for value in Self.secretValues { #expect(!r.text.contains(value), "a header value was printed: \(value)") }
        #expect(r.text.contains("in memory only") && r.out.last?.hasPrefix("anisette-check: ok in ") == true)
        // The WebSocket half went to the anisette server, Apple's half through Ycode's transport.
        #expect(net.base.anisetteServer?.provisioned == true)
        #expect(net.base.requests.map(\.url.lastPathComponent) == ["client_info", "lookup", "startMachineProvisioning", "finishMachineProvisioning", "get_headers"])
    }

    @Test func jsonReport() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        let r = await Self.run(["anisette-check", "--json", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        #expect(r.code == 0)
        let report = try JSONDecoder().decode(AnisetteCheckReport.self, from: Data(r.text.utf8))
        #expect(report.steps.map(\.stage) == AnisetteStage.allCases && report.steps.allSatisfy { $0.result == .ok })
        #expect(report.exitCode == 0 && report.error == nil && report.state == "memory" && report.server == Self.server)
        #expect(report.headerNames == report.headerNames.sorted() && report.headerNames.contains("X-Apple-I-MD"))
        for value in Self.secretValues { #expect(!r.text.contains(value), "a header value was in the JSON: \(value)") }
    }

    @Test func theGateIsSignIns() async {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        for address in ["http://anisette.test", "ftp://anisette.test", "anisette.test"] {
            let r = await Self.run(["anisette-check", "--server", address], net, accounts: Self.accounts(dir, net))
            #expect(r.code == 1 && r.text.hasPrefix("anisette-check: refused:"), "\(address): \(r.text)")
        }
        #expect(net.base.requests.isEmpty, "a refused server is never asked")
        #expect(AnisetteCheck.refusal("http://127.0.0.1:6969") == nil && AnisetteCheck.refusal("http://localhost:6969") == nil)
        #expect(AnisetteCheck.refusal("http://192.0.2.1:6969")?.contains("https") == true)
    }

    @Test func unreachableOrNotAnAnisetteServerExits1() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        net.answer = { r in
            if r.url?.host == "anisette.test" { throw URLError(.cannotConnectToHost) }
            return nil
        }
        var r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        #expect(r.code == 1 && line(r, .clientInfo)?.contains("FAILED") == true && line(r, .lookup) == nil)
        #expect(r.out.last?.hasPrefix("anisette-check: the server cannot be used: ") == true)
        // The legacy v1 answer of a v3 server is irrelevant; a 500 on client_info is not.
        net.answer = { r in r.url?.lastPathComponent == "client_info" ? (500, Data()) : nil }
        r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        #expect(r.code == 1 && r.text.contains("client_info answered 500"))
    }

    @Test func provisioningRefusedByTheServerExits2WithItsMessage() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        net.socketReplies = [#"{"result":"GiveIdentifier"}"#, #"{"result":"StartProvisioningError","message":"ADI error -45061"}"#]
        let r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        #expect(r.code == 2)
        #expect(line(r, .startProvisioning)?.contains("ok") == true && line(r, .session)?.contains("FAILED") == true)
        #expect(line(r, .getHeaders) == nil)
        #expect(r.out.last?.hasPrefix("anisette-check: provisioning failed: ") == true && r.text.contains("StartProvisioningError: ADI error -45061"))
    }

    @Test func provisioningRefusedByAppleExits2WithApplesMessage() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        net.answer = { r in
            r.url?.lastPathComponent == "finishMachineProvisioning"
                ? (200, FakeNetwork.plist(["Response": ["Status": ["ec": -45061, "em": "This device could not be provisioned."]]])) : nil
        }
        let r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        #expect(r.code == 2 && line(r, .finishProvisioning)?.contains("FAILED") == true)
        #expect(r.text.contains("This device could not be provisioned. (-45061)"))
    }

    @Test func headersRefusedExits3() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        net.answer = { r in
            r.url?.lastPathComponent == "get_headers" ? (200, FakeNetwork.json(["result": "GetHeadersError", "message": "unknown device"])) : nil
        }
        let r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: Self.accounts(dir, net))
        #expect(r.code == 3 && line(r, .sessionResult)?.contains("ok") == true && line(r, .getHeaders)?.contains("FAILED") == true)
        #expect(r.out.last == "anisette-check: headers failed: The anisette server answered with an error: unknown device")
        #expect(!r.text.contains("header names:"))
    }

    /// The server Settings ▸ Accounts uses: the provisioning goes where sign-in keeps it, and is reused.
    @Test func signInsServerKeepsAndReusesItsProvisioning() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        let accounts = Self.accounts(dir, net)
        try accounts.setAnisetteServer(AnisetteServerSetting(address: Self.server, acknowledged: true))
        var r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: accounts)
        #expect(r.code == 0 && r.text.contains("kept where sign-in keeps it (memory), for this server"))
        let saved = try #require(accounts.anisetteState.load())
        #expect(saved.server == Self.server && saved.adiPb == Data("ADI-PB".utf8) && saved.routingInfo == 17_106_176)

        r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: accounts)
        #expect(r.code == 0 && AnisetteStage.provisioning.allSatisfy { line(r, $0)?.contains("skipped") == true })
        #expect(r.text.contains("provisioning skipped") && net.base.anisetteServer?.messages.count == 3)

        // --fresh provisions again, in memory: the saved provisioning stays.
        net.base.anisetteServer = FakeAnisetteServer()
        r = await Self.run(["anisette-check", "--fresh", "--server", Self.server], net, accounts: accounts)
        #expect(r.code == 0 && r.text.contains("--fresh") && net.base.anisetteServer?.provisioned == true)
        #expect(accounts.anisetteState.load() == saved)
    }

    @Test func anotherServersProvisioningIsLeftAlone() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        let accounts = Self.accounts(dir, net)
        try accounts.setAnisetteServer(AnisetteServerSetting(address: "https://other.test", acknowledged: true))
        let theirs = AnisetteProvisioning(routingInfo: 1, adiPb: Data([1, 2]), server: "https://other.test")
        accounts.anisetteState.save(theirs)
        let r = await Self.run(["anisette-check", "--server", Self.server], net, accounts: accounts)
        #expect(r.code == 0 && r.text.contains("uses another anisette server"))
        #expect(accounts.anisetteState.load() == theirs)
    }

    @Test func usage() async {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = ScriptedNetwork()
        for args in [[], ["anisette-check"], ["anisette-check", "--server"], ["anisette-check", "--server", Self.server, "--loud"], ["other"]] {
            let r = await Self.run(args, net, accounts: Self.accounts(dir, net))
            #expect(r.code == 64 && r.out.isEmpty && r.err.first?.hasPrefix("usage: ycode appleid") == true, "\(args)")
        }
        let help = await Self.run(["--help"], net, accounts: Self.accounts(dir, net))
        #expect(help.code == 0 && help.text.contains("Exit status"))
        #expect(net.base.requests.isEmpty)
    }
}

#if !os(Windows) // a server with POSIX sockets
/// A TCP listener on 127.0.0.1 (an ephemeral port), standing in for a local anisette server.
final class FakeLocalListener: @unchecked Sendable {
    enum Mode { case anisette, notAnisette, silent }

    let fd: Int32
    let port: UInt16
    let mode: Mode
    let lock = NSLock()
    var stopped = false
    var held: [Int32] = []
    var thread: Thread?

    var address: String { "http://127.0.0.1:\(port)" }

    init(_ mode: Mode) throws {
        self.mode = mode
        #if os(Linux)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let s = socket(AF_INET, stream, 0)
        guard s >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) } }
        guard bound == 0, listen(s, 8) == 0 else {
            close(s)
            throw POSIXError(.EADDRINUSE)
        }
        var out = sockaddr_in()
        var len = size
        _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        fd = s
        port = UInt16(bigEndian: out.sin_port)
        let t = Thread { [self] in serve() }
        thread = t
        t.start()
    }

    func serve() {
        while !lock.withLock({ stopped }) {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 50) > 0 else { continue }
            let c = accept(fd, nil, nil)
            guard c >= 0 else { continue }
            var buffer = [UInt8](repeating: 0, count: 4096)
            _ = read(c, &buffer, buffer.count)
            let body: String
            switch mode {
            case .silent:
                lock.withLock { held.append(c) }
                continue
            case .anisette: body = #"{"client_info":"<a client>","user_agent":"an agent"}"#
            case .notAnisette: body = "hello"
            }
            let answer = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            _ = answer.withCString { write(c, $0, strlen($0)) }
            close(c)
        }
    }

    func stop() {
        let fds = lock.withLock { () -> [Int32] in
            stopped = true
            defer { held = [] }
            return held
        }
        while thread?.isFinished == false { usleep(10_000) }
        for c in fds { close(c) }
        close(fd)
    }
}

/// Time for answers that must come (the test process's other suites load the machine);
/// the 300 ms limit itself is checked with a listener that never answers.
let probeTime: Duration = .seconds(5)

/// The sign-in sheet's suggestion of a local anisette server (both IDEs share the model).
@MainActor @Suite(.serialized) struct LocalAnisetteSuggestionTests {
    func model(_ dir: URL) -> AppleIDSignInModel {
        AppleIDSignInModel(accounts: AppleIDAccounts(directory: dir, secrets: MemorySecretStore(), transport: FakeNetwork()))
    }

    @Test func offInTestProcessesUnlessGiven() {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(AppleIDSignInModel.defaultLocalServerProbe == nil && model(dir).localServerProbe == nil)
        #expect(AnisetteLocalServer.address == "http://127.0.0.1:6969" && AnisetteLocalServer.timeout == .milliseconds(300))
    }

    @Test func theProbeAsksTheLocalServer() async throws {
        let anisette = try FakeLocalListener(.anisette)
        defer { anisette.stop() }
        #expect(await AnisetteLocalServer.answers(URL(string: anisette.address)!, timeout: probeTime))
        let other = try FakeLocalListener(.notAnisette)
        defer { other.stop() }
        #expect(await !AnisetteLocalServer.answers(URL(string: other.address)!, timeout: probeTime), "a server that is not an anisette server")
        let silent = try FakeLocalListener(.silent)
        defer { silent.stop() }
        let started = ContinuousClock.now
        #expect(await !AnisetteLocalServer.answers(URL(string: silent.address)!), "no answer within 300 ms")
        #expect(ContinuousClock.now - started < .milliseconds(1500))
        let gone = try FakeLocalListener(.anisette)
        let closed = gone.address
        gone.stop()
        #expect(await !AnisetteLocalServer.answers(URL(string: closed)!, timeout: probeTime), "nothing listening")
    }

    @Test func theSheetPrefillsTheAddressAndLeavesTheTickOff() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let listener = try FakeLocalListener(.anisette)
        defer { listener.stop() }
        let url = URL(string: listener.address)!
        // The field starts with the self-run server's address (spec §4): a server answering at 6969 doesn't replace it.
        let prefilled = model(dir)
        prefilled.localServerProbe = { _ in await AnisetteLocalServer.answers(url, timeout: probeTime) }
        #expect(prefilled.chooseKind())
        await prefilled.suggestion?.value
        #expect(prefilled.serverAddress == AnisetteServers.defaultAddress && !prefilled.serverAcknowledged)

        // With the field emptied, a local server answering fills it in.
        let m = model(dir)
        m.serverAddress = ""
        m.localServerProbe = { _ in await AnisetteLocalServer.answers(url, timeout: probeTime) }
        #expect(m.chooseKind())
        await m.suggestion?.value
        #expect(m.serverAddress == AnisetteLocalServer.address && !m.serverAcknowledged)
        m.appleID = "dev@example.com"
        m.password = "pw"
        #expect(!m.canSignIn && m.credentialsProblem?.contains("third party") == true, "the tick is still required")
        m.serverAcknowledged = true
        #expect(m.canSignIn)

        // The probe's own address works the same (suggestLocalServer(at:)).
        let n = model(dir)
        n.serverAddress = ""
        n.localServerProbe = { await AnisetteLocalServer.answers($0, timeout: probeTime) }
        n.stage = .credentials
        #expect(await n.suggestLocalServer(at: listener.address))
        #expect(n.serverAddress == listener.address && !n.serverAcknowledged)
    }

    @Test func noSuggestionWhenSomethingIsThereOrNothingAnswers() async throws {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let listener = try FakeLocalListener(.anisette)
        defer { listener.stop() }
        let url = URL(string: listener.address)!

        // A server the user chose earlier stays.
        let accounts = AppleIDAccounts(directory: dir, secrets: MemorySecretStore(), transport: FakeNetwork())
        try accounts.setAnisetteServer(AnisetteServerSetting(address: "https://anisette.example.com", acknowledged: true))
        let m = AppleIDSignInModel(accounts: accounts)
        m.localServerProbe = { _ in await AnisetteLocalServer.answers(url, timeout: probeTime) }
        m.chooseKind()
        await m.suggestion?.value
        #expect(m.serverAddress == "https://anisette.example.com" && !m.serverAcknowledged)

        // Typing started: no change.
        let empty = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: empty) }
        let typed = model(empty)
        typed.serverAddress = ""
        typed.localServerProbe = { _ in await AnisetteLocalServer.answers(url, timeout: probeTime) }
        typed.stage = .credentials
        typed.appleID = "dev@example.com"
        #expect(await !typed.suggestLocalServer() && typed.serverAddress.isEmpty)

        // Nothing answering in time, or no probe: the field stays empty.
        let silent = try FakeLocalListener(.silent)
        defer { silent.stop() }
        let quiet = model(empty)
        quiet.serverAddress = ""
        quiet.localServerProbe = { _ in await AnisetteLocalServer.answers(URL(string: silent.address)!) }
        quiet.chooseKind()
        await quiet.suggestion?.value
        #expect(quiet.serverAddress.isEmpty)
        let none = model(empty)
        none.serverAddress = ""
        none.chooseKind()
        await none.suggestion?.value
        #expect(none.serverAddress.isEmpty)
    }
}
#endif
