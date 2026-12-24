import Foundation
import Observation
import SwiftUI
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
import YcodeAppleID
import YcodeIDECore
import YcodeProvisioning

/// Settings ▸ Accounts' second card on Linux (B7-AUTOPROV, merged with
/// B7-SIGNBUILD's rows), as the macOS IDE's `AccountsProvisioningCard`: the
/// selected key's teams (Team, Team ID), a status line, Refresh and "Manage
/// Certificates…", then "Download Manual Profiles" and "Import Profiles…"
/// side by side. It follows the list's selection (`AccountsKeys.selected`);
/// account work goes through `AccountsProvisioningState`. Manage
/// Certificates (`SigningCertificatesSheetView`) and Import Profiles work
/// without an account.
struct AccountsProvisioningSection: View {
    @Bindable var keys: AccountsKeys
    var store: any AppStoreConnectKeyStore
    @Bindable var view: AccountsProvisioningView = .shared
    @Bindable var signing: SigningIdentities = .shared
    @Environment(\.colorScheme) private var scheme

    /// The macOS card's 226 and 112.
    static let height: CGFloat = 226
    static let tableHeight: CGFloat = 112

    var body: some View {
        let c = ShellColors(scheme)
        let p = SettingsPalette(scheme)
        let state = view.state(following: keys.selected, store: store)
        SettingsSection {
            SettingsContentRow(inset: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: tr(AccountsProvisioning.teamsHeader)).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.label)
                    table(state, c, p)
                    Text(verbatim: tr(state.status ?? "")).font(.system(size: 11))
                        .foregroundStyle(state.statusIsError ? c.error : p.help).lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
                        .shellTarget("settings accounts status")
                    HStack(spacing: 8) {
                        Button(tr(AccountsProvisioning.refreshTitle)) { Task { await state.refreshTeams() } }
                            .buttonStyle(.bordered).shellTarget("settings accounts refresh")
                            .disabled(!state.hasAccount || state.isWorking)
                        Spacer(minLength: 0)
                        Button(tr(AccountsProvisioning.manageCertificatesTitle)) { signing.open(account: state) }
                            .buttonStyle(.bordered).shellTarget("settings accounts manage certificates")
                            .disabled(state.isWorking)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button(tr(AccountsProvisioning.downloadProfilesTitle)) { Task { await state.downloadManualProfiles() } }
                            .buttonStyle(.bordered).shellTarget("settings accounts download profiles")
                            .disabled(!state.hasAccount || state.isWorking)
                        Button(tr(SigningIdentitiesPage.importProfilesTitle)) { signing.account = state; signing.isChoosingProfiles = true }
                            .buttonStyle(.bordered).shellTarget("settings accounts import profiles")
                            .disabled(state.isWorking)
                    }
                }
                .padding(.horizontal, SettingsLayout.labelInset)
                .padding(.vertical, 10)
                .frame(height: Self.height)
                .id(view.revision)
            }
        }
        .sheet(isPresented: $signing.isShown) { SigningCertificatesSheetView(state: signing) }
        .fileImporter(isPresented: $signing.isChoosingProfiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { signing.importProfiles(urls) }
        }
    }

    func table(_ state: AccountsProvisioningState, _ c: ShellColors, _ p: SettingsPalette) -> some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Text(verbatim: tr(AccountsProvisioning.teamColumn)).frame(width: 300, alignment: .leading)
                    Text(verbatim: tr(AccountsProvisioning.teamIDColumn)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11)).foregroundStyle(p.help).padding(.horizontal, 6).frame(height: 20)
                Rectangle().fill(p.separator).frame(height: 1)
                ForEach(Array(state.teams.enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 0) {
                        Text(verbatim: t.menuTitle).frame(width: 300, alignment: .leading).lineLimit(1)
                        Text(verbatim: t.id).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12)).foregroundStyle(p.label).padding(.horizontal, 6).frame(height: 22)
                    .background(i % 2 == 1 ? c.secondaryLabel.opacity(0.06) : Color.clear)
                    .shellTarget("settings accounts team \(t.id)")
                }
                Spacer(minLength: 0)
            }
            if state.teams.isEmpty {
                Text(verbatim: tr(!state.hasAccount ? AccountsProvisioning.selectAccountText : AccountsProvisioning.noTeamsText))
                    .font(.system(size: 12)).foregroundStyle(p.help).shellTarget("settings accounts teams empty")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.tableHeight)
        .overlay(Rectangle().stroke(p.separator, lineWidth: 1))
        .shellTarget("settings accounts teams")
    }
}

/// The Linux section's observable wrapper around `AccountsProvisioningState`.
@MainActor @Observable
final class AccountsProvisioningView {
    static let shared = AccountsProvisioningView()
    var revision = 0
    @ObservationIgnored var stateStorage: AccountsProvisioningState?

    /// The state, made on first use (walks set their own first).
    var state: AccountsProvisioningState {
        if let s = stateStorage { return s }
        let s = AccountsProvisioningState()
        use(s)
        return s
    }

    func use(_ s: AccountsProvisioningState) {
        stateStorage = s
        s.onChange = { [weak self] in self?.revision += 1 }
    }

    /// The state with the list's selected key selected.
    /// Follows the list: an API key, or an Apple Account, whose teams this section lists too.
    func state(following selected: String?, store: any AppStoreConnectKeyStore) -> AccountsProvisioningState {
        let s = state
        let key = selected.flatMap { id in store.keys().first { $0.keyID == id } }
        let provider = AppleIDAccountProvider(accounts: AppleIDLinuxAccounts.accounts)
        if key == nil, let id = selected, let info = provider.accounts().first(where: { $0.id == id }), let a = provider.store.account(id) {
            s.select(account: info, teams: AppleIDAccountProvider.teams(of: a)) {
                provider.service(for: info, environment: ProcessInfo.processInfo.environment)
            }
        } else if key != s.key || s.account != nil {
            s.select(key)
        }
        return s
    }
}
