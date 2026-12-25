import Foundation

/// Settings ▸ Accounts (`specs/ide/settings.md` §Accounts), shared by the
/// macOS IDE (`AccountsSettingsPane` in YcodeUI) and the Linux IDE
/// (`ycode-ide`'s `SettingsPaneAccounts.swift`): a list of App Store
/// Connect API keys (and Apple Accounts, `extraRows`), + to add one and −
/// to remove the selected one. Ycode never stores passwords; a
/// key is recorded as its IDs and the path of the `.p8` file the user
/// chose (`AppStoreConnectKeyFileStore`).
public enum AccountsPage {
    public static let title = "Accounts"
    /// Shown beside the list while it is empty.
    public static let emptyText = "No Accounts"
    /// The + button's accessibility label.
    public static let addLabel = "Add account"
    /// The − button's accessibility label.
    public static let removeLabel = "Remove account"
    /// The sheet + shows.
    public static let sheetTitle = "Add App Store Connect API Key"
    /// The sheet's fields and buttons.
    public static let issuerLabel = "Issuer ID:"
    public static let keyIDLabel = "Key ID:"
    public static let keyFileLabel = "Private Key:"
    public static let chooseTitle = "Choose…"
    public static let addTitle = "Add"
    public static let noFileText = "No file chosen"
    /// What a key is for, under the explanation.
    public static let keyNote = "An App Store Connect API key lets XIDE download your team's provisioning profiles. "
        + "XIDE records the key ID, the issuer ID and where the .p8 file is, and reads the file only when it signs a request."

    /// The sheet's text. On macOS signing uses the keychain's identities; on
    /// Linux there is no keychain, so the identities are the ones Ycode
    /// finds on the computer (certificate and key files the user keeps,
    /// `specs/ide/signing.md` §8).
    public static func explanation(keychain: Bool) -> String {
        let source = keychain ? "identities already in your keychain" : "identities XIDE finds on this computer"
        return "An API key does not sign in to an account. Signing uses \(source); XIDE never stores passwords."
    }

    /// The explanation for the platform Ycode runs on.
    public static var explanation: String {
        #if os(macOS)
        explanation(keychain: true)
        #else
        explanation(keychain: false)
        #endif
    }

    /// One row of the account list.
    public struct Row: Hashable, Sendable {
        public var title: String
        public var detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    /// The list's rows: one per App Store Connect API key the store knows.
    public static func rows(from store: any AppStoreConnectKeyStore) -> [Row] {
        store.keys().map { Row(title: "App Store Connect API Key", detail: $0.keyID) } + extraRows()
    }

    /// The add sheet's values. Choosing `AuthKey_<key ID>.p8` (the name
    /// App Store Connect downloads it under) fills in an empty key ID.
    public struct KeyForm: Equatable, Sendable {
        public var issuerID = ""
        public var keyID = ""
        public var keyFile: URL?

        public init(issuerID: String = "", keyID: String = "", keyFile: URL? = nil) {
            self.issuerID = issuerID
            self.keyID = keyID
            self.keyFile = keyFile
        }

        public mutating func choose(_ file: URL) {
            keyFile = file
            let name = file.deletingPathExtension().lastPathComponent
            if keyID.trimmingCharacters(in: .whitespaces).isEmpty, name.hasPrefix("AuthKey_") { keyID = String(name.dropFirst(8)) }
        }

        /// Why the values cannot be added, or nil. The file must hold a
        /// PEM private key; whether it is a P-256 key is checked when it
        /// signs a request (`YcodeCodeSigner.AppStoreConnectKey`).
        public var problem: String? {
            let issuer = issuerID.trimmingCharacters(in: .whitespaces), id = keyID.trimmingCharacters(in: .whitespaces)
            if UUID(uuidString: issuer) == nil { return "An issuer ID is a UUID, as App Store Connect shows it." }
            if id.count != 10 || !id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                return "A key ID is 10 letters and digits, as App Store Connect shows it."
            }
            guard let keyFile else { return "Choose the key's .p8 file." }
            guard let data = FileManager.default.contents(atPath: keyFile.path), let text = String(data: data, encoding: .utf8) else {
                return "XIDE cannot read \(keyFile.lastPathComponent)."
            }
            if !text.contains("-----BEGIN PRIVATE KEY-----") { return "\(keyFile.lastPathComponent) is not an App Store Connect API key." }
            return nil
        }

        /// The key to store, when the values are valid.
        public var key: AppStoreConnectAPIKey? {
            guard problem == nil, let keyFile else { return nil }
            return AppStoreConnectAPIKey(keyID: keyID.trimmingCharacters(in: .whitespaces).uppercased(),
                                         issuerID: issuerID.trimmingCharacters(in: .whitespaces).lowercased(), keyFile: keyFile)
        }
    }
}

/// An App Store Connect API key (Apple's public App Store Connect REST API),
/// the one kind of account Ycode lists (issue #43). The private key (`.p8`)
/// stays where the user keeps it: Ycode records only its path, the key ID
/// and the issuer ID, never the key itself, and nothing goes to the user
/// defaults or a project.
public struct AppStoreConnectAPIKey: Hashable, Sendable, Codable {
    /// The key's ID (10 characters, as App Store Connect shows it).
    public var keyID: String
    /// The issuer ID (a UUID) of the team that owns the key.
    public var issuerID: String
    /// The `.p8` file, where the user keeps it.
    public var keyFile: URL

    public init(keyID: String, issuerID: String, keyFile: URL) {
        self.keyID = keyID
        self.issuerID = issuerID
        self.keyFile = keyFile
    }
}

/// Where the Accounts page reads App Store Connect API keys from and
/// writes them to (`AppStoreConnectKeyFileStore` in Ycode).
public protocol AppStoreConnectKeyStore: Sendable {
    /// The keys, in the order the list shows them.
    func keys() -> [AppStoreConnectAPIKey]
    /// Adds a key, or replaces the one with the same key ID.
    func add(_ key: AppStoreConnectAPIKey) throws
    func remove(keyID: String) throws
}

/// A store with no keys that keeps nothing (tests and previews).
public struct NoAppStoreConnectKeys: AppStoreConnectKeyStore {
    public init() {}
    public func keys() -> [AppStoreConnectAPIKey] { [] }
    public func add(_ key: AppStoreConnectAPIKey) throws {}
    public func remove(keyID: String) throws {}
}

/// The Settings window's panes in order (`specs/ide/settings.md` §Window).
public enum SettingsPaneOrder {
    /// The sidebar's panes: the reference's twelve in its order (Ycode's
    /// names for Accounts and Coding Assistant). At most twelve rows fit
    /// the window with no scroller (council round 4, R4.2).
    public static let all = ["General", "Appearance", "Accounts", "Coding Assistant", "Behaviors", "Navigation", "Notifications",
                             "Editing", "Shortcuts", "Source Control", "Components", "Locations"]
    /// Pages with no sidebar row, and the pane that leads to each: Ycode's
    /// own simulator-host page ("Simulators") opens from the Simulator Host
    /// row at the end of Components' "Other Components" (R5.5).
    public static let subPages = ["Simulators": "Components"]
    /// The pages the Linux IDE does not offer: none since round 5 (the
    /// host page is on both IDEs).
    public static let notOnLinux: Set<String> = []
    /// The Linux IDE's panes: the same order.
    public static var linux: [String] { all.filter { !notOnLinux.contains($0) } }
}
