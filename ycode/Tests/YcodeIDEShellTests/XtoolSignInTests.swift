import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import YcodeAppleID
@testable import YcodeIDEShell

/// The sign-in card's model against a stand-in xtool that asks and fails with
/// xtool 1.26.0's own words. No test reaches Apple.
@MainActor
@Suite(.serialized) struct XtoolSignInTests {
    private static let xtool = #"""
    #!/bin/bash
    echo "$*" >> "$HOME/calls"
    fail() { echo "Error: $1" >&2; exit 1; }
    if [ "$2" = logout ]; then echo "Forgot device"; exit 0; fi
    # As xtool: a reset does not make a new ID, only a missing one does.
    id="$HOME/.config/xtool/data/XTLLocalUserUID"
    [ -e "$id" ] || touch "$HOME/fresh"
    printf 'Heads up:\n  Still, consider using a secondary Apple ID since this is a private API.\nApple ID: '
    read -r id
    printf 'Password: '
    read -rs pw
    printf '\nLogging in...\n'
    [ "$id" = dev@example.com ] || fail "Unknown account $id"
    case "$pw" in
        'r\ght "pä$s' | teams) ;;
        stale) [ -e "$HOME/fresh" ] || fail "This action could not be completed due to possible environment mismatch. (-29004)" ;;
        alwaysstale) fail "This action could not be completed due to possible environment mismatch. (-29004)" ;;
        odd) fail "Something new happened. (-1)" ;;
        *) fail "Enter the correct password for this Apple Account. (-22406)" ;;
    esac
    printf 'Code: '
    read -r code
    [ "$code" = 123456 ] || fail "Could not complete 2-factor authentication."
    if [ "$pw" = teams ]; then
        printf '\nSelect a team\n0: Dana (AAAA)\n1: Work: Tools (BBBB)\nChoice (0-1): '
        read -r n
        echo "$n" > "$HOME/team"
    fi
    printf 'Logged in.\n- Apple ID: %s\n' "$id"
    """#

    private func card(_ body: (XtoolSignIn, URL) async throws -> Void) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("signin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let tool = home.appendingPathComponent("xtool")
        try Self.xtool.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let s = XtoolSignIn(environment: ["HOME": home.path, "PATH": home.path + ":/usr/bin:/bin"])
        let data = home.appendingPathComponent(".config/xtool/data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try "old".write(to: data.appendingPathComponent("XTLLocalUserUID"), atomically: true, encoding: .utf8)
        s.open()
        s.email = " dev@example.com "
        try await body(s, home)
        // The password is in no argument.
        let calls = try String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8).split(separator: "\n")
        #expect(calls.allSatisfy { ["auth login --mode password", "auth logout --reset-2fa"].contains($0) })
    }

    private func wait(_ s: XtoolSignIn, _ done: (XtoolSignIn) -> Bool) async {
        for _ in 0..<1000 where !done(s) { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(done(s), "still \(s.page)")
    }

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func signsInAfterAWrongPasswordAndAWrongCode() async throws {
        try await card { s, _ in
            var signedIn = 0
            s.onSignedIn = { signedIn += 1 }
            for _ in 0..<2 {   // as often as it takes
                s.password = "old one"
                s.signIn()
                await wait(s) { $0.page == .account }
                #expect(s.problem?.contains("did not accept") == true && s.password.isEmpty && s.email == " dev@example.com " && s.isShown)
            }
            s.password = "r\\ght \"pä$s"
            s.signIn()
            #expect(s.problem == nil)
            await wait(s) { $0.page == .code }
            #expect(!s.needsOwnCode && s.problem == nil)
            s.code = "000000"
            s.sendCode()
            await wait(s) { $0.page == .code }
            #expect(s.problem?.contains("not right") == true && s.code.isEmpty)
            s.code = "123 456"
            s.sendCode()
            await wait(s) { !$0.isShown }
            #expect(signedIn == 1 && s.password.isEmpty && s.code.isEmpty && s.page == .account)
        }
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func getsANewDeviceOnce() async throws {
        try await card { s, home in
            s.password = "stale"
            s.signIn()
            await wait(s) { $0.page == .code }
            #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("fresh").path))
            s.cancel()
            #expect(!s.isShown && s.password.isEmpty && s.page == .account)
            s.open()
            s.password = "alwaysstale"
            s.signIn()
            await wait(s) { if case .failed(let why) = $0.page { why.hasSuffix("(-29004)") } else { false } }
        }
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func showsAnUnknownErrorAndTriesAgain() async throws {
        try await card { s, _ in
            s.password = "odd"
            s.signIn()
            await wait(s) { $0.page == .failed("The sign-in did not work.\nSomething new happened. (-1)") }
            s.tryAgain()
            #expect(s.page == .account && s.canSignIn)
        }
    }
    #endif

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    @Test func asksForTheTeam() async throws {
        try await card { s, home in
            s.password = "teams"
            s.signIn()
            await wait(s) { $0.page == .code }
            s.code = "123456"
            s.sendCode()
            await wait(s) { $0.page == .team(["Dana (AAAA)", "Work: Tools (BBBB)"]) }
            s.choose(team: 1)
            await wait(s) { !$0.isShown }
            let team = try String(contentsOf: home.appendingPathComponent("team"), encoding: .utf8)
            #expect(team == "1\n")
        }
    }
    #endif

    /// No network: it counts who would have been asked.
    private actor Offline: AppleIDTransport, AppleIDWebSocketFactory {
        var asked: [String] = []
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { asked.append(request.url?.host ?? ""); throw URLError(.notConnectedToInternet) }
        func open(_ url: URL) async throws -> any AppleIDWebSocket { asked.append(url.host ?? ""); throw URLError(.notConnectedToInternet) }
    }

    /// Windows' sign-in: nothing leaves this computer before the user accepts the device data server.
    @Test func ownSignInWaitsForTheServerToBeAccepted() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("signin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let net = Offline(), own = AppleIDSignInModel(accounts: AppleIDAccounts(directory: folder, secrets: MemorySecretStore(), transport: net))
        let s = XtoolSignIn(environment: [:], own: own)
        s.open()
        (s.email, s.password) = (" dev@example.com ", "secret")
        #expect(own.serverAddress == AnisetteServers.recommended && !s.canSignIn)
        s.signIn()
        #expect(s.page == .account)
        #expect(await net.asked.isEmpty)
        own.serverAcknowledged = true
        #expect(s.canSignIn)
        s.signIn()
        await wait(s) { $0.page == .account }
        #expect(s.problem != nil && s.password.isEmpty && own.password.isEmpty && own.appleID == "dev@example.com")
        #expect(await !net.asked.isEmpty)
        s.cancel()
        #expect(!s.isShown)
    }

    @Test func readsWhatXtoolSays() {
        typealias S = XtoolSignIn
        #expect(S.question(in: "warning: Could not send verification code. Generate one manually.\nCode: ") == .code && S.question(in: "Code: 1") == nil)
        func trouble(_ s: String, code: Bool = false) -> S.Trouble { S.trouble(in: s, askedForCode: code) }
        #expect(trouble("\nLogging in...\nError: Your account information was entered incorrectly. (-20101)") == .wrongPassword)
        #expect(trouble("Error: incorrectVerificationCode", code: true) == .wrongCode)
        #expect(trouble("Error: POST https://gsa.apple.com/auth/verify/phone/securitycode failed: HTTP 412", code: true) == .wrongCode)
        #expect(trouble("Error: DecodingError.keyNotFound: Key 'X-Apple-I-MD-M' not found") == .staleDevice("DecodingError.keyNotFound: Key 'X-Apple-I-MD-M' not found"))
        func says(_ s: String, _ part: String) -> Bool { if case .other(let t) = trouble(s) { t.contains(part) } else { false } }
        #expect(says("Error: This Apple Account has been locked for security reasons. (-20209)", "iforgot"))
        #expect(says("Error: POST https://gsa.apple.com/grandslam/GsService2 failed: HTTP 503", "busy"))
        #expect(says("Error: HTTPClientError.connectTimeout", "connection was lost") && says("", "without saying why"))
    }
}
