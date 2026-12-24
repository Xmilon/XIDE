import Foundation
import Observation
import SwiftUI
import YcodeAppleID
import YcodeIDECore

// Settings ▸ Accounts, Apple Accounts on the Linux IDE (B7-APPLEID,
// specs/ide/apple-account.md), as the macOS IDE's `AppleIDAccountSheets.swift`:
// + shows the account-kind chooser; Apple Account leads to the sign-in
// (Apple Account, password, the anisette server with its disclosure, then
// the verification code); App Store Connect API Key leads to the existing
// key sheet (`AccountsKeySheet`). The Accounts pane belongs to
// B7-SIGNBUILD and calls in here through one-line hooks.

/// The Linux IDE's Apple Account state: the account list and the sheet model.
@MainActor @Observable
final class AppleIDLinuxAccounts {
    static let shared = AppleIDLinuxAccounts()

    /// `YCODE_APPLE_ACCOUNTS` names another folder (the drivers' scratch one).
    @ObservationIgnored nonisolated(unsafe) static var accounts: AppleIDAccounts = .user()

    var model = AppleIDSignInModel(accounts: accounts)
    /// Bumped after a change so the list reads the accounts again.
    var revision = 0

    /// At launch: Apple Accounts become provisioning accounts (`ProvisioningAccounts`).
    static func registerProvisioning() { AppleIDAccounts.registerProvisioning(accounts) }

    /// Lists Apple Accounts after the API keys (`AccountsPage.extraRows`).
    static func install() {
        AccountsPage.extraRows = { accounts.accounts().map { AccountsPage.Row(title: AppleIDSignInPage.rowTitle, detail: $0.appleID) } }
    }

    /// A fresh sheet (each + starts at the chooser).
    func reset() { model = AppleIDSignInModel(accounts: Self.accounts) }

    /// − on a selected Apple Account row: signs it out (an API key's ID is never an Apple Account).
    static func remove(_ selected: String?) {
        guard let selected, accounts.account(selected) != nil else { return }
        try? accounts.remove(selected)
        shared.revision += 1
    }
}

/// The sheet + shows: the chooser, then the Apple Account sign-in or the API key sheet.
struct AppleIDAddAccountSheet: View {
    @Bindable var keys: AccountsKeys
    var add: () -> Void
    var close: () -> Void
    @Bindable var state: AppleIDLinuxAccounts = .shared
    @State private var showsKeySheet = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if showsKeySheet {
                AccountsKeySheet(keys: keys, add: add, close: close)
            } else {
                AppleIDSignInView(model: state.model, chooseKey: {
                    state.reset()
                    showsKeySheet = true
                }, close: {
                    state.revision += 1
                    keys.revision += 1
                    state.reset()
                    close()
                })
            }
        }
    }
}

/// The chooser, sign-in, code and progress steps.
struct AppleIDSignInView: View {
    @Bindable var model: AppleIDSignInModel
    var chooseKey: () -> Void
    var close: () -> Void
    @Environment(\.colorScheme) private var scheme

    static let width: CGFloat = 480

    var body: some View {
        let c = ShellColors(scheme)
        // The stage's content scrolls when it is taller than the sheet (a long problem,
        // the anisette disclosure); Cancel and the primary button stay at the bottom.
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    content(c)
                    if let problem = model.problem {
                        Text(verbatim: tr(problem)).font(.system(size: 11)).foregroundStyle(c.error).fixedSize(horizontal: false, vertical: true)
                            .shellTarget("appleid problem")
                    }
                    // B7-F15: after a failure that points to the anisette server, one click fills the
                    // field with the macOS-based server (its box unticked again).
                    if model.suggestsRecommendedServer {
                        Button(tr(AppleIDSignInPage.useRecommendedServer)) { model.useRecommendedServer() }
                            .buttonStyle(.plain).foregroundStyle(c.accent).font(.system(size: 11))
                            .shellTarget("appleid use recommended server")
                    }
                }
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
                .frame(width: Self.width, alignment: .leading)
            }
            .shellTarget("appleid content")
            HStack(spacing: 8) {
                Spacer()
                Button(tr(AppleIDSignInPage.cancelTitle)) {
                    model.cancel()
                    close()
                }
                .keyboardShortcut(.cancelAction).buttonStyle(.bordered).shellTarget("appleid cancel")
                primary
            }
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 20)
            .shellTarget("appleid buttons")
        }
        // Its own height when the window has room; less (the content scrolling, the
        // buttons still shown) when the window can't grow to it (OpenViews gives a sheet
        // at most the window less 40 points).
        .frame(width: Self.width)
        .frame(minHeight: Self.minHeight, idealHeight: height, maxHeight: height)
        .background(c.content)
    }

    /// The least the sheet shrinks to: the buttons and a few lines of content.
    static let minHeight: CGFloat = 160

    @ViewBuilder func content(_ c: ShellColors) -> some View {
        switch model.stage {
        case .chooseKind: chooser(c)
        case .credentials: credentials(c)
        case .code(let delivery): code(delivery, c)
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: tr(text)).font(.system(size: 13)).foregroundStyle(c.label)
            }
            .shellTarget("appleid working")
        case .finished:
            Text(verbatim: "").onAppear { close() }
        }
    }

    var height: CGFloat {
        switch model.stage {
        case .chooseKind: 230
        case .credentials: (model.showsServer ? 600 : 420) + (model.serverWarning == nil ? 0 : 50) + (model.suggestsRecommendedServer ? 40 : 0)
        case .code: (model.problem == nil ? 270 : 300) + (model.suggestsRecommendedServer ? 60 : 0)
        default: model.problem == nil ? 150 : 190
        }
    }

    @ViewBuilder var primary: some View {
        switch model.stage {
        case .chooseKind:
            Button(tr(AppleIDSignInPage.continueTitle)) { if !model.chooseKind() { chooseKey() } }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).shellTarget("appleid continue")
        case .credentials:
            Button(tr(AppleIDSignInPage.signInButton)) { Task { await model.signIn() } }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(model.unavailableReason != nil)
                .shellTarget("appleid sign in")
        case .code:
            Button(tr(AppleIDSignInPage.verifyTitle)) { Task { await model.submitCode() } }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).shellTarget("appleid verify")
        default:
            EmptyView()
        }
    }

    func chooser(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: tr(AppleIDSignInPage.chooserTitle)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
            kindRow(.appleAccount, AppleIDSignInPage.appleAccountKind, AppleIDSignInPage.appleAccountKindDetail, c)
            kindRow(.apiKey, AppleIDSignInPage.apiKeyKind, AppleIDSignInPage.apiKeyKindDetail, c)
        }
    }

    func kindRow(_ kind: AppleIDSignInModel.Kind, _ title: String, _ detail: String, _ c: ShellColors) -> some View {
        let on = model.kind == kind
        return HStack(alignment: .top, spacing: 8) {
            ZStack {
                Circle().stroke(on ? c.accent : c.secondaryLabel, lineWidth: 1).frame(width: 14, height: 14)
                if on { Circle().fill(c.accent).frame(width: 14, height: 14); Circle().fill(Color.white).frame(width: 6, height: 6) }
            }
            .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tr(title)).font(.system(size: 13)).foregroundStyle(c.label)
                Text(verbatim: tr(detail)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.kind = kind }
        .shellTarget(kind == .appleAccount ? "appleid kind account" : "appleid kind key")
    }

    func field<V: View>(_ label: String, _ c: ShellColors, @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: tr(label)).font(.system(size: 13)).foregroundStyle(c.label).frame(width: 100, alignment: .trailing)
            content()
        }
    }

    func credentials(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: tr(AppleIDSignInPage.signInTitle)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
            field(AppleIDSignInPage.appleIDLabel, c) {
                TextField(tr(AppleIDSignInPage.appleIDPlaceholder), text: $model.appleID).textFieldStyle(.roundedBorder).frame(width: 300)
                    .shellTarget("appleid account")
            }
            field(AppleIDSignInPage.passwordLabel, c) {
                SecureField(tr(AppleIDSignInPage.passwordPlaceholder), text: $model.password).textFieldStyle(.roundedBorder).frame(width: 300)
                    .shellTarget("appleid password")
            }
            Text(verbatim: tr(AppleIDSignInPage.passwordNote)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: tr(AppleIDSignInPage.riskNote)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            if model.showsServer {
                Text(verbatim: tr(AppleIDSignInPage.serverHeading)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label).padding(.top, 4)
                Text(verbatim: tr(AppleIDSignInPage.serverDisclosure)).font(.system(size: 11)).foregroundStyle(c.label)
                    .fixedSize(horizontal: false, vertical: true).shellTarget("appleid server disclosure")
                field(AppleIDSignInPage.serverLabel, c) {
                    TextField(tr(AppleIDSignInPage.serverPlaceholder), text: $model.serverAddress).textFieldStyle(.roundedBorder).frame(width: 300)
                        .shellTarget("appleid server")
                }
                // B7-F15: a known Android-based server: a warning, never a block.
                if let warning = model.serverWarning {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(c.warning)
                        Text(verbatim: tr(warning)).font(.system(size: 11)).foregroundStyle(c.label).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 108).shellTarget("appleid server warning")
                }
                Toggle(tr(AppleIDSignInPage.serverAcknowledgement), isOn: $model.serverAcknowledged).toggleStyle(.checkbox)
                    .font(.system(size: 11)).shellTarget("appleid server acknowledge")
            }
            if let reason = model.unavailableReason {
                Text(verbatim: tr(reason)).font(.system(size: 11)).foregroundStyle(c.label).fixedSize(horizontal: false, vertical: true)
                Button(tr(AppleIDSignInPage.useKeyInstead)) { chooseKey() }.buttonStyle(.bordered).shellTarget("appleid use key")
            }
        }
    }

    func code(_ delivery: AppleIDCodeDelivery, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: tr(AppleIDSignInPage.codeTitle)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
            Text(verbatim: tr(AppleIDSignInPage.codePrompt(delivery))).font(.system(size: 13)).foregroundStyle(c.label)
            TextField(tr(AppleIDSignInPage.codePlaceholder), text: $model.code).textFieldStyle(.roundedBorder)
                .font(.system(size: 20).monospacedDigit()).multilineTextAlignment(.center).frame(width: 160)
                .shellTarget("appleid code")
            if delivery != .textMessage {
                Button(tr(AppleIDSignInPage.sendText)) { Task { await model.sendTextMessage() } }
                    .buttonStyle(.plain).foregroundStyle(c.accent).shellTarget("appleid send text")
            }
        }
    }
}

/// The selected Apple Account's teams, in a card under the account list.
struct AppleIDTeamsSection: View {
    var selected: String?
    @Bindable var state: AppleIDLinuxAccounts = .shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = SettingsPalette(scheme)
        let _ = state.revision
        if let id = selected, let account = AppleIDLinuxAccounts.accounts.account(id) {
            SettingsSection {
                SettingsContentRow {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: account.name.isEmpty ? account.appleID : "\(account.name) (\(account.appleID))")
                            .font(SettingsFonts.header).foregroundStyle(p.label).shellTarget("appleid details title")
                        Text(verbatim: tr(account.expiry <= Date() ? AppleIDSignInPage.expired
                             : AppleIDSignInPage.storedIn(AppleIDLinuxAccounts.accounts.secrets.name)))
                            .font(SettingsFonts.help).foregroundStyle(p.help).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .shellTarget("appleid details")
        }
    }
}
