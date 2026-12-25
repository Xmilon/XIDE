import Foundation
import YcodeCodeSigner
import YcodeSubprocess
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A transport that sends nothing: it prints every request an upload would
/// make (method, URL, headers with the token hidden, the JSON body or the
/// size of a file part) and answers with made-up responses shaped like App
/// Store Connect's, so the whole sequence (app lookup, builds, reserve,
/// parts, commit, state) runs. `ycodebuild -exportArchive --dry-run`.
public final class AppStoreConnectDryRun: AppStoreConnectTransport, @unchecked Sendable {
    let print: @Sendable (String) -> Void
    let lock = NSLock()
    /// Bytes per made-up upload operation.
    public var partSize = 8 * 1024 * 1024
    /// The requests printed so far.
    public private(set) var requests: [URLRequest] = []

    public init(print: @escaping @Sendable (String) -> Void) { self.print = print }

    func record(_ r: URLRequest) -> Int {
        lock.withLock {
            requests.append(r)
            return requests.count
        }
    }

    /// The placeholder `AppStoreConnectDistribution.tokenPlaceholder` sends.
    public static let token = "<JWT signed with the API key; not shown>"

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let n = record(request)
        let method = request.httpMethod ?? "GET"
        let url = request.url?.absoluteString ?? ""
        var lines = ["[dry run] request \(n): \(method) \(url)"]
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append("    \(name): \(name == "Authorization" ? "Bearer " + Self.token : value)")
        }
        let path = request.url?.path ?? ""
        let isAPI = request.url?.host == DistributionValues.appStoreConnectBaseURL.host
        if let body = request.httpBody {
            if isAPI, let text = String(data: body, encoding: .utf8) { lines.append("    body: " + text) }
            else { lines.append("    body: \(body.count) bytes of the package") }
        }
        print(lines.joined(separator: "\n"))
        var answer: [String: Any] = [:]
        let uploads = "/v1/" + DistributionValues.buildUploadsCollection, files = "/v1/" + DistributionValues.buildUploadFilesCollection
        switch (method, path) {
        case ("GET", "/v1/" + DistributionValues.appsCollection):
            let bid = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == DistributionValues.appsFilterBundleID }?.value ?? ""
            answer = ["data": [["type": "apps", "id": "DRY-RUN-APP", "attributes": ["name": "(app record for \(bid))", "bundleId": bid]]]]
        case ("GET", "/v1/" + DistributionValues.buildsCollection):
            answer = ["data": [[String: Any]]()]
        case ("POST", uploads):
            answer = ["data": ["type": DistributionValues.buildUploadsCollection, "id": "DRY-RUN-UPLOAD"]]
        case ("POST", files):
            let size = (((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any])?["data"] as? [String: Any])
                .flatMap { ($0["attributes"] as? [String: Any])?["fileSize"] as? Int } ?? 0
            var ops: [[String: Any]] = []
            var offset = 0, part = 1
            repeat {
                let length = min(partSize, max(size - offset, 0))
                ops.append(["method": "PUT", "url": "https://dry-run.invalid/part/\(part)", "offset": offset, "length": max(length, 1), "partNumber": part,
                            "requestHeaders": [["name": "Content-Type", "value": "application/octet-stream"]]])
                offset += length
                part += 1
            } while offset < size
            answer = ["data": ["type": DistributionValues.buildUploadFilesCollection, "id": "DRY-RUN-FILE", "attributes": ["uploadOperations": ops]]]
        case ("GET", _) where path.hasPrefix(uploads + "/"):
            answer = ["data": ["type": DistributionValues.buildUploadsCollection, "id": "DRY-RUN-UPLOAD",
                               "attributes": ["state": ["state": "COMPLETE", "errors": [Any](), "warnings": [Any](), "infos": [Any]()]]]]
        default:
            break
        }
        let data = answer.isEmpty ? Data() : try JSONSerialization.data(withJSONObject: answer)
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

/// The App Store Connect API key the command line uses: the one named by
/// `-authenticationKeyPath`/`-authenticationKeyID`/`-authenticationKeyIssuerID`,
/// or else the key added in Settings ▸ Accounts (its record in
/// `Application Support/Ycode/AppStoreConnectKeys.json`; with several, the
/// one whose ID `YCODE_ASC_KEY_ID` names, else the first).
public enum CommandLineAPIKey {
    public static var storeURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ycode/AppStoreConnectKeys.json")
    }

    public static func resolve(path: String?, keyID: String?, issuerID: String?, cwd: String, environment: [String: String],
                               store: URL = storeURL) -> AppStoreConnectKey? {
        if let path, let keyID, let issuerID {
            return AppStoreConnectKey(keyID: keyID, issuerID: issuerID, keyFile: URL(fileURLWithPath: path.isAbsolutePath ? path : cwd + "/" + path))
        }
        guard path == nil, keyID == nil || issuerID == nil, let data = FileManager.default.contents(atPath: store.path),
              let records = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let wanted = keyID ?? environment["YCODE_ASC_KEY_ID"]
        guard let r = records.first(where: { wanted == nil || $0["keyID"] as? String == wanted }),
              let id = r["keyID"] as? String, let issuer = r["issuerID"] as? String, let file = r["keyFile"] as? String else { return nil }
        let url = URL(string: file).flatMap { $0.isFileURL ? $0 : nil } ?? URL(fileURLWithPath: file)
        return AppStoreConnectKey(keyID: id, issuerID: issuer, keyFile: url)
    }
}
