// XIDE: the sign-in card's model. It runs xtool's own sign-in and answers its
// questions (xtool 1.26.0: AuthCommand.swift, Console.swift). xtool ends at
// every mistake, so each new try is a new run. The password is only in memory
// and only until the card is done. Windows has no xtool: there the card is
// Ycode's own sign-in (AppleIDSignInModel).

import Foundation
import Observation
import YcodeAppleID
import YcodeTerminal

@MainActor
@Observable
public final class XtoolSignIn {
    public enum Page: Equatable, Sendable { case account, working(String), code, team([String]), failed(String) }

    public private(set) var isShown = false
    public private(set) var page = Page.account
    /// Why the last answer was not taken, over the field that asks again.
    public private(set) var problem: String?
    /// Apple sent no code by itself.
    public private(set) var needsOwnCode = false
    public var email = ""
    public var password = ""
    public var code = ""

    @ObservationIgnored var onSignedIn: () -> Void = {}
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var process: PromptedProcess?

    /// Ycode's own sign-in, in place of xtool's. It needs a server for the device data, which the user has to accept first.
    public let own: AppleIDSignInModel?

    init(environment: [String: String], own: AppleIDSignInModel? = nil) {
        self.environment = environment
        #if os(Windows)
        self.own = own ?? AppleIDSignInModel(accounts: .user(environment: environment))
        #else
        self.own = own
        #endif
        if let own = self.own, own.accounts.anisetteServer == nil { own.serverAddress = AnisetteServers.recommended }
    }

    public var canSignIn: Bool {
        !email.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty && (own.map { $0.serverAcknowledged && !$0.serverAddress.isEmpty } ?? true)
    }
    public var canSendCode: Bool { code.filter(\.isWholeNumber).count == 6 }

    public func open() { isShown = true }

    public func cancel() {
        work?.cancel()
        process?.stop()
        own?.cancel()
        close()
    }

    private func close() {
        process = nil
        (password, code, problem, page, isShown) = ("", "", nil, .account, false)
    }

    public func signIn() {
        guard page == .account, canSignIn else { return }
        if let own {
            own.appleID = email.trimmingCharacters(in: .whitespaces)
            own.password = password
            step(own, "Signing in. This can take a minute.") { await own.signIn() }
            return
        }
        guard let xtool = ShellToolchain.locate("xtool", environment: environment) else {
            page = .failed(XtoolBuild.missing("xtool"))
            return
        }
        problem = nil
        page = .working("Signing in. This can take a minute.")
        work = Task { await run(xtool) }
    }

    public func sendCode() {
        guard page == .code, canSendCode else { return }
        if let own {
            own.code = code
            code = ""
            step(own, "Checking the code") { await own.submitCode() }
            return
        }
        page = .working("Checking the code")
        process?.answer(code.filter(\.isWholeNumber))
        code = ""
    }

    public func choose(team: Int) {
        page = .working("Signing in. This can take a minute.")
        process?.answer("\(team)")
    }

    public func tryAgain() { page = .account }

    /// One step of Ycode's own sign-in, then the page it ends on.
    private func step(_ own: AppleIDSignInModel, _ text: String, _ action: @escaping @MainActor () async -> Void) {
        problem = nil
        page = .working(text)
        work = Task {
            await action()
            guard !Task.isCancelled else { return }
            problem = own.problem
            switch own.stage {
            case .code(let delivery):
                if case .notSent = delivery { needsOwnCode = true } else { needsOwnCode = false }
                page = .code
            case .finished:
                close()
                onSignedIn()
            default:
                password = ""
                page = .account
            }
        }
    }

    private func run(_ xtool: String) async {
        var isFresh = false
        while !Task.isCancelled {
            let end = await login(xtool)
            guard !Task.isCancelled else { return }
            switch end {
            case nil:
                close()
                onSignedIn()
                return
            case .wrongPassword:
                password = ""
                problem = "Apple did not accept this email and password. If you just changed the password, type the new one."
                page = .account
                return
            case .wrongCode:
                problem = "That code was not right. Type the new one."
                page = .working("That code was not right. Asking Apple for a new one.")
            case .staleDevice where !isFresh:
                // xtool keeps the device it once made up for this PC; Apple refuses an old one (xtool #556, #549).
                isFresh = true
                // Its own reset registers anew but keeps the ID, and Apple refuses an ID with another registration.
                forgetDevice()
                page = .working("Apple asks for a new device ID. Trying again.")
                let reset = PromptedProcess([xtool, "auth", "logout", "--reset-2fa"], environment: environment)
                process = reset
                for await _ in reset.output {}
            case .staleDevice(let why):
                page = .failed(["Apple refuses the device ID that xtool made for this PC. Try again later.", why].joined(separator: "\n"))
                return
            case .other(let why):
                page = .failed(why)
                return
            }
        }
    }

    /// The next run of xtool makes up a new device (xtool 1.26.0, ADIDataProvider.swift).
    private func forgetDevice() {
        try? FileManager.default.removeItem(atPath: (environment["HOME"] ?? NSHomeDirectory()) + "/.config/xtool/data/XTLLocalUserUID")
    }

    /// One run of xtool's sign-in; nil when it worked.
    private func login(_ xtool: String) async -> Trouble? {
        let p = PromptedProcess([xtool, "auth", "login", "--mode", "password"], environment: environment)
        process = p
        var said: [UInt8] = [], askedForCode = false
        for await bytes in p.output {
            guard !Task.isCancelled else { return nil }
            said += bytes
            let text = Self.text(said)
            guard let question = Self.question(in: text) else { continue }
            said = []
            switch question {
            case .email: p.answer(email.trimmingCharacters(in: .whitespaces))
            case .password: p.answer(password)
            case .code:
                askedForCode = true
                needsOwnCode = text.contains("Generate one manually")
                page = .code
            case .team(let names): page = .team(names)
            }
        }
        return p.exitCode == 0 ? nil : Self.trouble(in: Self.text(said), askedForCode: askedForCode)
    }

    // MARK: What xtool says

    enum Question: Equatable { case email, password, code, team([String]) }
    enum Trouble: Equatable { case wrongPassword, wrongCode, staleDevice(String), other(String) }

    static func text(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// The question at the end of the output.
    static func question(in text: String) -> Question? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        switch lines.last {
        case "Apple ID: ": return .email
        case "Password: ": return .password
        case "Code: ": return .code
        case let l? where l.wholeMatch(of: #/Choice \(0-\d+\): /#) != nil:
            return .team(lines.compactMap { $0.wholeMatch(of: #/\d+: (.+)/#).map { String($0.1) } })
        default: return nil
        }
    }

    /// Why it ended. Apple's messages end with their number.
    static func trouble(in text: String, askedForCode: Bool) -> Trouble {
        let why = (text.range(of: "Error: ").map { String(text[$0.upperBound...]) } ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        // A wrong code from another device shows only as a sign-in that still wants one (xtool #552).
        if askedForCode, ["incorrectVerificationCode", "Could not complete 2-factor", "/phone/securitycode failed: HTTP 4"].contains(where: why.contains) { return .wrongCode }
        if why.contains("X-Apple-I-MD") { return .staleDevice(String(why.prefix(400))) }
        switch why.firstMatch(of: /\((-\d+)\)/).flatMap({ Int($0.1) }) {
        case GrandSlamError.wrongPasswordCode, -20101: return .wrongPassword
        case GrandSlamError.wrongVerificationCode: return .wrongCode
        case -29004, -29003: return .staleDevice(String(why.prefix(400)))
        case -20209: return .other(["Apple locked this account for its safety. Unlock it at iforgot.apple.com, then try again.", why].joined(separator: "\n"))
        default: break
        }
        let said = String(why.prefix(400))
        func other(_ meaning: String) -> Trouble { .other([meaning, said].joined(separator: "\n")) }
        if why.contains("HTTP 5") { return other("Apple's server or the device ID server is busy. Try again in a few minutes.") }
        if ["Timeout", "timed out", "Connection re", "deadlineExceeded", "NIOConnectionError", "resolve"].contains(where: why.contains) {
            return other("The connection was lost. Check the internet and try again.")
        }
        return said.isEmpty ? .other("xtool ended without saying why.") : other("The sign-in did not work.")
    }
}
