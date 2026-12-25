import Crypto
import Foundation
import Testing
@testable import YcodeAppleID
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Remembers the identifier the provisioning session got (the fake anisette server's socket underneath).
final class IdentifierSocket: AppleIDWebSocket, @unchecked Sendable {
    let inner: any AppleIDWebSocket
    let lock = NSLock()
    var identifier: String?
    init(_ inner: any AppleIDWebSocket) { self.inner = inner }
    func send(text: String) async throws {
        if let d = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let id = d["identifier"] as? String {
            lock.withLock { identifier = id }
        }
        try await inner.send(text: text)
    }
    func receive() async throws -> Data { try await inner.receive() }
    func close() { inner.close() }
}

/// GrandSlam's two provisioning requests against xtool's (MIT) as the
/// reference, and `anisette-check --verbose`.
@Suite(.serialized) struct AnisetteProvisioningRequestTests {
    static let clientInfo = "<iMac20,2> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>"
    static let userAgent = "akd/1.0 CFNetwork/1404.0.5 Darwin/22.3.0"

    func check(_ args: [String], _ net: ScriptedNetwork) async -> (AnisetteCheckTests.Run, IdentifierSocket?) {
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        final class Holder: @unchecked Sendable { var socket: IdentifierSocket? }
        let holder = Holder()
        let base = net.base
        net.opener = { url in
            let s = IdentifierSocket(try await base.open(url))
            holder.socket = s
            return s
        }
        let r = await AnisetteCheckTests.run(args, net, accounts: AnisetteCheckTests.accounts(dir, net))
        return (r, holder.socket)
    }

    /// Would have caught the live 401's suspects: every property of the start and finish requests the
    /// orchestrator listed, against xtool's requests, and the same device on both.
    @Test func startAndFinishAreXtoolsRequestsForOneDevice() async throws {
        let net = ScriptedNetwork()
        let (r, socket) = await check(["anisette-check", "--server", AnisetteCheckTests.server], net)
        #expect(r.code == 0, "\(r.out) \(r.err)")
        let apple = net.base.requests.filter { $0.url.host == "gsa.apple.com" }
        #expect(apple.map(\.url.path) == ["/grandslam/GsService2/lookup", "/grandslam/MidService/startMachineProvisioning",
                                          "/grandslam/MidService/finishMachineProvisioning"])
        // The bag's URLs, as the fake lookup gives them.
        let start = try #require(apple.first { $0.url.absoluteString == "https://gsa.apple.com/grandslam/MidService/startMachineProvisioning" })
        let finish = try #require(apple.first { $0.url.absoluteString == "https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning" })

        let identifier = try #require(socket?.lock.withLock { socket?.identifier })
        let raw = try #require(Data(base64Encoded: identifier))
        #expect(raw.count == 16)
        let uuid = raw.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        let lu = SHA256.hash(data: Data(uuid.uuidString.utf8)).map { String(format: "%02X", $0) }.joined()

        for q in [start, finish] {
            #expect(q.method == "POST")
            #expect(q.headers["Content-Type"] == "text/x-xml-plist")
            #expect(q.headers["Accept"] == "*/*")
            #expect(q.headers["Accept-Language"] == "en_US")
            #expect(q.headers["User-Agent"] == Self.userAgent, "the akd User-Agent from client_info")
            #expect(q.headers["X-MMe-Client-Info"] == Self.clientInfo)
            #expect(q.headers["X-Mme-Device-Id"] == uuid.uuidString, "the device is the session's identifier")
            #expect(q.headers["X-Apple-I-MD-LU"] == lu)
            // Not provisioned yet: no one-time password or machine ID.
            #expect(q.headers["X-Apple-I-MD"] == nil && q.headers["X-Apple-I-MD-M"] == nil)
        }
        for name in ["X-Mme-Device-Id", "X-MMe-Client-Info", "X-Apple-I-MD-LU", "User-Agent"] {
            #expect(start.headers[name] == finish.headers[name], "\(name)")
        }
        func body(_ q: SeenRequest) throws -> [String: Any] {
            try #require(try PropertyListSerialization.propertyList(from: q.body, format: nil) as? [String: Any])
        }
        let startBody = try body(start), finishBody = try body(finish)
        #expect(Set(startBody.keys) == ["Header", "Request"] && Set(finishBody.keys) == ["Header", "Request"])
        #expect((startBody["Header"] as? [String: Any])?.isEmpty == true && (startBody["Request"] as? [String: Any])?.isEmpty == true)
        #expect((finishBody["Header"] as? [String: Any])?.isEmpty == true)
        let request = try #require(finishBody["Request"] as? [String: Any])
        #expect(Set(request.keys) == ["cpim"])
        #expect(request["cpim"] as? String == Data("CPIM".utf8).base64EncodedString(), "the cpim from the session's GiveEndProvisioningData")
        #expect(String(decoding: finish.body, as: UTF8.self).hasPrefix("<?xml"), "an XML property list")
    }

    @Test func aRefusalCarriesApplesStatus() async throws {
        let net = ScriptedNetwork()
        net.answer = { r in
            guard r.url?.lastPathComponent == "finishMachineProvisioning" else { return nil }
            return (401, FakeNetwork.plist(["Response": ["Status": ["ec": -45061, "em": "Your session has expired."]]]))
        }
        let (r, _) = await check(["anisette-check", "--server", AnisetteCheckTests.server], net)
        // The fakes keep each conversation's state: a new network per run.
        #expect(r.code == AnisetteCheck.provisioningFailed)
        #expect(r.out.last == "anisette-check: provisioning failed: Provisioning with the anisette server failed: "
            + "gsa.apple.com answered 401 (-45061: Your session has expired.)", "\(r.out)")
        // A bare 401 stays as it was.
        let bareNet = ScriptedNetwork()
        bareNet.answer = { r in r.url?.lastPathComponent == "finishMachineProvisioning" ? (401, Data()) : nil }
        let (bare, _) = await check(["anisette-check", "--server", AnisetteCheckTests.server], bareNet)
        #expect(bare.out.last?.hasSuffix("gsa.apple.com answered 401") == true, "\(bare.out)")
    }

    @Test func verboseNamesEachRequestToAppleWithoutValues() async throws {
        let token = String(repeating: "QUJD", count: 10)
        func network() -> ScriptedNetwork {
            let net = ScriptedNetwork()
            net.answer = { r in
                guard r.url?.lastPathComponent == "finishMachineProvisioning" else { return nil }
                return (401, FakeNetwork.plist(["Response": ["Status": ["ec": -45061, "em": "refused \(token)"]]]))
            }
            return net
        }
        let (r, socket) = await check(["anisette-check", "--server", AnisetteCheckTests.server, "--verbose"], network())
        #expect(r.code == AnisetteCheck.provisioningFailed)
        let text = r.out.joined(separator: "\n")
        if ProcessInfo.processInfo.environment["YCODE_ANISETTE_CHECK_PRINT"] == "1" { print(text) }
        #expect(text.contains("  requests to Apple (--verbose; names only, never values):"))
        #expect(text.contains("    1. GET gsa.apple.com/grandslam/GsService2/lookup → 200"))
        #expect(text.contains("    2. POST gsa.apple.com/grandslam/MidService/startMachineProvisioning → 200, Status ec 0"))
        #expect(text.contains("    3. POST gsa.apple.com/grandslam/MidService/finishMachineProvisioning → 401, Status ec -45061, em \"refused <redacted>\""))
        // Header names are case-insensitive; Foundation on Linux title-cases them (X-Apple-I-Md-Lu).
        let lower = text.lowercased()
        #expect(lower.contains("       headers set by ycode: accept, accept-language, content-type, user-agent, x-apple-i-md-lu, x-mme-client-info, x-mme-device-id")
                || lower.contains("       headers set by ycode: accept, accept-language, content-type, user-agent, x-apple-i-md-lu, x-mme-client-info, x-mme-country, x-mme-device-id"),
                "\(text)")
        #expect(text.contains("       body keys: Header{}, Request{}"))
        #expect(text.contains("       body keys: Header{}, Request{cpim}"))
        #expect(text.contains("on every request to Apple: yes"))
        #expect(text.contains("got as its identifier: yes"))
        #expect(text.contains("the spim the server got is Apple's (same bytes): yes"))
        #expect(text.contains("the cpim Apple got is the server's (same bytes, base64 text in a <string>): yes"))
        #expect(text.contains("    provisioning requests' Accept-Language en_US, X-MMe-Country "))
        #expect(r.out.last == "anisette-check: provisioning failed: Provisioning with the anisette server failed: "
            + "gsa.apple.com answered 401 (-45061: refused <redacted>)")
        // No value: not the device, the client info, the user agent, the cpim, the token.
        let id = try #require(socket?.lock.withLock { socket?.identifier })
        let uuid = try #require(Data(base64Encoded: id)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        for secret in AnisetteCheckTests.secretValues + [uuid.uuidString, id, Data("CPIM".utf8).base64EncodedString(), Data("SPIM".utf8).base64EncodedString(), token] {
            #expect(!text.contains(secret), "\(secret)")
        }

        let (j, _) = await check(["anisette-check", "--server", AnisetteCheckTests.server, "--verbose", "--json"], network())
        let report = try JSONDecoder().decode(AnisetteCheckReport.self, from: Data(j.out.joined().utf8))
        let requests = try #require(report.appleRequests)
        try #require(requests.count == 3)
        #expect(requests.map(\.status) == [200, 200, 401] && requests.map(\.ec) == [nil, 0, -45061])
        #expect(requests[2].bodyKeys == ["Header{}", "Request{cpim}"] && report.sameDeviceOnEveryRequest == true && report.deviceIsSessionIdentifier == true)
        #expect(!j.out.joined().contains(uuid.uuidString))

        // Without --verbose, none of it.
        let (plain, _) = await check(["anisette-check", "--server", AnisetteCheckTests.server, "--json"], network())
        #expect(!plain.out.joined().contains("appleRequests"))
    }

    /// Apple's spim and the server's cpim go on as standard base64 of the same bytes, as
    /// xtool sends them (it decodes and re-encodes both): a line break one side added
    /// doesn't reach the other, and the cpim is a plist <string>, never <data>.
    @Test func spimAndCpimPassAsTheSameBytes() async throws {
        let net = ScriptedNetwork()
        net.answer = { r in
            guard r.url?.lastPathComponent == "startMachineProvisioning" else { return nil }
            return (200, FakeNetwork.plist(["Response": ["Status": ["ec": 0], "spim": "U1BJ\nTQ=="]]))   // "SPIM", with a line break
        }
        final class Rewriting: AppleIDWebSocket, @unchecked Sendable {
            let inner: any AppleIDWebSocket
            let lock = NSLock()
            var sent: [String] = []
            init(_ inner: any AppleIDWebSocket) { self.inner = inner }
            func send(text: String) async throws {
                lock.withLock { sent.append(text) }
                try await inner.send(text: text)
            }
            func receive() async throws -> Data {
                // The server's cpim ("CPIM"), with a line break.
                let text = String(decoding: try await inner.receive(), as: UTF8.self)
                return Data(text.replacingOccurrences(of: #""cpim":"Q1BJTQ==""#, with: #""cpim":"Q1BJ\r\nTQ==""#).utf8)
            }
            func close() { inner.close() }
        }
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var socket: Rewriting?
        }
        let box = Box()
        let base = net.base
        net.opener = { url in
            let s = Rewriting(try await base.open(url))
            box.lock.withLock { box.socket = s }
            return s
        }
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = await AnisetteCheckTests.run(["anisette-check", "--server", AnisetteCheckTests.server, "--verbose"], net,
                                             accounts: AnisetteCheckTests.accounts(dir, net))
        #expect(r.code == 0, "\(r.out)")
        let socket = try #require(box.lock.withLock { box.socket })
        let sent = socket.lock.withLock { socket.sent }
        #expect(sent.contains(#"{"spim":"U1BJTQ=="}"#), "\(sent)")
        let finish = try #require(net.base.requests.first { $0.url.lastPathComponent == "finishMachineProvisioning" })
        let xml = String(decoding: finish.body, as: UTF8.self)
        #expect(xml.contains("<string>Q1BJTQ==</string>") && !xml.contains("<data>"), "\(xml)")
        let text = r.out.joined(separator: "\n")
        #expect(text.contains("the spim the server got is Apple's (same bytes): yes"))
        #expect(text.contains("the cpim Apple got is the server's (same bytes, base64 text in a <string>): yes"))
    }

    @Test func http2IsAHiddenExperiment() async throws {
        #expect(!AppleIDCLI.usage.contains("http2"))
        let net = ScriptedNetwork()
        let dir = AppleIDProvisioningTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = await AnisetteCheckTests.run(["anisette-check", "--server", AnisetteCheckTests.server, "--http2", "--verbose", "--json"], net,
                                             accounts: AnisetteCheckTests.accounts(dir, net))
        #expect(r.code == 0)
        let report = try JSONDecoder().decode(AnisetteCheckReport.self, from: Data(r.out.joined().utf8))
        #expect(report.http2Requested == true)
        #expect(AnisetteCheck.verboseLines(report, report.appleRequests ?? []).contains { $0.contains("--http2: libcurl was asked for HTTP/2") })
    }

    /// No Connection header on the libcurl route (Linux, Windows) to Apple (xtool's clients send none); URLSession's requests keep "close".
    @Test func connectionHeader() {
        let apple = URLSessionAppleIDTransport.outgoing(URLRequest(url: URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!))
        let other = URLSessionAppleIDTransport.outgoing(URLRequest(url: URL(string: "https://anisette.test/v3/client_info")!))
        #expect(other.value(forHTTPHeaderField: "Connection") == "close")
        #if os(Linux) || os(Windows)
        #expect(apple.value(forHTTPHeaderField: "Connection") == nil)
        #else
        #expect(apple.value(forHTTPHeaderField: "Connection") == "close")
        #endif
    }

    @Test func base64Text() {
        #expect(RemoteAnisetteProvider.base64Text("U1BJ\r\nTQ==") == "U1BJTQ==")
        #expect(RemoteAnisetteProvider.base64Text(Data("SPIM".utf8)) == "U1BJTQ==")
        #expect(RemoteAnisetteProvider.base64Text("not base64!") == nil && RemoteAnisetteProvider.base64Text("") == nil && RemoteAnisetteProvider.base64Text(nil) == nil)
    }

    @Test func verboseSaysNoWhenTheDeviceDiffers() {
        let recorder = AnisetteCheckRecorder(ScriptedNetwork())
        let a = UUID(), b = UUID()
        recorder.identities = [[AnisetteDeviceInfo.deviceIDKey: a.uuidString], [AnisetteDeviceInfo.deviceIDKey: b.uuidString]]
        recorder.sessionIdentifier = withUnsafeBytes(of: a.uuid) { Data($0) }.base64EncodedString()
        var report = AnisetteCheckReport(server: "s", state: "memory", stateNote: "")
        recorder.fill(&report)
        #expect(report.sameDeviceOnEveryRequest == false && report.deviceIsSessionIdentifier == nil)
        recorder.identities = [[AnisetteDeviceInfo.deviceIDKey: b.uuidString], [AnisetteDeviceInfo.deviceIDKey: b.uuidString]]
        recorder.fill(&report)
        #expect(report.sameDeviceOnEveryRequest == true && report.deviceIsSessionIdentifier == false)
        let lines = AnisetteCheck.verboseLines(report, [])
        #expect(lines.contains("    none (provisioning was skipped or stopped before Apple)"))
        #expect(lines.contains("    X-Mme-Device-Id is the UUID the provisioning session got as its identifier: NO"))
        #expect(lines.contains("    the spim the server got is Apple's (same bytes): not known"))
    }

    @Test func redaction() {
        #expect(AnisetteCheck.redact("bad cpim AAAAAAAAAAAAAAAAAAAAAAAAAAAA== here") == "bad cpim <redacted> here")
        #expect(AnisetteCheck.redact("Your session has expired.") == "Your session has expired.")
    }
}
