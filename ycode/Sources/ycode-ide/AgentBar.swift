// XIDE: agent mode's switches (the terminal bar's Agent button) and the bar
// over the iPhone: who controls it, Stop, and what the agent did.
#if !os(macOS)
import SwiftUI
import YcodeIDEShell
import YcodeMCP

/// The terminal bar's Agent button and its popover.
struct AgentButton: View {
    var model: WorkspaceShellModel
    @State private var shown = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme), agent = model.agent
        Button { shown.toggle() } label: {
            HStack(spacing: 4) {
                Circle().fill(agent.isOn ? Color.orange : c.secondaryLabel.opacity(0.5)).frame(width: 7, height: 7)
                Text(verbatim: tr("Agent")).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1).fixedSize()
            }
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Agent Mode")
        .accessibilityLabel("Agent Mode")
        .shellTarget("agent")
        .popover(isPresented: $shown, arrowEdge: .top) { AgentSettings(model: model, shown: $shown) }
        .onAppear {
            agent.connect = { [weak model] agent in
                guard let model else { throw CancellationError() }
                return try AgentModeServer(model: model, agent: agent)
            }
            agent.onQuestion = { [weak model] in
                guard let model, !model.phone.isShown else { return }
                model.isDebugAreaShown = true
                model.showTerminal(true)   // its bar has the question
            }
            model.phone.onUserTouch = { [weak agent] _ in agent?.userTouchedPhone() }
        }
    }
}

struct AgentSettings: View {
    var model: WorkspaceShellModel
    @Binding var shown: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme), agent = model.agent
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Agent mode for this project", isOn: Binding(get: { agent.isOn }, set: { $0 ? agent.turnOn() : agent.turnOff() })).shellTarget("agent on")
            Toggle("Let the agent change files", isOn: Binding(get: { agent.allowsWrites }, set: { agent.setAllowsWrites($0) })).shellTarget("agent writes")
            Toggle("Whole iPhone, not only the app being built", isOn: Binding(get: { agent.wholePhone }, set: { agent.setWholePhone($0) })).shellTarget("agent whole phone")
            if case .failed(let why) = agent.phase { Text(verbatim: why).foregroundStyle(Color.red) }
            Text(verbatim: tr("With the whole iPhone, private apps and apps that are not Apple's ask you first. iOS updates are always blocked."))
                .foregroundStyle(c.secondaryLabel).frame(width: 330, alignment: .leading)
            Text(verbatim: tr("Pictures of the iPhone's screen go to the agent's AI company. An agent in a terminal can run any command on this PC, so these limits stop mistakes, not a malicious agent. Text on the iPhone's screen could try to trick it."))
                .foregroundStyle(c.secondaryLabel).frame(width: 330, alignment: .leading)
            HStack(spacing: 6) {
                start("Start Claude Code", .claude)
                start("Start Codex", .codex)
                start("Start opencode", .opencode)
            }
            start("Connect another command", .other)
        }
        .font(ShellFonts.small)
        .foregroundStyle(c.label)
        .padding(12)
    }

    private func start(_ title: String, _ which: AgentCommands.Agent) -> some View {
        Button(tr(title)) {
            guard let line = model.agent.command(for: which) else { return }
            shown = false
            model.terminal.session(in: model.assistantFolder).run(line)
        }
        .font(ShellFonts.small).buttonStyle(.bordered).controlSize(.small)
        .disabled(!model.agent.isOn)
        .shellTarget("agent start \(which.rawValue)")
    }
}

/// Above the iPhone's picture; takes no room while agent mode is off.
struct AgentBar: View {
    var model: WorkspaceShellModel
    @State private var showsList = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let agent = model.agent
        if agent.phase != .off {
            let c = ShellColors(scheme)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(agent.phase == .on ? Color.orange : c.secondaryLabel).frame(width: 8, height: 8)
                    Text(verbatim: tr(title(agent.phase))).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1).shellTarget("agent status")
                    Spacer(minLength: 4)
                    if agent.phase == .paused { AgentBarButton(agent: agent, does: .resume) }
                    if agent.isOn { AgentBarButton(agent: agent, does: .stop) }
                    Button(showsList ? "Hide Actions" : "Show Actions") { showsList.toggle() }.font(ShellFonts.small).buttonStyle(.bordered).controlSize(.small).shellTarget("agent actions")
                }
                if let q = agent.question {
                    Text(verbatim: tr("The agent wants to use %@. Allow it until agent mode ends?").replacingOccurrences(of: "%@", with: q.app)).font(ShellFonts.small).foregroundStyle(c.label)
                    HStack(spacing: 6) {
                        AgentBarButton(agent: agent, does: .refuse)
                        AgentBarButton(agent: agent, does: .allow)
                    }
                }
                if showsList {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(agent.actions.reversed()) { AgentActionRow(action: $0) }
                        }
                    }
                    .frame(height: 116)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.12))
            .shellTarget("agent bar")
        }
    }

    private func title(_ p: AgentModeModel.Phase) -> String {
        switch p {
        case .off: ""
        case .on: "Agent is controlling iPhone"
        case .paused: "Agent is paused"
        case .stopped: "Agent stopped"
        case .failed: "Agent mode did not start"
        }
    }
}

/// No stored closures here and in the rows: the toolkit takes a view with one as always changed.
struct AgentBarButton: View {
    enum Work: String { case resume = "Continue", stop = "Stop", refuse = "Don't Allow", allow = "Allow" }
    var agent: AgentModeModel
    var does: Work

    var body: some View {
        Button(tr(does.rawValue)) {
            switch does {
            case .resume: agent.resume()
            case .stop: agent.stop()
            case .refuse: agent.answer(false)
            case .allow: agent.answer(true)
            }
        }
        .font(ShellFonts.small).buttonStyle(.bordered).controlSize(.small).shellTarget("agent \(does.rawValue.lowercased())")
    }
}

struct AgentActionRow: View {
    var action: AgentModeModel.Action
    @Environment(\.colorScheme) private var scheme

    private var outcome: String {
        switch action.outcome {
        case .running: "Running"
        case .done: "Done"
        case .failed: "Failed"
        case .refused: "Refused"
        case .stopped: "Stopped"
        }
    }

    var body: some View {
        let c = ShellColors(scheme)
        HStack(alignment: .top, spacing: 8) {
            if let p = action.picture { FileImage(url: p).frame(width: 24, height: 52) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tr(action.text)).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(2)
                Text(verbatim: tr(outcome)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
            }
            Spacer(minLength: 0)
        }
    }
}
#endif
