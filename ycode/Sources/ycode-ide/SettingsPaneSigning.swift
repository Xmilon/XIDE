import Foundation
import Observation
import SwiftUI
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
import YcodeIDECore
import YcodeProvisioning

// B7-SIGNBUILD: the Manage Certificates sheet and Import Profiles… of
// Settings ▸ Accounts on Linux, one to one with the macOS IDE's
// (`SigningCertificatesSheet.swift`). Both buttons sit in the teams card
// (`AccountsProvisioningSection`). The data and texts are
// `SigningIdentitiesPage` / `SigningIdentitiesSheet` (YcodeIDECore).
// Identities go into Ycode's identity store (`YcodeIdentityStore`: the
// private key sealed with a store key kept in the Secret Service, or in a
// 0600 key file where there is none). The `.p12` password is typed into a
// secure field, used once and cleared.

/// The sheet: the identities (Name, Team, Expires, Location), + and − with
/// the account's status, where imports go, Done. + is a menu: "Import from
/// File…" (then the password prompt covers the sheet: a secure field,
/// Import and Cancel) and, with an account that has a team, the
/// certificates Ycode creates through it.
struct SigningCertificatesSheetView: View {
    @Bindable var state: SigningIdentities
    @Environment(\.colorScheme) private var scheme

    static let size = CGSize(width: 600, height: 340)
    static let columnWidths: [CGFloat] = [226, 96, 100, 72]

    var body: some View {
        let c = ShellColors(scheme)
        ZStack {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: tr(SigningIdentitiesPage.sheetTitle)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
                list(c)
                HStack(spacing: 4) {
                    Menu {
                        ForEach(Array(state.addChoices.enumerated()), id: \.offset) { i, item in
                            if i == 1 { Divider() }
                            Button(tr(item.title)) { state.perform(item.choice) }
                        }
                    } label: { barIcon("plus", c) }
                        .fixedSize().accessibilityLabel(tr(SigningIdentitiesPage.addLabel)).shellTarget("settings signing add")
                    Button { state.removeSelected() } label: { barIcon("minus", c) }
                        .buttonStyle(.plain).accessibilityLabel(tr(SigningIdentitiesPage.removeLabel)).shellTarget("settings signing remove")
                        .disabled(!state.sheet.canRemove)
                    Text(verbatim: tr(state.account?.status ?? "")).font(.system(size: 11))
                        .foregroundStyle(state.account?.statusIsError == true ? c.error : c.secondaryLabel).lineLimit(1)
                        .padding(.leading, 6).shellTarget("settings signing status")
                    Spacer(minLength: 0)
                }
                Text(verbatim: tr(state.sheet.library.storageNote)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true).shellTarget("settings signing note")
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button(tr(SigningIdentitiesPage.doneTitle)) { state.isShown = false }.keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent).shellTarget("settings signing done")
                }
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
            if state.sheet.pendingFile != nil { passwordPrompt(c) }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(c.content)
        .fileImporter(isPresented: $state.isChoosingIdentity,
                      allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { state.choose(url) }
        }
    }

    func list(_ c: ShellColors) -> some View {
        let rows = state.sheet.rows
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(SigningIdentitiesPage.columns.enumerated()), id: \.offset) { i, title in
                    Text(verbatim: tr(title)).font(.system(size: 11, weight: .semibold)).foregroundStyle(c.secondaryLabel)
                        .padding(.leading, 6).frame(width: Self.columnWidths[i], alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            Rectangle().fill(c.separator).frame(height: 1)
            ZStack {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.hash) { i, r in
                        let selected = state.sheet.selected == r.hash
                        HStack(spacing: 0) {
                            ForEach(Array([r.name, r.team, r.expires, r.location].enumerated()), id: \.offset) { col, text in
                                Text(verbatim: text).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(selected ? Color.white : (col == 2 && r.expired ? c.error : c.label))
                                    .padding(.leading, 6).frame(width: Self.columnWidths[col], alignment: .leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(height: 22)
                        .background(selected ? c.accent : (i % 2 == 1 ? c.separator.opacity(0.35) : Color.clear))
                        .contentShape(Rectangle())
                        .onTapGesture { state.sheet.selected = r.hash }
                        .shellTarget("settings signing row \(r.name)")
                    }
                    Spacer(minLength: 0)
                }
                if rows.isEmpty {
                    Text(verbatim: tr(SigningIdentitiesPage.emptyText)).font(.system(size: 13)).foregroundStyle(c.secondaryLabel)
                        .shellTarget("settings signing empty")
                }
            }
        }
        .frame(height: 190)
        .overlay { RoundedRectangle(cornerRadius: 4).stroke(c.separator, lineWidth: 1) }
        .id(state.revision)
        .shellTarget("settings signing list")
    }

    /// The password prompt over the sheet.
    func passwordPrompt(_ c: ShellColors) -> some View {
        ZStack {
            Color.black.opacity(0.18)
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: tr(SigningIdentitiesPage.passwordPrompt(file: state.sheet.pendingFile?.lastPathComponent ?? "")))
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(c.label).fixedSize(horizontal: false, vertical: true)
                if let problem = state.sheet.problem {
                    Text(verbatim: tr(problem)).font(.system(size: 11)).foregroundStyle(c.error).fixedSize(horizontal: false, vertical: true)
                        .shellTarget("settings signing problem")
                }
                Text(verbatim: tr(SigningIdentitiesPage.passwordNote)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(verbatim: tr(SigningIdentitiesPage.passwordLabel)).font(.system(size: 13)).foregroundStyle(c.label)
                    SecureField("Password", text: $state.sheet.password).textFieldStyle(.roundedBorder).frame(width: 240)
                        .shellTarget("settings signing password")
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button(tr(SigningIdentitiesPage.cancelButton)) { state.cancelImport() }.keyboardShortcut(.cancelAction)
                        .buttonStyle(.bordered).shellTarget("settings signing cancel")
                    Button(tr(SigningIdentitiesPage.importButton)) { state.importPending() }.keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent).shellTarget("settings signing import")
                }
            }
            .padding(16)
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: 10).fill(c.content))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(c.separator, lineWidth: 1) }
        }
    }

    func barIcon(_ symbol: String, _ c: ShellColors) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(c.secondaryLabel)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
    }
}

/// Manage Certificates' and Import Profiles' state: the sheet's model, what
/// is shown, the account + creates through, the last profile import's result.
@MainActor @Observable
final class SigningIdentities {
    static let shared = SigningIdentities()

    /// Ycode's identity store (`YCODE_SIGNING_STORE` names another folder; the automation uses a scratch one).
    nonisolated(unsafe) static var library: any SigningIdentityLibrary = SigningIdentitiesSheet.platformLibrary()
    /// Where "Import Profiles…" installs (nil: the first `ProfileStore` folder).
    nonisolated(unsafe) static var profileDirectory: URL?

    var sheet = SigningIdentitiesSheet(library: SigningIdentities.library)
    var isShown = false
    var isChoosingIdentity = false
    var isChoosingProfiles = false
    var profileSummary: String?
    /// The selected account (its status line, its create kinds); nil: none.
    @ObservationIgnored var account: AccountsProvisioningState?
    /// Bumped after a change so the list redraws.
    var revision = 0

    func open(account: AccountsProvisioningState? = nil) {
        self.account = account
        sheet = SigningIdentitiesSheet(library: SigningIdentitiesSheet.library(Self.library, account: account?.store))
        isShown = true
    }

    /// What + offers now.
    var addChoices: [(title: String, choice: SigningIdentitiesPage.AddChoice)] { SigningIdentitiesPage.addChoices(account: account) }

    func perform(_ choice: SigningIdentitiesPage.AddChoice) {
        switch choice {
        case .importFile: isChoosingIdentity = true
        case .create(let kind): Task { await create(kind) }
        }
    }

    /// + ▸ Apple Development / Apple Distribution through the account; the list shows it.
    func create(_ kind: ProvisioningCertificateKind) async {
        guard let account else { return }
        revision += 1
        await account.createCertificate(kind)
        sheet.reload()
        revision += 1
    }

    func choose(_ file: URL) { sheet.choose(file) }

    @discardableResult func importPending() -> Bool {
        let ok = sheet.importPending()
        revision += 1
        return ok
    }

    func cancelImport() { sheet.cancelImport() }

    func removeSelected() {
        sheet.removeSelected()
        revision += 1
    }

    /// Installs the chosen profiles; the result goes to the teams card's status line.
    func importProfiles(_ files: [URL]) {
        let result = ProfileImporter.importProfiles(files, into: Self.profileDirectory)
        let summary = ProfileImporter.summary(result)
        profileSummary = summary
        account?.report(summary, isError: result.installed.isEmpty)
    }
}
