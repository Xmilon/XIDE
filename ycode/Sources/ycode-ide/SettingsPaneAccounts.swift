import Foundation
import Observation
import SwiftUI
import YcodeIDECore

/// Settings ▸ Accounts (`specs/ide/settings.md` §Accounts) in the card
/// style, as the macOS IDE's pane: one card holding the list of App Store
/// Connect API keys ("No Accounts" centred while it is empty) and, under a
/// separator, a bar with + and −. + shows a sheet that explains Ycode does
/// not sign in and asks for a key's issuer ID, key ID and `.p8` file;
/// − removes the selected key from the list (the file stays). Only the IDs
/// and the file's path are stored (`AppStoreConnectKeyFileStore`).
struct AccountsSettingsPane: View {
    @Bindable var model: ShellSettingsModel
    var store: any AppStoreConnectKeyStore = AccountsKeys.store
    @Environment(\.colorScheme) private var scheme
    @Bindable var keys: AccountsKeys = .shared

    /// The card: the list, then the + − bar (the macOS IDE's 240 and 28).
    static let listHeight: CGFloat = 240
    static let barHeight: CGFloat = 28
    static let addSize = CGSize(width: 20, height: 20)

    var body: some View {
        let c = ShellColors(scheme)
        let p = SettingsPalette(scheme)
        let rows = AccountsPage.rows(from: store)
        SettingsForm {
            SettingsSection {
                SettingsContentRow(inset: 0) {
                    VStack(spacing: 0) {
                        list(rows, c, p)
                        Rectangle().fill(p.separator).frame(height: 1)
                        HStack(spacing: 4) {
                            Button { model.isAccountsSheetShown = true } label: { barIcon("plus", c) }
                                .buttonStyle(.plain).accessibilityLabel(tr(AccountsPage.addLabel)).shellTarget("settings accounts add")
                            Button { remove() } label: { barIcon("minus", c) }
                                .buttonStyle(.plain).accessibilityLabel(tr(AccountsPage.removeLabel)).shellTarget("settings accounts remove")
                                .disabled(keys.selected == nil)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, SettingsLayout.labelInset)
                        .frame(height: Self.barHeight)
                    }
                    .frame(height: Self.listHeight)
                    .id(keys.revision)
                }
            }
            AppleIDTeamsSection(selected: keys.selected)   // the selected Apple Account's teams (AppleIDSignInSheet.swift)
            AccountsProvisioningSection(keys: keys, store: store) // B7-AUTOPROV: teams, profiles, certificates
        }
        .sheet(isPresented: Binding(get: { model.isAccountsSheetShown }, set: { if !$0 { close() } })) { AppleIDAddAccountSheet(keys: keys, add: add, close: close) }   // chooser, Apple Account or key (AppleIDSignInSheet.swift)
    }

    func list(_ rows: [AccountsPage.Row], _ c: ShellColors, _ p: SettingsPalette) -> some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.self) { r in
                    HStack(spacing: 6) {
                        Text(verbatim: tr(r.title)).foregroundStyle(keys.selected == r.detail ? Color.white : p.label).lineLimit(1)
                        Text(verbatim: tr(r.detail)).font(ShellFonts.small).foregroundStyle(keys.selected == r.detail ? Color.white : p.help).lineLimit(1)
                    }
                    .padding(.horizontal, SettingsLayout.labelInset)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .background(keys.selected == r.detail ? c.accent : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { keys.selected = r.detail }
                    .shellTarget("settings accounts row \(r.detail)")
                }
                Spacer(minLength: 0)
            }
            if rows.isEmpty {
                Text(verbatim: tr(AccountsPage.emptyText))
                    .font(SettingsFonts.label)
                    .foregroundStyle(p.help)
                    .shellTarget("settings accounts empty")
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shellTarget("settings accounts list")
    }

    func barIcon(_ symbol: String, _ c: ShellColors) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(c.secondaryLabel)
            .frame(width: Self.addSize.width, height: Self.addSize.height)
            .contentShape(Rectangle())
    }

    func add() {
        if keys.add(to: store) { close() }
    }

    func close() {
        keys.reset()
        model.isAccountsSheetShown = false
    }

    func remove() { AppleIDLinuxAccounts.remove(keys.selected); keys.removeSelected(from: store) }   // Apple Accounts too
}

/// The sheet + shows: the explanation, what a key is for, the fields. Its
/// own view, so it redraws when the form changes (the chosen file, the
/// reason a value is refused).
struct AccountsKeySheet: View {
    @Bindable var keys: AccountsKeys
    var add: () -> Void
    var close: () -> Void
    @Environment(\.colorScheme) private var scheme

    /// The sheet + shows: the explanation, what a key is for, the fields.
    var body: some View {
        let c = ShellColors(scheme)
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: tr(AccountsPage.sheetTitle)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
            Text(verbatim: tr(AccountsPage.explanation)).font(.system(size: 11)).foregroundStyle(c.label)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: tr(AccountsPage.keyNote)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            row(AccountsPage.issuerLabel, c) {
                TextField("00000000-0000-0000-0000-000000000000", text: $keys.form.issuerID).textFieldStyle(.roundedBorder).frame(width: 300)
                    .shellTarget("settings accounts issuer")
            }
            row(AccountsPage.keyIDLabel, c) {
                TextField("ABCDE12345", text: $keys.form.keyID).textFieldStyle(.roundedBorder).frame(width: 300)
                    .shellTarget("settings accounts key id")
            }
            row(AccountsPage.keyFileLabel, c) {
                HStack {
                    Text(verbatim: keys.form.keyFile?.lastPathComponent ?? tr(AccountsPage.noFileText))
                        .font(.system(size: 12)).foregroundStyle(keys.form.keyFile == nil ? c.secondaryLabel : c.label)
                        .lineLimit(1).truncationMode(.middle).frame(width: 210, alignment: .leading)
                        .shellTarget("settings accounts key file")
                    Button(tr(AccountsPage.chooseTitle)) { keys.isChoosing = true }.buttonStyle(.bordered).shellTarget("settings accounts choose")
                }
            }
            if let problem = keys.problem {
                Text(verbatim: tr(problem)).font(.system(size: 11)).foregroundStyle(c.error).fixedSize(horizontal: false, vertical: true)
                    .shellTarget("settings accounts problem")
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered).shellTarget("settings accounts cancel")
                Button(tr(AccountsPage.addTitle)) { add() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .shellTarget("settings accounts confirm")
            }
        }
        .padding(16)
        .frame(width: 460, height: 330)
        .background(c.content)
        .fileImporter(isPresented: $keys.isChoosing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { keys.form.choose(url) }
        }
    }

    func row<V: View>(_ label: String, _ c: ShellColors, @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: tr(label)).font(.system(size: 13)).foregroundStyle(c.label).frame(width: 90, alignment: .trailing)
            content()
        }
    }

}

/// The Accounts pane's state: the selected key, the add sheet's values and
/// why they were refused. Also the key list the pane uses: Ycode's, in its
/// user data, unless `YCODE_ACCOUNTS_KEYS` names another file (the
/// automation drivers point it at a scratch folder so they never touch the
/// user's list).
@MainActor @Observable
final class AccountsKeys {
    static let shared: AccountsKeys = { AppleIDLinuxAccounts.install(); return AccountsKeys() }()   // Apple Accounts after the keys

    nonisolated(unsafe) static var store: any AppStoreConnectKeyStore = {
        if let path = ProcessInfo.processInfo.environment["YCODE_ACCOUNTS_KEYS"], !path.isEmpty {
            return AppStoreConnectKeyFileStore(url: URL(fileURLWithPath: path))
        }
        return AppStoreConnectKeyFileStore()
    }()

    var selected: String?
    var form = AccountsPage.KeyForm()
    var problem: String?
    var isChoosing = false
    /// Bumped after a change so the list reads the store again.
    var revision = 0

    /// Adds the form's key; on a problem keeps the sheet open and says why.
    func add(to store: any AppStoreConnectKeyStore) -> Bool {
        problem = form.problem
        guard let key = form.key else { return false }
        do {
            try store.add(key)
        } catch {
            problem = "Ycode could not save the key list (\(error.localizedDescription))."
            return false
        }
        revision += 1
        return true
    }

    func reset() {
        form = AccountsPage.KeyForm()
        problem = nil
    }

    /// Removes the selected key from the list (its .p8 file stays).
    func removeSelected(from store: any AppStoreConnectKeyStore) {
        guard let id = selected else { return }
        try? store.remove(keyID: id)
        selected = nil
        revision += 1
    }
}
