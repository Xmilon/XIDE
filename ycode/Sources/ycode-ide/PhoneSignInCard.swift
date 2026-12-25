#if !os(macOS)
import SwiftUI
import YcodeAppleID
import YcodeIDECore
import YcodeIDEShell

/// Shows the iPhone setup's sign-in card over the window, which is blurred
/// behind it (XtoolSignIn has the state).
struct PhoneSignInLayer: ViewModifier {
    var signIn: XtoolSignIn
    @State private var isUp = false
    /// The toolkit never shows a sheet that is asked for while it still goes away, so that waits.
    @State private var isGoing = false

    func body(content: Content) -> some View {
        content
            .blur(radius: isUp ? 14 : 0)   // 0 costs nothing: the renderer leaves it out
            .sheet(isPresented: Binding(get: { isUp }, set: { if !$0 { signIn.cancel() } }), onDismiss: {
                isGoing = false
                isUp = signIn.isShown
            }) { PhoneSignInCard(signIn: signIn) }
            .onChange(of: signIn.isShown, initial: true) { _, shown in
                if shown { isUp = !isGoing } else if isUp { (isUp, isGoing) = (false, true) }
            }
    }
}

struct PhoneSignInCard: View {
    @Bindable var signIn: XtoolSignIn
    @State private var showsPassword = false
    @FocusState private var focus: Field?
    @Environment(\.colorScheme) private var scheme

    private enum Field { case email, password, code }

    var body: some View {
        let c = ShellColors(scheme)
        VStack(alignment: .leading, spacing: 14) {
            switch signIn.page {
            case .account: account(c)
            case .code: code(c)
            case .team(let names): teams(names, c)
            case .working(let text):
                title("Sign in with your Apple Account", c)
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: tr(text)).font(.system(size: 13)).foregroundStyle(c.label).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 16).shellTarget("signin working")
                buttons { EmptyView() }
            case .failed(let why):
                title("Could not sign in", c)
                Text(verbatim: why.split(separator: "\n").map { tr(String($0)) }.joined(separator: "\n"))
                    .font(.system(size: 13)).foregroundStyle(c.label).fixedSize(horizontal: false, vertical: true).shellTarget("signin failed")
                buttons { main("Try Again", "signin again") { signIn.tryAgain() } }
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .frame(minHeight: 330)   // one height, so it does not jump from page to page
        .background(c.content)
    }

    private func account(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Sign in with your Apple Account", c)
            field("Account email", c) {
                TextField("name@example.com", text: $signIn.email).focused($focus, equals: .email)
                    .onSubmit { if signIn.password.isEmpty { focus = .password } else { signIn.signIn() } }
                    .shellTarget("signin email")
            }
            field("Password", c) {
                HStack(spacing: 8) {
                    Group {
                        if showsPassword { TextField("Password", text: $signIn.password) } else { SecureField("Password", text: $signIn.password) }
                    }
                    .focused($focus, equals: .password)
                    .onSubmit { signIn.signIn() }
                    .shellTarget("signin password")
                    Button(showsPassword ? "Hide" : "Show") {
                        showsPassword.toggle()
                        focus = .password
                    }
                    .buttonStyle(.bordered).shellTarget("signin show password")
                }
            }
            if let own = signIn.own { server(own, c) }
            problem(c)
            note("The password goes only to Apple, and XIDE does not keep it. A third-party server makes the device ID that Apple asks for; it does not see the password.", c)
            buttons { main("Sign In", "signin go", isOn: signIn.canSignIn) { signIn.signIn() } }
        }
        .onAppear { focus = signIn.email.isEmpty ? .email : .password }
    }

    /// Ycode's own sign-in sends nothing before the user accepts the server.
    private func server(_ own: AppleIDSignInModel, _ c: ShellColors) -> some View {
        @Bindable var own = own
        return VStack(alignment: .leading, spacing: 8) {
            field("Device ID server", c) { TextField(AppleIDSignInPage.serverPlaceholder, text: $own.serverAddress).shellTarget("signin server") }
            Toggle(isOn: $own.serverAcknowledged) {
                Text(verbatim: tr(AppleIDSignInPage.serverAcknowledgement)).font(.system(size: 12)).foregroundStyle(c.label).fixedSize(horizontal: false, vertical: true)
            }
            .shellTarget("signin accept server")
        }
    }

    private func code(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Two-Factor Authentication", c)
            note(signIn.needsOwnCode
                ? "Apple sent no code by itself. To get one, sign in at account.apple.com in a browser: your iPhone shows a code. Type it here and not there."
                : "Apple sent a 6-digit code to your iPhone or to your phone number. Type it here.", c)
            TextField("6-digit code", text: $signIn.code).focused($focus, equals: .code)
                .textFieldStyle(.roundedBorder).font(.system(size: 20).monospacedDigit()).multilineTextAlignment(.center).frame(width: 180)
                .onSubmit { signIn.sendCode() }
                .frame(maxWidth: .infinity)
                .shellTarget("signin code")
            problem(c)
            buttons { main("Continue", "signin send code", isOn: signIn.canSendCode) { signIn.sendCode() } }
        }
        .onAppear { focus = .code }
    }

    private func teams(_ names: [String], _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Choose a team", c)
            ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                Button { signIn.choose(team: i) } label: { Text(verbatim: name).frame(maxWidth: .infinity, alignment: .leading) }
                    .buttonStyle(.bordered).shellTarget("signin team \(i)")
            }
            buttons { EmptyView() }
        }
    }

    // MARK: Parts

    private func title(_ text: String, _ c: ShellColors) -> some View {
        Text(verbatim: tr(text)).font(.system(size: 17, weight: .semibold)).foregroundStyle(c.label)
    }

    private func note(_ text: String, _ c: ShellColors) -> some View {
        Text(verbatim: tr(text)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func problem(_ c: ShellColors) -> some View {
        if let p = signIn.problem {
            Text(verbatim: tr(p)).font(.system(size: 12)).foregroundStyle(c.error).fixedSize(horizontal: false, vertical: true).shellTarget("signin problem")
        }
    }

    private func field<V: View>(_ label: String, _ c: ShellColors, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: tr(label)).font(.system(size: 12, weight: .medium)).foregroundStyle(c.label)
            content().textFieldStyle(.roundedBorder).font(.system(size: 13))
        }
    }

    @ViewBuilder private func buttons<V: View>(@ViewBuilder _ main: () -> V) -> some View {
        Spacer(minLength: 4)
        HStack(spacing: 8) {
            Spacer()
            Button("Cancel") { signIn.cancel() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered).shellTarget("signin cancel")
            main()
        }
    }

    private func main(_ text: String, _ target: String, isOn: Bool = true, _ action: @escaping @MainActor @Sendable () -> Void) -> some View {
        Button(tr(text), action: action).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!isOn).shellTarget(target)
    }
}
#endif
