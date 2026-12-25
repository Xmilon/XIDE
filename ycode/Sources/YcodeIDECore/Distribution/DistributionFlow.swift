import Foundation
import YcodeSigning
import YcodeXcodebuild

/// The Distribute App (and Validate App) sheet's state, shared by the macOS
/// IDE and the Linux IDE, which only draw it: the page shown, the method,
/// the options, the re-sign choice and the buttons. `specs/ide/distribution.md` §4.
public struct DistributionFlow: Sendable {
    /// A row of the method list (§4.1).
    public enum Preset: String, CaseIterable, Sendable {
        case appStoreConnect, testFlightInternal, releaseTesting, enterprise, debugging, custom
    }

    public struct MethodRow: Equatable, Sendable {
        public var preset: Preset
        public var title: String
        public var detail: String
        /// The row's symbol (a name both macOS and OpenViews draw).
        public var symbol: String
    }

    /// The method list's rows: titles from the spec, descriptions in Ycode's words.
    public static let allRows: [MethodRow] = [
        MethodRow(preset: .appStoreConnect, title: "App Store Connect",
                  detail: "Upload to App Store Connect to test with TestFlight (internal and external testers) and submit to the App Store.", symbol: "cloud"),
        MethodRow(preset: .testFlightInternal, title: "TestFlight Internal Only",
                  detail: "Upload a build only your team can test in TestFlight. It can't be submitted to the App Store.", symbol: "person.2"),
        MethodRow(preset: .releaseTesting, title: "Release Testing",
                  detail: "Export a distribution-signed package to install on your registered devices.", symbol: "iphone"),
        MethodRow(preset: .enterprise, title: "Enterprise",
                  detail: "Export a package signed for in-house distribution in your organization.", symbol: "building.columns"),
        MethodRow(preset: .debugging, title: "Debugging",
                  detail: "Export a development-signed package to install on your team's registered devices.", symbol: "hammer"),
        MethodRow(preset: .custom, title: "Custom", detail: "Choose the method, destination, options and signing yourself.", symbol: "slider.horizontal.3"),
    ]

    public enum Page: String, Sendable {
        case methods, customMethod, destination, options, resign, review, progress, result
    }

    /// What the sheet does: Distribute App, or Validate App (§4.5).
    public enum Mode: Sendable { case distribute, validate }

    public let archive: ArchiveContents
    public let mode: Mode
    public private(set) var page: Page
    public private(set) var visited: [Page] = []
    public var preset: Preset = .appStoreConnect
    /// Custom's method page.
    public var customMethod = "app-store-connect"
    public var destination = "upload"
    // Options (§4.3).
    public var uploadSymbols = true
    public var manageVersionAndBuildNumber = true
    public var stripSwiftSymbols = true
    public var testFlightInternalOnly = false
    public var thinning = DistributionValues.thinningNone
    public var includeManifest = false
    public var manifestAppURL = "", manifestDisplayImageURL = "", manifestFullSizeImageURL = ""
    public var iCloudContainerEnvironment: String?
    /// Re-sign (§4.2 step 4).
    public var automaticSigning = true
    /// Manual signing: per item path ("" = the app), the certificate's SHA-1
    /// and the profile's UUID.
    public var manualCertificate: String?
    public var manualProfiles: [String: String] = [:]
    /// Whether the team is an enterprise team (Enterprise row shown).
    public var enterpriseTeam = false
    /// The team the export signs for: the archive's (from its signature),
    /// else the one team of the user's signing identities (`DistributionRunner.prepare`).
    public var team: String?
    /// Whether Settings ▸ Accounts has an App Store Connect API key (§8.4).
    public var hasAPIKey = false
    /// Progress and result.
    public var progressLines: [String] = []
    public var progressFraction: Double = 0
    public var outcome: DistributionOutcome?

    public init(archive: ArchiveContents, mode: Mode = .distribute) {
        self.archive = archive
        self.mode = mode
        page = mode == .validate ? .resign : .methods
        if mode == .validate { customMethod = "validation" }
    }

    /// The rows the method list shows (Enterprise only for enterprise teams).
    public var rows: [MethodRow] { Self.allRows.filter { $0.preset != .enterprise || enterpriseTeam } }

    /// Custom's methods (§4.2 step 1).
    public var customMethods: [(method: String, title: String)] {
        [("app-store-connect", "App Store Connect"), ("release-testing", "Release Testing")] + (enterpriseTeam ? [("enterprise", "Enterprise")] : [])
            + [("debugging", "Debugging")]
    }

    /// The method the export runs with.
    public var method: String {
        if mode == .validate { return "validation" }
        switch preset {
        case .appStoreConnect, .testFlightInternal: return "app-store-connect"
        case .releaseTesting: return "release-testing"
        case .enterprise: return "enterprise"
        case .debugging: return "debugging"
        case .custom: return customMethod
        }
    }

    public var isAppStore: Bool { method == "app-store-connect" || method == "validation" }

    /// Whether the run uploads (or validates) rather than exports.
    public var uploads: Bool {
        if mode == .validate { return true }
        switch preset {
        case .appStoreConnect, .testFlightInternal: return true
        case .custom: return customMethod == "app-store-connect" && destination == "upload"
        default: return false
        }
    }

    /// The pages of this run, in order.
    public var pages: [Page] {
        if mode == .validate { return [.resign, .review, .progress, .result] }
        switch preset {
        case .custom:
            return [.methods, .customMethod] + (customMethod == "app-store-connect" ? [.destination] : []) + [.options, .resign, .review, .progress, .result]
        default:
            return [.methods, .review, .progress, .result]
        }
    }

    /// The page header.
    public var title: String {
        switch page {
        case .methods: "Select a method for distribution"
        case .customMethod: "Select a method for distribution"
        case .destination: "Select a destination"
        case .options: isAppStore ? "App Store Connect distribution options" : "Distribution options"
        case .resign: "Select signing options"
        case .review: "Review content"
        case .progress: uploads ? (mode == .validate ? "Validating…" : "Uploading…") : "Exporting…"
        case .result: resultTitle
        }
    }

    var resultTitle: String {
        guard let outcome else { return "" }
        switch outcome {
        case .exported: return "Export complete"
        case .uploaded: return "Upload complete"
        case .validated: return "Validation complete"
        case .failed: return mode == .validate ? "Validation failed" : (uploads ? "Upload failed" : "Export failed")
        }
    }

    /// The default button's title on this page.
    public var nextTitle: String {
        switch page {
        case .methods: preset == .custom ? "Next" : "Distribute"
        case .review: mode == .validate ? "Validate" : (uploads ? "Upload" : "Export")
        case .result: "Done"
        default: "Next"
        }
    }

    public var canGoBack: Bool { !visited.isEmpty && page != .progress && page != .result }

    /// Why Next is disabled on this page (nil: enabled).
    public var blocker: String? {
        switch page {
        case .methods, .customMethod:
            if uploads && !hasAPIKey { return "Uploading needs an App Store Connect API key. Add one in Settings ▸ Accounts." }
        case .options:
            if includeManifest, [manifestAppURL, manifestDisplayImageURL, manifestFullSizeImageURL].contains(where: { !$0.hasPrefix("https://") }) {
                return "The manifest's URLs must start with https://."
            }
        case .resign:
            if !automaticSigning && manualCertificate == nil { return "Choose a distribution certificate." }
        case .progress:
            return "Working…"
        default:
            break
        }
        return nil
    }

    public var canGoNext: Bool { blocker == nil }

    /// Goes to the next page; on the review page this is the run, which the
    /// caller starts after this returns `.progress`.
    @discardableResult
    public mutating func next() -> Page {
        guard canGoNext else { return page }
        if page == .methods, preset != .custom { visited.append(page); page = .review; return page }
        let list = pages
        guard let i = list.firstIndex(of: page), i + 1 < list.count else { return page }
        visited.append(page)
        page = list[i + 1]
        if page == .options { applyMethodDefaults() }
        return page
    }

    public mutating func back() {
        guard canGoBack, let last = visited.popLast() else { return }
        page = last
    }

    /// Selects a method row by its title (the drivers' and tests' hook).
    public mutating func choose(_ preset: Preset) {
        self.preset = preset
        destination = preset == .releaseTesting || preset == .enterprise || preset == .debugging ? "export" : "upload"
    }

    mutating func applyMethodDefaults() {
        if !isAppStore { destination = "export" }
    }

    /// The run finished.
    public mutating func finish(_ outcome: DistributionOutcome) {
        self.outcome = outcome
        progressFraction = 1
        visited.append(page)
        page = .result
    }

    /// The export options of this run (§4.1's presets, §4.2–§4.3's choices).
    public var exportOptions: [String: Any] {
        typealias K = DistributionValues.Key
        var d: [String: Any] = [K.method: method, K.destination: uploads ? "upload" : "export",
                                K.signingStyle: automaticSigning ? "automatic" : "manual", K.stripSwiftSymbols: stripSwiftSymbols]
        if let team = team ?? archive.signatureTeam { d[K.teamID] = team }
        if isAppStore {
            d[K.uploadSymbols] = uploadSymbols
            d[K.manageAppVersionAndBuildNumber] = manageVersionAndBuildNumber
            d[K.testFlightInternalTestingOnly] = preset == .testFlightInternal || testFlightInternalOnly
        } else {
            d[K.thinning] = thinning
            if includeManifest {
                d[K.manifest] = [K.manifestAppURL: manifestAppURL, K.manifestDisplayImageURL: manifestDisplayImageURL,
                                 K.manifestFullSizeImageURL: manifestFullSizeImageURL]
            }
            if let iCloudContainerEnvironment { d[K.iCloudContainerEnvironment] = iCloudContainerEnvironment }
        }
        if !automaticSigning, let manualCertificate {
            d[K.signingCertificate] = manualCertificate
            if !manualProfiles.isEmpty { d[K.provisioningProfiles] = manualProfiles }
        }
        return d
    }

    /// The export folder's name: `<Name> <yyyy-MM-dd HH-mm-ss>` (§4.2 step 7).
    public static func exportFolderName(_ name: String, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = DistributionValues.exportFolderDateFormat
        return "\(name) \(f.string(from: date))"
    }
}

/// How a run ended.
public enum DistributionOutcome: Equatable, Sendable {
    case exported(URL)
    case uploaded(buildUploadID: String, state: String, build: String)
    case validated(warnings: [String])
    case failed([String])

    /// The result page's message.
    public var message: String {
        switch self {
        case .exported(let url): "Your app was exported to \(url.lastPathComponent)."
        case .uploaded(_, let state, let build):
            "Build \(build) was uploaded to App Store Connect (\(state == "COMPLETE" ? "processing finished" : "processing")). It appears in TestFlight when App Store Connect has processed it."
        case .validated(let w): w.isEmpty ? "Your app passed XIDE's checks." : "Your app passed XIDE's checks with \(w.count) warning\(w.count == 1 ? "" : "s")."
        case .failed(let errors): errors.first ?? "The distribution failed."
        }
    }
}
