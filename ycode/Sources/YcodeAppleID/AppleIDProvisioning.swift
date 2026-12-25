// Automatic provisioning with an Apple Account: register the run
// destination, make sure the App ID exists with the capabilities the
// entitlements need, make sure this computer has a development
// certificate (its key in Ycode's identity store), and make a development
// profile for the App ID, the team's devices and that certificate.
// Adapted from xtool (https://github.com/xtool-org/xtool) at a6373094:
// Sources/XKit/DeveloperServices/DeveloperServicesProvisioningOperation.swift
// (the order: device, certificate, App ID, profile),
// Devices/DeveloperServicesAddDeviceOperation.swift (409 = already
// registered), Certificates/DeveloperServicesFetchCertificateOperation.swift
// (reuse this computer's certificate when the team still lists it by
// serial number and it has not expired; a free team's other development
// certificates are revoked first, after the user agrees),
// App IDs/DeveloperServicesAddAppOperation.swift (find the App ID by an
// exact identifier, because filter[identifier] matches prefixes; add the
// missing capabilities, sending the capability relationship that
// developer services require), App IDs/Entitlements/DeveloperServicesCapability.swift
// (which entitlements need which capability, and which a free team may
// use) and Profiles/DeveloperServicesFetchProfileOperation.swift (replace
// a profile of the same name, include the team's enabled devices and the
// certificate matched by serial number locally). Copyright (c) 2024 Kabir
// Oberai, MIT License; see THIRD_PARTY_NOTICES.md.
//
// Ycode's changes: the real bundle identifier is registered (as Xcode
// does), not a prefixed copy; a team's existing capabilities are left in
// place; the certificate's key goes to Ycode's identity store
// (B7-SIGNBUILD) so ProductSigner signs with it on both platforms; the
// profile is installed where `ProfileStore` reads.
import _CryptoExtras
import Crypto
import Foundation
import YcodeCodeSigner
import YcodeSigning

/// The platforms developer services name.
public enum AppleIDPlatform: String, Codable, Sendable, CaseIterable {
    case iOS, macOS, tvOS, watchOS, visionOS

    /// From an SDK name (`iphoneos`, `macosx`, `appletvos`, …).
    public init(sdk: String) {
        let s = sdk.lowercased()
        if s.hasPrefix("macosx") { self = .macOS } else if s.hasPrefix("appletv") { self = .tvOS } else if s.hasPrefix("watch") { self = .watchOS }
        else if s.hasPrefix("xr") { self = .visionOS } else { self = .iOS }
    }

    /// bundleIds `platform` and devices `platform`.
    var bundlePlatform: String { self == .macOS ? "MAC_OS" : "IOS" }
    var devicePlatform: String { self == .macOS ? "MAC_OS" : "IOS" }

    /// The development profile type.
    var developmentProfileType: String {
        switch self {
        case .macOS: "MAC_APP_DEVELOPMENT"
        case .tvOS: "TVOS_APP_DEVELOPMENT"
        default: "IOS_APP_DEVELOPMENT"
        }
    }

    var profileExtension: String { self == .macOS ? "provisionprofile" : "mobileprovision" }
}

/// A capability an entitlement needs on its App ID.
public struct AppleIDCapability: Equatable, Hashable, Sendable {
    public var type: String
    /// Whether a free (Personal Team) account may use it.
    public var free: Bool
    /// `settings` for the capability, when it has one.
    public var settings: [[String: Any]]? { setting.map { [["key": $0.key, "options": [["key": $0.option]]]] } }
    var setting: (key: String, option: String)?

    public static func == (l: Self, r: Self) -> Bool { l.type == r.type }
    public func hash(into h: inout Hasher) { h.combine(type) }

    /// The capabilities the entitlements need (xtool's table).
    public static func required(by entitlements: Entitlements) -> [AppleIDCapability] {
        var out: [AppleIDCapability] = []
        for key in entitlements.keys.sorted() {
            switch key {
            case "com.apple.security.application-groups": out.append(.init(type: "APP_GROUPS", free: true))
            case "com.apple.developer.associated-domains": out.append(.init(type: "ASSOCIATED_DOMAINS", free: false))
            case "com.apple.developer.healthkit": out.append(.init(type: "HEALTHKIT", free: true))
            case "com.apple.developer.homekit": out.append(.init(type: "HOMEKIT", free: true))
            case "inter-app-audio": out.append(.init(type: "INTER_APP_AUDIO", free: true))
            case "com.apple.developer.networking.multipath": out.append(.init(type: "MULTIPATH", free: false))
            case "com.apple.developer.networking.networkextension": out.append(.init(type: "NETWORK_EXTENSIONS", free: false))
            case "com.apple.networking.vpn.configuration": out.append(.init(type: "PERSONAL_VPN", free: false))
            case "aps-environment": out.append(.init(type: "PUSH_NOTIFICATIONS", free: false))
            case "com.apple.developer.siri": out.append(.init(type: "SIRIKIT", free: false))
            case "com.apple.external-accessory.wireless-configuration": out.append(.init(type: "WIRELESS_ACCESSORY_CONFIGURATION", free: true))
            case "com.apple.developer.applesignin":
                out.append(.init(type: "APPLE_ID_AUTH", free: false, setting: ("APPLE_ID_AUTH_APP_CONSENT", "PRIMARY_APP_CONSENT")))
            case "com.apple.developer.default-data-protection":
                let option = switch entitlements[key]?.stringValue {
                case "NSFileProtectionCompleteUnlessOpen": "PROTECTED_UNLESS_OPEN"
                case "NSFileProtectionCompleteUntilFirstUserAuthentication": "PROTECTED_UNTIL_FIRST_USER_AUTH"
                default: "COMPLETE_PROTECTION"
                }
                out.append(.init(type: "DATA_PROTECTION", free: true, setting: ("DATA_PROTECTION_PERMISSION_LEVEL", option)))
            default: break
            }
        }
        return out
    }
}

/// What to provision.
public struct AppleIDProvisioningRequest: Sendable {
    public var teamID: String
    public var bundleIdentifier: String
    public var platform: AppleIDPlatform
    /// The target's entitlements (after build-setting expansion).
    public var entitlements: Entitlements
    /// Devices to register first (UDID and name), e.g. the run destination.
    public var devices: [(udid: String, name: String)]

    public init(teamID: String, bundleIdentifier: String, platform: AppleIDPlatform = .iOS, entitlements: Entitlements = [:],
                devices: [(udid: String, name: String)] = []) {
        self.teamID = teamID
        self.bundleIdentifier = bundleIdentifier
        self.platform = platform
        self.entitlements = entitlements
        self.devices = devices
    }
}

/// What provisioning produced.
public struct AppleIDProvisioningResult: Sendable {
    /// The development identity (now in Ycode's identity store).
    public var identity: SigningIdentity
    /// The installed profile file and its UUID.
    public var profile: URL
    public var profileUUID: String
    /// Capabilities the team could not have (a free team asking for a paid one).
    public var skippedCapabilities: [String]
}

public enum AppleIDProvisioningError: Error, Equatable, CustomStringConvertible {
    case revocationDeclined
    case noCertificateContent
    case noProfileContent
    case appIDNotFound(String)

    public var description: String {
        switch self {
        case .revocationDeclined: "XIDE needs a new development certificate, and the team's existing one must be revoked first."
        case .noCertificateContent: "Apple's developer services did not return the new certificate."
        case .noProfileContent: "Apple's developer services did not return the profile's content."
        case .appIDNotFound(let id): "No App ID for \(id) was found or created."
        }
    }
}

/// Provisioning operations for one team of an Apple Account.
public struct AppleIDProvisioner: Sendable {
    public let client: DeveloperServicesClient
    public let identities: YcodeIdentityStore
    /// Where profiles are installed (`ProfileStore.directories().first`).
    public let profileDirectory: URL
    /// Asked before a free team's development certificates are revoked; gets their names.
    public let confirmRevocation: @Sendable ([String]) async -> Bool

    public init(client: DeveloperServicesClient, identities: YcodeIdentityStore = .user(),
                profileDirectory: URL = URL(fileURLWithPath: ProfileStore.directories().first ?? NSTemporaryDirectory(), isDirectory: true),
                confirmRevocation: @escaping @Sendable ([String]) async -> Bool = { _ in false }) {
        self.client = client
        self.identities = identities
        self.profileDirectory = profileDirectory
        self.confirmRevocation = confirmRevocation
    }

    /// Everything, in xtool's order.
    public func provision(_ request: AppleIDProvisioningRequest, team: DeveloperTeam) async throws -> AppleIDProvisioningResult {
        let c = client.team(request.teamID)
        for d in request.devices { try await registerDevice(udid: d.udid, name: d.name, platform: request.platform, client: c) }
        let identity = try await developmentIdentity(team: team, client: c)
        let wanted = AppleIDCapability.required(by: request.entitlements)
        let allowed = team.isPersonal ? wanted.filter(\.free) : wanted
        let appID = try await ensureAppID(request.bundleIdentifier, platform: request.platform, capabilities: allowed, client: c)
        let (url, uuid) = try await developmentProfile(appID: appID, bundleIdentifier: request.bundleIdentifier, platform: request.platform,
                                                       identity: identity, client: c)
        return AppleIDProvisioningResult(identity: identity, profile: url, profileUUID: uuid,
                                         skippedCapabilities: wanted.filter { !allowed.contains($0) }.map(\.type))
    }

    /// Registers a device; one already registered is fine.
    public func registerDevice(udid: String, name: String, platform: AppleIDPlatform, client c: DeveloperServicesClient) async throws {
        do {
            _ = try await c.create("devices", type: "devices", attributes: ["name": name, "platform": platform.devicePlatform, "udid": udid])
        } catch DeveloperServicesError.conflict {
            return
        }
    }

    /// The App ID for exactly `identifier`, created when missing, with the capabilities added.
    public func ensureAppID(_ identifier: String, platform: AppleIDPlatform, capabilities: [AppleIDCapability],
                            client c: DeveloperServicesClient) async throws -> DeveloperResource {
        let found = try await c.list("bundleIds", query: [URLQueryItem(name: "filter[identifier]", value: identifier)])
            .first { $0.attributes["identifier"] == identifier }
        let appID: DeveloperResource
        if let found {
            appID = found
        } else {
            let name = "Ycode " + identifier.replacingOccurrences(of: ".", with: " ")
            appID = try await c.create("bundleIds", type: "bundleIds",
                                       attributes: ["name": name, "identifier": identifier, "platform": platform.bundlePlatform])
        }
        guard !capabilities.isEmpty else { return appID }
        let existing = Set(try await c.list("bundleIds/\(appID.id)/bundleIdCapabilities").compactMap { $0.attributes["capabilityType"] })
        for cap in capabilities where !existing.contains(cap.type) {
            var attributes: [String: Any] = ["capabilityType": cap.type]
            if let s = cap.settings { attributes["settings"] = s }
            _ = try await c.create("bundleIdCapabilities", type: "bundleIdCapabilities", attributes: attributes, relationships: [
                "bundleId": DeveloperServicesClient.link("bundleIds", appID.id),
                "capability": DeveloperServicesClient.link("capabilities", cap.type),
            ])
        }
        return appID
    }

    static let developmentTypes: Set<String> = ["DEVELOPMENT", "IOS_DEVELOPMENT", "MAC_APP_DEVELOPMENT"]

    /// This computer's development identity for the team: one in Ycode's
    /// store that the team still lists and that has not expired, else a new one.
    public func developmentIdentity(team: DeveloperTeam, client c: DeveloperServicesClient, now: Date = Date()) async throws -> SigningIdentity {
        let certificates = try await c.list("certificates")
        for entry in identities.entries() where entry.team == team.id && (entry.expires ?? .distantFuture) > now {
            guard let cert = try? CodeSigningCertificate(der: [UInt8](entry.certificate)) else { continue }
            if certificates.contains(where: { $0.attributes["serialNumber"].map(cert.hasSerialNumber) == true }) { return entry.identity }
        }
        if team.isPersonal {
            let old = certificates.filter { Self.developmentTypes.contains($0.attributes["certificateType"] ?? "") }
            if !old.isEmpty {
                guard await confirmRevocation(old.map { $0.attributes["name"] ?? $0.attributes["displayName"] ?? $0.id }) else {
                    throw AppleIDProvisioningError.revocationDeclined
                }
                for cert in old { try await c.delete("certificates/\(cert.id)") }
            }
        }
        let key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
        let csr = try CertificateRequest.pem(key: key, commonName: "Ycode")
        let created = try await c.create("certificates", type: "certificates", attributes: ["csrContent": csr, "certificateType": "DEVELOPMENT"])
        guard let content = created.attributes["certificateContent"], let der = Data(base64Encoded: content) else {
            throw AppleIDProvisioningError.noCertificateContent
        }
        let identity = try CodeSigningIdentity(certificate: CodeSigningCertificate(der: [UInt8](der)), key: .rsa(key))
        return try identities.add(identity)
    }

    /// A development profile for the App ID with the team's enabled devices
    /// and this computer's certificate, installed for `ProfileStore`.
    public func developmentProfile(appID: DeveloperResource, bundleIdentifier: String, platform: AppleIDPlatform, identity: SigningIdentity,
                                   client c: DeveloperServicesClient) async throws -> (URL, String) {
        guard let entry = identities.entries().first(where: { $0.hash == identity.hash }),
              let cert = try? CodeSigningCertificate(der: [UInt8](entry.certificate)) else { throw AppleIDProvisioningError.noCertificateContent }
        let certificates = try await c.list("certificates").filter { $0.attributes["serialNumber"].map(cert.hasSerialNumber) == true }
        let devices = platform == .macOS ? [] : try await c.list("devices").filter { $0.attributes["status"] != "DISABLED" }
        let name = "Ycode Development: \(bundleIdentifier)"
        for old in try await c.list("profiles", query: [URLQueryItem(name: "filter[name]", value: name)]) where old.attributes["name"] == name {
            try await c.delete("profiles/\(old.id)")
        }
        let profile = try await c.create("profiles", type: "profiles", attributes: ["name": name, "profileType": platform.developmentProfileType],
                                         relationships: [
                                            "bundleId": DeveloperServicesClient.link("bundleIds", appID.id),
                                            "certificates": DeveloperServicesClient.link("certificates", certificates.map(\.id)),
                                            "devices": DeveloperServicesClient.link("devices", devices.map(\.id)),
                                         ])
        guard let content = profile.attributes["profileContent"], let data = Data(base64Encoded: content) else {
            throw AppleIDProvisioningError.noProfileContent
        }
        let uuid = profile.attributes["uuid"] ?? profile.id
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        let url = profileDirectory.appendingPathComponent("\(uuid).\(platform.profileExtension)")
        try data.write(to: url, options: .atomic)
        return (url, uuid)
    }
}
