import Foundation

/// Every text automatic provisioning shows: progress in the Signing &
/// Capabilities status rows and the build log, and the errors in the issue
/// navigator. `specs/ide/signing.md` §7 gives the signing texts; the ones
/// here are those it does not give (specs/ide/automatic-provisioning.md), kept in one table so a
/// later observation can replace them in one place. **Ycode decision**
/// wording, modelled on the messages developers know; `Ycode` where the
/// reference names itself.
public enum ProvisioningTexts {
    // MARK: Names Ycode gives what it creates

    /// The App ID's name: the portal allows letters, digits and spaces only.
    public static func appIDName(_ bundleIdentifier: String) -> String {
        let cleaned = bundleIdentifier.map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
        return "Ycode " + cleaned.split(separator: " ").joined(separator: " ")
    }

    /// Profiles Ycode makes start with this, so Ycode only ever deletes its own.
    public static let profileNamePrefix = "Ycode Managed: "

    /// A profile's name: "Ycode Managed: iOS App Development com.example.App".
    public static func profileName(_ type: ProvisioningProfileType, _ bundleIdentifier: String) -> String {
        profileNamePrefix + typeTitle(type) + " " + bundleIdentifier
    }

    /// The Provisioning Profile row's value for a profile Ycode manages.
    public static let managedProfileTitle = "XIDE Managed Profile"

    /// The common name a new certificate's request carries (Apple replaces it).
    public static func csrCommonName(_ kind: ProvisioningCertificateKind) -> String { "Ycode \(kind.identityKind)" }

    // MARK: Titles

    public static func typeTitle(_ type: ProvisioningProfileType) -> String {
        let platform: String = switch type.platform {
        case .iOS: "iOS"
        case .tvOS: "tvOS"
        case .macOS: "Mac"
        case .macCatalyst: "Mac Catalyst"
        case nil: type.rawValue
        }
        let kind: String = switch type.distribution {
        case .development: "App Development"
        case .adHoc: "Ad Hoc"
        case .appStore: "App Store"
        case .inHouse: "In House"
        case .developerID: "Direct Distribution"
        case nil: ""
        }
        return kind.isEmpty ? platform : "\(platform) \(kind)"
    }

    /// The Team pop-up's title for a team.
    /// "<name> (<kind>)"; a name that already ends in "(<kind>)" (an Apple personal team's) is left as it is.
    public static func teamTitle(name: String, kind: String) -> String {
        kind.isEmpty || name.hasSuffix("(\(kind))") ? name : "\(name) (\(kind))"
    }

    // MARK: Progress (status rows, build log)

    public static func checkingAccount(_ team: String) -> String { "Checking the account for team \(team)…" }
    public static func registeringBundleID(_ id: String) -> String { "Registering bundle identifier \"\(id)\"…" }
    public static func updatingCapabilities(_ id: String, _ names: [String]) -> String {
        "Adding \(names.joined(separator: ", ")) to \"\(id)\"…"
    }
    public static func creatingCertificate(_ kind: ProvisioningCertificateKind) -> String { "Creating an \(kind.identityKind) certificate…" }
    public static func registeringDevice(_ name: String) -> String { "Registering device \"\(name)\"…" }
    public static func creatingProfile(_ name: String) -> String { "Creating provisioning profile \"\(name)\"…" }
    public static func downloadingProfile(_ name: String) -> String { "Downloading provisioning profile \"\(name)\"…" }
    public static func installedProfile(_ name: String) -> String { "Installed provisioning profile \"\(name)\"." }
    public static func deletingProfile(_ name: String) -> String { "Replacing provisioning profile \"\(name)\"…" }
    /// The build log's group title for the provisioning step.
    public static let logTitle = "Provisioning"
    public static func logHeader(target: String, project: String) -> String {
        "Provision \(target)" + (project.isEmpty ? "" : " (in target '\(target)' from project '\(project)')")
    }

    // MARK: Errors

    public static let noAccounts = "No Accounts: Add a new account in Accounts settings."
    public static func noAccountForTeam(_ team: String) -> String {
        "No Account for Team \"\(team)\": Add a new account in Accounts settings or verify that your accounts have valid credentials."
    }
    /// The CLI without `-allowProvisioningUpdates` (or the IDE with no account) and no usable profile.
    public static func updatesNotAllowed(_ type: ProvisioningProfileType?, _ bundleIdentifier: String, tool: String) -> String {
        let kind = type.map { typeTitle($0) + " " } ?? ""
        return "No profiles for '\(bundleIdentifier)' were found: XIDE couldn't find any \(kind)provisioning profiles matching "
            + "'\(bundleIdentifier)'. Automatic signing is disabled and unable to generate a profile. To enable automatic signing, "
            + "pass -allowProvisioningUpdates to \(tool)."
    }
    public static let dryRun = "Dry run: no request was sent."

    public static func describe(_ e: ProvisioningError) -> String {
        switch e {
        case .notAuthorized(let account, let detail):
            "Authentication failed for \(account)\(detail.isEmpty ? "" : ": " + detail). Check the account in Settings \u{203A} Accounts."
        case .forbidden(let detail):
            "The account is not allowed to manage signing for this team\(detail.isEmpty ? "" : ": " + detail). "
                + "It needs access to Certificates, Identifiers & Profiles."
        case .certificateLimit(let kind, let detail):
            "You already have a current \(kind.identityKind) certificate or a pending certificate request\(detail.isEmpty ? "" : " (" + detail + ")"). "
                + "Its private key is not on this computer: import the identity, or revoke a certificate in Settings \u{203A} Accounts \u{203A} Manage Certificates."
        case .bundleIDUnavailable(let id, _):
            "Failed to register bundle identifier: The app identifier \"\(id)\" cannot be registered to your development team because it is "
                + "not available. Change your bundle identifier to a unique string to try again."
        case .noDevices:
            "Your team has no devices from which to generate a provisioning profile. Register a device (its UDID) in Certificates, "
                + "Identifiers & Profiles, or pass -allowProvisioningDeviceRegistration with a connected device."
        case .rejected(let status, let detail):
            "The developer account refused the request (\(status))\(detail.isEmpty ? "" : ": " + detail)."
        case .transport(let detail): "XIDE could not reach the developer account: \(detail)"
        case .dryRun: dryRun
        case .unsupported(let detail): detail
        }
    }

    public static let inHouseNotSupported = "In-house profiles cannot be created with an App Store Connect API key; "
        + "the Apple Developer Enterprise Program has no App Store Connect API."
    public static func noProfileType(_ platform: ProvisioningProfilePlatform, _ distribution: ProvisioningDistribution) -> String {
        "There is no \(distribution.rawValue) provisioning profile for \(platform.rawValue)."
    }
    public static func teamMismatch(account: String, team: String, accountTeams: [String]) -> String {
        "\(account) belongs to team \(accountTeams.joined(separator: ", ")), not to the development team \(team)."
    }
}
