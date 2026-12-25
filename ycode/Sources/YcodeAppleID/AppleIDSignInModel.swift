import Foundation
import Observation

/// Texts of the account sheets (`specs/ide/apple-account.md`), shared by
/// the macOS IDE (`YcodeUI`'s `AppleIDSignInSheet`) and the Linux IDE
/// (`ycode-ide`'s `AppleIDSignInSheet`).
public enum AppleIDSignInPage {
    // The kind chooser + shows first.
    public static let chooserTitle = "Choose the type of account to add:"
    public static let appleAccountKind = "Apple Account"
    public static let appleAccountKindDetail = "Sign in to use your teams for automatic signing."
    public static let apiKeyKind = "App Store Connect API Key"
    public static let apiKeyKindDetail = "Use a team's API key to download provisioning profiles."
    public static let continueTitle = "Continue"
    public static let cancelTitle = "Cancel"

    // Sign-in.
    public static let signInTitle = "Sign in with your Apple Account"
    public static let appleIDLabel = "Account email:"
    public static let appleIDPlaceholder = "Email or Phone Number"
    public static let passwordLabel = "Password:"
    public static let passwordPlaceholder = "Required"
    public static let signInButton = "Sign In"
    public static let passwordNote = "Ycode signs in to Apple's developer services as Xcode does. Your password is sent only to Apple, "
        + "as a cryptographic proof; Ycode never stores it."
    public static let riskNote = "Apple can change these private services or restrict accounts that use them outside Xcode. "
        + "Use a separate Apple Account for development."
    public static let useKeyInstead = "Use an API Key Instead…"

    // The anisette server (macOS and Linux).
    public static let serverHeading = "Anisette Server"
    public static let serverLabel = "Server:"
    public static let serverPlaceholder = "https://anisette.example.com"
    public static let serverDisclosure = "Apple's sign-in needs device data (anisette data) that only Apple's software computes. Ycode asks "
        + "a server you choose for it. The server is run by a third party, not by Apple or Ycode: it sees the device data of every request "
        + "Ycode sends to Apple for this account, and when. It never sees your password or the codes you type."
    public static let serverAcknowledgement = "I understand that this server is run by a third party and sees the device data of my requests."
    /// Under the field when the typed server is on the list of Android-based servers (a warning only).
    public static let serverWarning = "Two-factor authentication may fail with this server: it computes the device data with Android's "
        + "libraries, which have been associated with refused two-factor steps. A macOS-based server such as \(AnisetteServers.recommendedHost) is suggested."
    /// After a failure that points to the anisette server (§4.1), under the problem,
    /// when the field holds another server than the suggested one.
    public static let recommendedServerSuggestion = "Try \(AnisetteServers.recommendedHost), a macOS-based anisette server."
    public static let useRecommendedServer = "Use \(AnisetteServers.recommendedHost)"
    /// The code step after Apple refused the automatic text message with 403.
    public static let textRefusedNote = "Apple refused to send a text message (403)."

    // Two-factor authentication.
    public static let codeTitle = "Two-Factor Authentication"
    public static func codePrompt(_ delivery: AppleIDCodeDelivery) -> String {
        switch delivery {
        // A successful answer from Apple does not prove a device showed a code: ask for one, claim nothing.
        case .trustedDevice, .alreadySent: "Enter the verification code from a device signed in to this Apple Account."
        case .textMessage: "Enter the verification code sent to your trusted phone number."
        case .notSent(let why): "Apple didn't send a code to your other devices (\(why)). "
            + "Get a verification code on a device signed in to this Apple Account (in Settings, under Sign-In & Security), "
            + "or send one by text message."
        }
    }
    public static let codePlaceholder = "6-digit code"
    public static let sendText = "Send Code by Text Message"
    public static let verifyTitle = "Continue"

    // Progress.
    public static let signingIn = "Signing in…"
    public static let verifying = "Verifying…"
    public static let sendingText = "Sending a text message…"
    public static let readingTeams = "Reading your teams…"

    // The Accounts list and the details card.
    public static let rowTitle = "Apple Account"
    public static let teamsHeading = "Teams"
    public static let teamNameColumn = "Name"
    public static let teamRoleColumn = "Role"
    public static let noTeams = "No teams"
    public static let expired = "Session expired. Remove the account and sign in again."
    public static func storedIn(_ name: String) -> String { "The account's token is kept in \(name). The password is not stored." }
}

/// The account sheet's state on both IDEs: the kind chooser, the sign-in
/// fields, the code, progress and the reason something failed. The
/// password is handed to `AppleIDSignIn` and cleared from here at once.
@MainActor @Observable
public final class AppleIDSignInModel {
    public enum Kind: Equatable, Sendable { case appleAccount, apiKey }

    public enum Stage: Equatable, Sendable {
        case chooseKind
        case credentials
        case code(AppleIDCodeDelivery)
        case working(String)
        case finished(String)
    }

    public var stage: Stage = .chooseKind
    public var kind: Kind = .appleAccount
    public var appleID = ""
    public var password = ""
    public var code = ""
    /// Editing it clears the acknowledgement until it is ticked for the new address.
    public var serverAddress = "" {
        didSet { if serverAddress != oldValue { serverAcknowledged = false } }
    }
    public var serverAcknowledged = false
    public var problem: String?
    /// The problem names the macOS-based server, with a button that fills the field.
    public private(set) var suggestsRecommendedServer = false
    /// Set when a sign-in finished: the account now listed.
    public private(set) var account: AppleIDAccount?

    @ObservationIgnored public let accounts: AppleIDAccounts
    @ObservationIgnored var session: AppleIDSignIn?
    /// Called on the main actor after each change the sheet must draw (AppKit).
    @ObservationIgnored public var changed: () -> Void = {}
    /// Looks for an anisette server on this computer when the sign-in shows
    /// (`AnisetteLocalServer.swift`); nil turns the suggestion off.
    @ObservationIgnored public var localServerProbe: (@Sendable (URL) async -> Bool)?
    /// The running suggestion, if any (tests wait for it).
    @ObservationIgnored public private(set) var suggestion: Task<Void, Never>?

    public init(accounts: AppleIDAccounts) {
        self.accounts = accounts
        localServerProbe = Self.defaultLocalServerProbe
        // The saved server, or the self-run server's local address to start with. A new sheet always
        // starts unticked, even for a saved server that was acknowledged: nothing is sent until the box is ticked.
        serverAddress = accounts.anisetteServer?.address ?? AnisetteServers.defaultAddress
        serverAcknowledged = false
    }

    /// Whether this platform shows the anisette server fields.
    public var showsServer: Bool { AnisetteSetup.serverAllowed }

    /// The warning under the server field, when the typed server is a known Android-based one.
    public var serverWarning: String? {
        showsServer && AnisetteServers.isAndroidBased(serverAddress) ? AppleIDSignInPage.serverWarning : nil
    }

    /// The suggestion can name the macOS-based server: the fields show a server and it
    /// isn't that one already.
    var canSuggestServer: Bool { showsServer && !AnisetteServers.isRecommended(serverAddress) }

    /// Whether a failure points to the anisette server (§4.1) and the field holds
    /// another server than the suggested one.
    func suggestsServer(for error: Error) -> Bool {
        canSuggestServer && AppleIDErrorText.pointsToAnisetteServer(error)
    }

    /// The problem text, naming the suggested server when `suggest`.
    func problemText(_ message: String, suggest: Bool) -> String {
        suggest ? message + "\n" + AppleIDSignInPage.recommendedServerSuggestion : message
    }

    /// "Use mac-ani.jkcoxson.com": ends the sign-in, fills the field with the suggested
    /// server and unticks the acknowledgement (a different third party).
    public func useRecommendedServer() {
        if let s = session { Task { await s.cancel() } }
        session = nil
        code = ""
        password = ""
        serverAddress = AnisetteServers.recommended
        serverAcknowledged = false
        set(.credentials)
    }

    /// Why sign-in cannot start here at all (macOS today), or nil.
    public var unavailableReason: String? { AnisetteSetup.serverAllowed ? nil : AnisetteSetup.unavailable }

    var serverSetting: AnisetteServerSetting? {
        guard showsServer else { return nil }
        return AnisetteServerSetting(address: serverAddress, acknowledged: serverAcknowledged)
    }

    /// Why the sign-in fields cannot be sent, or nil.
    public var credentialsProblem: String? {
        if let unavailableReason { return unavailableReason }
        if appleID.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter your Apple Account." }
        if password.isEmpty { return "Enter your password." }
        if let s = serverSetting, let p = s.problem { return p }
        return nil
    }

    public var canSignIn: Bool { credentialsProblem == nil }

    var isWorking: Bool { if case .working = stage { true } else { false } }

    func set(_ s: Stage, problem p: String? = nil, suggestServer: Bool = false) {
        stage = s
        problem = p
        suggestsRecommendedServer = suggestServer
        changed()
    }

    /// Continue in the chooser: true when the Apple Account sign-in follows,
    /// false when the caller shows the App Store Connect key sheet.
    @discardableResult
    public func chooseKind() -> Bool {
        guard kind == .appleAccount else { return false }
        set(.credentials)
        suggestion = Task { _ = await self.suggestLocalServer() }
        return true
    }

    /// Sign In: saves the server setting, starts the exchange. The password
    /// field is emptied as soon as the exchange has it.
    public func signIn() async {
        guard !isWorking else { return }
        if let p = credentialsProblem {
            set(.credentials, problem: p)
            return
        }
        if let s = serverSetting {
            do { try accounts.setAnisetteServer(s) } catch {
                set(.credentials, problem: "Ycode could not save the anisette server (\(error))")
                return
            }
        }
        let s = accounts.signIn(appleID: appleID, password: password)
        password = ""
        session = s
        set(.working(AppleIDSignInPage.signingIn))
        await run { try await s.start() }
    }

    /// Continue on the code step.
    public func submitCode() async {
        guard let s = session, !isWorking else { return }
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else {
            problem = "Enter the 6-digit code."
            changed()
            return
        }
        let delivery: AppleIDCodeDelivery = if case .code(let d) = stage { d } else { .trustedDevice }
        set(.working(AppleIDSignInPage.verifying))
        do {
            try await finish(try await s.submit(code: digits))
        } catch GrandSlamError.incorrectCode {
            code = ""
            set(.code(delivery), problem: GrandSlamError.incorrectCode.description)
        } catch GrandSlamError.notAccepted(let why) {
            // Apple refused the code check itself (the sign-in is still open): stay on the code.
            AppleIDLog.line("code not accepted: \(AnisetteCheck.redact(why))")
            code = ""
            set(.code(delivery), problem: why)
        } catch {
            // After the code: one try, then a short message (no retry).
            fail(error)
        }
    }

    /// "Send Code by Text Message". A refusal keeps the code step (a code from a
    /// device still works) with Apple's reason under it.
    public func sendTextMessage() async {
        guard let s = session, !isWorking else { return }
        let back: AppleIDCodeDelivery = if case .code(let d) = stage { d } else { .trustedDevice }
        set(.working(AppleIDSignInPage.sendingText))
        do {
            try await finish(try await s.sendTextMessage())
        } catch {
            AppleIDLog.line("text message failed: " + AnisetteCheck.redact(AppleIDErrorText.message(for: error).replacingOccurrences(of: "\n", with: " ")))
            code = ""
            let refused = await s.textRefused
            let suggest = suggestsServer(for: error) || (canSuggestServer && refused)
            set(.code(back), problem: problemText(AppleIDErrorText.message(for: error), suggest: suggest), suggestServer: suggest)
        }
    }

    /// Cancel: ends the sign-in and forgets everything typed.
    public func cancel() {
        if let s = session { Task { await s.cancel() } }
        session = nil
        password = ""
        code = ""
        set(.chooseKind)
    }

    func run(_ step: () async throws -> AppleIDSignIn.Step) async {
        do { try await finish(try await step()) } catch { fail(error) }
    }

    func finish(_ step: AppleIDSignIn.Step) async throws {
        switch step {
        case .needsCode(let d):
            code = ""
            // Right after Sign In: the automatic text message was refused with 403 (the devices
            // were asked instead). The possible cause shows with any server; the suggestion only
            // when another server than the suggested one is selected.
            if stage == .working(AppleIDSignInPage.signingIn), showsServer, let s = session, await s.textRefused {
                let suggest = canSuggestServer
                set(.code(d), problem: problemText(AppleIDSignInPage.textRefusedNote + "\n" + AppleIDErrorText.twoFactorRefusedHint, suggest: suggest),
                    suggestServer: suggest)
            } else {
                set(.code(d))
            }
        case .signedIn(let credentials):
            session = nil
            set(.working(AppleIDSignInPage.readingTeams))
            do {
                account = try await accounts.complete(credentials)
            } catch {
                // Signed in, but the teams could not be read: keep the account and say why in the log
                // (`ycode appleid teams` reads them again).
                AppleIDLog.line("teams not read: " + AnisetteCheck.redact(AppleIDErrorText.message(for: error).replacingOccurrences(of: "\n", with: " ")))
                account = accounts.account(credentials.appleID)
            }
            set(.finished(credentials.appleID))
        }
    }

    /// Back to the sign-in fields with a short message. The log gets the same message
    /// on one line; the failed request's own line above it has its URL and status.
    public func fail(_ error: Error) {
        let message = AppleIDErrorText.message(for: error)
        AppleIDLog.line("sign-in failed: " + AnisetteCheck.redact(message.replacingOccurrences(of: "\n", with: " ")))
        session = nil
        password = ""
        let suggest = suggestsServer(for: error)
        set(.credentials, problem: problemText(message, suggest: suggest), suggestServer: suggest)
    }
}
