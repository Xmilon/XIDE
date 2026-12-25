// Signs an app for one iPhone with the user's Apple Account: registers its
// ID, gets a certificate and a profile, and signs the app and what is in it.
// The IDs are xtool's ("XTL-<team>.<id>"), so that an app from Linux and one
// from Windows are the same app on the iPhone, and an ID that somebody else
// has taken does not matter. (After xtool's XKit, https://github.com/xtool-org/xtool,
// Copyright (c) 2024 Kabir Oberai, MIT License; see THIRD_PARTY_NOTICES.md.)

import Foundation
import YcodeAppleID
import YcodeCodeSigner
import YcodeProvisioning
import YcodeSigning
import YcodeSubprocess
import YcodeXcodebuild

public struct AppSigner: Sendable {
    public var service: any ProvisioningService
    public var team: String
    public var keys: YcodeIdentityStore
    /// Where downloaded profiles are kept.
    public var profiles: URL

    public init(service: any ProvisioningService, team: String, keys: YcodeIdentityStore, profiles: URL) {
        self.service = service
        self.team = team
        self.keys = keys
        self.profiles = profiles
    }

    /// The signed-in account's; a paid team before a personal one.
    public static func user(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AppSigner {
        let accounts = AppleIDAccounts.user(environment: environment), provider = AppleIDAccountProvider(accounts: accounts)
        let signIn = IOSKitError("Sign in with your Apple Account first: choose Set Up in the iPhone panel. With XLauncher on the iPhone you need no sign-in: click the device at the top of the window and choose your iPhone (in XLauncher).")
        guard let account = accounts.accounts().last, let team = account.teams.first(where: { !$0.isPersonal }) ?? account.teams.first else { throw signIn }
        guard let service = provider.service(for: ProvisioningAccountInfo(id: account.appleID, kind: AppleIDProvisioningService.accountKind, title: account.name), environment: environment) else {
            throw IOSKitError("Your Apple sign-in has expired. Sign in again: choose Set Up in the iPhone panel.")
        }
        return AppSigner(service: service, team: team.id, keys: .user(environment: environment), profiles: accounts.directory.appendingPathComponent("Profiles"))
    }

    /// The ID the app gets on the iPhone.
    func identifier(_ id: String) -> String { id.hasPrefix("XTL-\(team).") ? id : "XTL-\(team).\(id)" }

    /// The app's entitlements for this team. Keychain groups start with the team of whoever signed the app before.
    func entitlements(_ old: Entitlements, id: String) -> Entitlements {
        var e = old
        if let groups = old["keychain-access-groups"]?.strings {
            let before = old["application-identifier"]?.stringValue?.split(separator: ".").first.map(String.init)
            e["keychain-access-groups"] = .array(groups.map { g in
                let name = g.replacingOccurrences(of: "$(AppIdentifierPrefix)", with: "\(team).").replacingOccurrences(of: "$(CFBundleIdentifier)", with: identifier(id))
                let first = name.prefix { $0 != "." }
                let isTeam = first == before ?? "" || first.wholeMatch(of: /[A-Z0-9]{10}/) != nil
                return .string(isTeam ? team + name.dropFirst(first.count) : "\(team).\(name)")
            })
        }
        return e
    }

    /// Signs `app` in place.
    public func sign(_ app: URL, for device: AutomaticProvisioningRequest.DeviceRegistration, say: @escaping @Sendable (String) -> Void) async throws {
        let provisioner = AutomaticProvisioner(service: service, keyring: keys, profilesDirectory: profiles)
        var options = BundleSigningOptions(digests: CodeSignerDigests.crypto)
        // Extensions first: the app's own profile is then the newest, and iOS shows its team.
        for place in ProfileEntitlements.provisionedBundles(app: app).reversed() {
            let bundle = place.isEmpty ? app : app.appendingPathComponent(place), layout = BundleLayout(bundle)
            guard let info = layout.info, let old = info["CFBundleIdentifier"]?.stringValue, let program = layout.executableURL, let code = try? Data(contentsOf: program) else {
                throw IOSKitError("\(bundle.lastPathComponent) is not a complete app.")
            }
            let id = identifier(old)
            let wanted = entitlements((try? MachOSignatureReader.read([UInt8](code)))?.first?.entitlements ?? [:], id: old)
            say("[Preparing] \(id)")
            try await allowMoreMemory(id, wanted)
            let result = try await provisioner.provision(AutomaticProvisioningRequest(team: team, bundleIdentifier: id, targetName: bundle.deletingPathExtension().lastPathComponent,
                                                                                      entitlements: wanted, registerDevices: [device])) { say("[Preparing] \($0.message)") }
            let merged = ProfileEntitlements.merge(app: wanted, profile: result.profile, bundleIdentifier: id, platform: .device("iphoneos"))
            if !merged.dropped.isEmpty { say("[Signing] warning: this Apple Account does not allow \(merged.dropped.joined(separator: ", ")) in \(bundle.lastPathComponent)") }
            guard let path = result.profile.path, let profile = FileManager.default.contents(atPath: path) else { throw IOSKitError("The profile for \(id) could not be read.") }
            options.entitlements[place] = merged.entitlements
            options.profiles[place] = profile
            options.signer = try keys.signer(for: result.identity.hash)
            var new = info
            new["CFBundleIdentifier"] = .string(id)
            try new.xmlPropertyList().write(to: layout.infoPlist)
        }
        say("[Signing]")
        try BundleSigner.sign(app, options: options)
    }

    /// The memory limit is a capability that the profile lists only when it is on. Without it the app still works.
    private func allowMoreMemory(_ id: String, _ e: Entitlements) async throws {
        let types = ["com.apple.developer.kernel.increased-memory-limit": "INCREASED_MEMORY_LIMIT", "com.apple.developer.kernel.extended-virtual-addressing": "EXTENDED_VIRTUAL_ADDRESSING"]
            .filter { e[$0.key]?.boolValue == true }.map { ProvisioningCapabilityType(rawValue: $0.value) }
        guard !types.isEmpty else { return }
        var found = try await service.bundleIDs(team: team, identifier: id).first { $0.identifier == id }
        if found == nil { found = try await service.registerBundleID(team: team, identifier: id, name: ProvisioningTexts.appIDName(id), platform: .iOS) }
        guard let found else { return }
        let have = Set(try await service.capabilities(team: team, bundleID: found).map(\.type))
        for t in types where !have.contains(t) { _ = try? await service.enableCapability(team: team, bundleID: found, ProvisioningCapabilityRequest(type: t, settings: [])) }
    }
}

/// Puts an app or an .ipa on an iPhone.
public struct AppInstaller {
    public var signer: AppSigner
    /// xide-phone, which talks to the iPhone.
    public var phone: String
    public var environment: [String: String]

    public init(signer: AppSigner, phone: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.signer = signer
        self.phone = phone
        self.environment = environment
    }

    /// xide-phone beside this program, or on the search path.
    public static func phoneTool(_ environment: [String: String] = ProcessInfo.processInfo.environment, beside program: URL? = Bundle.main.executableURL) -> String? {
        program.flatMap { SearchPath.program("xide-phone", in: $0.deletingLastPathComponent().path) } ?? SearchPath.find("xide-phone", environment: environment)
    }

    public func install(_ package: URL, udid: String, say: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default, work = fm.temporaryDirectory.appendingPathComponent("xide-ios-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let app = try Self.app(package, in: work)

        let list = try Subprocess.run(phone, ["devices"], environment: environment, timeout: 30)
        guard let line = list.stdoutText.split(whereSeparator: \.isNewline).first(where: { $0.hasSuffix("\t" + udid) }) else {
            throw IOSKitError("The iPhone is not connected with the cable.")
        }
        try await signer.sign(app, for: .init(name: String(line.dropLast(udid.count + 1)), udid: udid), say: say)

        let tools = IOSTools(swift: "", linker: "", macros: [], environment: environment)
        var errors: [String] = []
        let status = try tools.run(phone, ["install", udid, app.path], in: work) { if $0.hasPrefix("[") { say($0) } else { errors.append($0) } }
        guard status == 0 else { throw IOSKitError(errors.isEmpty ? "The iPhone did not install the app." : errors.joined(separator: "\n")) }
    }

    /// A copy of the app to sign: the folder itself, or what is in the .ipa.
    static func app(_ package: URL, in work: URL) throws -> URL {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: package.path, isDirectory: &isFolder) else { throw IOSKitError("\(package.path) does not exist.") }
        if isFolder.boolValue {
            let copy = work.appendingPathComponent(package.lastPathComponent)
            try fm.copyItem(at: package, to: copy)
            return copy
        }
        #if os(Windows)
        // Windows' own tar reads .zip files, and keeps what is in them inside the folder.
        let tar = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:/Windows") + "/System32/tar.exe"
        let r = try Subprocess.run(tar, ["-xf", package.path, "-C", work.path])
        guard r.status == 0 else { throw IOSKitError("\(package.lastPathComponent) could not be unpacked: \(r.stderrText)") }
        #else
        try ZipArchive.extract(package, to: work)
        #endif
        let payload = work.appendingPathComponent("Payload")
        guard let name = try? fm.contentsOfDirectory(atPath: payload.path).first(where: { $0.hasSuffix(".app") }) else { throw IOSKitError("There is no app in \(package.lastPathComponent).") }
        return payload.appendingPathComponent(name)
    }
}
