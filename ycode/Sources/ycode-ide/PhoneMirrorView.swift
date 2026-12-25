// XIDE: the live iPhone beside the editor (PhoneMirrorModel).
#if !os(macOS)
import SwiftUI
import YcodeIDEShell

struct PhoneMirrorView: View {
    var phone: PhoneMirrorModel
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "iphone").font(.system(size: 11)).foregroundStyle(c.accent)
                Text(verbatim: phone.info?.device ?? "iPhone").font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: tr(status)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1).shellTarget("phone status")
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            Hairline(color: c.separator)
            AgentBar(model: model)
            Group {
                if phone.guide != nil {
                    PhoneGuideView(phone: phone)
                } else {
                    switch phone.state {
                    case .needsSetup: PhoneSetupView(runner: phone.setup, showGuide: phone.showGuide)
                    case .failed(let why): message(why, c)
                    default: PhoneScreenView(phone: phone)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Hairline(color: c.separator)
            HStack(spacing: 6) {
                button("Home", "house", c) { phone.press("home") }.disabled(phone.state != .live)
                button("Lock", "lock.doc", c) { phone.press("lock") }.disabled(phone.state != .live)
                Button { phone.isMuted.toggle() } label: {
                    Image(systemName: "speaker.wave.2").font(.system(size: 12)).foregroundStyle(phone.isMuted ? c.secondaryLabel.opacity(0.5) : c.accent)
                        .frame(width: 24, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr(phone.isMuted ? "Play iPhone Sound" : "Mute iPhone Sound"))
                .accessibilityLabel(tr(phone.isMuted ? "Play iPhone Sound" : "Mute iPhone Sound"))
                .shellTarget("phone sound")
                Spacer(minLength: 8)
                button("iPhone Guide", "questionmark.circle", c) { if phone.guide == nil { phone.showGuide() } else { phone.guide = nil } }
                button("Reconnect", "arrow.clockwise", c) { phone.connect() }
                button("Close", "xmark", c) { phone.hide() }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
        }
        .background(PreviewCanvasView.background(scheme))
        .shellTarget("phone")
    }

    var status: String {
        switch phone.state {
        case .off: ""
        case .checking: "Checking setup"
        case .connecting: "Connecting"
        case .live: "Live"
        case .needsSetup: "Setup"
        case .failed: "Not connected"
        }
    }

    func message(_ text: String, _ c: ShellColors) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "iphone").font(.system(size: 30)).foregroundStyle(c.secondaryLabel)
            Text(verbatim: tr(text)).font(.system(size: 12)).foregroundStyle(c.label).multilineTextAlignment(.center).frame(maxWidth: 280)
            Button("Try Again") { phone.connect() }.buttonStyle(.bordered).controlSize(.small).font(.system(size: 11)).shellTarget("phone try again")
        }
        .padding(18)
    }

    func button(_ name: String, _ symbol: String, _ c: ShellColors, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(c.secondaryLabel).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tr(name))
        .accessibilityLabel(tr(name))
        .shellTarget("phone \(name)")
    }
}

/// The phone's frame and picture; the pointer is a finger.
struct PhoneScreenView: View {
    var phone: PhoneMirrorModel
    @State private var touching = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geo in
            DeviceHubFrameDrawing(layout: phone.layout, picture: phone.picture, problem: phone.picture == nil ? "Connecting…" : nil)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        if touching {
                            phone.touch(.move, x: Double(v.location.x), y: Double(v.location.y))
                        } else {
                            touching = phone.touch(.down, x: Double(v.startLocation.x), y: Double(v.startLocation.y))
                        }
                    }
                    .onEnded { v in
                        if !touching { touching = phone.touch(.down, x: Double(v.startLocation.x), y: Double(v.startLocation.y)) }
                        if touching { phone.touch(.up, x: Double(v.location.x), y: Double(v.location.y)) }
                        touching = false
                    })
                .shellTarget("phone screen")
                .onAppear { phone.setCanvas(width: Double(geo.size.width), height: Double(geo.size.height), density: Double(displayScale)) }
                .onChange(of: geo.size) { _, s in phone.setCanvas(width: Double(s.width), height: Double(s.height), density: Double(displayScale)) }
        }
    }
}

/// First setup: one step at a time, each checked before the next.
struct PhoneSetupView: View {
    var runner: PhoneSetupRunner
    var showGuide: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // In a low panel the steps scroll, and the note and the buttons stay in view.
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 12) {
                steps
                controls
            }
            .padding(18)
            .frame(maxWidth: 360, maxHeight: .infinity, alignment: .topLeading)
            VStack(spacing: 0) {
                ScrollViewReader { reader in
                    ScrollView { steps.padding(18).frame(maxWidth: 360, alignment: .leading) }
                        .onChange(of: runner.setup?.current, initial: true) { _, step in if let step { reader.scrollTo(step, anchor: .center) } }
                }
                controls.padding(.horizontal, 18).padding(.vertical, 10).frame(maxWidth: 360, alignment: .leading)
            }
        }
    }

    private var steps: some View {
        let c = ShellColors(scheme), setup = runner.setup ?? PhoneSetup(facts: .init()), current = setup.current
        return VStack(alignment: .leading, spacing: 12) {
            Text("Set Up Your iPhone").font(.system(size: 15, weight: .semibold)).foregroundStyle(c.label)
            Text("Once only. XIDE downloads and installs everything, here and on the iPhone.")
                .font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
            ForEach(PhoneSetup.Step.allCases, id: \.self) { step in
                let done = setup.isDone(step), isCurrent = current == step
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.system(size: 13))
                        .foregroundStyle(done ? Color.green : (isCurrent ? c.accent : c.secondaryLabel))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: tr(PhoneSetup.title(step))).font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(done || isCurrent ? c.label : c.secondaryLabel)
                        if isCurrent {
                            Text(verbatim: tr(setup.detail(step))).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                            if step == .account {
                                Button("Sign In…") { runner.signIn.open() }
                                    .buttonStyle(.bordered).controlSize(.small).font(.system(size: 11)).shellTarget("phone sign in")
                            }
                        }
                    }
                }
                .id(step)
                .shellTarget("phone step \(step.rawValue)")
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let p = runner.progress { ProgressView(value: p).shellTarget("phone setup progress") }
            if !runner.note.isEmpty {
                Text(verbatim: runner.note.split(separator: "\n").map { tr(String($0)) }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(runner.hasFailed ? Color.red : ShellColors(scheme).label)
                    .lineLimit(8).help(runner.note).shellTarget("phone setup note")
            }
            HStack(spacing: 8) {
                Button(runner.isRunning ? "Stop" : (runner.hasFailed ? "Try Again" : "Set Up")) {
                    if runner.isRunning { runner.stop() } else { start() }
                }
                .buttonStyle(.bordered).controlSize(.small).font(.system(size: 11)).shellTarget("phone set up")
                Button("Show Me How", action: showGuide)
                    .buttonStyle(.bordered).controlSize(.small).font(.system(size: 11)).shellTarget("phone show guide")
            }
        }
    }

    private func start() {
        runner.openLink = { ShellApp.model.openLink($0) }
        runner.start()
    }
}

/// Help ▸ iPhone Guide: one step open at a time.
struct PhoneGuideView: View {
    var phone: PhoneMirrorModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("iPhone Guide").font(.system(size: 15, weight: .semibold)).foregroundStyle(c.label)
                Text("What to do on your iPhone and with your Apple Account.").font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                ForEach(PhoneGuide.allCases, id: \.self) { step in
                    let isOpen = phone.guide == step
                    if step == .firstExtra {
                        Text("Beyond a first app").font(.system(size: 11, weight: .semibold)).foregroundStyle(c.secondaryLabel).padding(.top, 8)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button { phone.guide = step } label: { header(step, isOpen, c) }
                            .buttonStyle(.plain).shellTarget("guide \(step.rawValue)")
                        if isOpen { content(step, c) }
                    }
                }
                Button("Done") { phone.guide = nil }
                    .buttonStyle(.bordered).controlSize(.small).font(.system(size: 11)).shellTarget("guide done")
            }
            .padding(18)
            .frame(maxWidth: 360, alignment: .leading)
        }
    }

    private func header(_ step: PhoneGuide, _ isOpen: Bool, _ c: ShellColors) -> some View {
        HStack(spacing: 8) {
            Image(systemName: step.symbol).font(.system(size: 13)).foregroundStyle(isOpen ? c.accent : c.secondaryLabel).frame(width: 18)
            Text(verbatim: tr(step.title)).font(.system(size: 12, weight: isOpen ? .semibold : .regular)).foregroundStyle(c.label)
            Spacer(minLength: 8)
            if let setup = phone.setup.setup, step.isDone(setup) == true {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color.green)
            }
        }
        .contentShape(Rectangle())
    }

    private func content(_ step: PhoneGuide, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(step.steps.enumerated()), id: \.offset) { i, text in
                HStack(alignment: .top, spacing: 6) {
                    Text(verbatim: "\(i + 1).").font(.system(size: 11)).foregroundStyle(c.secondaryLabel).frame(width: 14, alignment: .trailing)
                    Text(verbatim: tr(text)).font(.system(size: 11)).foregroundStyle(c.label)
                }
            }
            HStack(spacing: 8) {
                ForEach(step.links, id: \.title) { link in
                    Button(tr(link.title)) { ShellApp.model.openLink(link.url) }.buttonStyle(.bordered).controlSize(.small).font(.system(size: 11))
                }
                // Also for a new sign-in after the password changed: xtool only sees that it has an old one.
                if step == .account, phone.setup.setup?.facts.hasXtool == true {
                    Button("Sign In…") { phone.setup.signIn.open() }
                        .buttonStyle(.bordered).controlSize(.small).font(.system(size: 11)).shellTarget("guide sign in")
                }
            }
            .padding(.leading, 20)
        }
        .padding(.leading, 6)
    }
}
#endif
