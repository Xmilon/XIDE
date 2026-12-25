// Apple's own root for Apple's account hosts, on Linux (B7-ANISETTE).
//
// GrandSlam (gsa.apple.com) and developer services
// (developerservices2.apple.com) present chains that end at "Apple Root CA",
// which macOS trusts and Linux CA bundles do not: every Apple Account request
// from Linux failed with "self-signed certificate in certificate chain".
// Ycode trusts that root **only for these requests**: requests from
// `URLSessionAppleIDTransport` to an https `*.apple.com` host go through
// libcurl (`CYcodeCurl`) with a CA file of the system bundle plus Apple's
// root. Everything else, the anisette server included, keeps URLSession and
// the system's trust. Foundation's URLSession on Linux has no per-session CA
// setting, hence libcurl directly. Windows does not trust that root either:
// there the libcurl and the CA file are those of Git for Windows.
//
// The certificate is not in the repository. On first need it is downloaded
// from Apple's public certificate authority page (over www.apple.com, which
// the system bundle trusts), checked against its SHA-256 fingerprint, and kept
// in Ycode's per-user Apple Accounts folder. `YCODE_APPLE_ROOT_CA` names a
// local file (PEM or DER) to use instead; that file is trusted as given.
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Linux) || os(Windows)
import CYcodeCurl
#endif
#if os(Windows)
import YcodeSubprocess
#endif

/// "Apple Inc. Root" from https://www.apple.com/certificateauthority/.
public enum AppleRootCertificate {
    public static let downloadURL = URL(string: "https://www.apple.com/appleca/AppleIncRootCertificate.cer")!
    /// SHA-256 of the certificate's DER, upper-case hex.
    public static let sha256 = "B0B1730ECBC7FF4505142C49F1295E6EDA6BCAED7E2C68C5BE91B5A11001F024"
    /// A local certificate file to trust instead of the downloaded one.
    public static let overrideVariable = "YCODE_APPLE_ROOT_CA"
}

public enum AppleTrustError: Error, Equatable, CustomStringConvertible {
    case rootUnavailable(String)
    case fingerprintMismatch(found: String)
    case request(String)

    public var description: String {
        switch self {
        case .rootUnavailable(let why):
            "Ycode needs Apple's root certificate (Apple Root CA) to reach Apple's account services from this computer, and could not get it: \(why) "
                + "Set \(AppleRootCertificate.overrideVariable) to a copy of the certificate you trust."
        case .fingerprintMismatch(let found):
            "The certificate downloaded from \(AppleRootCertificate.downloadURL.absoluteString) has the SHA-256 fingerprint \(found), "
                + "not Apple Root CA's \(AppleRootCertificate.sha256). Ycode does not trust it. "
                + "Set \(AppleRootCertificate.overrideVariable) to a copy of the certificate you trust."
        case .request(let what): what
        }
    }
}

/// Gets, checks and keeps Apple's root, and writes the CA file for Apple's hosts.
public final class AppleRootTrust: @unchecked Sendable {
    public static let rootFileName = "AppleRootCA.cer"
    public static let bundleFileName = "apple-hosts-ca.pem"
    /// The bundles libcurl looks for on Linux distributions, in order.
    #if os(Windows)
    public static let systemBundles = [GitForWindows.file("etc/ssl/certs/ca-bundle.crt")].compactMap { $0 }
    #else
    public static let systemBundles = ["/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt", "/etc/ssl/ca-bundle.pem",
                                       "/etc/pki/tls/cacert.pem", "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", "/etc/ssl/cert.pem"]
    #endif

    public let directory: URL
    let expectedSHA256: String
    let overridePath: String?
    let systemBundles: [String]
    let fetch: @Sendable (URL) async throws -> Data
    let lock = NSLock()
    var bundle: String?

    public init(directory: URL, expectedSHA256: String = AppleRootCertificate.sha256, overridePath: String? = nil,
                systemBundles: [String] = AppleRootTrust.systemBundles, fetch: @escaping @Sendable (URL) async throws -> Data = AppleRootTrust.download) {
        self.directory = directory
        self.expectedSHA256 = expectedSHA256.uppercased()
        self.overridePath = overridePath
        self.systemBundles = systemBundles
        self.fetch = fetch
    }

    /// The user's: `Trust` in the Apple Accounts folder, `YCODE_APPLE_ROOT_CA` if set.
    public static let user: AppleRootTrust = {
        let env = ProcessInfo.processInfo.environment
        return AppleRootTrust(directory: AppleIDAccounts.userDirectory(environment: env).appendingPathComponent("Trust", isDirectory: true),
                              overridePath: env[AppleRootCertificate.overrideVariable].flatMap { $0.isEmpty ? nil : $0 })
    }()

    /// A plain GET with the system's trust (www.apple.com has a public chain).
    public static let download: @Sendable (URL) async throws -> Data = { url in
        let s = URLSession(configuration: .ephemeral)
        defer { s.finishTasksAndInvalidate() }
        let (data, response) = try await s.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppleTrustError.rootUnavailable("\(url.absoluteString) answered \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return data
    }

    static func sha256(_ der: [UInt8]) -> String { SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined() }

    /// DER from a PEM or DER file's contents.
    static func der(_ data: Data) -> [UInt8]? {
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN CERTIFICATE-----") {
            let body = text.components(separatedBy: "-----BEGIN CERTIFICATE-----")[1].components(separatedBy: "-----END CERTIFICATE-----")[0]
            return Data(base64Encoded: body.filter { !$0.isWhitespace }).map(Array.init)
        }
        // A DER certificate is an ASN.1 SEQUENCE.
        return data.first == 0x30 ? Array(data) : nil
    }

    static func pem(_ der: [UInt8]) -> String {
        let b64 = Data(der).base64EncodedString()
        var lines: [String] = []
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 64, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[i..<j]))
            i = j
        }
        return "-----BEGIN CERTIFICATE-----\n" + lines.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n"
    }

    var rootFile: URL { directory.appendingPathComponent(Self.rootFileName) }

    /// Apple's root, DER: the override, else the kept copy, else a download; checked by fingerprint.
    func root() async throws -> [UInt8] {
        if let overridePath {
            guard let data = FileManager.default.contents(atPath: overridePath) else {
                throw AppleTrustError.rootUnavailable("\(AppleRootCertificate.overrideVariable) names \(overridePath), which cannot be read.")
            }
            guard let der = Self.der(data) else {
                throw AppleTrustError.rootUnavailable("\(AppleRootCertificate.overrideVariable) names \(overridePath), which is not a PEM or DER certificate.")
            }
            return der
        }
        if let data = FileManager.default.contents(atPath: rootFile.path), Self.sha256(Array(data)) == expectedSHA256 { return Array(data) }
        let data: Data
        do { data = try await fetch(AppleRootCertificate.downloadURL) } catch let e as AppleTrustError { throw e } catch {
            throw AppleTrustError.rootUnavailable("the download from \(AppleRootCertificate.downloadURL.absoluteString) failed (\(error.localizedDescription)).")
        }
        guard let der = Self.der(data) else { throw AppleTrustError.rootUnavailable("the download is not a certificate.") }
        let found = Self.sha256(der)
        guard found == expectedSHA256 else { throw AppleTrustError.fingerprintMismatch(found: found) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data(der).write(to: rootFile, options: .atomic)
        return der
    }

    /// The CA file for Apple's hosts: the system bundle (if any) and Apple's root. Written once per process.
    public func caBundle() async throws -> String {
        if let b = lock.withLock({ bundle }) { return b }
        let der = try await root()
        var text = systemBundles.lazy.compactMap { FileManager.default.contents(atPath: $0) }.first.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += "# Apple Root CA, for Ycode's Apple Account requests only\n" + Self.pem(der)
        let file = directory.appendingPathComponent(Self.bundleFileName)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(text.utf8).write(to: file, options: .atomic)
        } catch {
            throw AppleTrustError.rootUnavailable("\(file.path) could not be written (\(error.localizedDescription)).")
        }
        lock.withLock { bundle = file.path }
        return file.path
    }
}

/// The request header lines libcurl sent for one request to Apple (Linux),
/// for `ycode appleid anisette-check --verbose`. Set as a task local around
/// one `send`; only header names leave it (`names`).
public final class AppleWireTrace: @unchecked Sendable {
    @TaskLocal public static var current: AppleWireTrace?
    let lock = NSLock()
    var text = ""

    public init() {}

    func append(_ block: String) { lock.withLock { text += block } }

    /// The request line's protocol ("HTTP/1.1", "HTTP/2"), when libcurl reported one.
    public var protocolVersion: String? {
        lock.withLock { text }.components(separatedBy: "\r\n").first { $0.contains(" HTTP/") }?.split(separator: " ").last.map(String.init)
    }

    /// The header names sent, in order, without values.
    public var names: [String] {
        lock.withLock { text }.components(separatedBy: "\r\n").compactMap { line in
            guard !line.contains(" HTTP/"), let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return nil }
            return String(line[..<colon])
        }
    }
}

/// Which requests get Apple's root, and how they are sent on Linux.
public enum AppleHostsTLS {
    /// Ask libcurl for HTTP/2 over TLS explicitly (`anisette-check --http2`, an experiment;
    /// libcurl's default is the same, so what Apple's server picks decides).
    @TaskLocal public static var preferHTTP2 = false

    /// https to apple.com or a host under it (GrandSlam, its lookup's URLs, developer services).
    public static func applies(to url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com")
    }

    /// A body that still starts with gzip's magic under `Content-Encoding: gzip`: libcurl did not decode it.
    static func stillCompressed(_ body: Data, headers: [String: String]) -> Bool {
        let encoding = headers.first { $0.key.lowercased() == "content-encoding" }?.value.lowercased() ?? ""
        return encoding.contains("gzip") && body.starts(with: [0x1F, 0x8B])
    }

    #if os(Linux) || os(Windows)
    #if os(Windows)
    /// Newer Git has a libcurl with OpenSSL, which reads the CA file, beside the one with Windows' own TLS.
    static let library: Void = {
        if let h = GitForWindows.library("libcurl-openssl-4.dll") ?? GitForWindows.library("libcurl-4.dll") { ycc_use_library(h) }
    }()
    #endif

    // libcurl option and info numbers (curl/curl.h; stable ABI).
    static let optWriteData: Int32 = 10001, optURL: Int32 = 10002, optErrorBuffer: Int32 = 10010, optHTTPHeader: Int32 = 10023
    static let optHeaderData: Int32 = 10029, optCustomRequest: Int32 = 10036, optPost: Int32 = 47, optPostFieldSize: Int32 = 60
    static let optCAInfo: Int32 = 10065, optHTTPGet: Int32 = 80, optNoSignal: Int32 = 99, optTimeoutMS: Int32 = 155
    static let optConnectTimeoutMS: Int32 = 156, optCopyPostFields: Int32 = 10165, optProtocols: Int32 = 181
    static let optWriteFunction: Int32 = 20011, optHeaderFunction: Int32 = 20079, infoResponseCode: Int32 = 0x200002
    static let protoHTTPS = 2, optHTTPVersion: Int32 = 84, httpVersion2TLS = 4, optAcceptEncoding: Int32 = 10102

    final class Sink {
        var body = Data()
        var status = 0
        var version = "HTTP/1.1"
        var headers: [String: String] = [:]

        func header(_ line: String) {
            let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if l.hasPrefix("HTTP/") {
                // A new status line (after 100 Continue) starts the headers again.
                let parts = l.split(separator: " ")
                version = parts.first.map(String.init) ?? version
                headers = [:]
            } else if let colon = l.firstIndex(of: ":") {
                let name = String(l[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(l[l.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[name] = headers[name].map { "\($0), \(value)" } ?? value
            }
        }
    }

    /// Sends `request` with libcurl, verifying the server against `caFile` only.
    public static func send(_ request: URLRequest, caFile: String) async throws -> (Data, HTTPURLResponse) {
        let trace = AppleWireTrace.current
        let http2 = preferHTTP2
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(with: Result { try perform(request, caFile: caFile, trace: trace, http2: http2) })
            }
        }
    }

    static func perform(_ request: URLRequest, caFile: String, trace: AppleWireTrace? = nil, http2: Bool = false) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.scheme?.lowercased() == "https" else { throw AppleTrustError.request("Apple's hosts are reached over https only.") }
        #if os(Windows)
        _ = library
        #endif
        guard let h = ycc_easy_init() else { throw AppleTrustError.request("Ycode cannot use libcurl: \(String(cString: ycc_load_error()))") }
        defer { ycc_easy_cleanup(h) }
        let sink = Sink()
        let context = Unmanaged.passUnretained(sink).toOpaque()
        var errorBuffer = [CChar](repeating: 0, count: 256)
        var headers: UnsafeMutableRawPointer?
        defer { ycc_slist_free_all(headers) }
        var fields = request.allHTTPHeaderFields ?? [:]
        // libcurl would add a form content type to a POST without one.
        if fields.keys.contains(where: { $0.lowercased() == "content-type" }) == false { fields["Content-Type"] = "" }
        // No "Expect: 100-continue", whatever the libcurl release's threshold for it:
        // URLSession and xtool's clients never send it to Apple. (8.5 doesn't for a
        // 2 KB body; some releases did above 1 KiB.)
        if fields.keys.contains(where: { $0.lowercased() == "expect" }) == false { fields["Expect"] = "" }
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) { headers = ycc_slist_append(headers, v.isEmpty ? "\(k):" : "\(k): \(v)") }
        let method = (request.httpMethod ?? "GET").uppercased()
        let body = request.httpBody ?? Data()
        let timeout = Int(max(1, request.timeoutInterval) * 1000)

        // libcurl copies string options when they are set.
        func string(_ option: Int32, _ value: String) { _ = value.withCString { ycc_setopt_ptr(h, option, $0) } }
        let traceBox = trace.map { Unmanaged.passRetained($0) }
        defer { traceBox?.release() }
        // libcurl keeps the hook's address until the transfer ends.
        let traceHook = UnsafeMutablePointer<ycc_trace>.allocate(capacity: 1)
        defer { traceHook.deallocate() }
        traceHook.initialize(to: ycc_trace(sink: { data, size, ctx in
            guard let data, let ctx else { return }
            Unmanaged<AppleWireTrace>.fromOpaque(ctx).takeUnretainedValue()
                .append(String(decoding: UnsafeRawBufferPointer(start: data, count: size), as: UTF8.self))
        }, context: traceBox?.toOpaque()))
        let code: Int32 = errorBuffer.withUnsafeMutableBufferPointer { eb in
            if trace != nil { ycc_trace_headers(h, traceHook) }
            if http2 { ycc_setopt_long(h, optHTTPVersion, httpVersion2TLS) }
            string(optURL, url.absoluteString)
            ycc_setopt_long(h, optProtocols, protoHTTPS)
            string(optCAInfo, caFile)
            // Apple's developer services answer gzip-compressed (live, 2026-12-15). As URLSession does on
            // macOS, libcurl offers the encodings it was built with and decodes the answer ("" = all of them).
            string(optAcceptEncoding, "")
            ycc_setopt_long(h, optNoSignal, 1)
            ycc_setopt_long(h, optTimeoutMS, timeout)
            ycc_setopt_long(h, optConnectTimeoutMS, min(timeout, 30000))
            ycc_setopt_ptr(h, optErrorBuffer, eb.baseAddress)
            ycc_setopt_ptr(h, optHTTPHeader, headers)
            ycc_setopt_fn(h, optWriteFunction) { data, size, count, ctx in
                let n = size * count
                if let data, let ctx { Unmanaged<Sink>.fromOpaque(ctx).takeUnretainedValue().body.append(Data(bytes: data, count: n)) }
                return n
            }
            ycc_setopt_ptr(h, optWriteData, context)
            ycc_setopt_fn(h, optHeaderFunction) { data, size, count, ctx in
                let n = size * count
                if let data, let ctx {
                    Unmanaged<Sink>.fromOpaque(ctx).takeUnretainedValue().header(String(decoding: UnsafeRawBufferPointer(start: data, count: n), as: UTF8.self))
                }
                return n
            }
            ycc_setopt_ptr(h, optHeaderData, context)
            if method == "GET" {
                ycc_setopt_long(h, optHTTPGet, 1)
            } else {
                if method == "POST" { ycc_setopt_long(h, optPost, 1) } else { string(optCustomRequest, method) }
                if !body.isEmpty || method == "POST" {
                    ycc_setopt_long(h, optPostFieldSize, body.count)
                    if body.isEmpty { string(optCopyPostFields, "") } else { _ = body.withUnsafeBytes { ycc_setopt_ptr(h, optCopyPostFields, $0.baseAddress) } }
                }
            }
            return withExtendedLifetime(sink) { ycc_perform(h) }
        }
        guard code == 0 else {
            let detail = String(decoding: errorBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw AppleTrustError.request("\(url.host ?? ""): \(detail.isEmpty ? String(cString: ycc_strerror(code)) : detail)")
        }
        var status = 0
        ycc_getinfo_long(h, infoResponseCode, &status)
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: sink.version, headerFields: sink.headers) else {
            throw AppleTrustError.request("\(url.host ?? ""): an unreadable answer")
        }
        if stillCompressed(sink.body, headers: sink.headers) {
            throw AppleTrustError.request("\(url.host ?? "") sent a gzip-compressed answer that this libcurl did not decode (built without zlib?).")
        }
        return (sink.body, response)
    }
    #endif
}
