import Foundation
import YcodeCodeSigner
import YcodeSigning
import YcodeSubprocess

/// The provisioning step of a build (`specs/ide/automatic-provisioning.md`
/// §Build): before a target signs, a target that signs automatically with a
/// team, for a destination that needs a profile, gets its identity and
/// profile from an account when the installed ones do not sign it. The
/// IDE runs it before each build (accounts in Settings ▸ Accounts);
/// `ycodebuild` runs it with `-allowProvisioningUpdates` (an account, or
/// `-authenticationKeyPath/-ID/-IssuerID`). `ProductSigner` then signs with
/// what is installed, as before.
public enum AutomaticSigning {
    /// The target and what it needs, from its expanded build settings.
    public struct Target: Sendable {
        public var settings: [String: String]
        /// The target's entitlements; nil reads `CODE_SIGN_ENTITLEMENTS`.
        public var entitlements: Entitlements?
        /// Development for builds; the export method's for archives and exports.
        public var distribution: ProvisioningDistribution

        public init(settings: [String: String], entitlements: Entitlements? = nil, distribution: ProvisioningDistribution = .development) {
            self.settings = settings
            self.entitlements = entitlements
            self.distribution = distribution
        }

        func value(_ k: String) -> String { settings[k] ?? "" }
        var name: String { value("TARGET_NAME") }
        var sdk: String { settings["SDK_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? settings["PLATFORM_NAME"] ?? "" }
        var platform: SigningPlatform { SigningPlatform(sdk: sdk, variant: settings["SDK_VARIANT"]) }
        var team: String { value("DEVELOPMENT_TEAM") }
        var bundleIdentifier: String { value("PRODUCT_BUNDLE_IDENTIFIER") }

        /// Whether the target is one automatic provisioning is for: signing
        /// allowed, automatic style, a team, a bundle identifier, an app or
        /// extension (or a product that sets `PROVISIONING_PROFILE_REQUIRED`),
        /// not a simulator SDK (always ad hoc), and not "Sign to Run Locally".
        public var wantsProvisioning: Bool {
            guard value("CODE_SIGNING_ALLOWED") != "NO", value("CODE_SIGN_STYLE") != "Manual", !team.isEmpty, !bundleIdentifier.isEmpty,
                  !sdk.isEmpty, !platform.isSimulator, value("CODE_SIGN_IDENTITY") != "-" else { return false }
            if value("PROVISIONING_PROFILE_REQUIRED") == "NO" && platform.isMac { return false }
            let wrapper = value("WRAPPER_EXTENSION")
            let type = value("PRODUCT_TYPE")
            return ["app", "appex"].contains(wrapper) || type.hasPrefix("com.apple.product-type.application")
                || type.hasPrefix("com.apple.product-type.app-extension") || value("PROVISIONING_PROFILE_REQUIRED") == "YES"
        }

        /// The target's entitlements with settings expanded (the prefixes stay).
        public func expandedEntitlements() -> Entitlements {
            if let entitlements { return entitlements }
            let path = value("CODE_SIGN_ENTITLEMENTS")
            guard !path.isEmpty else { return [:] }
            let dir = settings["PROJECT_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? value("SRCROOT")
            let url = path.isAbsolutePath ? URL(fileURLWithPath: path) : URL(fileURLWithPath: dir).appendingPathComponent(path)
            guard let data = FileManager.default.contents(atPath: url.path), let e = try? Entitlements.fromPropertyList(data) else { return [:] }
            var s = settings
            s["AppIdentifierPrefix"] = nil
            s["TeamIdentifierPrefix"] = nil
            return e.mapValues { AutomaticSigning.expand($0, s) }
        }

        /// The provisioning request for the target.
        public var request: AutomaticProvisioningRequest {
            AutomaticProvisioningRequest(team: team, bundleIdentifier: bundleIdentifier, targetName: name,
                                         platform: ProvisioningProfilePlatform(sdk: sdk, variant: settings["SDK_VARIANT"]),
                                         distribution: distribution, entitlements: expandedEntitlements())
        }

        /// The resolver's question for the target (as `ProductSigner` asks it).
        func signingRequest() -> SigningRequest {
            var identity = value("CODE_SIGN_IDENTITY")
            if identity.isEmpty { identity = distribution == .development ? "Apple Development" : "Apple Distribution" }
            return SigningRequest(targetName: name, identity: identity, style: .automatic, team: team, bundleIdentifier: bundleIdentifier,
                                  profileSupport: platform.isMac && value("PROVISIONING_PROFILE_REQUIRED") != "YES" ? .optional : .required,
                                  projectEntitlements: expandedEntitlements(), sdk: sdk, sdkVariant: settings["SDK_VARIANT"],
                                  productType: value("PRODUCT_TYPE"), debuggable: distribution == .development)
        }
    }

    /// What the step did.
    public struct Outcome: Sendable {
        public enum Status: Equatable, Sendable {
            /// The target needs nothing from an account (not automatic, a simulator, …).
            case notNeeded
            /// The installed identity and profile already sign it.
            case satisfied
            /// Provisioned now: the profile is installed.
            case provisioned
            /// It could not be provisioned (see `issues`).
            case failed
        }
        public var status: Status
        /// The build log's Provision step (header, then one line per action).
        public var logLines: [String] = []
        public var issues: [SigningIssue] = []
        public var result: AutomaticProvisioningResult?

        public init(status: Status, logLines: [String] = [], issues: [SigningIssue] = [], result: AutomaticProvisioningResult? = nil) {
            self.status = status
            self.logLines = logLines
            self.issues = issues
            self.result = result
        }

        /// The issues as build-log lines.
        public var issueLines: [String] { issues.map(\.line) }
    }

    /// Runs the step for one target.
    /// - Parameters:
    ///   - allowUpdates: the IDE: always; `ycodebuild`: `-allowProvisioningUpdates`.
    ///   - service: the account for the target's team (nil: none).
    ///   - tool: the name the "pass -allowProvisioningUpdates to …" text uses.
    public static func run(_ target: Target, allowUpdates: Bool, service: (any ProvisioningService)?, tool: String = "ycodebuild",
                           keyring: any ProvisioningKeyring = UserProvisioningKeyring(),
                           profilesDirectory: URL = AutomaticProvisioner.defaultProfilesDirectory(),
                           signing: SigningEnvironment = SigningEnvironment.userWithStore(),
                           progress: @Sendable (ProvisioningProgress) -> Void = { _ in }) async -> Outcome {
        guard target.wantsProvisioning else { return Outcome(status: .notNeeded) }
        let resolution = ProvisioningResolver.resolve(target.signingRequest(), environment: signing)
        if resolution.errors.isEmpty, resolution.profile != nil || target.platform.isMac { return Outcome(status: .satisfied) }
        let project = target.value("PROJECT_NAME")
        var outcome = Outcome(status: .failed, logLines: [ProvisioningTexts.logHeader(target: target.name, project: project)])
        let request = target.request
        guard allowUpdates else {
            outcome.issues = [SigningIssue(.error, ProvisioningTexts.updatesNotAllowed(request.profileType, request.bundleIdentifier, tool: tool))]
            return outcome
        }
        guard let service else {
            let none = ProvisioningAccounts.accounts().isEmpty
            outcome.issues = [SigningIssue(.error, none ? ProvisioningTexts.noAccounts : ProvisioningTexts.noAccountForTeam(target.team))]
            return outcome
        }
        let provisioner = AutomaticProvisioner(service: service, keyring: keyring, profilesDirectory: profilesDirectory)
        do {
            let result = try await provisioner.provision(request, progress: progress)
            outcome.status = .provisioned
            outcome.result = result
            outcome.logLines += result.log.map { "    " + $0 }
        } catch let e as ProvisioningError {
            outcome.issues = [SigningIssue(.error, e.description)]
        } catch {
            outcome.issues = [SigningIssue(.error, "\(error)")]
        }
        return outcome
    }

    /// Runs `run` and waits (synchronous callers: `ycodebuild`, `ycode codesign`).
    public static func runBlocking(_ target: Target, allowUpdates: Bool, service: (any ProvisioningService)?, tool: String = "ycodebuild",
                                   keyring: any ProvisioningKeyring = UserProvisioningKeyring(),
                                   profilesDirectory: URL = AutomaticProvisioner.defaultProfilesDirectory(),
                                   signing: SigningEnvironment = SigningEnvironment.userWithStore(),
                                   progress: @escaping @Sendable (ProvisioningProgress) -> Void = { _ in }) -> Outcome {
        final class Box: @unchecked Sendable { var value = Outcome(status: .failed) }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await run(target, allowUpdates: allowUpdates, service: service, tool: tool, keyring: keyring,
                                  profilesDirectory: profilesDirectory, signing: signing, progress: progress)
            done.signal()
        }
        done.wait()
        return box.value
    }

    // MARK: Expansion (as ProductSigner expands entitlements)

    static func expand(_ v: EntitlementValue, _ settings: [String: String]) -> EntitlementValue {
        switch v {
        case .string(let s): .string(expand(s, settings))
        case .array(let a): .array(a.map { expand($0, settings) })
        case .dictionary(let d): .dictionary(d.mapValues { expand($0, settings) })
        default: v
        }
    }

    static func expand(_ text: String, _ settings: [String: String]) -> String {
        var out = text
        for (open, close) in [("$(", ")"), ("${", "}")] {
            while let start = out.range(of: open), let end = out[start.upperBound...].range(of: close) {
                let name = String(out[start.upperBound..<end.lowerBound]).split(separator: ":").first.map(String.init) ?? ""
                guard let value = settings[name] else { break }
                out.replaceSubrange(start.lowerBound..<end.upperBound, with: value)
            }
        }
        return out
    }
}

extension SigningEnvironment {
    /// The user's identities (Ycode's identity store, and the keychain on
    /// macOS) and installed profiles.
    public static func userWithStore(environment: [String: String] = ProcessInfo.processInfo.environment) -> SigningEnvironment {
        ProductSigningEnvironment.user(environment: environment).signing
    }
}
