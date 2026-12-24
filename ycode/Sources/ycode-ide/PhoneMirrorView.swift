// XIDE: the live iPhone beside the editor (PhoneMirrorModel).
#if os(Linux)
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
                switch phone.state {
                case .needsSetup: PhoneSetupView(runner: phone.setup, model: model)
                case .failed(let why): message(why, c)
                default: PhoneScreenView(phone: phone)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Hairline(color: c.separator)
            HStack(spacing: 6) {
                button("Home", "house", c) { phone.press("home") }.disabled(phone.state != .live)
                button("Lock", "lock.doc", c) { phone.press("lock") }.disabled(phone.state != .live)
                Spacer(minLength: 8)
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
            Button("Try Again") { phone.connect() }.buttonStyle(.bordered).controlSize(.small).shellTarget("phone try again")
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
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme), setup = runner.setup ?? PhoneSetup(facts: .init()), current = setup.current
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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
                            }
                        }
                    }
                    .shellTarget("phone step \(step.rawValue)")
                }
                if let p = runner.progress { ProgressView(value: p).shellTarget("phone setup progress") }
                if !runner.note.isEmpty {
                    Text(verbatim: runner.note.split(separator: "\n").map { tr(String($0)) }.joined(separator: "\n"))
                        .font(.system(size: 11)).foregroundStyle(runner.hasFailed ? Color.red : c.label).shellTarget("phone setup note")
                }
                Button(runner.isRunning ? "Stop" : (runner.hasFailed ? "Try Again" : "Set Up")) {
                    if runner.isRunning { runner.stop() } else { start() }
                }
                .buttonStyle(.bordered).controlSize(.small).shellTarget("phone set up")
            }
            .padding(18)
            .frame(maxWidth: 360, alignment: .leading)
        }
    }

    private func start() {
        runner.openLink = { ShellApp.model.openLink($0) }
        runner.typeInTerminal = { [weak model] line in
            guard let model else { return }
            model.isDebugAreaShown = true
            model.showTerminal(true)
            model.terminal.session(in: model.assistantFolder).run(line)
        }
        runner.start()
    }
}
#endif
