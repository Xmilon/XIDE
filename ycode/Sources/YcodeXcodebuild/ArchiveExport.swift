import Foundation
import YcodeSigning

/// A signing identity an export can use: its description, and the signer
/// that makes the signature (an identity loaded from a file, through
/// Ycode's own signer on macOS and Linux). With no signer the identity is
/// in the macOS keychain and `codesign` signs with it.
public struct ExportIdentity: Sendable {
    public var identity: SigningIdentity
    public var signer: (any CodeSignatureSigner)?

    public init(identity: SigningIdentity, signer: (any CodeSignatureSigner)? = nil) {
        self.identity = identity
        self.signer = signer
    }
}

/// What an export signs with: the identities and installed profiles, the
/// digests and the clock. The IDE fills it from Settings ▸ Accounts and the
/// profile folders; `ycodebuild` from the keychain, the profile folders
/// and `YCODE_EXPORT_P12`; tests with a throwaway identity.
public struct ExportSigningEnvironment: Sendable {
    public var identities: [ExportIdentity]
    public var profiles: [ProvisioningProfile]
    public var digests: SigningDigests
    public var now: Date

    public init(identities: [ExportIdentity], profiles: [ProvisioningProfile], digests: SigningDigests = .builtIn, now: Date = Date()) {
        self.identities = identities
        self.profiles = profiles
        self.digests = digests
        self.now = now
    }
}

/// What an `.xcarchive` holds for an export: its `Info.plist` and the
/// application's.
public struct ArchiveContents: Sendable {
    public var url: URL
    public var name: String
    /// `Applications/X.app`.
    public var applicationPath: String
    public var appURL: URL { url.appendingPathComponent("Products/" + applicationPath) }
    public var appName: String { URL(fileURLWithPath: applicationPath).deletingPathExtension().lastPathComponent }
    public var bundleIdentifier: String
    public var version: String
    public var build: String
    public var team: String?
    /// The platform the app was built for (`DTPlatformName`, else from the
    /// bundle's layout): `iphoneos`, `iphonesimulator`, `macosx`, …
    public var platform: String
    /// A flat bundle (iOS, tvOS, watchOS, visionOS); false for a macOS app.
    public var isFlatBundle: Bool
    public var architectures: [String]
    public var minimumOSVersion: String?
    /// The team of the app's own signature (not `Info.plist`'s `Team`:
    /// `distribution.md` §5.3); nil for an unsigned or ad hoc app.
    public var signatureTeam: String?
    public var appInfo: [String: Any] { (try? Self.plist(appURL.appendingPathComponent(isFlatBundle ? "Info.plist" : "Contents/Info.plist"))) ?? [:] }

    static func plist(_ url: URL) throws -> [String: Any] {
        guard let d = try PropertyListSerialization.propertyList(from: try Data(contentsOf: url), format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return d
    }

    /// Reads an archive; nil when it has no `Info.plist` or no application.
    public static func read(_ url: URL) -> ArchiveContents? {
        guard let info = try? plist(url.appendingPathComponent("Info.plist")),
              let props = info["ApplicationProperties"] as? [String: Any], let appPath = props["ApplicationPath"] as? String else { return nil }
        let app = url.appendingPathComponent("Products/" + appPath)
        // A macOS bundle has a Contents folder; iOS-family bundles are flat.
        let flat = !FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents").path)
        let appInfo = (try? plist(app.appendingPathComponent(flat ? "Info.plist" : "Contents/Info.plist"))) ?? [:]
        let supported = (appInfo["CFBundleSupportedPlatforms"] as? [String])?.first?.lowercased()
        let platform = (appInfo["DTPlatformName"] as? String) ?? supported ?? (flat ? "iphoneos" : "macosx")
        let team = (props["Team"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ArchiveContents(url: url, name: info["Name"] as? String ?? url.deletingPathExtension().lastPathComponent, applicationPath: appPath,
                               bundleIdentifier: props["CFBundleIdentifier"] as? String ?? appInfo["CFBundleIdentifier"] as? String ?? "",
                               version: props["CFBundleShortVersionString"] as? String ?? appInfo["CFBundleShortVersionString"] as? String ?? "",
                               build: props["CFBundleVersion"] as? String ?? appInfo["CFBundleVersion"] as? String ?? "",
                               team: team, platform: platform.lowercased(), isFlatBundle: flat,
                               architectures: props["Architectures"] as? [String] ?? [], minimumOSVersion: appInfo["MinimumOSVersion"] as? String,
                               signatureTeam: (appInfo["CFBundleExecutable"] as? String).flatMap { exe in
                                   let t = Archives.signingIdentity(executable: app.appendingPathComponent(flat ? exe : "Contents/MacOS/" + exe).path).team
                                   return t.isEmpty ? nil : t
                               })
    }

    /// Whether the app was built for a simulator.
    public var isSimulatorBuild: Bool { platform.hasSuffix("simulator") }
}

/// A failed export: the message `-exportArchive` prints after
/// `error: exportArchive ` (`distribution.md` §5.3), and the recovery line
/// printed under it.
public struct ExportError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public var recovery: String?
    /// A message printed without the `exportArchive` prefix (a plist that cannot be read).
    public var plain = false
    public init(_ message: String, recovery: String? = nil, plain: Bool = false) {
        self.message = message
        self.recovery = recovery
        self.plain = plain
    }
    public var description: String { message + (recovery.map { "\n  " + $0 } ?? "") }
    /// The stderr text after `error: `.
    public var printed: String { (plain ? "" : "exportArchive ") + description }
}

/// The result of an export: the folder, the package and the files written.
public struct ExportResult: Sendable {
    public var exportPath: URL
    /// `<App>.ipa` in the export folder, or the staging package of an upload.
    public var package: URL?
    /// The names of the files in the export folder (paths for `Apps/…`).
    public var files: [String]
    /// The identity used (nil: ad hoc) and the profile of each bundle identifier.
    public var identity: SigningIdentity?
    public var profiles: [String: ProvisioningProfile]
    /// The entitlements each item was signed with, by path in the app ("" = the app).
    public var entitlements: [String: Entitlements]
    /// The build number in the package (changed when App Store Connect had the archive's).
    public var build: String
    public var log: [String]
    /// The distribution log folder (`<Name>_<date>.xcdistributionlogs`).
    public var logsFolder: URL?
}

/// What signing an export uses, resolved before anything is written: the
/// identity (nil = ad hoc, §5.4) and, per item, the profile.
public struct ExportPlan: Sendable {
    public var team: String
    public var identity: ExportIdentity?
    /// By path in the app ("" = the app) → (bundle identifier, profile).
    public var items: [(path: String, bundleIdentifier: String, profile: ProvisioningProfile?)]
    public var isAdHoc: Bool { identity == nil }
}

/// Distribute App's export for apps with flat bundles (iOS and the other
/// device platforms), following `specs/ide/distribution.md` §5–§7: the
/// options checked in the spec's order, the app re-signed with the
/// method's identity and profiles (or ad hoc), packaged as `<App>.ipa`
/// with the export folder's records.
public enum ArchiveExporter {
    /// Where the `<Name>_<date>.xcdistributionlogs` folder goes (default:
    /// the temporary folder). Tests and walks set their own folder.
    @TaskLocal public static var logsDirectory: URL?

    /// The profile kind each method needs (§6.3).
    public static func profileKind(for method: String) -> ProvisioningProfile.Kind {
        switch method {
        case "app-store-connect", "validation": .distribution
        case "release-testing": .adHoc
        case "enterprise": .enterprise
        default: .development
        }
    }

    /// The device model identifiers `thinning` accepts: Ycode's device
    /// catalog (iPhone, iPad and the Mac and Vision families that run iOS
    /// apps; `distribution.md` §7.4, OPEN list).
    public static let thinningModels = ["iPhone15,2", "iPhone15,3", "iPhone16,1", "iPhone16,2", "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4",
                                        "iPhone17,5", "iPhone18,1", "iPhone18,2", "iPhone18,3", "iPhone18,4", "iPad14,3", "iPad16,3", "iPad16,3-A",
                                        "iPad16,5", "MacFamily20,1", "RealityFamily22,1"]

    /// The checks of §5.3 that need no identity, in the spec's order.
    /// Returns the team the export signs for.
    public static func check(_ options: ExportOptions, archive: ArchiveContents) throws(ExportError) -> String {
        let methods = DistributionValues.methods(forPlatform: archive.platform.replacingOccurrences(of: "simulator", with: "os"))
        guard methods.contains(options.method) else { throw ExportError(DistributionValues.Message.methodNotValid(options.method, set: methods)) }
        let destinations = DistributionValues.destinations(forMethod: options.method)
        guard destinations.contains(options.destination) else {
            throw ExportError(DistributionValues.Message.destinationNotValid(options.destination, set: destinations))
        }
        guard let team = options.teamID ?? archive.signatureTeam else {
            throw ExportError(DistributionValues.Message.noTeam, recovery: DistributionValues.Message.noTeamRecovery)
        }
        if let s = options.signingStyle, !DistributionValues.signingStyles.contains(s) {
            throw ExportError(DistributionValues.Message.unknownSigningStyle(s))
        }
        if !options.isAppStore, options.method != "validation",
           ![DistributionValues.thinningNone, DistributionValues.thinningAllVariants].contains(options.thinning), !thinningModels.contains(options.thinning) {
            throw ExportError(DistributionValues.Message.thinningNotValid(options.thinning, models: thinningModels))
        }
        return team
    }

    /// The search selector for a certificate kind the spec names
    /// (`iOS Distribution` finds Apple Distribution certificates).
    static func searchSelector(_ s: String) -> String {
        switch s {
        case "iOS Distribution": "Apple Distribution"
        case "iOS Development", "iOS Developer": "Apple Development"
        default: s
        }
    }

    /// Resolves the identity and the profile of each item (§5.3's identity
    /// and profile checks, §6.3's matching). `signingCertificate -` with
    /// manual signing is the ad hoc path (§5.4): no identity, no profiles.
    public static func plan(_ options: ExportOptions, archive: ArchiveContents, app: URL, team: String,
                            signing env: ExportSigningEnvironment) throws(ExportError) -> ExportPlan {
        var items: [(String, String, ProvisioningProfile?)] = []
        for rel in ProfileEntitlements.provisionedBundles(app: app) {
            let bundle = rel.isEmpty ? app : app.appendingPathComponent(rel)
            guard let bid = BundleLayout(bundle).bundleIdentifier else { throw ExportError("\(bundle.lastPathComponent) has no CFBundleIdentifier.") }
            items.append((rel, bid, nil))
        }
        if options.signingCertificate == "-" && options.signingStyle == "manual" {
            return ExportPlan(team: team, identity: nil, items: items)
        }
        let type = DistributionValues.profileTypes[options.method] ?? "iOS App Development"
        let kind = profileKind(for: options.method)
        let manual = options.signingStyle == "manual"
        // A named profile is checked before the certificate.
        for i in items.indices {
            let productsPath = archive.applicationPath + (items[i].0.isEmpty ? "" : "/" + items[i].0)
            guard manual, let named = options.provisioningProfiles[items[i].1] ?? options.provisioningProfiles[productsPath] else { continue }
            guard let p = env.profiles.first(where: { ($0.name == named || $0.uuid.caseInsensitiveCompare(named) == .orderedSame)
                && ($0.teamIdentifiers.isEmpty || $0.teamIdentifiers.contains(team)) && $0.kind == kind }) else {
                throw ExportError(DistributionValues.Message.profileNotInstalled(type: type, team: team, name: named),
                                  recovery: DistributionValues.Message.profileNotInstalledRecovery)
            }
            items[i].2 = p
        }
        let named = options.signingCertificate
        let selector = named ?? DistributionValues.defaultCertificateKind(forMethod: options.method)
        let found = IdentitySelector.candidates(searchSelector(selector), team: team, in: env.identities.map(\.identity), now: env.now)
        guard let first = found.first, let id = env.identities.first(where: { $0.identity.hash == first.hash }) else {
            if let named, manual { throw ExportError(DistributionValues.Message.certificateNotFound(team: team, certificate: named),
                                                     recovery: DistributionValues.Message.certificateNotFoundRecovery) }
            throw ExportError(DistributionValues.Message.defaultCertificateNotFound(kind: selector),
                              recovery: DistributionValues.Message.defaultCertificateNotFoundRecovery(kind: selector, team: team))
        }
        for i in items.indices {
            if let p = items[i].2 {
                guard p.certificateHashes.contains(id.identity.hash) else {
                    throw ExportError("Provisioning profile \"\(p.name)\" doesn't include signing certificate \"\(id.identity.name)\".")
                }
                continue
            }
            let bid = items[i].1
            let fitting = env.profiles.filter {
                $0.covers(bundleIdentifier: bid) && !$0.isExpired(at: env.now) && $0.certificateHashes.contains(id.identity.hash) && $0.kind == kind
                    && ($0.teamIdentifiers.isEmpty || $0.teamIdentifiers.contains(team))
            }.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            guard let p = fitting.first else {
                throw ExportError(DistributionValues.Message.noProfiles(bid), recovery: DistributionValues.Message.noProfilesRecovery(type: type, bundleID: bid))
            }
            items[i].2 = p
        }
        return ExportPlan(team: team, identity: id, items: items)
    }

    /// Exports the archive's app into `exportPath` (created when missing;
    /// files of the same names are replaced). Work happens in a private
    /// folder; the results move at the end (§6). With `stagingPackage` the
    /// package goes there instead of the export folder (an upload). `build`
    /// replaces `CFBundleVersion` in every bundle of the package.
    @discardableResult
    public static func export(_ archive: ArchiveContents, options: ExportOptions, to exportPath: URL, signing env: ExportSigningEnvironment,
                              stagingPackage: URL? = nil, build: String? = nil, writeLogsFolder: Bool = true,
                              log: (String) -> Void = { _ in }) throws(ExportError) -> ExportResult {
        var lines: [String] = []
        let stamp = ISO8601DateFormatter()
        func note(_ s: String) {
            lines.append("\(stamp.string(from: Date())) \(s)")
            log(s)
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ycode-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        var logsFolder: URL?
        func writeLogs() {
            guard writeLogsFolder else { return }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = DistributionValues.distributionLogsDateFormat
            let folder = (Self.logsDirectory ?? fm.temporaryDirectory).appendingPathComponent("\(archive.name)_\(f.string(from: Date())).\(DistributionValues.distributionLogsExtension)")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("Packaging.log"))
            logsFolder = folder
        }
        if let old = options.deprecatedMethod { note(DistributionValues.Message.deprecatedMethod(old, options.method)) }
        note("Exporting \(archive.name) (\(archive.bundleIdentifier) \(archive.version) (\(archive.build))) with method \(options.method), destination \(options.destination)")
        guard archive.isFlatBundle else { throw ExportError("The method \(options.method) needs an iOS, tvOS, watchOS or visionOS app; this archive holds a macOS app.") }
        let root = work.appendingPathComponent("Root")
        let payload = root.appendingPathComponent(DistributionValues.ipaPayloadFolder)
        let app = payload.appendingPathComponent(URL(fileURLWithPath: archive.applicationPath).lastPathComponent)
        let plan: ExportPlan
        do throws(ExportError) {
            let team = try check(options, archive: archive)
            // 1. Copy the app.
            do {
                try fm.createDirectory(at: payload, withIntermediateDirectories: true)
                try fm.copyItem(at: archive.appURL, to: app)
            } catch {
                throw ExportError("Could not copy the app from the archive: \(error.localizedDescription)")
            }
            note("Copied \(archive.applicationPath) to Payload")
            plan = try Self.plan(options, archive: archive, app: app, team: team, signing: env)
        } catch {
            note("error: \(error.description)")
            writeLogs()
            throw error
        }
        note(plan.identity.map { "Signing identity: \($0.identity.name) (\($0.identity.hash))" } ?? "Signing ad hoc (Sign to Run Locally)")
        // The build number App Store Connect assigns (manageAppVersionAndBuildNumber).
        let finalBuild = build ?? archive.build
        if finalBuild != archive.build {
            for item in plan.items {
                let infoURL = (item.path.isEmpty ? app : app.appendingPathComponent(item.path)).appendingPathComponent("Info.plist")
                guard var info = try? ArchiveContents.plist(infoURL) else { continue }
                info["CFBundleVersion"] = finalBuild
                try? PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: infoURL)
            }
            note("Build number \(archive.build) → \(finalBuild)")
        }
        // 2, 8. Entitlements and signing, nested code first.
        var entitlements: [String: Entitlements] = [:]
        var profileData: [String: Data] = [:]
        var chosen: [String: ProvisioningProfile] = [:]
        var hasICloud = false
        let platform = SigningPlatform.device(archive.isSimulatorBuild ? "iphoneos" : archive.platform)
        for item in plan.items {
            let layout = BundleLayout(item.path.isEmpty ? app : app.appendingPathComponent(item.path))
            let own = existingEntitlements(layout) ?? [:]
            guard let p = item.profile else {
                entitlements[item.path] = own
                continue
            }
            guard let path = p.path, let data = fm.contents(atPath: path) else { throw ExportError("The profile \"\(p.name)\" could not be read.") }
            note("Profile for \(item.bundleIdentifier): \(p.name) (\(p.uuid))")
            let merged = ProfileEntitlements.merge(app: own, profile: p, bundleIdentifier: item.bundleIdentifier, platform: platform)
            for key in merged.dropped { note("warning: the profile \"\(p.name)\" does not allow \(key); it is left out") }
            entitlements[item.path] = distributionEntitlements(merged.entitlements, profile: p, options: options)
            if entitlements[item.path]?["com.apple.developer.icloud-container-environment"] != nil { hasICloud = true }
            profileData[item.path] = data
            chosen[item.bundleIdentifier] = p
        }
        do {
            if let id = plan.identity, id.signer == nil {
                try signWithCodesign(app, identity: id.identity.hash, entitlements: entitlements, profiles: profileData, work: work, note: note)
            } else {
                let items = try BundleSigner.sign(app, options: BundleSigningOptions(signer: plan.identity?.signer, entitlements: entitlements,
                                                                                    profiles: profileData, deep: true, digests: env.digests))
                for item in items { note("Signed \(item.path.isEmpty ? app.lastPathComponent : item.path) (\(item.identifier))") }
            }
        } catch let e as ExportError {
            throw e
        } catch {
            throw ExportError("Signing failed: \(error)")
        }
        // 4, 5. App Store content: symbols and the Swift libraries.
        let appStore = options.isAppStore || options.method == "validation"
        var symbols = false
        let swiftLibs = ((try? fm.contentsOfDirectory(atPath: app.appendingPathComponent("Frameworks").path)) ?? []).filter { $0.hasPrefix("libswift") && $0.hasSuffix(".dylib") }
        if appStore {
            if options.uploadSymbols { symbols = writeSymbols(archive, into: root.appendingPathComponent("Symbols"), note: note) }
            let support = archive.url.appendingPathComponent("SwiftSupport")
            if fm.fileExists(atPath: support.path) {
                try? fm.copyItem(at: support, to: root.appendingPathComponent("SwiftSupport"))
                note("SwiftSupport copied from the archive")
            }
        }
        if options.generateAppStoreInformation { note("warning: generateAppStoreInformation: XIDE does not write AppStoreInfo.plist") }
        // 9. The package(s).
        var written: [String] = []
        let out = work.appendingPathComponent("Out")
        let ipaName = archive.appName + ".ipa"
        var packages: [(name: String, descriptors: [[String: String]])] = []
        if appStore || options.thinning == DistributionValues.thinningNone { packages = [(ipaName, [])]
        } else if options.thinning == DistributionValues.thinningAllVariants {
            packages = [("Apps/" + ipaName, [])]
            note("warning: XIDE makes no thinned variants; Apps/ holds the universal package only")
        } else {
            packages = [("\(archive.appName)-\(UUID().uuidString).ipa", [["device": options.thinning, "os-version": archive.minimumOSVersion ?? ""]])]
            note("warning: the variant for \(options.thinning) is the universal app (XIDE does not thin asset catalogs)")
        }
        do {
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            var entries: [ZipArchive.Entry] = []
            for top in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() {
                entries.append(ZipArchive.Entry(path: top + "/", mode: 0o040755, data: Data()))
                try ZipArchive.collect(root.appendingPathComponent(top), relative: top + "/", into: &entries)
            }
            entries.removeAll { $0.path.split(separator: "/").last.map { $0 == ".DS_Store" || $0.hasPrefix("._") } ?? false }
            for pkg in packages {
                let dest = stagingPackage ?? out.appendingPathComponent(pkg.name)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try ZipArchive.write(entries, to: dest)
                if stagingPackage == nil { written.append(pkg.name) }
                note("Packaged \(pkg.name) (\(entries.count) items)")
            }
            if !appStore, options.thinning != DistributionValues.thinningNone {
                try thinningOutputs(archive, packages: packages, in: out)
                written += [DistributionValues.thinningPlist, DistributionValues.thinningReport]
            }
        } catch {
            throw ExportError("Could not write \(ipaName): \(error)")
        }
        // 11. The records.
        do {
            let echo = options.echoed(team: plan.team, appHasSwiftLibraries: !swiftLibs.isEmpty, hasICloud: hasICloud)
            try PropertyListSerialization.data(fromPropertyList: echo, format: .xml, options: 0).write(to: out.appendingPathComponent("ExportOptions.plist"))
            written.append("ExportOptions.plist")
            let summary = distributionSummary(archive, package: ipaName, plan: plan, entitlements: entitlements, build: finalBuild,
                                              symbols: appStore ? symbols : nil)
            try PropertyListSerialization.data(fromPropertyList: summary, format: .xml, options: 0)
                .write(to: out.appendingPathComponent("DistributionSummary.plist"))
            written.append("DistributionSummary.plist")
            if let manifest = options.manifest, !appStore {
                try PropertyListSerialization.data(fromPropertyList: overTheAirManifest(archive, urls: manifest), format: .xml, options: 0)
                    .write(to: out.appendingPathComponent("manifest.plist"))
                written.append("manifest.plist")
                note("manifest.plist for over-the-air installation")
            }
            note("Export finished")
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: out.appendingPathComponent("Packaging.log"))
            written.append("Packaging.log")
            // Move the results into the export folder.
            try fm.createDirectory(at: exportPath, withIntermediateDirectories: true)
            for name in written {
                let dest = exportPath.appendingPathComponent(name)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: out.appendingPathComponent(name), to: dest)
            }
        } catch {
            throw ExportError("Could not write the export folder: \(error)")
        }
        writeLogs()
        let package = stagingPackage ?? packages.first.map { exportPath.appendingPathComponent($0.name) }
        return ExportResult(exportPath: exportPath, package: package, files: written.sorted(), identity: plan.identity?.identity,
                            profiles: chosen, entitlements: entitlements, build: finalBuild, log: lines, logsFolder: logsFolder)
    }

    /// §6.2: `get-task-allow` only for debugging, `beta-reports-active` for
    /// App Store profiles, `aps-environment` and the iCloud container
    /// environment from the profile type and the options.
    static func distributionEntitlements(_ e: Entitlements, profile p: ProvisioningProfile, options: ExportOptions) -> Entitlements {
        var e = e
        e["get-task-allow"] = options.method == "debugging" ? .bool(true) : nil
        if p.kind == .distribution, p.entitlements["beta-reports-active"] != nil || options.isAppStore || options.method == "validation" {
            e["beta-reports-active"] = .bool(true)
        }
        if e["aps-environment"] != nil, let aps = p.entitlements["aps-environment"] { e["aps-environment"] = aps }
        let icloud = "com.apple.developer.icloud-container-environment"
        if e[icloud] != nil || (options.iCloudContainerEnvironment != nil && p.entitlements[icloud] != nil) {
            e[icloud] = .string(options.iCloudContainerEnvironment ?? (p.kind == .development ? "Development" : "Production"))
        }
        return e
    }

    /// `Symbols/<UUID>.symbols` from the archive's dSYMs through
    /// `symbols(1)` (macOS); elsewhere none, with a warning (§6.1 step 4).
    static func writeSymbols(_ archive: ArchiveContents, into dir: URL, note: (String) -> Void) -> Bool {
        let tool = "/usr/bin/symbols"
        let dsyms = ((try? FileManager.default.contentsOfDirectory(atPath: archive.url.appendingPathComponent("dSYMs").path)) ?? []).filter { $0.hasSuffix(".dSYM") }
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            note("warning: no symbols(1) on this system: the package has no Symbols folder")
            return false
        }
        guard !dsyms.isEmpty else {
            note("warning: the archive has no dSYMs: the package has no Symbols folder")
            return false
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var ok = true
        for d in dsyms.sorted() {
            let r = CommandRunner.system.run(tool, ["-noTextInSOD", "-noDaemon", "-arch", "all", "-symbolsPackageDir", dir.path,
                                                    archive.url.appendingPathComponent("dSYMs/" + d).path])
            note("symbols \(d): exit \(r.status)")
            ok = ok && r.status == 0
        }
        return ok
    }

    static func relativePath(_ item: URL, to root: URL) -> String {
        let a = item.standardizedFileURL.pathComponents, b = root.standardizedFileURL.pathComponents
        return a.starts(with: b) ? a.dropFirst(b.count).joined(separator: "/") : item.lastPathComponent
    }

    static func existingEntitlements(_ layout: BundleLayout) -> Entitlements? {
        guard let exe = layout.executableURL, let data = FileManager.default.contents(atPath: exe.path) else { return nil }
        return (try? MachOSignatureReader.read([UInt8](data)))?.first?.entitlements
    }

    /// Signing with a keychain identity (macOS): the profiles embedded, then
    /// `codesign` for each item, nested code first (§6.1 step 8).
    static func signWithCodesign(_ app: URL, identity: String, entitlements: [String: Entitlements], profiles: [String: Data], work: URL,
                                 note: (String) -> Void) throws {
        guard FileManager.default.isExecutableFile(atPath: CodesignCommand.codesign) else {
            throw ExportError("The identity is in the keychain, which needs codesign (macOS). Import the identity in Settings ▸ Accounts to sign on this system.")
        }
        for (rel, data) in profiles {
            try data.write(to: (rel.isEmpty ? app : app.appendingPathComponent(rel)).appendingPathComponent("embedded.mobileprovision"))
        }
        for item in NestedCode.signingOrder(bundle: app) {
            let rel = relativePath(item, to: app)
            var args = ["-f", "-s", identity]
            if let e = entitlements[rel] {
                let url = work.appendingPathComponent("entitlements-\(UUID().uuidString).plist")
                try e.xmlPropertyList().write(to: url)
                args += ["--entitlements", url.path, "--generate-entitlement-der"]
            }
            args += ["--preserve-metadata=identifier,flags,runtime,launch-constraints,library-constraints", "--strip-disallowed-xattrs", item.path]
            let r = CommandRunner.system.run(CodesignCommand.codesign, args)
            guard r.status == 0 else { throw ExportError("codesign failed for \(rel.isEmpty ? app.lastPathComponent : rel) (exit \(r.status)).") }
            note("codesign \(args.dropLast().joined(separator: " ")) \(rel.isEmpty ? app.lastPathComponent : rel)")
        }
    }

    /// `DistributionSummary.plist` (§7.3): per package, one dictionary for
    /// the app with its nested items in `embeddedBinaries`.
    static func distributionSummary(_ a: ArchiveContents, package: String, plan: ExportPlan, entitlements: [String: Entitlements], build: String,
                                    symbols: Bool?) -> [String: Any] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = DistributionValues.summaryDateFormat
        let certificate: [String: Any] = plan.identity.map { id in
            ["type": id.identity.kind, "SHA1": id.identity.hash, "dateExpires": id.identity.expires.map(f.string(from:)) ?? ""]
        } ?? ["type": DistributionValues.adHocCertificateType, "SHA1": "", "dateExpires": ""]
        func entry(_ item: (path: String, bundleIdentifier: String, profile: ProvisioningProfile?)) -> [String: Any] {
            var d: [String: Any] = [
                "name": item.path.isEmpty ? a.appName + ".app" : URL(fileURLWithPath: item.path).lastPathComponent,
                "versionNumber": a.version, "buildNumber": build, "architectures": a.architectures, "certificate": certificate,
                "team": ["id": plan.team, "name": item.profile?.teamName ?? ""],
            ]
            if let symbols { d["symbols"] = symbols }
            if let p = item.profile {
                d["profile"] = ["name": p.name, "UUID": p.uuid]
                d["entitlements"] = (entitlements[item.path] ?? [:]).mapValues(\.propertyList)
            }
            return d
        }
        guard let app = plan.items.first(where: { $0.path.isEmpty }) else { return [package: []] }
        var top = entry(app)
        let nested = plan.items.filter { !$0.path.isEmpty }.map(entry)
        if !nested.isEmpty { top["embeddedBinaries"] = nested }
        return [package: [top]]
    }

    /// `app-thinning.plist` and the size report (§7.4) for the packages written.
    static func thinningOutputs(_ a: ArchiveContents, packages: [(name: String, descriptors: [[String: String]])], in dir: URL) throws {
        var variants: [String: Any] = [:]
        var report = "App Thinning Size Report for All Variants of \(a.appName)\n\n"
        func kb(_ n: Int) -> String { n == 0 ? "Zero KB" : "\(max(1, n / 1024)) KB" }
        for p in packages {
            let url = dir.appendingPathComponent(p.name)
            let compressed = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let uncompressed = ((try? ZipArchive.read(url)) ?? []).reduce(0) { $0 + $1.data.count }
            variants[p.name] = [
                "variantDescriptors": p.descriptors, "sizeCompressedApp": compressed, "sizeUncompressedApp": uncompressed,
                "sizeCompressedODR": 0, "sizeUncompressedODR": 0, "sizeCompressedAppAndODR": compressed, "sizeUncompressedAppAndODR": uncompressed,
                "sizeUncompressedInitialPrefetchedODR": 0, "limitUncompressedInitialPrefetchedODR": DistributionValues.thinningODRLimit,
                "sizeUncompressedInitialPrefetchedODRExceedsLimit": false, "tagsUncompressedInitialPrefetchedODR": [String](),
                "onDemandResourcesAssetPacks": [String: Any](),
            ] as [String: Any]
            let described = p.descriptors.isEmpty ? "Universal" : p.descriptors.map { "[device: \($0["device"] ?? ""), os-version: \($0["os-version"] ?? "")]" }.joined(separator: ", ")
            report += "Variant: \(URL(fileURLWithPath: p.name).lastPathComponent)\nSupported variant descriptors: \(described)\n"
            report += "App + On Demand Resources size: \(kb(compressed)) compressed, \(kb(uncompressed)) uncompressed\n"
            report += "App size: \(kb(compressed)) compressed, \(kb(uncompressed)) uncompressed\n"
            report += "On Demand Resources size: Zero KB compressed, Zero KB uncompressed\n\n"
        }
        try PropertyListSerialization.data(fromPropertyList: ["variants": variants], format: .xml, options: 0)
            .write(to: dir.appendingPathComponent(DistributionValues.thinningPlist))
        try Data(report.utf8).write(to: dir.appendingPathComponent(DistributionValues.thinningReport))
    }

    /// The over-the-air installation manifest (§7.5).
    static func overTheAirManifest(_ a: ArchiveContents, urls: [String: String]) -> [String: Any] {
        typealias K = DistributionValues.Key
        var assets: [[String: Any]] = [["kind": "software-package", "url": urls[K.manifestAppURL] ?? ""]]
        if let u = urls[K.manifestDisplayImageURL] { assets.append(["kind": "display-image", "url": u]) }
        if let u = urls[K.manifestFullSizeImageURL] { assets.append(["kind": "full-size-image", "url": u]) }
        let metadata: [String: Any] = ["bundle-identifier": a.bundleIdentifier, "bundle-version": a.version, "kind": "software",
                                       "platform-identifier": DistributionValues.manifestPlatformIdentifier, "title": a.appName]
        return ["items": [["assets": assets, "metadata": metadata] as [String: Any]]]
    }
}
