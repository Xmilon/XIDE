import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// The project editor on Linux (P-107, L-150): the macOS
/// `ProjectEditorController`'s layout. At the left the PROJECT / TARGETS
/// list (133 points, glyphs, a + / − / Filter bar; it slides out and in,
/// P-103; a target row's context menu); at the top the collapse button and
/// the tab bar (small centred buttons, the selected one a blue capsule,
/// P-102); the configuration pop-up where it applies; then the tab. The
/// New Target sheet and the Add Package sheet are presented from here; the
/// capability library is a panel inside the workspace window
/// (`CapabilityLibraryLayer.swift`).
struct ProjectEditorView: View {
    var model: WorkspaceShellModel
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let _ = editor.revision
        HStack(spacing: 0) {
            ProjectEditorSidebar(editor: editor)
                .frame(width: editor.isSidebarCollapsed ? 0 : CGFloat(PEM.sidebarWidth))
                .clipped()
            if !editor.isSidebarCollapsed { Hairline(color: c.separator, vertical: true) }
            VStack(spacing: 0) {
                ProjectEditorTabBar(editor: editor)
                if editor.showsConfigurationPopUp {
                    HStack {
                        Spacer()
                        PEPopUp(title: editor.configuration, choices: editor.configurationNames, target: "pe configuration") {
                            editor.chooseConfiguration($0)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                }
                if let p = editor.problem { ProblemBanner(message: p) { editor.problem = nil } }
                ProjectEditorTabContent(model: model, editor: editor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(c.content)
        .sheet(isPresented: Binding(get: { editor.newTarget != nil }, set: { if !$0 { editor.cancelNewTarget() } })) {
            if let s = editor.newTarget { ProjectEditorNewTargetSheet(sheet: s, editor: editor) }
        }
        .sheet(isPresented: Binding(get: { editor.addPackage != nil }, set: { if !$0 { editor.cancelAddPackage() } })) {
            if let s = editor.addPackage { ProjectEditorAddPackageSheet(sheet: s, editor: editor) }
        }
        .alert(tr(ProjectEditorShellModel.deleteTargetMessage(editor.pendingTargetDeletion ?? "").0),
               isPresented: Binding(get: { editor.pendingTargetDeletion != nil }, set: { if !$0 { editor.answerDeleteTarget(false) } })) {
            Button("Delete", role: .destructive) { editor.answerDeleteTarget(true) }
            Button("Cancel", role: .cancel) { editor.answerDeleteTarget(false) }
        } message: {
            Text(verbatim: tr(ProjectEditorShellModel.deleteTargetMessage(editor.pendingTargetDeletion ?? "").1))
        }
        .shellTarget("project editor")
    }
}

/// The PROJECT / TARGETS list and its + / − / Filter bar.
struct ProjectEditorSidebar: View {
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(editor.sidebarRows.enumerated()), id: \.offset) { pair in
                        row(pair.element, c)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 6)
            }
            Hairline(color: c.separator)
            HStack(spacing: 0) {
                PEIconButton(symbol: "plus", help: "Add target", target: "pe target add") { editor.showNewTargetSheet() }
                    .frame(width: CGFloat(PEM.sidebarBarButtonWidth))
                PEIconButton(symbol: "minus", help: "Delete the selected targets", enabled: editor.canRemoveTarget, target: "pe target remove") {
                    editor.requestDeleteTarget()
                }
                .frame(width: CGFloat(PEM.sidebarBarButtonWidth))
                Spacer(minLength: 0)
                PEFilterField(text: editor.sidebarFilter, width: CGFloat(PEM.sidebarFilterWidth), target: "pe target filter") { editor.setSidebarFilter($0) }
            }
            .padding(.horizontal, 4)
            .frame(height: CGFloat(PEM.sidebarBarHeight))
        }
        .frame(width: CGFloat(PEM.sidebarWidth))
        .background(c.sidebar)
        .shellTarget("pe sidebar")
    }

    @ViewBuilder
    func row(_ r: ProjectEditorShellModel.SidebarRow, _ c: ShellColors) -> some View {
        if r.isHeader {
            Text(verbatim: tr(r.title)).font(.system(size: 10, weight: .bold)).foregroundStyle(c.secondaryLabel)
                .padding(.leading, 4)
                .frame(height: CGFloat(PEM.sidebarHeaderHeight), alignment: .bottom)
        } else if let t = r.target {
            rowBody(r, c)
                .contextMenu {
                    ForEach(Array(editor.targetMenu(t).enumerated()), id: \.offset) { pair in
                        let item = pair.element
                        if item.action == .separator {
                            Divider()
                        } else {
                            Button { editor.performTargetMenu(item.action, target: t) } label: {
                                Text(verbatim: (item.checked ? "✓ " : "") + trMixed(item.title))
                            }
                            .disabled(!item.enabled)
                        }
                    }
                }
                .shellTarget("pe target \(t)")
        } else {
            // The project's row has no context menu.
            rowBody(r, c).shellTarget("pe project \(r.title)")
        }
    }

    func rowBody(_ r: ProjectEditorShellModel.SidebarRow, _ c: ShellColors) -> some View {
        let on = editor.isSelected(r)
        return HStack(spacing: 5) {
            if r.symbol == PEM.projectSymbol {
                YcodeSmallMark(size: 14).frame(width: 16)
            } else if let s = r.symbol {
                Image(systemName: s).font(.system(size: 12)).foregroundStyle(on ? Color.white : c.accent).frame(width: 16)
            }
            Text(verbatim: r.title).font(.system(size: 12)).foregroundStyle(on ? Color.white : c.label).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: CGFloat(PEM.sidebarRowHeight))
        .background { if on { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.accent) } }
        .contentShape(Rectangle())
        .onTapGesture { editor.select(target: r.target) }
        .accessibilityLabel(r.title)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// The collapse button at the left and the tab bar, centred over the
/// content: small buttons with 11-point labels, the selected one a blue
/// capsule, no pressed state (P-102).
struct ProjectEditorTabBar: View {
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        ZStack {
            HStack(spacing: CGFloat(PEM.tabSpacing)) {
                ForEach(editor.availableTabs, id: \.self) { t in
                    let on = editor.tab == t
                    Text(verbatim: tr(t.rawValue)).font(.system(size: CGFloat(PEM.tabLabelSize), weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.white : c.label)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, CGFloat(PEM.tabHorizontalPadding))
                        .frame(minWidth: PEM.tabWidth(t.rawValue).map { CGFloat($0) })
                        .frame(height: CGFloat(PEM.tabHeight))
                        .background { if on { Capsule(style: .continuous).fill(c.accent) } }
                        .contentShape(Rectangle())
                        .onTapGesture { editor.select(tab: t) }
                        .accessibilityLabel(tr(t.rawValue))
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                        .shellTarget("pe tab \(t.rawValue)")
                }
            }
            HStack {
                Button {
                    let hide = !editor.isSidebarCollapsed
                    // Hiding eases in and out; showing is linear (§4).
                    let curve: Animation = hide || !PEM.sidebarShowIsLinear ? .easeInOut(duration: PEM.sidebarHideDuration) : .linear(duration: PEM.sidebarShowDuration)
                    withAnimation(curve.delay(PEM.sidebarSlideDelay)) {
                        editor.toggleSidebar()
                    }
                } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 13)).foregroundStyle(c.toolbarIcon)
                        .frame(width: 24, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr(editor.isSidebarCollapsed ? "Show the project and targets list" : "Hide the project and targets list"))
                .shellTarget("pe sidebar toggle")
                Spacer()
            }
            .padding(.leading, 6)
        }
        .frame(height: CGFloat(PEM.tabBarHeight))
        .shellTarget("pe tab bar")
    }
}

/// The shown tab.
struct ProjectEditorTabContent: View {
    var model: WorkspaceShellModel
    var editor: ProjectEditorShellModel

    var body: some View {
        switch (editor.selectedTarget, editor.tab) {
        case (nil, .info): ProjectEditorProjectInfo(editor: editor)
        case (nil, .packageDependencies): ProjectEditorPackages(editor: editor)
        case (_, .buildSettings): ProjectEditorBuildSettings(editor: editor)
        case (.some, .general): ProjectEditorGeneral(editor: editor)
        case (.some, .signing): ProjectEditorSigning(editor: editor)
        case (.some, .resourceTags): ProjectEditorResourceTags(editor: editor)
        case (.some, .info): ProjectEditorInfo(editor: editor)
        case (.some, .buildPhases): ProjectEditorBuildPhases(editor: editor)
        case (.some, .buildRules): ProjectEditorBuildRules(editor: editor)
        default: Color.clear
        }
    }
}
