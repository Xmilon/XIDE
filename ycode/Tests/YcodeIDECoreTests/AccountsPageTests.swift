import Foundation
import Testing
import YcodeIDECore

/// Settings ▸ Accounts (`specs/ide/settings.md` §Accounts), the part both
/// IDEs share: the texts, the empty list, the App Store Connect key seam
/// the add sheet's form and where the page sits in the pane order. Runs on macOS and Linux.
@Suite struct AccountsPageTests {
    @Test func explanationSaysYcodeNeverHandlesPasswords() {
        for keychain in [true, false] {
            let text = AccountsPage.explanation(keychain: keychain)
            #expect(text.hasPrefix("An API key does not sign in to an account."))
            #expect(text.hasSuffix("Ycode never stores passwords."))
        }
        #expect(AccountsPage.explanation(keychain: true).contains("identities already in your keychain"))
        #expect(AccountsPage.explanation(keychain: false).contains("identities Ycode finds on this computer"))
        #if os(Linux) || os(Windows)
        #expect(!AccountsPage.explanation.contains("keychain"))
        #else
        #expect(AccountsPage.explanation.contains("keychain"))
        #endif
    }

    @Test func pageTexts() {
        #expect(AccountsPage.title == "Accounts")
        #expect(AccountsPage.emptyText == "No Accounts")
        #expect(AccountsPage.sheetTitle == "Add App Store Connect API Key")
        #expect(AccountsPage.keyNote.contains(".p8") && !AccountsPage.keyNote.lowercased().contains("password"))
    }

    /// The add sheet's values: what is refused and why, the key ID taken
    /// from `AuthKey_<ID>.p8`, and the key that is stored.
    @Test func keyForm() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-key-form-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("AuthKey_ABCDE12345.p8")
        try "-----BEGIN PRIVATE KEY-----\nMIGT\n-----END PRIVATE KEY-----\n".write(to: file, atomically: true, encoding: .utf8)
        var form = AccountsPage.KeyForm()
        #expect(form.problem?.contains("issuer ID") == true && form.key == nil)
        form.issuerID = " 6053B7FE-68A8-4ACB-89BE-165AA6465141 "
        #expect(form.problem?.contains("key ID") == true)
        form.keyID = "abc"
        #expect(form.problem?.contains("key ID") == true)
        form.keyID = ""
        form.choose(file)
        #expect(form.keyID == "ABCDE12345" && form.problem == nil)
        let key = try #require(form.key)
        #expect(key.issuerID == "6053b7fe-68a8-4acb-89be-165aa6465141" && key.keyFile == file)
        // A key ID the user typed is kept.
        var typed = AccountsPage.KeyForm(keyID: "ZYXWV98765")
        typed.choose(file)
        #expect(typed.keyID == "ZYXWV98765")
        // A file that is not a PEM private key is refused.
        let junk = dir.appendingPathComponent("junk.p8")
        try "hello".write(to: junk, atomically: true, encoding: .utf8)
        form.keyFile = junk
        #expect(form.problem?.contains("not an App Store Connect API key") == true)
        form.keyFile = dir.appendingPathComponent("missing.p8")
        #expect(form.problem?.contains("cannot read") == true)
    }

    @Test func listIsEmptyWithoutKeys() throws {
        try NoAppStoreConnectKeys().add(AppStoreConnectAPIKey(keyID: "ABC123DEFG", issuerID: "x", keyFile: URL(fileURLWithPath: "/k.p8")))
        #expect(NoAppStoreConnectKeys().keys().isEmpty)
        #expect(AccountsPage.rows(from: NoAppStoreConnectKeys()).isEmpty)
    }

    /// A store with a key gives one row naming its key ID; the key file is
    /// only a path.
    @Test func keyStoreSeam() throws {
        struct OneKey: AppStoreConnectKeyStore {
            func add(_ key: AppStoreConnectAPIKey) throws {}
            func remove(keyID: String) throws {}
            func keys() -> [AppStoreConnectAPIKey] {
                [AppStoreConnectAPIKey(keyID: "ABC123DEFG", issuerID: "00000000-0000-0000-0000-000000000000",
                                       keyFile: URL(fileURLWithPath: "/keys/AuthKey_ABC123DEFG.p8"))]
            }
        }
        #expect(AccountsPage.rows(from: OneKey()) == [AccountsPage.Row(title: "App Store Connect API Key", detail: "ABC123DEFG")])
        let key = OneKey().keys()[0]
        let decoded = try JSONDecoder().decode(AppStoreConnectAPIKey.self, from: JSONEncoder().encode(key))
        #expect(decoded == key)
    }

    @Test func paneOrder() {
        // The reference's twelve in its order (R4.2: at most twelve rows);
        // Simulators (Ycode's own, macOS only) is a page of Components.
        #expect(SettingsPaneOrder.all.count == SettingsLayout.sidebarMaxRows)
        #expect(Array(SettingsPaneOrder.all.prefix(4)) == ["General", "Appearance", "Accounts", "Coding Assistant"])
        #expect(SettingsPaneOrder.all.last == "Locations" && !SettingsPaneOrder.all.contains("Simulators"))
        #expect(SettingsPaneOrder.subPages == ["Simulators": "Components"])
        #expect(SettingsPaneOrder.linux == ["General", "Appearance", "Accounts", "Coding Assistant", "Behaviors", "Navigation",
                                            "Notifications", "Editing", "Shortcuts", "Source Control", "Components", "Locations"])
    }
}
