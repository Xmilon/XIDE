import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// The debug bar's branch item (P-127, L-166): the branch glyph and name,
/// a menu of the local branches with the current one checked, as the
/// AppKit IDE's (`reference-ui-5.md` §6.2); choosing one checks it out
/// (`SourceControlShellModel.perform(.checkout)`, local changes carried).
struct DebugBarBranchMenu: View {
    var model: WorkspaceShellModel
    var branch: String
    var color: Color

    var body: some View {
        let branches = DebugBarBranches.rows(model.sourceControl.snapshot)
        Menu {
            if branches.isEmpty {
                Button(tr(DebugBarBranches.noBranches)) {}.disabled(true)
            } else {
                ForEach(branches, id: \.name) { b in
                    Button((b.isCurrent ? "✓ " : "") + b.name) {
                        if !b.isCurrent { model.sourceControl.perform(.checkout(b.name, .carry)) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
                Text(verbatim: branch).font(ShellFonts.small).tracking(ShellFonts.smallTracking).lineLimit(1)
            }
            .foregroundStyle(color)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(tr(DebugBarBranches.toolTip))
        .shellTarget("debug bar branch")
    }
}

/// The paused debug bar's path as three pop-up menus, "<process> › Thread
/// <n> › <index> <function>" (P-129, `DebugBarPathMenus`), as the AppKit
/// IDE's `DebugBarPathView`: the thread menu shows another thread's stack,
/// the frame menu selects a frame.
struct DebugBarPathMenusView: View {
    var model: WorkspaceShellModel
    var menus: DebugBarPathMenus
    var color: Color

    var body: some View {
        let d = model.debug
        HStack(spacing: 0) {
            segment(menus.process, items: [.init(title: menus.process, id: 0, checked: true)], target: "bar path process") { _ in }
            chevron
            threadSegment(d)
            if !menus.frame.isEmpty {
                chevron
                segment(menus.frame, items: menus.frames, target: "bar path frame") { d.selectPathFrame($0) }
            }
        }
        .help(tr(DebugBarTable.pathHelp))   // §8
        .shellTarget("bar path")
    }

    var chevron: some View {
        Text(verbatim: DebugBarPathMenus.separator.trimmingCharacters(in: .whitespaces))
            .font(ShellFonts.small).foregroundStyle(color.opacity(0.6)).frame(width: 14)
    }

    /// The thread pop-up (§8): every thread, each a 22-pt row with a thread
    /// icon and a submenu chevron; a thread's submenu is its stack, and a
    /// frame chosen there shows that thread's stack with the frame selected.
    func threadSegment(_ d: ShellDebugModel) -> some View {
        Menu {
            ForEach(menus.threads, id: \.id) { thread in
                Menu {
                    if thread.children.isEmpty {
                        Button(tr(DebugBarTable.threadStackLoading)) {}.disabled(true)
                    }
                    ForEach(thread.children, id: \.id) { f in
                        Button { if !f.checked { d.selectPathThreadFrame(thread: thread.id, frame: f.id) } } label: {
                            Text(verbatim: (f.checked ? "✓ " : "") + f.title)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: DebugBarTable.threadMenuSymbol).font(.system(size: 11))
                        Text(verbatim: (thread.checked ? "✓ " : "") + thread.title)
                    }
                }
                .shellTarget("bar path thread \(thread.title)")
            }
        } label: {
            segmentLabel(menus.thread)
        }
        .menuStyle(.borderlessButton)
        .menuRowHeight(CGFloat(DebugBarTable.threadMenuRowHeight))   // §8: 22-pt thread rows
        .fixedSize()
        .shellTarget("bar path thread")
    }

    func segmentLabel(_ title: String) -> some View {
        Text(verbatim: trMixed(title)).font(ShellFonts.small).tracking(ShellFonts.smallTracking).lineLimit(1)
            .foregroundStyle(color)
    }

    func segment(_ title: String, items: [DebugBarPathMenus.Item], target: String,
                 choose: @escaping (Int) -> Void) -> some View {
        Menu {
            ForEach(items, id: \.id) { item in
                Button { if !item.checked { choose(item.id) } } label: {
                    Text(verbatim: (item.checked ? "✓ " : "") + item.title)
                }
            }
        } label: {
            Text(verbatim: title).font(ShellFonts.small).tracking(ShellFonts.smallTracking).lineLimit(1)
                .foregroundStyle(color)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .shellTarget(target)
    }
}

/// The debug bar's buttons after Step Out (P-129, L-165, §8;
/// `DebugBarExtrasTable`), as the AppKit IDE's: Backtrace in Editor
/// toggles; Debug View Hierarchy, Debug Memory Graph and Environment
/// Overrides say what they need (a run on the Ycode simulator, which the
/// Linux IDE's runs are not yet); Simulate Location's menu says the same.
struct DebugBarExtraButtons: View {
    var model: WorkspaceShellModel
    /// The note a button shows (its action), nil when none is open.
    @State private var note: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let d = model.debug
        ForEach(DebugBarExtrasTable.buttons, id: \.action) { b in
            let on = DebugBarExtrasTable.isEnabled(b.action, debugging: d.isDebugging, paused: d.isPaused)
            switch b.action {
            case "simulateLocation:":
                Menu {
                    Button(tr("✓ " + DebugBarExtrasTable.dontSimulateLocation)) {}.disabled(true)
                    Divider()
                    Button(tr(DebugBarExtrasTable.locationNeedsSimulator)) {}.disabled(true)
                } label: { BarIcon(b.symbol, isEnabled: on) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!on)
                .help(tr(b.title))
                .accessibilityLabel(tr(b.name))
                .shellTarget("bar \(b.title)")
            case "showEnvironmentOverrides:", "debugViewHierarchy:", "debugMemoryGraph:":
                Button { note = b.action } label: { BarIcon(b.symbol, isEnabled: on) }
                    .buttonStyle(.plain)
                    .disabled(!on)
                    .help(tr(b.title))
                    .accessibilityLabel(tr(b.name))
                    .popover(isPresented: Binding(get: { note == b.action || d.barNote == b.action }, set: { if !$0 { note = nil; d.barNote = nil } }), arrowEdge: .top) {   // barNote: Capture View Hierarchy (ShellMenuWiring.swift)
                        Text(verbatim: tr(Self.noteText(b.action)))
                            .font(ShellFonts.small).foregroundStyle(c.label)
                            .frame(width: 260, alignment: .leading).padding(12)
                            .shellTarget("bar note")
                    }
                    .shellTarget("bar \(b.title)")
            default:
                let tint: Color? = b.action == "toggleBacktraceInEditor:" && d.backtraceInEditor ? c.accent : nil
                Button { if b.action == "toggleBacktraceInEditor:" { d.backtraceInEditor.toggle() } } label: {
                    BarIcon(b.symbol, color: on ? tint : nil, isEnabled: on)
                }
                .buttonStyle(.plain)
                .disabled(!on)
                .help(tr(b.title))
                .accessibilityLabel(tr(b.name))
                .shellTarget("bar \(b.title)")
            }
        }
    }

    /// The Linux IDE's runs are not on the Ycode simulator (yet).
    static func noteText(_ action: String) -> String {
        DebugBarExtrasTable.captureNote(action, simulatorRun: false) ?? DebugBarExtrasTable.overridesNeedSimulator
    }
}
