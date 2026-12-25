import Foundation
import YcodeCodeSigner
import YcodeProvisioning
import YcodeSigning
#if canImport(Security)
import Security
#endif

// B7-SIGNBUILD: Settings ▸ Accounts' signing identities and profiles
// (signing.md §10.4, automatic-provisioning.md), shared by the macOS IDE
// (`AccountsSettingsPane`) and the Linux IDE (`SettingsPaneAccounts`). The
// teams card under the account list (`AccountsProvisioningCard`,
// `AccountsProvisioningSection`) has "Manage Certificates…", which opens a
// sheet listing the signing identities (+ ▸ "Import from File…" imports a
// `.p12` after asking its password in a secure field, and with an account
// that has a team, + ▸ Apple Development / Apple Distribution creates one
// through the account; − removes one from Ycode's store), and "Import
// Profiles…" next to "Download Manual Profiles", which installs the
// provisioning profiles the user chose. The password is used once to open
// the file and is never logged, kept or written anywhere.

public enum SigningIdentitiesPage {
    public static let manageTitle = "Manage Certificates\u{2026}"
    public static let importProfilesTitle = "Import Profiles\u{2026}"
    public static let sheetTitle = "Signing Certificates"
    public static let columns = ["Name", "Team", "Expires", "Location"]
    public static let emptyText = "No Signing Certificates"
    public static let importTitle = "Import Identity\u{2026}"
    public static let addLabel = "Add a signing certificate"
    public static let importFromFileTitle = "Import from File\u{2026}"
    public static let removeLabel = "Remove the signing identity"
    public static let doneTitle = "Done"
    public static let passwordTitle = "Enter the password for \u{201C}%@\u{201D}"
    public static let passwordNote = "XIDE uses the password once to open the file. It is not saved."
    public static let passwordLabel = "Password:"
    public static let importButton = "Import"
    public static let cancelButton = "Cancel"

    /// The password prompt's title for a file.
    /// What + offers.
    public enum AddChoice: Hashable, Sendable {
        case importFile
        case create(ProvisioningCertificateKind)
    }

    /// + : "Import from File…", then, when the selected account has a team,
    /// the certificates Ycode creates through it.
    @MainActor
    public static func addChoices(account: AccountsProvisioningState?) -> [(title: String, choice: AddChoice)] {
        var out: [(title: String, choice: AddChoice)] = [(importFromFileTitle, .importFile)]
        if let account, account.hasAccount, !account.teams.isEmpty {
            out += AccountsProvisioning.createCertificateItems.map { ($0.title, .create($0.kind)) }
        }
        return out
    }

    public static func passwordPrompt(file: String) -> String { passwordTitle.replacingOccurrences(of: "%@", with: file) }

    /// Where imported identities go, as the sheet's footnote says it.
    public static func storageNote(keychain: Bool, keyLocation: String) -> String {
        keychain ? "Imported identities go into your login keychain."
            : "Imported identities go into XIDE's identity store, encrypted with a key kept in \(keyLocation)."
    }

    /// One row of the sheet's list.
    public struct Row: Hashable, Sendable {
        public var hash: String
        public var name: String
        public var team: String
        public var expires: String
        /// "Keychain" or "Ycode".
        public var location: String
        public var removable: Bool
        public var expired: Bool
    }

    static func expiryText(_ d: Date?) -> String {
        guard let d else { return "\u{2014}" }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }

    static func row(_ id: SigningIdentity, location: String, removable: Bool, now: Date) -> Row {
        Row(hash: id.hash, name: id.name, team: id.team ?? "\u{2014}", expires: expiryText(id.expires), location: location,
            removable: removable, expired: id.expires.map { $0 <= now } ?? false)
    }

    /// Why an import failed, in words for the sheet.
    public static func message(for error: Error, file: String) -> String {
        if let e = error as? PKCS12Error, e == .wrongPassword { return "The password for \u{201C}\(file)\u{201D} is not correct." }
        if error is PKCS12Error || error is ASN1Node.ParseError { return "\u{201C}\(file)\u{201D} is not a PKCS #12 (.p12) file XIDE can read." }
        if let e = error as? CodeSignerError { return "\u{201C}\(file)\u{201D} cannot be used for signing: \(e)" }
        return "\u{201C}\(file)\u{201D} could not be imported: \(error)"
    }
}

/// The identities the sheet lists and where imports go.
public protocol SigningIdentityLibrary: Sendable {
    /// The identities, by name.
    func rows(now: Date) -> [SigningIdentitiesPage.Row]
    /// Opens a PKCS #12 file and adds its identity. The password is not kept.
    @discardableResult func importPKCS12(_ data: Data, password: String) throws -> SigningIdentity
    func remove(hash: String) throws
    /// The sheet's footnote.
    var storageNote: String { get }
}

/// Ycode's identity store (Linux; tests on both platforms).
public struct StoreIdentityLibrary: SigningIdentityLibrary {
    public var store: YcodeIdentityStore
    public init(store: YcodeIdentityStore = .user()) { self.store = store }

    public func rows(now: Date = Date()) -> [SigningIdentitiesPage.Row] {
        store.identities().map { SigningIdentitiesPage.row($0, location: "XIDE", removable: true, now: now) }
            .sorted { $0.name == $1.name ? $0.hash < $1.hash : $0.name < $1.name }
    }

    public func importPKCS12(_ data: Data, password: String) throws -> SigningIdentity {
        let id = try store.importPKCS12(data, password: password)
        SigningStatusSource.shared.reload()
        return id
    }

    public func remove(hash: String) throws {
        try store.remove(hash)
        SigningStatusSource.shared.reload()
    }

    public var storageNote: String { SigningIdentitiesPage.storageNote(keychain: false, keyLocation: store.keyProvider.name) }
}

#if canImport(Security) && os(macOS)
/// The macOS keychain: lists the code-signing identities (`security
/// find-identity`) and imports a `.p12` into the login keychain (or the
/// keychain file given, for tests) with the Security framework. Keychain
/// identities are not removed here (Keychain Access does that).
public struct KeychainIdentityLibrary: SigningIdentityLibrary {
    /// A keychain file to use instead of the default (tests); its password unlocks it.
    public var keychainPath: String?

    public init(keychainPath: String? = nil) { self.keychainPath = keychainPath }

    public func rows(now: Date = Date()) -> [SigningIdentitiesPage.Row] {
        identities().map { SigningIdentitiesPage.row($0, location: "Keychain", removable: false, now: now) }
            .sorted { $0.name == $1.name ? $0.hash < $1.hash : $0.name < $1.name }
    }

    /// The keychain's identities (all of them, so a self-signed one shows too).
    func identities() -> [SigningIdentity] {
        guard let keychainPath else { return Keychain.identities() }
        let r = CommandRunner.system.run(Keychain.security, ["find-identity", "-p", "codesigning", keychainPath])
        return Keychain.parseFindIdentity(String(decoding: r.output, as: UTF8.self)).map { SigningIdentity(hash: $0.hash, name: $0.name) }
    }

    public func importPKCS12(_ data: Data, password: String) throws -> SigningIdentity {
        // Ycode's own reader first: a wrong password or a file that cannot sign is said the same way on both IDEs.
        let parsed = try CodeSigningIdentity.load(pkcs12: data, password: password)
        // SecPKCS12Import puts the identity into the default (login) keychain on
        // macOS, or into the keychain named by kSecImportExportKeychain.
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        if let keychainPath {
            var keychain: SecKeychain?
            // SecKeychainOpen is the only way to name a keychain file; it is deprecated but works.
            guard SecKeychainOpen(keychainPath, &keychain) == errSecSuccess, let keychain else { throw KeychainImportError(status: errSecNoSuchKeychain) }
            options[kSecImportExportKeychain as String] = keychain
        }
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw KeychainImportError(status: status) }
        SigningStatusSource.shared.reload()
        return parsed.certificate.signingIdentity
    }

    public func remove(hash: String) throws {}

    public var storageNote: String { SigningIdentitiesPage.storageNote(keychain: true, keyLocation: "") }
}

public struct KeychainImportError: Error, CustomStringConvertible {
    public var status: OSStatus
    public var description: String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The keychain refused the identity (\(text))."
    }
}
#endif

/// A library plus the identities created through an account (kept in
/// Ycode's identity store): rows `base` lists already are not repeated;
/// imports go to `base`; − removes from the store that holds the row.
public struct AccountIdentityLibrary: SigningIdentityLibrary {
    public var base: any SigningIdentityLibrary
    public var account: StoreIdentityLibrary

    public func rows(now: Date = Date()) -> [SigningIdentitiesPage.Row] {
        let own = base.rows(now: now)
        let hashes = Set(own.map(\.hash))
        return own + account.rows(now: now).filter { !hashes.contains($0.hash) }
    }

    public func importPKCS12(_ data: Data, password: String) throws -> SigningIdentity { try base.importPKCS12(data, password: password) }

    public func remove(hash: String) throws {
        if account.rows(now: Date()).contains(where: { $0.hash == hash }) { try account.remove(hash: hash) } else { try base.remove(hash: hash) }
    }

    public var storageNote: String { base.storageNote }
}

/// The sheet's state, UI-free (both IDEs hold one).
public struct SigningIdentitiesSheet: Sendable {
    public var library: any SigningIdentityLibrary
    public var rows: [SigningIdentitiesPage.Row] = []
    public var selected: String?
    /// The file waiting for its password.
    public var pendingFile: URL?
    public var password = ""
    /// Why the last import failed (red in the password sheet).
    public var problem: String?

    public init(library: any SigningIdentityLibrary) {
        self.library = library
        reload()
    }

    /// The library for this platform: the keychain on macOS, Ycode's store elsewhere.
    public static func platformLibrary() -> any SigningIdentityLibrary {
        #if os(macOS)
        KeychainIdentityLibrary()
        #else
        StoreIdentityLibrary()
        #endif
    }

    /// `base` with the identities an account created (`account`: the
    /// store `AccountsProvisioningState` writes to), unless that is the same store.
    public static func library(_ base: any SigningIdentityLibrary, account: YcodeIdentityStore?) -> any SigningIdentityLibrary {
        guard let account else { return base }
        if let b = base as? StoreIdentityLibrary, b.store.directory.standardizedFileURL == account.directory.standardizedFileURL { return base }
        return AccountIdentityLibrary(base: base, account: StoreIdentityLibrary(store: account))
    }

    public mutating func reload(now: Date = Date()) {
        rows = library.rows(now: now)
        if let s = selected, !rows.contains(where: { $0.hash == s }) { selected = nil }
    }

    public var canRemove: Bool { rows.first { $0.hash == selected }?.removable ?? false }

    /// A file was chosen: ask for its password.
    public mutating func choose(_ file: URL) {
        pendingFile = file
        password = ""
        problem = nil
    }

    /// Imports the pending file with the typed password. On success the
    /// password is cleared and the new identity selected; on failure the
    /// prompt stays with `problem` (and the password is cleared too).
    @discardableResult
    public mutating func importPending() -> Bool {
        guard let file = pendingFile else { return false }
        defer { password = "" }
        guard let data = FileManager.default.contents(atPath: file.path) else {
            problem = "XIDE cannot read \u{201C}\(file.lastPathComponent)\u{201D}."
            return false
        }
        do {
            let id = try library.importPKCS12(data, password: password)
            pendingFile = nil
            problem = nil
            reload()
            selected = id.hash
            return true
        } catch {
            problem = SigningIdentitiesPage.message(for: error, file: file.lastPathComponent)
            return false
        }
    }

    public mutating func cancelImport() {
        pendingFile = nil
        password = ""
        problem = nil
    }

    public mutating func removeSelected() {
        guard let s = selected, canRemove else { return }
        try? library.remove(hash: s)
        selected = nil
        reload()
    }
}

/// Installs provisioning profiles the user chose ("Import Profiles…"):
/// each file is read (CMS envelope or a plain property list), checked to
/// be a profile, and copied as `<UUID>.mobileprovision` (or
/// `.provisionprofile` for a Mac profile) into the first profile folder
/// (`ProfileStore.directories`).
public enum ProfileImporter {
    public struct Result: Equatable, Sendable {
        public var installed: [String] = []
        public var problems: [String] = []
    }

    public static func importProfiles(_ files: [URL], into directory: URL? = nil,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> Result {
        let target = directory ?? URL(fileURLWithPath: ProfileStore.directories(environment: environment)[0], isDirectory: true)
        var out = Result()
        for file in files {
            guard let content = ProfileStore.contents(ofFile: file.path),
                  let profile = try? ProvisioningProfile(propertyList: content, path: file.path) else {
                out.problems.append("\u{201C}\(file.lastPathComponent)\u{201D} is not a provisioning profile.")
                continue
            }
            let ext = profile.platforms == ["OSX"] ? "provisionprofile" : "mobileprovision"
            let dest = target.appendingPathComponent("\(profile.uuid).\(ext)")
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: file, to: dest)
                out.installed.append(profile.name)
            } catch {
                out.problems.append("\u{201C}\(file.lastPathComponent)\u{201D} could not be installed: \(error.localizedDescription)")
            }
        }
        if !out.installed.isEmpty { SigningStatusSource.shared.reload() }
        return out
    }

    /// The sentence the pane shows after an import.
    public static func summary(_ r: Result) -> String {
        var parts: [String] = []
        if !r.installed.isEmpty {
            parts.append(r.installed.count == 1 ? "Installed \u{201C}\(r.installed[0])\u{201D}." : "Installed \(r.installed.count) profiles.")
        }
        return (parts + r.problems).joined(separator: " ")
    }
}
