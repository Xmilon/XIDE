import Foundation

/// Every value Ycode's distribution code takes from `specs/ide/distribution.md`
/// and Apple's public documentation, in one place (B7-ARCHIVE). Values the
/// spec marks OPEN use its default and say so. Sources:
///
/// - **`specs/ide/distribution.md`** (levels 1–3): method sets per
///   platform, profile types and certificate kinds per method, the
///   `-exportArchive` messages and recovery lines (§5.3), echo rules
///   (§5.2), the export folder (§7), status words and the GUI's export
///   folder name (OPEN defaults).
/// - **ExportOptions**: `xcodebuild -help`, "Available keys for
///   -exportOptionsPlist" (the tool's own public help text): key names,
///   types, method names (current and deprecated), defaults and the
///   automatic certificate selectors.
/// - **App Store Connect API** (developer.apple.com, App Store Connect API
///   4.1, "Build uploads", "Uploading assets to App Store Connect",
///   "Generating Tokens for API Requests"): the endpoints, resource types,
///   attribute names, enumerations and the upload procedure (reserve,
///   send each upload operation's byte range, commit with the MD5 of the
///   whole file, poll the state).
/// - **The `.ipa` package**: a ZIP archive with the app in `Payload/`
///   (`specs/simulator/app-install-launch.md` names the same layout).
public enum DistributionValues {
    // MARK: ExportOptions (`xcodebuild -help`)

    /// Option keys of `-exportOptionsPlist`.
    public enum Key {
        public static let destination = "destination"
        public static let distributionBundleIdentifier = "distributionBundleIdentifier"
        public static let embedOnDemandResourcesAssetPacksInBundle = "embedOnDemandResourcesAssetPacksInBundle"
        public static let generateAppStoreInformation = "generateAppStoreInformation"
        public static let iCloudContainerEnvironment = "iCloudContainerEnvironment"
        public static let installerSigningCertificate = "installerSigningCertificate"
        public static let manageAppVersionAndBuildNumber = "manageAppVersionAndBuildNumber"
        public static let manifest = "manifest"
        public static let method = "method"
        public static let onDemandResourcesAssetPacksBaseURL = "onDemandResourcesAssetPacksBaseURL"
        public static let provisioningProfiles = "provisioningProfiles"
        public static let signingCertificate = "signingCertificate"
        public static let signingStyle = "signingStyle"
        public static let stripSwiftSymbols = "stripSwiftSymbols"
        public static let teamID = "teamID"
        public static let testFlightInternalTestingOnly = "testFlightInternalTestingOnly"
        public static let thinning = "thinning"
        public static let uploadSymbols = "uploadSymbols"
        /// The keys of `manifest`.
        public static let manifestAppURL = "appURL"
        public static let manifestDisplayImageURL = "displayImageURL"
        public static let manifestFullSizeImageURL = "fullSizeImageURL"
        public static let manifestAssetPackManifestURL = "assetPackManifestURL"
    }

    /// `method` values; the default is `debugging`.
    public static let methods = ["app-store-connect", "release-testing", "enterprise", "debugging", "developer-id", "mac-application", "validation"]
    public static let defaultMethod = "debugging"
    /// Deprecated `method` names and their current names.
    public static let deprecatedMethods = ["app-store": "app-store-connect", "ad-hoc": "release-testing", "development": "debugging"]
    /// `destination` values; the default is `export`.
    public static let destinations = ["export", "upload"]
    /// `signingStyle` values.
    public static let signingStyles = ["manual", "automatic"]
    /// `thinning` special values (otherwise a device model identifier).
    public static let thinningNone = "<none>"
    public static let thinningAllVariants = "<thin-for-all-variants>"
    /// The automatic certificate selectors `signingCertificate` accepts.
    public static let certificateSelectors = ["Apple Development", "Apple Distribution", "Developer ID Application", "iOS Developer",
                                              "iOS Distribution", "Mac App Distribution", "Mac Developer"]
    /// Defaults the help text states: uploadSymbols, stripSwiftSymbols and
    /// manageAppVersionAndBuildNumber YES; testFlightInternalTestingOnly and
    /// generateAppStoreInformation NO.
    public static let defaultUploadSymbols = true
    public static let defaultStripSwiftSymbols = true
    public static let defaultManageVersionAndBuildNumber = true

    // MARK: Methods, profiles and certificates per platform (distribution.md §4.4, §5.3, §6.3)

    /// The `method` values an archive of each platform takes (iOS observed;
    /// the others are the spec's OPEN defaults).
    public static func methods(forPlatform platform: String) -> [String] {
        switch platform {
        case "macosx": ["app-store-connect", "developer-id", "debugging", "mac-application", "validation"]
        case "watchos": ["app-store-connect", "release-testing", "enterprise", "debugging"]
        default: ["app-store-connect", "release-testing", "enterprise", "debugging", "validation"]
        }
    }

    /// The `destination` values each method takes.
    public static func destinations(forMethod method: String) -> [String] {
        switch method {
        case "app-store-connect": ["upload", "export"]
        case "validation": ["upload"]
        default: ["export"]
        }
    }

    /// The profile type each iOS method needs, as the messages name it.
    public static let profileTypes = ["debugging": "iOS App Development", "release-testing": "iOS Ad Hoc",
                                      "app-store-connect": "iOS App Store", "validation": "iOS App Store", "enterprise": "iOS In House"]
    /// The default certificate kind (manual signing, no `signingCertificate`).
    public static func defaultCertificateKind(forMethod method: String) -> String { method == "debugging" ? "iOS Development" : "iOS Distribution" }
    /// The summary's certificate type for ad hoc signing (§5.4).
    public static let adHocCertificateType = "Sign to Run Locally"
    /// The `dateExpires` format of the summary (OPEN default `M/d/yy`).
    public static let summaryDateFormat = "M/d/yy"

    // MARK: Messages of -exportArchive (distribution.md §5.3, §9)

    public enum Message {
        public static func methodNotValid(_ found: String, set: [String]) -> String {
            "exportOptionsPlist error for key \"method\" expected one {\(set.joined(separator: ", "))} but found \(found)"
        }
        public static func destinationNotValid(_ found: String, set: [String]) -> String {
            "exportOptionsPlist error for key \"destination\": expected one of {\(set.joined(separator: ", "))}, but found \(found)"
        }
        public static let noTeam = "No Team Found in Archive"
        public static let noTeamRecovery = "Use the Signing & Capabilities editor to assign a team to the targets and build a new archive."
        public static func unknownSigningStyle(_ s: String) -> String { "Unknown \"signingStyle\" specified \(s). Must be either automatic or manual." }
        public static func thinningNotValid(_ found: String, models: [String]) -> String {
            "exportOptionsPlist error for key \"thinning\": expected one of {\(([thinningNone, thinningAllVariants] + models).joined(separator: ", "))}, but found \(found)"
        }
        public static func profileNotInstalled(type: String, team: String, name: String) -> String {
            "No \"\(type)\" profiles for team '\(team)' matching '\(name)' are installed."
        }
        public static let profileNotInstalledRecovery = "Install a profile (in Settings ▸ Accounts or the profiles folder) or specify a different profile in your Export Options property list."
        public static func certificateNotFound(team: String, certificate: String) -> String { "No certificate for team '\(team)' matching '\(certificate)' found" }
        public static let certificateNotFoundRecovery = "Specify a different signing certificate for \"signingCertificate\" in your Export Options property list."
        public static func defaultCertificateNotFound(kind: String) -> String { "No signing certificate \"\(kind)\" found" }
        public static func defaultCertificateNotFoundRecovery(kind: String, team: String) -> String {
            "No \"\(kind)\" signing certificate matching team ID \"\(team)\" with a private key was found."
        }
        public static func noProfiles(_ bundleID: String) -> String { "No profiles for '\(bundleID)' were found" }
        public static func noProfilesRecovery(type: String, bundleID: String) -> String {
            "XIDE couldn't find any \(type) provisioning profiles matching '\(bundleID)'. Automatic signing is disabled and unable to generate a profile. To enable automatic signing, pass -allowProvisioningUpdates to xcodebuild."
        }
        public static func deprecatedMethod(_ old: String, _ new: String) -> String { "Command line name \"\(old)\" is deprecated. Use \"\(new)\" instead." }
        public static let uploadNeedsKey = "exportArchive: Uploading requires an App Store Connect API key."
        public static func wrongType(_ key: String, expected: String, found: String) -> String {
            "Couldn't load -exportOptionsPlist Failed to decode \"\(key)\". Expected to decode \(expected) but found \(found) instead."
        }
    }

    // MARK: Organizer (distribution.md §3, §4.2; OPEN defaults)

    /// The archive types by platform (`CFBundleSupportedPlatforms`).
    public static let archiveTypes = ["iphoneos": "iOS App Archive", "iphonesimulator": "iOS App Archive", "appletvos": "tvOS App Archive",
                                      "xros": "visionOS App Archive", "watchos": "watchOS App Archive", "macosx": "macOS App Archive"]
    /// Status words after a session action.
    public static let statusUploaded = "Uploaded", statusExported = "Exported", statusValidated = "Validated"
    /// The GUI's export folder: `<Name> <yyyy-MM-dd HH-mm-ss>`.
    public static let exportFolderDateFormat = "yyyy-MM-dd HH-mm-ss"
    /// The distribution log folder: `<Name>_<yyyy-MM-dd_HH-mm-ss.SSS>.xcdistributionlogs`.
    public static let distributionLogsDateFormat = "yyyy-MM-dd_HH-mm-ss.SSS"
    public static let distributionLogsExtension = "xcdistributionlogs"

    // MARK: The `.ipa` package

    /// The folder inside an `.ipa` that holds the application.
    public static let ipaPayloadFolder = "Payload"
    /// The over-the-air manifest's `platform-identifier` (§7.5).
    public static let manifestPlatformIdentifier = "com.apple.platform.iphoneos"
    /// Thinning outputs (§7, §7.4).
    public static let thinningPlist = "app-thinning.plist"
    public static let thinningReport = "App Thinning Size Report.txt"
    public static let thinningODRLimit = 2_147_483_648

    // MARK: App Store Connect API (developer.apple.com)

    public static let appStoreConnectBaseURL = URL(string: "https://api.appstoreconnect.apple.com/v1/")!
    /// Resource types and collection paths.
    public static let appsCollection = "apps"
    public static let buildsCollection = "builds"
    public static let buildUploadsCollection = "buildUploads"
    public static let buildUploadFilesCollection = "buildUploadFiles"
    /// `Platform`: `IOS`, `MAC_OS`, `TV_OS`, `VISION_OS`.
    public static let platformValues = ["iphoneos": "IOS", "macosx": "MAC_OS", "appletvos": "TV_OS", "xros": "VISION_OS"]
    /// `BuildUploadFileCreateRequest` `assetType` for the binary, and `uti` for an `.ipa`.
    public static let uploadAssetType = "ASSET"
    public static let ipaUTI = "com.apple.ipa"
    /// `ChecksumAlgorithm` of the commit's `sourceFileChecksums.file`.
    public static let checksumAlgorithm = "MD5"
    /// `BuildUploadState`.
    public static let uploadStates = ["AWAITING_UPLOAD", "PROCESSING", "FAILED", "COMPLETE"]
    /// `GET /v1/builds` filters used to find a build already uploaded.
    public static let buildsFilterApp = "filter[app]"
    public static let buildsFilterVersion = "filter[version]"
    public static let buildsFilterPreReleaseVersion = "filter[preReleaseVersion.version]"
    public static let buildsFilterPlatform = "filter[preReleaseVersion.platform]"
    public static let appsFilterBundleID = "filter[bundleId]"
}
