import Crypto
import Foundation
import YcodeSigning

/// Ycode's own store of signing identities (Settings ▸ Accounts ▸ Manage
/// Certificates on Linux; specs/ide/signing.md §10.4).
///
/// - `identities.json` (`IdentityIndex`): the public parts, readable
///   without the key, so the resolver and `ycode-swb` can list them.
/// - `<SHA-1>.sealed`: the private key and the certificate chain, sealed
///   with AES-256-GCM under the store key. The `.p12` password the user
///   typed is used once to open the file and is never written anywhere.
/// - The store key (32 random bytes) is held by a `StoreKeyProvider`: the
///   desktop's Secret Service (the login keyring, through libsecret's
///   `secret-tool`) when one answers, else a key file the user can see
///   (`store.key`, mode 0600, beside the store) — what `ssh` does with an
///   unencrypted private key. The pane says which one is in use.
///
/// The folder and files are mode 0700/0600. Nothing here is sent anywhere.
public struct YcodeIdentityStore: Sendable {
    public var directory: URL
    public var keyProvider: StoreKeyProvider

    public init(directory: URL, keyProvider: StoreKeyProvider) {
        self.directory = directory
        self.keyProvider = keyProvider
    }

    /// The user's store: `IdentityIndex.directory`, with the Secret Service
    /// when it is reachable (or `YCODE_SIGNING_STORE_KEY=secret-service`),
    /// else the key file (`YCODE_SIGNING_STORE_KEY=file`).
    public static func user(environment: [String: String] = ProcessInfo.processInfo.environment) -> YcodeIdentityStore {
        let dir = IdentityIndex.directory(environment: environment)
        #if os(Windows)
        return YcodeIdentityStore(directory: dir, keyProvider: .windowsUser(dir.appendingPathComponent("store.key")))
        #else
        let choice = environment["YCODE_SIGNING_STORE_KEY"]
        let secret = StoreKeyProvider.secretService(environment: environment)
        let file = StoreKeyProvider.keyFile(dir.appendingPathComponent("store.key"))
        let provider: StoreKeyProvider = switch choice {
        case "file": file
        case "secret-service": secret
        default: StoreKeyProvider.secretServiceAvailable(environment: environment) ? secret : file
        }
        return YcodeIdentityStore(directory: dir, keyProvider: provider)
        #endif
    }

    public enum StoreError: Error, Equatable, CustomStringConvertible {
        case notFound(String)
        case noStoreKey(String)
        case damaged(String)

        public var description: String {
            switch self {
            case .notFound(let h): "No identity with SHA-1 \(h) is in Ycode's identity store."
            case .noStoreKey(let why): "Ycode's identity store cannot be opened: \(why)"
            case .damaged(let f): "\(f) in Ycode's identity store cannot be read."
            }
        }
    }

    /// The identities in the store (public parts only).
    public func identities() -> [SigningIdentity] { IdentityIndex.identities(in: directory) }

    public func entries() -> [IdentityIndex.Entry] { IdentityIndex.entries(in: directory) }

    public func contains(_ hash: String) -> Bool { entries().contains { $0.hash == hash.uppercased() } }

    /// Opens a PKCS #12 file with its password and adds the identity
    /// (replacing one with the same certificate). Returns it.
    @discardableResult
    public func importPKCS12(_ data: Data, password: String) throws -> SigningIdentity {
        try add(CodeSigningIdentity.load(pkcs12: data, password: password))
    }

    /// Adds an identity (replacing one with the same certificate).
    @discardableResult
    public func add(_ identity: CodeSigningIdentity) throws -> SigningIdentity {
        guard let key = try keyProvider.key(create: true) else { throw StoreError.noStoreKey("no key could be made (\(keyProvider.name))") }
        let sealed = SealedIdentity(key: Data(identity.key.derRepresentation), chain: identity.chain.map { Data($0) })
        let plain = try JSONEncoder().encode(sealed)
        guard let box = try AES.GCM.seal(plain, using: key).combined else { throw StoreError.damaged("the sealed key") }
        let hash = identity.certificate.sha1Hex
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = sealedURL(hash)
        try box.write(to: file, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let cert = identity.certificate
        var list = entries().filter { $0.hash != hash }
        list.append(.init(hash: hash, name: cert.commonName ?? hash, team: cert.organizationalUnit, expires: cert.notAfter,
                          certificate: Data(cert.der), added: Date()))
        try IdentityIndex.write(list, to: directory)
        return cert.signingIdentity
    }

    /// Removes an identity and its sealed key.
    public func remove(_ hash: String) throws {
        let h = hash.uppercased()
        try IdentityIndex.write(entries().filter { $0.hash != h }, to: directory)
        try? FileManager.default.removeItem(at: sealedURL(h))
    }

    /// The identity with its private key, for signing.
    public func signer(for hash: String) throws -> CodeSigningIdentity {
        let h = hash.uppercased()
        guard let entry = entries().first(where: { $0.hash == h }) else { throw StoreError.notFound(h) }
        guard let box = FileManager.default.contents(atPath: sealedURL(h).path) else { throw StoreError.damaged("\(h).sealed") }
        guard let key = try keyProvider.key(create: false) else { throw StoreError.noStoreKey("its key is missing (\(keyProvider.name))") }
        let plain: Data
        do { plain = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key) } catch { throw StoreError.damaged("\(h).sealed") }
        let sealed = try JSONDecoder().decode(SealedIdentity.self, from: plain)
        return try CodeSigningIdentity(certificate: CodeSigningCertificate(der: [UInt8](entry.certificate)), chain: sealed.chain.map { [UInt8]($0) },
                                       key: CodeSigningKey(der: [UInt8](sealed.key)))
    }

    func sealedURL(_ hash: String) -> URL { directory.appendingPathComponent("\(hash).sealed") }

    struct SealedIdentity: Codable {
        var key: Data
        var chain: [Data]
    }
}

/// Where the store key lives.
public struct StoreKeyProvider: Sendable {
    /// Shown in Settings ▸ Accounts ("the login keyring (Secret Service)", "the key file <path>").
    public var name: String
    /// The key; nil when there is none yet (`create` false) .
    public var load: @Sendable () throws -> SymmetricKey?
    public var save: @Sendable (SymmetricKey) throws -> Void

    public init(name: String, load: @escaping @Sendable () throws -> SymmetricKey?, save: @escaping @Sendable (SymmetricKey) throws -> Void) {
        self.name = name
        self.load = load
        self.save = save
    }

    /// The key, made and saved on first use when `create` is true.
    public func key(create: Bool) throws -> SymmetricKey? {
        if let k = try load() { return k }
        guard create else { return nil }
        let k = SymmetricKey(size: .bits256)
        try save(k)
        return k
    }

    /// A key held in memory only (tests).
    public static func memory() -> StoreKeyProvider {
        let box = KeyBox()
        return StoreKeyProvider(name: "memory", load: { box.value }, save: { box.value = $0 })
    }

    final class KeyBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: SymmetricKey?
        var value: SymmetricKey? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// A key file (mode 0600).
    public static func keyFile(_ url: URL) -> StoreKeyProvider {
        StoreKeyProvider(name: "the key file \(url.path)", load: {
            guard let d = FileManager.default.contents(atPath: url.path) else { return nil }
            guard d.count == 32 else { throw YcodeIdentityStore.StoreError.damaged(url.lastPathComponent) }
            return SymmetricKey(data: d)
        }, save: { key in
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let bytes = key.withUnsafeBytes { Data($0) }
            guard fm.createFile(atPath: url.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
                throw YcodeIdentityStore.StoreError.noStoreKey("cannot write \(url.path)")
            }
        })
    }

    /// The attributes the store key is filed under in the Secret Service.
    static let secretAttributes = ["application", "ycode", "purpose", "signing-identity-store"]

    /// libsecret's `secret-tool` on PATH.
    static func secretTool(environment: [String: String]) -> String? {
        for dir in (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":") {
            let p = "\(dir)/secret-tool"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Whether a desktop session's Secret Service can be asked (a session
    /// bus and `secret-tool`).
    public static func secretServiceAvailable(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        #if os(macOS)
        false
        #else
        environment["DBUS_SESSION_BUS_ADDRESS"].map { !$0.isEmpty } == true && secretTool(environment: environment) != nil
        #endif
    }

    /// The desktop's Secret Service (GNOME Keyring, KWallet) through
    /// `secret-tool`. The key goes to `secret-tool store` on its standard
    /// input, never on a command line.
    public static func secretService(environment: [String: String] = ProcessInfo.processInfo.environment) -> StoreKeyProvider {
        StoreKeyProvider(name: "the login keyring (Secret Service)", load: {
            guard let tool = secretTool(environment: environment) else { throw YcodeIdentityStore.StoreError.noStoreKey("secret-tool is not installed") }
            let r = try runTool(tool, ["lookup"] + secretAttributes, input: nil)
            let text = String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard r.status == 0, let d = Data(base64Encoded: text), d.count == 32 else { return nil }
            return SymmetricKey(data: d)
        }, save: { key in
            guard let tool = secretTool(environment: environment) else { throw YcodeIdentityStore.StoreError.noStoreKey("secret-tool is not installed") }
            let text = key.withUnsafeBytes { Data($0) }.base64EncodedData()
            let r = try runTool(tool, ["store", "--label=Ycode signing identities"] + secretAttributes, input: text)
            guard r.status == 0 else { throw YcodeIdentityStore.StoreError.noStoreKey("the Secret Service refused to store its key") }
        })
    }

    static func runTool(_ tool: String, _ args: [String], input: Data?) throws -> (status: Int32, output: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = input == nil ? FileHandle.nullDevice : inp
        try p.run()
        if let input {
            inp.fileHandleForWriting.write(input)
            try? inp.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }
}

extension CodeSigningKey {
    /// The key in a form `init(der:)` reads back (PKCS #1 for RSA, SEC 1/PKCS #8 for P-256).
    public var derRepresentation: [UInt8] {
        switch self {
        case .rsa(let k): Array(k.derRepresentation)
        case .p256(let k): Array(k.derRepresentation)
        }
    }
}
