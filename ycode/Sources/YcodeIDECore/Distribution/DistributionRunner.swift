import Foundation
import YcodeCodeSigner
import YcodeSigning
import YcodeXcodebuild

/// Where Distribute App finds identities and profiles. The IDE's default
/// reads the keychain (macOS), the identity files the user imported and the
/// installed profiles; tests and walks give a throwaway identity.
/// (B7-SIGNBUILD publishes the IDE-wide signing API; this protocol is the
/// seam it plugs into.)
public protocol DistributionSigningSource: Sendable {
    func environment() -> ExportSigningEnvironment
}

/// The user's identities and profiles (B7-SIGNBUILD's
/// `ProductSigningEnvironment.user()`: Ycode's identity store on both
/// platforms, the keychain on macOS; the installed profiles).
public struct InstalledSigningSource: DistributionSigningSource {
    public init() {}
    public func environment() -> ExportSigningEnvironment { .user() }
}

/// A fixed environment (tests, walks, and identities loaded from files).
public struct FixedSigningSource: DistributionSigningSource {
    public let value: ExportSigningEnvironment
    public init(_ value: ExportSigningEnvironment) { self.value = value }
    public func environment() -> ExportSigningEnvironment { value }
}

/// One block of the review page (§4.2 step 5).
public struct DistributionReviewItem: Equatable, Sendable {
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var certificate: String
    public var team: String
    public var profile: String
    public var profilePath: String?
    public var entitlements: [(String, String)]

    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.bundleIdentifier == b.bundleIdentifier && a.version == b.version && a.certificate == b.certificate
            && a.team == b.team && a.profile == b.profile && a.entitlements.map { $0.0 + "=" + $0.1 } == b.entitlements.map { $0.0 + "=" + $0.1 }
    }
}

/// Runs what the sheet chose: the review's plan, the export, the upload or
/// the validation, reporting progress. The HTTP layer is a parameter; the
/// IDE passes URLSession only when the user pressed Upload.
public struct DistributionRunner: Sendable {
    public var signing: any DistributionSigningSource
    public var key: AppStoreConnectKey?
    public var transport: (any AppStoreConnectTransport)?
    public var pollInterval: TimeInterval = 5
    /// Where export logs folders go (nil: the temporary folder).
    public var logsDirectory: URL?

    public init(signing: any DistributionSigningSource = InstalledSigningSource(), key: AppStoreConnectKey? = nil,
                transport: (any AppStoreConnectTransport)? = nil) {
        self.signing = signing
        self.key = key
        self.transport = transport
    }

    /// Sets what the sheet needs from this runner: whether a key is there,
    /// whether the team can sign in-house (Enterprise), and the team when
    /// the archive has none and the user's identities belong to one team.
    public func prepare(_ flow: inout DistributionFlow) {
        let env = signing.environment()
        flow.hasAPIKey = key != nil
        flow.enterpriseTeam = env.profiles.contains { $0.kind == .enterprise }
        if flow.archive.signatureTeam == nil {
            let teams = Set(env.identities.compactMap(\.identity.team))
            if teams.count == 1 { flow.team = teams.first }
        }
    }

    /// The key Settings ▸ Accounts holds (the first one).
    public static func storedKey(_ store: AppStoreConnectKeyStore = AppStoreConnectKeyFileStore()) -> AppStoreConnectKey? {
        store.keys().first.map { AppStoreConnectKey(keyID: $0.keyID, issuerID: $0.issuerID, keyFile: $0.keyFile) }
    }

    /// The review page's blocks, or the error that stops the run (§5.3).
    public func review(_ flow: DistributionFlow) -> Result<[DistributionReviewItem], ExportError> {
        do {
            let options = try ExportOptions.decode(flow.exportOptions)
            let team = try ArchiveExporter.check(options, archive: flow.archive)
            let plan = try ArchiveExporter.plan(options, archive: flow.archive, app: flow.archive.appURL, team: team, signing: signing.environment())
            let version = "\(flow.archive.version) (\(flow.archive.build))"
            return .success(plan.items.map { item in
                let p = item.profile
                let ent = p.map { ProfileEntitlements.merge(app: [:], profile: $0, bundleIdentifier: item.bundleIdentifier, platform: .device("iphoneos")).entitlements }
                return DistributionReviewItem(
                    name: item.path.isEmpty ? flow.archive.appName + ".app" : URL(fileURLWithPath: item.path).lastPathComponent,
                    bundleIdentifier: item.bundleIdentifier, version: version,
                    certificate: plan.identity.map(\.identity.name) ?? DistributionValues.adHocCertificateType,
                    team: p.map { "\($0.teamName ?? "") (\(team))" } ?? team, profile: p?.name ?? "None", profilePath: p?.path,
                    entitlements: (ent ?? [:]).keys.sorted().map { k in (k, ent?[k].map { "\($0.propertyList)" } ?? "") })
            })
        } catch {
            return .failure(error)
        }
    }

    /// Runs the export, upload or validation. `parent` is the folder the
    /// export folder goes in.
    public func run(_ flow: DistributionFlow, parent: URL, progress: @escaping @Sendable (String, Double) -> Void) async -> DistributionOutcome {
        let options: ExportOptions
        do { options = try ExportOptions.decode(flow.exportOptions) } catch { return .failed([error.description]) }
        let env = signing.environment()
        let archive = flow.archive
        if !flow.uploads {
            progress("Packaging…", 0.2)
            let folder = parent.appendingPathComponent(DistributionFlow.exportFolderName(archive.name))
            do {
                let r = try ArchiveExporter.$logsDirectory.withValue(logsDirectory ?? ArchiveExporter.logsDirectory) {
                    try ArchiveExporter.export(archive, options: options, to: folder, signing: env) { progress($0, 0.5) }
                }
                return .exported(r.exportPath)
            } catch {
                return .failed(["\(error)"])
            }
        }
        // Validate App and uploads: local checks first (§8.3).
        let local = AppStoreConnectDistribution.localIssues(archive)
        let errors = local.filter { $0.severity == .error }.map(\.message)
        if !errors.isEmpty { return .failed(errors) }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-distribute-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        let package = staging.appendingPathComponent(archive.appName + ".ipa")
        var build = archive.build
        var asc: AppStoreConnectDistribution?
        var appID = ""
        if let key, let transport, flow.mode == .distribute {
            var a = AppStoreConnectDistribution(key: key, transport: transport)
            a.pollInterval = pollInterval
            progress("Checking App Store Connect…", 0.1)
            let check = await a.check(archive, manageBuildNumber: options.manageAppVersionAndBuildNumber) { progress($0, 0.1) }
            let e = check.issues.filter { $0.severity == .error }.map(\.message)
            if !e.isEmpty { return .failed(e) }
            build = check.build
            appID = check.appID ?? ""
            asc = a
        } else if flow.mode == .distribute {
            return .failed([DistributionValues.Message.uploadNeedsKey])
        }
        progress("Signing…", 0.25)
        do {
            try ArchiveExporter.$logsDirectory.withValue(logsDirectory ?? ArchiveExporter.logsDirectory) {
                try ArchiveExporter.export(archive, options: options, to: staging.appendingPathComponent("records"), signing: env, stagingPackage: package,
                                           build: build, writeLogsFolder: true) { progress($0, 0.3) }
            }
        } catch {
            return .failed(["\(error)"])
        }
        let packageIssues = AppStoreConnectDistribution.packageIssues(package, appName: archive.appName)
        let packageErrors = packageIssues.filter { $0.severity == .error }.map(\.message)
        if !packageErrors.isEmpty { return .failed(packageErrors) }
        guard let asc else {
            return .validated(warnings: (local + packageIssues).filter { $0.severity == .warning }.map(\.message)
                + ["App Store Connect has no public validation service; only XIDE's checks ran."])
        }
        progress("Uploading…", 0.5)
        do {
            let platform = DistributionValues.platformValues[archive.platform] ?? "IOS"
            let r = try await asc.upload(package: package, appID: appID, version: archive.version, build: build, platform: platform) { progress($0, 0.7) }
            if r.state == "FAILED" { return .failed(r.issues.filter { $0.severity == .error }.map(\.message) + ["App Store Connect could not process the build."]) }
            return .uploaded(buildUploadID: r.buildUploadID, state: r.state, build: build)
        } catch {
            return .failed(["\(error)"])
        }
    }
}
