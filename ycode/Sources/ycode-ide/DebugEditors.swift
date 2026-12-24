import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
#if !os(Linux)
import AppKit
#endif

// The debugger's editing views (`specs/ide/debug.md` §The Linux IDE): the
// breakpoint editor popover, the breakpoints' context menus and the
// Breakpoint navigator's "+" menu, the disassembly and the memory browser
// over the editor. Their state is `ShellDebugModel`'s
// (ShellDebugModel+Editing.swift).

// MARK: - The breakpoint editor popover

private typealias L = BreakpointEditorLayout

/// The popover over the whole window (P-126, `workflows-observed.md` §8,
/// `popovers.md` §11.1): 476 × 220, below the line, centred on the
/// gutter's breakpoint marker with its arrow up (or below the navigator
/// row it was opened from). It fades in
/// (`BreakpointEditorLayout.openFadeSeconds`) and closes in one frame; a
/// click outside it or Escape closes it; changes apply as they are made.
struct BreakpointEditorLayer: View {
    var model: WorkspaceShellModel
    static var width: CGFloat { CGFloat(BreakpointEditorLayout.popoverWidth) }

    var body: some View {
        let d = model.debug
        GeometryReader { geo in
            if let e = d.breakpointEditor, let anchor = e.anchor {
                let origin = geo.frame(in: .global).origin
                let a = Self.arrowAnchor(anchor.offsetBy(dx: -origin.x, dy: -origin.y), fromRow: e.rowID != nil)
                let place = PopoverPlacement.place(anchor: a, bodySize: CGSize(width: Self.width, height: estimatedHeight(d)),
                                                   edge: BreakpointEditorLayout.edge,
                                                   bounds: CGRect(x: 8, y: 0, width: max(Self.width, geo.size.width - 16), height: geo.size.height))
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { d.closeBreakpointEditor() }
                        .shellTarget("breakpoint editor outside")
                    BreakpointEditorCard(model: model, arrowTipX: CGFloat(place.arrowTipX))
                        .id(Self.identity(e))
                        .offset(x: place.body.minX, y: place.body.minY - CGFloat(PopoverMetrics.arrowHeight))
                }
            }
        }
        .allowsHitTesting(model.debug.breakpointEditor?.anchor != nil)
    }

    /// The gutter's anchor is the marker's centre already; a navigator
    /// row's is the whole row, so the arrow goes under its title.
    static func arrowAnchor(_ a: CGRect, fromRow: Bool) -> CGRect {
        fromRow ? CGRect(x: a.minX + 60, y: a.minY, width: 2, height: a.height) : a
    }

    static func identity(_ e: BreakpointEditorState) -> String {
        switch e.target {
        case .line(let f, let l): "line:\(f):\(l)"
        case .symbolic(let i): "symbolic:\(i)"
        case .exception(let f): "exception:\(f)"
        }
    }

    func estimatedHeight(_ d: ShellDebugModel) -> CGFloat {
        switch d.breakpointEditor?.target {
        case .line?: CGFloat(BreakpointEditorLayout.popoverHeight) + CGFloat(d.editorActions.count) * 62
        default: 120
        }
    }
}

/// The popover's raised surface (as Quick Help's).
enum PopoverChrome {
    static func fill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(.sRGB, red: 0.19, green: 0.19, blue: 0.2) : Color.white
    }
    static func edge(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14) }
}

/// The editor's rows (P-126, `BreakpointEditorLayout`): for a line
/// breakpoint the header checkbox "Enable Breakpoint in File:12", Name,
/// Condition, Ignore with its stepper, Action ("Add Action"; each action
/// with its kind, "+", "−" and its text) and Options; focus opens in
/// Condition and Tab goes Condition → Ignore (its text selected) → Action →
/// Name; Escape closes it; fields #525252 in dark (§8). For a symbolic one
/// Symbol and Condition; for an exception one the kind and Break (On Throw
/// / On Catch).
struct BreakpointEditorCard: View {
    var model: WorkspaceShellModel
    var arrowTipX: CGFloat
    @FocusState private var symbolFocused: Bool
    @FocusState private var focus: BreakpointEditorLayout.Field?
    @State private var shown = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let d = model.debug
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            switch d.breakpointEditor?.target {
            case .line?:
                Toggle(isOn: Binding(get: { d.editorEnabled }, set: { d.editorEnabled = $0 })) {
                    Text(verbatim: tr(d.editorHeaderTitle)).font(ShellFonts.rowBold).foregroundStyle(c.label)
                }
                .toggleStyle(.checkbox)
                .shellTarget("breakpoint editor title")
                lineRows(d, c)
            case .symbolic?:
                title(d, c)
                symbolicRows(d, c)
            case .exception(let f)?:
                title(d, c)
                exceptionRows(d, c, filter: f)
            case nil: EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: BreakpointEditorLayer.width, alignment: .leading)
        .frame(minHeight: CGFloat(BreakpointEditorLayout.popoverHeight), alignment: .top)
        .padding(.top, CGFloat(PopoverMetrics.arrowHeight))
        .background {
            AnchoredPopoverBackground(edge: BreakpointEditorLayout.edge, arrowTipX: arrowTipX, fill: PopoverMaterial.chooserBody(dark: dark), dark: dark)
        }
        .opacity(shown ? 1 : 0)
        .onTapGesture {}
        .onKeyPress(.escape) {
            guard BreakpointEditorLayout.closesOnEscape else { return .ignored }
            d.closeBreakpointEditor()
            return .handled
        }
        .onKeyPress(keys: [.tab]) { press in
            guard case .line? = d.breakpointEditor?.target else { return .ignored }
            focus = BreakpointEditorLayout.next(after: focus ?? BreakpointEditorLayout.initialFocus, reverse: press.modifiers.contains(.shift))
            return .handled
        }
        .onAppear {
            withAnimation(.easeOut(duration: BreakpointEditorLayout.openFadeSeconds)) { shown = true }
            if d.breakpointEditor?.focusesSymbol == true { symbolFocused = true }
            if case .line? = d.breakpointEditor?.target { focus = BreakpointEditorLayout.initialFocus }
        }
        .shellTarget("breakpoint editor")
    }

    func title(_ d: ShellDebugModel, _ c: ShellColors) -> some View {
        Text(verbatim: tr(d.breakpointEditorTitle)).font(ShellFonts.rowBold).foregroundStyle(c.label)
            .shellTarget("breakpoint editor title")
    }

    static let labelWidth: CGFloat = 76
    /// Controls start `labelToControl` right of the labels' column (§8).
    static var gap: CGFloat { CGFloat(BreakpointEditorLayout.labelToControl) }

    func label(_ s: String, _ c: ShellColors) -> some View {
        Text(verbatim: tr(s)).font(ShellFonts.row).foregroundStyle(c.label)
            .frame(width: Self.labelWidth, alignment: .trailing)
    }

    /// The fields' fill: #525252 in dark (§8); `fieldFillLight` in light (not observed).
    var fieldFill: Color {
        let f = BreakpointEditorLayout.fieldFill(dark: scheme == .dark)
        return Color(.sRGB, red: Double(f.red) / 255, green: Double(f.green) / 255, blue: Double(f.blue) / 255)
    }

    /// The Condition field: the completion list's keys first (B7-F14).
    func conditionField(_ d: ShellDebugModel) -> some View {
        TextField("", text: Binding(get: { d.editorCondition }, set: { d.editorCondition = $0 }))
            .textFieldStyle(.plain)
            .font(ShellFonts.editor(12))
            .padding(.horizontal, 4)
            .frame(minHeight: CGFloat(BreakpointEditorLayout.nameFieldSize.height))
            .background { RoundedRectangle(cornerRadius: 4, style: .continuous).fill(fieldFill) }
            .onKeyPress(.downArrow) { guard d.conditionCompletion.isShown else { return .ignored }; d.moveConditionCompletion(1); return .handled }
            .onKeyPress(.upArrow) { guard d.conditionCompletion.isShown else { return .ignored }; d.moveConditionCompletion(-1); return .handled }
            .onKeyPress(.tab) {
                guard d.acceptConditionCompletion() else { return .ignored }
                focus = .condition   // the field keeps the keyboard
                return .handled
            }
            // Return with the list shown accepts before the field submits
            // (a submit ends the field's editing).
            .onKeyPress(.return) { d.acceptConditionCompletion() ? .handled : .ignored }
            .onSubmit { model.debug.closeBreakpointEditor() }
            .onKeyPress(.escape) {
                if !d.closeConditionCompletion() { model.debug.closeBreakpointEditor() }
                return .handled
            }
            .shellTarget("breakpoint condition")
    }

    func field(_ placeholder: String, _ get: @escaping () -> String, _ set: @escaping (String) -> Void, target: String) -> some View {
        TextField(tr(placeholder), text: Binding(get: get, set: set))
            .textFieldStyle(.plain)
            .font(ShellFonts.editor(12))
            .padding(.horizontal, 4)
            .frame(minHeight: CGFloat(BreakpointEditorLayout.nameFieldSize.height))
            .background { RoundedRectangle(cornerRadius: 4, style: .continuous).fill(fieldFill) }
            .onSubmit { model.debug.closeBreakpointEditor() }
            .onKeyPress(.escape) { model.debug.closeBreakpointEditor(); return .handled }
            .shellTarget(target)
    }

    @ViewBuilder
    func lineRows(_ d: ShellDebugModel, _ c: ShellColors) -> some View {
        let labels = L.rowLabels
        HStack(alignment: .top, spacing: Self.gap) {
            label(labels[0], c).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                field("", { d.editorName }, { d.editorName = $0 }, target: "breakpoint name")
                    .focused($focus, equals: .name)
                    .frame(width: L.nameFieldSize.width)
                // §8: the small-print hint.
                Text(verbatim: tr(L.nameHint)).font(ShellFonts.mini).foregroundStyle(c.secondaryLabel)
                    .shellTarget("breakpoint name hint")
            }
        }
        HStack(spacing: Self.gap) {
            label(labels[1], c)
            conditionField(d)
                .focused($focus, equals: .condition)
                .frame(width: L.nameFieldSize.width)
        }
        // B7-F14: the completions under the field, in the layout (an overlay
        // would be drawn under the rows that follow).
        if d.conditionCompletion.isShown {
            ConditionCompletionList(d: d, colors: c)
                .frame(width: L.nameFieldSize.width)
                .padding(.leading, Self.labelWidth + Self.gap)
                .padding(.top, -8)
        }
        HStack(spacing: Self.gap) {
            label(labels[2], c)
            field("", { d.editorIgnoreCount }, { d.editorIgnoreCount = $0 }, target: "breakpoint ignore")
                .focused($focus, equals: .ignore)
                .frame(width: L.ignoreFieldSize.width, height: L.ignoreFieldSize.height)
            Stepper(label: { EmptyView() }, onIncrement: { d.stepIgnoreCount(by: 1) }, onDecrement: { d.stepIgnoreCount(by: -1) })
                .labelsHidden()
                .shellTarget("breakpoint ignore stepper")
            Text(verbatim: tr(L.ignoreSuffix)).font(ShellFonts.row).foregroundStyle(c.label)
            Spacer(minLength: 0)
        }
        HStack(alignment: .top, spacing: Self.gap) {
            label(labels[3], c).padding(.top, 3)
            VStack(alignment: .leading, spacing: 8) {
                if d.editorActions.isEmpty {
                    Button { d.addBreakpointAction() } label: {
                        Text(verbatim: tr(L.addActionTitle)).font(ShellFonts.row).foregroundStyle(scheme == .dark ? Color.white : c.label)
                            .frame(width: L.addActionSize.width, height: L.addActionSize.height)
                            .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(addActionFill(c)) }
                    }
                    .buttonStyle(.plain)
                    .focusable()
                    .focused($focus, equals: .action)
                    .shellTarget("breakpoint add action")
                }
                ForEach(Array(d.editorActions.enumerated()), id: \.offset) { pair in
                    actionRow(pair.offset, pair.element, d, c)
                }
            }
        }
        HStack(spacing: Self.gap) {
            label(labels[4], c)
            Toggle(tr(L.autoContinueTitle),
                   isOn: Binding(get: { d.editorAutoContinue }, set: { d.editorAutoContinue = $0 }))
                .toggleStyle(.checkbox)
                .font(ShellFonts.row)
                .shellTarget("breakpoint auto continue")
        }
    }

    /// "Add Action"'s fill: #58595A in dark (§8); the pop-up fill in light.
    func addActionFill(_ c: ShellColors) -> Color {
        let f = BreakpointEditorLayout.addActionFill
        return scheme == .dark ? Color(.sRGB, red: Double(f.red) / 255, green: Double(f.green) / 255, blue: Double(f.blue) / 255) : c.popUpFill
    }

    @ViewBuilder
    func actionRow(_ i: Int, _ a: BreakpointStore.BreakpointAction, _ d: ShellDebugModel, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                PopUpMenu(title: BreakpointActionKind(a).rawValue, colors: c) {
                    ForEach(BreakpointActionKind.available, id: \.rawValue) { k in
                        Button(tr(k.rawValue)) { d.setBreakpointActionKind(k, at: i) }
                    }
                }
                .focusable(i == 0)
                .focused($focus, equals: i == 0 ? .action : nil)
                .shellTarget("breakpoint action kind \(i)")
                Spacer(minLength: 4)
                Button { d.addBreakpointAction(after: i) } label: { BarIcon("plus.circle", size: 13) }
                    .buttonStyle(.plain).help("Add an action after this one").shellTarget("breakpoint action add \(i)")
                Button { d.removeBreakpointAction(at: i) } label: { BarIcon("minus.circle", size: 13) }
                    .buttonStyle(.plain).help("Remove this action").shellTarget("breakpoint action remove \(i)")
            }
            switch a {
            case .log(let m):
                field("Message", { m }, { d.setBreakpointActionText($0, at: i) }, target: "breakpoint action text \(i)")
                Text(verbatim: tr("@exp@ = expression    %B = breakpoint name    %H = hit count"))
                    .font(ShellFonts.mini).foregroundStyle(c.secondaryLabel)
            case .debuggerCommand(let command):
                field("Debugger command", { command }, { d.setBreakpointActionText($0, at: i) }, target: "breakpoint action text \(i)")
            case .sound(let name):
                PopUpMenu(title: name.isEmpty ? "None" : name, colors: c) {
                    ForEach(BreakpointSound.names, id: \.self) { n in
                        Button(n) { d.setBreakpointActionText(n, at: i); BreakpointSound.play(n) }
                    }
                }
                .shellTarget("breakpoint action sound \(i)")
            }
        }
    }

    @ViewBuilder
    func symbolicRows(_ d: ShellDebugModel, _ c: ShellColors) -> some View {
        HStack(spacing: 8) {
            label("Symbol", c)
            TextField("Function or method name", text: Binding(get: { d.editorSymbol }, set: { d.editorSymbol = $0 }))
                .textFieldStyle(.roundedBorder)
                .font(ShellFonts.editor(12))
                .focused($symbolFocused)
                .onSubmit { d.closeBreakpointEditor() }
                .onKeyPress(.escape) { d.closeBreakpointEditor(); return .handled }
                .shellTarget("breakpoint symbol")
        }
        HStack(spacing: 8) {
            label("Condition", c)
            field("", { d.editorCondition }, { d.editorCondition = $0 }, target: "breakpoint condition")
        }
    }

    @ViewBuilder
    func exceptionRows(_ d: ShellDebugModel, _ c: ShellColors, filter: String) -> some View {
        HStack(spacing: 8) {
            label("Exception", c)
            Text(verbatim: filter.hasPrefix("swift_") ? "Swift" : filter.hasPrefix("objc_") ? "Objective-C" : "C++")
                .font(ShellFonts.row).foregroundStyle(c.label)
        }
        HStack(spacing: 8) {
            label("Break", c)
            PopUpMenu(title: d.editorBreaksOnCatch ? "On Catch" : "On Throw", colors: c) {
                Button("On Throw") { d.editorBreaksOnCatch = false }
                Button("On Catch") { d.editorBreaksOnCatch = true }
            }
            .shellTarget("breakpoint break")
        }
    }
}

/// A pop-up button: its title and the up-down chevron in a rounded box.
struct PopUpMenu<Items: View>: View {
    var title: String
    var colors: ShellColors
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu { items() } label: {
            HStack(spacing: 6) {
                Text(verbatim: tr(title)).font(ShellFonts.row).foregroundStyle(colors.label).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(colors.label)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(colors.fieldFill)
                    .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(colors.fieldStroke, lineWidth: 1) }
            }
            .fixedSize()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

// MARK: - Context menus and the "+" menu

/// The breakpoint context menus (P-125, `workflows-observed.md` §8): the
/// Breakpoint navigator row's (Move Breakpoint To › with "User" and the
/// project, each with its glyph) and the gutter marker's own shorter one,
/// from the shared `BreakpointMenu` tables.
struct BreakpointContextMenuItems: View {
    var model: WorkspaceShellModel
    var refs: [BreakpointRef]
    /// Edit Breakpoint…'s popover: at the gutter's marker, or at the row.
    var anchor: CGRect?
    var rowID: String?
    /// The gutter marker's menu rather than the row's.
    var gutter = false

    var body: some View {
        let d = model.debug
        let entries = gutter ? d.gutterBreakpointMenu(for: refs) : d.breakpointMenu(for: refs)
        ForEach(Array(entries.enumerated()), id: \.offset) { pair in
            let e = pair.element
            if e.separatorBefore { Divider() }
            if e.command == .moveTo {
                Menu(tr(e.title)) {
                    ForEach(Array(e.submenu.enumerated()), id: \.offset) { t in
                        Button {} label: { BreakpointMoveTargetLabel(target: t.element) }
                            .disabled(!t.element.isEnabled)
                    }
                }
                .disabled(!e.isEnabled)
            } else {
                Button(tr(e.title)) { d.performBreakpointMenu(e.command, refs: refs, anchor: anchor, rowID: rowID) }
                    .disabled(!e.isEnabled)
            }
        }
    }
}

/// A Move Breakpoint To › place: "User" with a user glyph, the project
/// with its glyph (§8).
struct BreakpointMoveTargetLabel: View {
    var target: BreakpointMoveTarget

    var body: some View {
        HStack(spacing: 6) {
            if target.glyph == .user {
                Image(systemName: "person.fill").font(.system(size: 11)).frame(width: 14, height: 14)
            } else {
                YcodeSmallMark(size: 14)
            }
            Text(verbatim: (target.isChecked ? "✓ " : "") + trMixed(target.title))
        }
    }
}

/// A breakpoint's context menu in the gutter (§8: its own list).
struct BreakpointMenuItems: View {
    var model: WorkspaceShellModel
    var breakpoint: BreakpointStore.Breakpoint
    let controller: SourceEditorController

    var body: some View {
        let b = breakpoint
        BreakpointContextMenuItems(model: model, refs: [.line(file: b.file, line: b.line)], anchor: DebugGutter.anchor(controller, line: b.line),
                                   gutter: true)
    }
}

/// A Breakpoint navigator row's context menu.
struct BreakpointRowMenuItems: View {
    var model: WorkspaceShellModel
    var row: DebugNavigatorRow

    var body: some View {
        if row.kind == .breakpoint, let r = model.debug.breakpointRef(row: row.id) {
            BreakpointContextMenuItems(model: model, refs: [r], rowID: row.id)
        }
    }
}

/// The Breakpoint navigator's "+" menu (L-168, §8): the six kinds, all
/// enabled, no separators, no key equivalents (`BreakpointAddKind`).
struct BreakpointAddMenuItems: View {
    var model: WorkspaceShellModel

    var body: some View {
        let d = model.debug
        ForEach(BreakpointAddKind.allCases, id: \.rawValue) { k in
            Button(tr(k.title)) { d.add(k) }
                .disabled(!d.isAddKindEnabled(k))
        }
    }
}

// MARK: - Over the editor: memory

/// What covers the source editor while the debugger shows something else:
/// the memory browser (View Memory). The disassembly is shown in the
/// source editor itself (DisassemblyEditor.swift, P-130 / L-171).
struct DebugEditorOverlay: View {
    var model: WorkspaceShellModel

    var body: some View {
        if model.debug.memoryBrowser != nil {
            MemoryBrowserView(model: model)
        }
    }
}

/// View Memory's browser: the address field, Previous / Next Page, and
/// 16 bytes a line (address, hex in two groups, ASCII).
struct MemoryBrowserView: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let d = model.debug
        let m = d.memoryBrowser ?? MemoryBrowserState()
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                Text(verbatim: m.title).font(ShellFonts.small).foregroundStyle(c.label).lineLimit(1)
                Spacer(minLength: 8)
                Text("Address").font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                TextField("Address or expression", text: Binding(get: { d.memoryBrowser?.addressText ?? "" },
                                                               set: { d.memoryBrowser?.addressText = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .font(ShellFonts.editor(11))
                    .frame(width: 200)
                    .onSubmit { d.loadMemory() }
                    .shellTarget("memory address")
                Button { d.pageMemory(forward: false) } label: { BarIcon("chevron.left", size: 11, isEnabled: m.block != nil) }
                    .buttonStyle(.plain).help("Previous Page").disabled(m.block == nil).shellTarget("memory previous")
                Button { d.pageMemory(forward: true) } label: { BarIcon("chevron.right", size: 11, isEnabled: m.block != nil) }
                    .buttonStyle(.plain).help("Next Page").disabled(m.block == nil).shellTarget("memory next")
                Button { d.closeMemoryBrowser() } label: { BarIcon("xmark", size: 10) }
                    .buttonStyle(.plain).help("Close the memory browser").shellTarget("memory close")
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            Hairline(color: c.separator, vertical: false)
            if let message = m.message {
                Text(verbatim: tr(message)).font(Font.system(size: 13)).foregroundStyle(c.secondaryLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(m.lines.enumerated()), id: \.offset) { pair in
                            let l = pair.element
                            HStack(spacing: 18) {
                                Text(verbatim: l.address).foregroundStyle(c.secondaryLabel)
                                Text(verbatim: l.hex).foregroundStyle(c.label)
                                Text(verbatim: l.ascii).foregroundStyle(c.label)
                                Spacer(minLength: 0)
                            }
                            .font(ShellFonts.editor(12))
                            .lineLimit(1)
                            .frame(height: 17)
                            .padding(.leading, 12)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .background(c.content)
        .shellTarget("memory browser")
    }
}

// MARK: - The clipboard

/// Copy and Copy Value go through the shell's one clipboard path
/// (`ShellPasteboard`: OpenViews' clipboard on Linux, AppKit's on macOS).
@MainActor
final class LocalDebugPasteboard: DebugPasteboard {
    weak var model: WorkspaceShellModel?
    init(model: WorkspaceShellModel) { self.model = model }

    func setString(_ s: String) { ShellPasteboard.copy(s) }
}

/// The Condition field's completion list under it (B7-F14,
/// `BreakpointConditionCompletion`): the names, the selected one
/// highlighted; a click accepts one.
struct ConditionCompletionList: View {
    var d: ShellDebugModel
    var colors: ShellColors

    var body: some View {
        let m = BreakpointConditionCompletion.self
        let comp = d.conditionCompletion
        if comp.isShown {
            let names = Array(comp.visible.prefix(m.maxRows))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(names.enumerated()), id: \.offset) { pair in
                    let (i, n) = pair
                    Text(verbatim: tr(n))
                        .font(.system(size: CGFloat(m.fontSize), design: .monospaced))
                        .foregroundStyle(i == comp.selected ? Color.white : colors.label)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: CGFloat(m.rowHeight), maxHeight: CGFloat(m.rowHeight), alignment: .leading)
                        .background { if i == comp.selected { RoundedRectangle(cornerRadius: 4).fill(colors.accent) } }
                        .contentShape(Rectangle())
                        .onTapGesture { d.acceptConditionCompletion(i) }
                        .shellTarget("condition completion \(n)")
                }
            }
            .padding(2)
            .frame(height: CGFloat(m.listHeight(count: comp.visible.count)), alignment: .top)
            .background {
                RoundedRectangle(cornerRadius: 5).fill(colors.content)
                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(colors.separator, lineWidth: 1) }
            }
            .accessibilityLabel("Completions")
            .shellTarget("condition completions")
        }
    }
}
