import Foundation
import YcodeCodeSigner
import YcodeSigning
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One finding of Validate App or an upload: an error stops the upload, a
/// warning does not.
public struct DistributionIssue: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Sendable { case error, warning }
    public var severity: Severity
    public var message: String
    /// App Store Connect's code (`StateDetail.code`), when it sent one.
    public var code: String?

    public init(_ severity: Severity, _ message: String, code: String? = nil) {
        self.severity = severity
        self.message = message
        self.code = code
    }

    public var description: String { "\(severity.rawValue): \(message)\(code.map { " (\($0))" } ?? "")" }
}

/// Validate App and Upload through the public App Store Connect API
/// (`DistributionValues` lists the endpoints and values, from Apple's
/// documentation). Requests carry a token made from the user's API key
/// (Settings ▸ Accounts); the HTTP layer is a parameter, so tests use a
/// mock and nothing reaches Apple unless the user starts an upload.
public struct AppStoreConnectDistribution: Sendable {
    public let tokens: AppStoreConnectTokenGenerator
    public let transport: any AppStoreConnectTransport
    /// Between two reads of a build upload's state.
    public var pollInterval: TimeInterval = 5
    /// Reads of the state before the upload is reported as still processing.
    public var maxPolls = 60
    /// A dry run: requests carry this text instead of a signed token (the
    /// key file is not read), for `AppStoreConnectDryRun`.
    public var tokenPlaceholder: String?

    public init(key: AppStoreConnectKey, transport: any AppStoreConnectTransport = URLSessionTransport(), now: @escaping @Sendable () -> Date = { Date() }) {
        tokens = AppStoreConnectTokenGenerator(key: key, now: now)
        self.transport = transport
    }

    // MARK: Requests

    /// A signed request to the API (`path` under `/v1/`).
    public func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) throws -> URLRequest {
        var c = URLComponents(url: DistributionValues.appStoreConnectBaseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.setValue("Bearer " + (try tokenPlaceholder ?? tokens.token()), forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return r
    }

    /// Sends a request and reads its JSON:API answer.
    func send(_ r: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await transport.send(r)
        guard (200..<300).contains(response.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let first = (object?["errors"] as? [[String: Any]])?.first
            let detail = (first?["detail"] as? String) ?? (first?["title"] as? String) ?? ""
            throw AppStoreConnectError.http(status: response.statusCode, detail: detail)
        }
        if data.isEmpty { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AppStoreConnectError.decoding("not an object") }
        return object
    }

    // MARK: Validate

    /// The app record for a bundle identifier: its ID and name.
    public func app(bundleIdentifier: String) async throws -> (id: String, name: String)? {
        let r = try request("GET", DistributionValues.appsCollection, query: [URLQueryItem(name: DistributionValues.appsFilterBundleID, value: bundleIdentifier),
                                                                             URLQueryItem(name: "fields[apps]", value: "name,bundleId"),
                                                                             URLQueryItem(name: "limit", value: "1")])
        let items = try await send(r)["data"] as? [[String: Any]] ?? []
        guard let first = items.first, let id = first["id"] as? String else { return nil }
        return (id, (first["attributes"] as? [String: Any])?["name"] as? String ?? "")
    }

    /// The build numbers already uploaded for a version of the app.
    public func buildNumbers(appID: String, version: String, platform: String) async throws -> [String] {
        let r = try request("GET", DistributionValues.buildsCollection, query: [
            URLQueryItem(name: DistributionValues.buildsFilterApp, value: appID),
            URLQueryItem(name: DistributionValues.buildsFilterPreReleaseVersion, value: version),
            URLQueryItem(name: DistributionValues.buildsFilterPlatform, value: platform),
            URLQueryItem(name: "fields[builds]", value: "version"), URLQueryItem(name: "limit", value: "200"),
        ])
        let items = try await send(r)["data"] as? [[String: Any]] ?? []
        return items.compactMap { ($0["attributes"] as? [String: Any])?["version"] as? String }
    }

    /// What App Store Connect knows about the archive: the app record, and
    /// the build numbers taken for its version.
    public struct RemoteCheck: Sendable {
        public var appID: String?
        public var appName: String?
        public var takenBuilds: [String] = []
        public var issues: [DistributionIssue] = []
        /// The build number to upload with: the archive's, or (when Ycode
        /// manages it and the archive's is taken) the next free one.
        public var build: String
    }

    public func check(_ archive: ArchiveContents, manageBuildNumber: Bool, progress: @Sendable (String) -> Void = { _ in }) async -> RemoteCheck {
        var out = RemoteCheck(build: archive.build)
        let platform = DistributionValues.platformValues[archive.platform] ?? "IOS"
        do {
            guard let app = try await app(bundleIdentifier: archive.bundleIdentifier) else {
                out.issues.append(DistributionIssue(.error, "App Store Connect has no app record for \(archive.bundleIdentifier). Create the app in App Store Connect first."))
                return out
            }
            out.appID = app.id
            out.appName = app.name
            progress("App record: \(app.name) (\(app.id))")
            out.takenBuilds = try await buildNumbers(appID: app.id, version: archive.version, platform: platform)
            progress("Builds uploaded for \(archive.version): \(out.takenBuilds.isEmpty ? "none" : out.takenBuilds.joined(separator: ", "))")
            if out.takenBuilds.contains(archive.build) {
                if manageBuildNumber {
                    out.build = Self.nextBuild(after: out.takenBuilds + [archive.build])
                    progress("Build \(archive.build) is taken; the package uses \(out.build)")
                } else {
                    out.issues.append(DistributionIssue(.error, "Build \(archive.build) of version \(archive.version) was already uploaded. Increase CFBundleVersion."))
                }
            }
        } catch {
            out.issues.append(DistributionIssue(.error, "\(error)"))
        }
        return out
    }

    /// One more than the highest numeric build (the last dotted part).
    public static func nextBuild(after builds: [String]) -> String {
        let highest = builds.compactMap { b -> [Int]? in
            let parts = b.split(separator: ".").map { Int($0) }
            return parts.contains(nil) ? nil : parts.compactMap { $0 }
        }.max { $0.lexicographicallyPrecedes($1) } ?? [0]
        var next = highest
        next[next.count - 1] += 1
        return next.map(String.init).joined(separator: ".")
    }

    /// The checks Ycode makes without App Store Connect: what the archive
    /// is built for, its version numbers and the keys App Store builds
    /// need; with a package, its signature and profile.
    public static func localIssues(_ a: ArchiveContents, package: URL? = nil) -> [DistributionIssue] {
        var out: [DistributionIssue] = []
        if a.isSimulatorBuild {
            out.append(DistributionIssue(.error, "The archive was built for the \(a.platform) platform. App Store Connect accepts builds for devices only: archive for Any iOS Device (generic/platform=iOS)."))
        }
        if !a.isFlatBundle { out.append(DistributionIssue(.error, "XIDE uploads iOS, tvOS, watchOS and visionOS apps; this archive holds a macOS app.")) }
        func numeric(_ s: String, max: Int) -> Bool {
            let parts = s.split(separator: ".", omittingEmptySubsequences: false)
            return !parts.isEmpty && parts.count <= max && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        }
        if a.bundleIdentifier.isEmpty { out.append(DistributionIssue(.error, "The app has no CFBundleIdentifier.")) }
        if a.version.isEmpty { out.append(DistributionIssue(.error, "The app has no CFBundleShortVersionString."))
        } else if !numeric(a.version, max: 3) { out.append(DistributionIssue(.error, "CFBundleShortVersionString \"\(a.version)\" must be one to three period-separated integers.")) }
        if a.build.isEmpty { out.append(DistributionIssue(.error, "The app has no CFBundleVersion."))
        } else if !numeric(a.build, max: 3) { out.append(DistributionIssue(.error, "CFBundleVersion \"\(a.build)\" must be one to three period-separated integers.")) }
        let others = a.architectures.filter { $0 != "arm64" }
        if !others.isEmpty { out.append(DistributionIssue(.error, "The app has architectures other than arm64 (\(others.joined(separator: ", "))); App Store apps are arm64 only.")) }
        let info = a.appInfo
        if info["MinimumOSVersion"] == nil { out.append(DistributionIssue(.warning, "The app's Info.plist has no MinimumOSVersion.")) }
        if info["CFBundleIcons"] == nil && info["CFBundleIconName"] == nil && info["CFBundleIconFiles"] == nil {
            out.append(DistributionIssue(.error, "The app has no app icon (CFBundleIcons from an AppIcon set in the asset catalog). App Store Connect needs one."))
        }
        if info["UILaunchScreen"] == nil && info["UILaunchStoryboardName"] == nil && a.platform == "iphoneos" {
            out.append(DistributionIssue(.warning, "The app has no launch screen (UILaunchScreen or UILaunchStoryboardName)."))
        }
        if info["UIRequiredDeviceCapabilities"] == nil {
            out.append(DistributionIssue(.warning, "The app's Info.plist has no UIRequiredDeviceCapabilities."))
        }
        if info["ITSAppUsesNonExemptEncryption"] == nil {
            out.append(DistributionIssue(.warning, "The app's Info.plist has no ITSAppUsesNonExemptEncryption; App Store Connect will ask about encryption."))
        }
        if let package { out += packageIssues(package, appName: a.appName) }
        return out
    }

    /// Checks of an exported package: the layout, the signature and the
    /// embedded profile.
    public static func packageIssues(_ package: URL, appName: String) -> [DistributionIssue] {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ycode-validate-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        do { try ZipArchive.extract(package, to: dir) } catch { return [DistributionIssue(.error, "The package could not be read: \(error)")] }
        let app = dir.appendingPathComponent("Payload/\(appName).app")
        guard fm.fileExists(atPath: app.path) else { return [DistributionIssue(.error, "The package has no Payload/\(appName).app.")] }
        var out: [DistributionIssue] = []
        for p in SignatureVerifier.check(app).problems { out.append(DistributionIssue(.error, "Signature: \(p)")) }
        if let data = fm.contents(atPath: app.appendingPathComponent("embedded.mobileprovision").path),
           let content = CMSSignedData.profileContent(data) ?? Optional(data), let profile = try? ProvisioningProfile(propertyList: content) {
            if profile.kind != .distribution { out.append(DistributionIssue(.error, "The embedded profile \"\(profile.name)\" is not an App Store profile.")) }
            if profile.isExpired(at: Date()) { out.append(DistributionIssue(.error, "The embedded profile \"\(profile.name)\" has expired.")) }
        } else {
            out.append(DistributionIssue(.error, "The app has no embedded provisioning profile."))
        }
        if let exe = BundleLayout(app).executableURL, let data = fm.contents(atPath: exe.path),
           let info = try? MachOSignatureReader.read([UInt8](data)).first, info.entitlements?["get-task-allow"]?.boolValue == true {
            out.append(DistributionIssue(.error, "The app is signed with get-task-allow (a development signature)."))
        }
        return out
    }

    // MARK: Upload

    public struct UploadResult: Sendable, Equatable {
        public var buildUploadID: String
        /// `BuildUploadState` when the last read was made.
        public var state: String
        public var issues: [DistributionIssue]
    }

    /// Uploads a package: a build upload for the app, a reservation for the
    /// file, each upload operation's byte range, the commit with the
    /// file's MD5, then the state until App Store Connect finishes.
    public func upload(package: URL, appID: String, version: String, build: String, platform: String,
                       progress: @Sendable (String) -> Void = { _ in }) async throws -> UploadResult {
        let data = try Data(contentsOf: package)
        let created = try await send(request("POST", DistributionValues.buildUploadsCollection, body: ["data": [
            "type": DistributionValues.buildUploadsCollection,
            "attributes": ["cfBundleShortVersionString": version, "cfBundleVersion": build, "platform": platform],
            "relationships": ["app": ["data": ["type": DistributionValues.appsCollection, "id": appID]]],
        ]]))
        guard let uploadID = (created["data"] as? [String: Any])?["id"] as? String else { throw AppStoreConnectError.decoding("no build upload ID") }
        progress("Reserved build upload \(uploadID) for \(version) (\(build)), \(platform)")
        let reserved = try await send(request("POST", DistributionValues.buildUploadFilesCollection, body: ["data": [
            "type": DistributionValues.buildUploadFilesCollection,
            "attributes": ["assetType": DistributionValues.uploadAssetType, "fileName": package.lastPathComponent, "fileSize": data.count,
                           "uti": DistributionValues.ipaUTI],
            "relationships": ["buildUpload": ["data": ["type": DistributionValues.buildUploadsCollection, "id": uploadID]]],
        ]]))
        guard let file = reserved["data"] as? [String: Any], let fileID = file["id"] as? String else { throw AppStoreConnectError.decoding("no build upload file ID") }
        let operations = ((file["attributes"] as? [String: Any])?["uploadOperations"] as? [[String: Any]]) ?? []
        guard !operations.isEmpty else { throw AppStoreConnectError.decoding("no upload operations") }
        progress("Reserved file \(fileID): \(package.lastPathComponent), \(data.count) bytes in \(operations.count) part\(operations.count == 1 ? "" : "s")")
        for (i, op) in operations.enumerated() {
            guard let urlText = op["url"] as? String, let url = URL(string: urlText) else { throw AppStoreConnectError.decoding("an upload operation without a URL") }
            let offset = (op["offset"] as? Int) ?? 0, length = (op["length"] as? Int) ?? data.count
            guard offset >= 0, length > 0, offset + length <= data.count else { throw AppStoreConnectError.decoding("an upload operation outside the file") }
            // The operation's URL is signed by App Store Connect: no token.
            var r = URLRequest(url: url)
            r.httpMethod = (op["method"] as? String) ?? "PUT"
            for h in (op["requestHeaders"] as? [[String: Any]]) ?? [] {
                if let n = h["name"] as? String, let v = h["value"] as? String { r.setValue(v, forHTTPHeaderField: n) }
            }
            r.httpBody = data.subdata(in: offset..<(offset + length))
            let (_, response) = try await transport.send(r)
            guard (200..<300).contains(response.statusCode) else { throw AppStoreConnectError.http(status: response.statusCode, detail: "upload part \(i + 1)") }
            progress("Sent part \(i + 1) of \(operations.count) (bytes \(offset)–\(offset + length - 1))")
        }
        let md5 = MD5.digest([UInt8](data)).map { String(format: "%02x", $0) }.joined()
        _ = try await send(request("PATCH", DistributionValues.buildUploadFilesCollection + "/" + fileID, body: ["data": [
            "type": DistributionValues.buildUploadFilesCollection, "id": fileID,
            "attributes": ["uploaded": true, "sourceFileChecksums": ["file": ["hash": md5, "algorithm": DistributionValues.checksumAlgorithm]]],
        ]]))
        progress("Committed \(package.lastPathComponent) (MD5 \(md5))")
        var state = "AWAITING_UPLOAD"
        var issues: [DistributionIssue] = []
        for n in 0..<max(maxPolls, 1) {
            if n > 0, pollInterval > 0 { try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000)) }
            let read = try await send(request("GET", DistributionValues.buildUploadsCollection + "/" + uploadID))
            let s = ((read["data"] as? [String: Any])?["attributes"] as? [String: Any])?["state"] as? [String: Any] ?? [:]
            state = s["state"] as? String ?? state
            issues = Self.details(s["errors"], .error) + Self.details(s["warnings"], .warning)
            progress("Processing state: \(state)\(n > 0 ? " (read \(n + 1))" : "")")
            if state == "COMPLETE" || state == "FAILED" { break }
        }
        return UploadResult(buildUploadID: uploadID, state: state, issues: issues)
    }

    static func details(_ value: Any?, _ severity: DistributionIssue.Severity) -> [DistributionIssue] {
        ((value as? [[String: Any]]) ?? []).map { DistributionIssue(severity, $0["description"] as? String ?? "", code: $0["code"] as? String) }
    }

    /// Runs async work to completion from synchronous code (the command line).
    public static func blocking<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }

    final class ResultBox<T>: @unchecked Sendable { var result: Result<T, Error>? }
}
