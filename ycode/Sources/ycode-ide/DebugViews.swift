import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

// The debugger's views (`specs/ide/debug.md`, `reference-ui-4.md` §5–§6,
// `reference-ui-2.md` §9): the Debug and Breakpoint navigators, the debug
// bar's controls, the variables view and the console's prompt and bar.
// Their state is `ShellDebugModel`'s.

/// Breakpoints' blue (the AppKit IDE's `Theme.breakpointColor`).
enum DebugColors {
    static let breakpoint = Color(.sRGB, red: 0, green: 122 / 255, blue: 1)
    /// The stopped line's band and its annotation (`Theme.currentLineColor`).
    static let pcLine = Color(.sRGB, red: 52 / 255, green: 199 / 255, blue: 89 / 255)
    static let argumentBadge = Color(.sRGB, red: 175 / 255, green: 82 / 255, blue: 222 / 255)
}

// MARK: - Navigators

/// The Debug navigator (⌘7): the process, its gauges, threads and the
/// stopped thread's frames; "No Debug Session" without one. The process
/// row carries the gauge toggle and the View Process by Thread / Queue
/// pop-up (P-128).
struct DebugNavigator: View {
    var model: WorkspaceShellModel

    var body: some View {
        let d = model.debug
        let rows = d.debugRows
        if rows.isEmpty {
            EmptyNavigator(lines: NavigatorBars.specs[ShellNavigator.debug.selectorIndex].emptyState)
                .shellTarget("debug navigator empty")
        } else {
            DebugOutline(rows: rows, selection: d.debugSelection, select: { d.selectDebugRow($0) },
                         toggle: { d.setDebugRowExpanded($0, $1) }, target: "debug navigator") { row in
                if row.kind == .process { DebugProcessControls(debug: d) }
            }
        }
    }
}

/// The process row's controls (P-128): the gauge toggle, then the
/// process-view pop-up.
struct DebugProcessControls: View {
    var debug: ShellDebugModel

    var body: some View {
        let d = debug
        HStack(spacing: 8) {
            // §8: "Hide Debug Gauges" (18 × 11), then "View Process by
            // Thread" (help "View process in different ways", 27 × 26).
            Button { d.showsGauges.toggle() } label: {
                BarIcon("gauge.with.dots.needle.33percent", size: 11).opacity(d.showsGauges ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .help(tr(DebugNavigatorLayout.gaugeToggleToolTip(shown: d.showsGauges)))
            .accessibilityLabel(tr(DebugNavigatorLayout.gaugeToggleTitle(shown: d.showsGauges)))
            .shellTarget("debug gauges toggle")
            Menu {
                ForEach(DebugNavigatorLayout.ProcessView.allCases, id: \.rawValue) { v in
                    Button(tr((d.processView == v ? "✓ " : "") + v.rawValue)) { d.processView = v }
                }
            } label: {
                BarIcon("list.bullet.indent", size: 11)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(tr(DebugNavigatorLayout.processViewHelp))
            .accessibilityLabel(tr(d.processView.rawValue))
            .shellTarget("debug process view")
        }
    }
}

/// A gauge's last samples as a line (P-128).
struct GaugeSparkline: View {
    var values: [Double]
    var color: Color

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            var p = Path()
            let n = max(1, DebugNavigatorLayout.sparklineSamples - 1)
            for (i, v) in values.enumerated() {
                let x = size.width - CGFloat(values.count - 1 - i) * size.width / CGFloat(n)
                let pt = CGPoint(x: x, y: size.height - 1 - CGFloat(v) * (size.height - 2))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            ctx.stroke(p, with: .color(color), lineWidth: 1)
        }
        .frame(width: CGFloat(DebugNavigatorLayout.sparklineWidth), height: CGFloat(DebugNavigatorLayout.sparklineHeight))
        .accessibilityHidden(true)
    }
}

/// The Breakpoint navigator (⌘8): the project, the files and their
/// breakpoints with their IDs and enabled markers; "No Breakpoints".
struct BreakpointNavigator: View {
    var model: WorkspaceShellModel

    var body: some View {
        let d = model.debug
        let rows = d.breakpointRows
        if rows.isEmpty {
            EmptyNavigator(lines: NavigatorBars.specs[ShellNavigator.breakpoints.selectorIndex].emptyState)
                .shellTarget("breakpoint navigator empty")
        } else {
            DebugOutline(rows: rows, selection: d.breakpointSelection, select: { d.selectBreakpointRow($0) },
                         toggle: { d.setBreakpointRowExpanded($0, $1) }, target: "breakpoint navigator",
                         contextMenu: { row in AnyView(BreakpointRowMenuItems(model: model, row: row)) },
                         open: { d.editBreakpointRow($0) },
                         rowFrame: { id, f in d.noteBreakpointRowFrame(id, f) }) { row in
                if let on = row.marker {
                    Button { d.toggleBreakpointEnabled(row.id) } label: {
                        Image(systemName: on ? "tag.fill" : "tag").font(.system(size: 11))
                            .foregroundStyle(on ? DebugColors.breakpoint : Color.gray)
                    }
                    .buttonStyle(.plain)
                    .help("Click to enable or disable the breakpoint")
                    .shellTarget("marker \(row.title)")
                }
            }
        }
    }
}

/// A navigator outline whose rows carry a value at their right end (a
/// gauge's reading, a breakpoint's ID) and, after it, the row's own
/// controls.
struct DebugOutline<Accessory: View>: View {
    var rows: [DebugNavigatorRow]
    var selection: String?
    var select: (String) -> Void
    var toggle: (String, Bool) -> Void
    var target: String
    var contextMenu: ((DebugNavigatorRow) -> AnyView)?
    /// A double-click on a breakpoint row (Edit Breakpoint).
    var open: ((String) -> Void)?
    /// Rows report their window frames (the breakpoint editor's anchor).
    var rowFrame: ((String, CGRect) -> Void)?
    @ViewBuilder var accessory: (DebugNavigatorRow) -> Accessory
    @Environment(\.colorScheme) private var scheme

    @Environment(\.navigatorFilterQuery) private var filterQuery

    var body: some View {
        let c = ShellColors(scheme)
        // P-037: the rows through the navigator's filter.
        let kept = Set(OutlineRows.filtered(self.rows.map(\.outline), query: filterQuery).map(\.id))
        let rows = self.rows.filter { kept.contains($0.id) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { r in
                    if r.kind == .separator {
                        // B7-F14: a run of left-out frames as one "…" row at the frames' indent.
                        Text(r.title)
                            .font(.system(size: 13))
                            .foregroundStyle(c.tertiaryLabel)
                            .padding(.leading, CGFloat(WorkspaceChrome.disclosureX + WorkspaceChrome.indentationPerLevel * Double(r.level)) + 13 + 16 + 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: CGFloat(r.height ?? DebugNavigatorLayout.separatorRowHeight))
                            .accessibilityLabel("Frames left out")
                            .shellTarget("row separator")
                    } else {
                    OutlineRowView(row: r.outline, isSelected: r.id == selection, colors: c, toggle: toggle)
                        .frame(height: r.height.map { CGFloat($0) })
                        .overlay(alignment: .leading) { letter(r) }
                        .overlay(alignment: .trailing) { trailing(r, c) }
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { if r.kind == .breakpoint { open?(r.id) } }
                        .onTapGesture { if r.kind != .separator && r.kind != .gauge { select(r.id) } }
                        .contextMenu {
                            if let contextMenu, r.kind == .breakpoint { contextMenu(r) }
                        }
                        .background {
                            if let rowFrame, r.kind == .breakpoint { RowFrameReader(id: r.id, report: rowFrame) }
                        }
                        .shellTarget("row \(r.title)")
                    }
                }
            }
            .padding(.top, CGFloat(WorkspaceChrome.firstRowGap))
            .padding(.bottom, 8)
        }
        .navigatorKeyboard(rows: rows.filter { $0.kind != .separator && $0.kind != .gauge }.map(\.outline), selection: selection, select: select,
                           toggle: toggle)   // P-051, NavigatorKeyboard.swift
        .shellTarget(target)
    }

    /// A breakpoint's kind letter on its icon (the icon sits after the
    /// disclosure column: `OutlineRowView`'s metrics).
    @ViewBuilder
    func letter(_ r: DebugNavigatorRow) -> some View {
        if let l = r.letter {
            Text(verbatim: l).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.white)
                .frame(width: 16, height: CGFloat(WorkspaceChrome.rowHeight))
                .padding(.leading, CGFloat(WorkspaceChrome.disclosureX) + CGFloat(WorkspaceChrome.indentationPerLevel) * CGFloat(r.level) + 13)
                .opacity(r.isDimmed ? 0.55 : 1)
                .allowsHitTesting(false)
        }
    }

    func trailing(_ r: DebugNavigatorRow, _ c: ShellColors) -> some View {
        HStack(spacing: 6) {
            if let s = r.sparkline { GaugeSparkline(values: s, color: c.secondaryLabel) }
            if let t = r.trailing {
                Text(verbatim: t).font(ShellFonts.small).tracking(ShellFonts.smallTracking).foregroundStyle(c.secondaryLabel).lineLimit(1)
            }
            accessory(r)
        }
        .padding(.trailing, 12)
        .frame(height: CGFloat(r.height ?? WorkspaceChrome.rowHeight))
    }
}

/// The compressed stack's separator row (§8): a dotted line, 2 points.
struct DottedSeparatorRow: View {
    var height: CGFloat
    var color: Color

    var body: some View {
        Canvas { ctx, size in
            var x: CGFloat = 4
            while x < size.width - 4 {
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: (size.height - height) / 2, width: height, height: height)), with: .color(color))
                x += height * 2
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - Debug bar

/// A bar's icon: a symbol in the secondary label color (dimmed when off).
struct BarIcon: View {
    var name: String
    var size: CGFloat
    var color: Color?
    var isEnabled = true
    @Environment(\.colorScheme) private var scheme

    init(_ name: String, size: CGFloat = 13, color: Color? = nil, isEnabled: Bool = true) {
        self.name = name
        self.size = size
        self.color = color
        self.isEnabled = isEnabled
    }

    var body: some View {
        let c = ShellColors(scheme)
        Image(systemName: name).font(.system(size: size))
            .foregroundStyle(color ?? (isEnabled ? c.barIcon : c.tertiaryLabel))
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
    }
}

/// The debug bar's left part (`workflows-observed.md` §8, P-129): the
/// Breakpoints button; while a session runs, continue (pause), step over,
/// step in, step out and the extras, with the reference's names and help
/// texts (`DebugBarTable`), then the frame path. After the session only
/// the Breakpoints button stays (with Line/Col, the branch and the area
/// toggle at the right).
struct DebugBarItems: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let d = model.debug
        HStack(spacing: 6) {
            BreakpointsToggle(model: model)   // DebugChrome.swift: the filled tag (F.9)
            if d.isDebugging {
                let cont = DebugBarTable.continueItem
                button(d.isPaused ? cont.symbol : "pause", name: d.isPaused ? cont.name : DebugBarTable.pauseName,
                       help: d.isPaused ? cont.help : DebugBarTable.pauseHelp, target: "bar continue") { model.perform(.pauseOrContinue) }
                button(DebugBarTable.stepOver, isEnabled: d.isPaused, target: "bar step over") { model.perform(.stepOver) }
                button(DebugBarTable.stepIn, isEnabled: d.isPaused, target: "bar step into") { model.perform(.stepInto) }
                button(DebugBarTable.stepOut, isEnabled: d.isPaused, target: "bar step out") { model.perform(.stepOut) }
                DebugBarExtraButtons(model: model)   // DebugBarExtras.swift (P-129, L-165)
                if let menus = d.barPathMenus {
                    DebugBarPathMenusView(model: model, menus: menus, color: c.label)   // P-129: three pop-ups
                        .padding(.leading, 6)
                }
            }
        }
    }

    func button(_ item: DebugBarTable.Item, isEnabled: Bool = true, target: String, action: @escaping () -> Void) -> some View {
        button(item.symbol, name: item.name, isEnabled: isEnabled, help: item.help, target: target, action: action)
    }

    func button(_ symbol: String, name: String, color: Color? = nil, isEnabled: Bool = true, help: String, target: String,
                action: @escaping () -> Void) -> some View {
        Button(action: action) { BarIcon(symbol, color: color, isEnabled: isEnabled) }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .help(tr(help))
            .accessibilityLabel(tr(name))
            .shellTarget(target)
    }
}

// MARK: - Variables view

/// The variables view (`reference-ui-4.md` §5.5): "A name: Type = value"
/// rows with disclosure triangles for aggregates, over its bottom bar: the
/// scope pop-up and the filter (`reference-ui-2.md` §9.1).
struct VariablesPane: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let d = model.debug
        VStack(spacing: 0) {
            ZStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if d.isAddingExpression { NewExpressionRow(model: model, colors: c) }
                        ForEach(d.variableRows) { r in
                            VariableRowView(row: r, isSelected: d.selectedVariable == r.id, colors: c, model: model) { on in d.setVariableExpanded(r, on) }
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { d.selectedVariable = r.id; d.beginEditing(r) }
                                .onTapGesture { d.selectedVariable = r.id }
                                .contextMenu { VariableMenuItems(model: model, row: r) }
                                .shellTarget("variable \(r.id)")
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                if d.isLoadingVariables && d.variableRows.isEmpty {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu {
                // The empty area: Add Expression… only.
                Button("Add Expression…") { d.beginAddingExpression() }.disabled(!d.isPaused)
            }
            HStack(spacing: 8) {
                Menu {
                    ForEach(VariableScope.allCases, id: \.rawValue) { s in
                        Button(tr(s.title)) { d.variableScope = s }
                    }
                } label: {
                    BarPopUpLook(title: d.variableScope.title)   // DebugChrome.swift: 76 × 20 with a bezel (parity §6)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Variables scope")
                .shellTarget("variables scope")
                // Quick Look and Print Description, as the AppKit bar (parity §6).
                QuickLookButton(text: { d.selectedVariable.flatMap { id in d.variableRows.first { $0.id == id } }.map { "\($0.name) = \($0.value)" } },
                                target: "variables quick look")
                Button { if let id = d.selectedVariable, let r = d.variableRows.first(where: { $0.id == id }) { d.printDescription(r) } } label: {
                    BarIcon("info.circle", size: 13, isEnabled: d.isPaused)
                }
                .buttonStyle(.plain).help("Print Description").accessibilityLabel("Print Description").shellTarget("variables print description")
                FilterField(text: Binding(get: { d.variableFilter }, set: { d.variableFilter = $0 }), colors: c)
                    .frame(width: CGFloat(DebugAreaLook.barFilterSize.width), height: CGFloat(DebugAreaLook.barFilterHeight))   // §8 width; the height fits the bar
                    .shellTarget("variables filter")
                Spacer(minLength: 0)
                // With the console hidden its bar's toggles come here.
                if !d.showsConsole { DebugHalvesToggles(model: model) }
            }
            .padding(.horizontal, CGFloat(WorkspaceChrome.bottomBarSideInset))
            .frame(height: CGFloat(WorkspaceChrome.bottomBarHeight))
        }
        .shellTarget("variables view")
        .onAppear { if d.pasteboard == nil { d.pasteboard = LocalDebugPasteboard(model: model) } }
    }
}

/// A variable's context menu (`debug.md` §Variables view depth).
struct VariableMenuItems: View {
    var model: WorkspaceShellModel
    var row: VariableRow

    /// The macOS IDE's variables menu (P-129, L-093): Print Description,
    /// Copy Value, Watch Variable ▸ Write / Read / Read & Write (a
    /// watchpoint, L-169), Edit Value…, Add Expression…; a watch row adds
    /// Delete Expression. View Memory stays in Debug ▸ Debug Workflow.
    var body: some View {
        let d = model.debug
        let r = row
        Button("Print Description") { d.printDescription(r) }.disabled(!d.isPaused)
        Button("Copy Value") { d.copyValue(r) }
        if !r.isWatch {
            Menu("Watch Variable") {
                ForEach(ShellDebugModel.watchAccessItems, id: \.access) { item in
                    Button(tr(item.title)) { d.watchVariable(r, access: item.access) }
                }
            }
            .disabled(!d.isPaused)
        }
        Button("Edit Value…") { d.selectedVariable = r.id; d.beginEditing(r) }.disabled(!d.isPaused || (r.isWatch && r.level == 0))
        Button("Add Expression…") { d.beginAddingExpression() }.disabled(!d.isPaused)
        if r.isWatch && r.level == 0 {
            Button("Delete Expression") { d.deleteWatch(r) }
        }
    }
}

/// Add Expression…'s field at the top of the variables view: Return adds
/// the watch expression, Escape cancels.
struct NewExpressionRow: View {
    var model: WorkspaceShellModel
    var colors: ShellColors
    @FocusState private var focused: Bool

    var body: some View {
        let d = model.debug
        HStack(spacing: 4) {
            Color.clear.frame(width: 12, height: 18).padding(.leading, 6)
            TextField("Expression", text: Binding(get: { d.expressionText }, set: { d.expressionText = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .focused($focused)
                .onSubmit { d.commitExpression() }
                .onKeyPress(.escape) { d.cancelExpression(); return .handled }
                .padding(.horizontal, 3)
                .frame(maxWidth: 320, minHeight: 16, maxHeight: 16)
                .background {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(DebugColors.breakpoint, lineWidth: 1)
                }
                .shellTarget("new expression")
            Spacer(minLength: 0)
        }
        .frame(height: 18)
        .onAppear { focused = true }
    }
}

/// Reports a view's window frame as it changes.
struct RowFrameReader: View {
    var id: String
    var report: (String, CGRect) -> Void

    var body: some View {
        GeometryReader { geo in
            let f = geo.frame(in: .global)
            Color.clear.onChange(of: f, initial: true) { _, new in report(id, new) }
        }
    }
}

struct VariableRowView: View {
    var row: VariableRow
    var isSelected: Bool
    var colors: ShellColors
    var model: WorkspaceShellModel?
    var toggle: (Bool) -> Void

    var body: some View {
        let c = colors
        HStack(spacing: 4) {
            Group {
                if row.isExpandable {
                    Button { toggle(!row.isExpanded) } label: {
                        Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold)).foregroundStyle(c.chevron)
                            .frame(width: 12, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .shellTarget("disclosure \(row.id)")
                } else {
                    Color.clear.frame(width: 12, height: 18)
                }
            }
            .padding(.leading, 6 + CGFloat(row.level) * 14)
            if let b = row.badge {
                Text(verbatim: b).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.white)
                    .frame(width: 13, height: 13)
                    .background { RoundedRectangle(cornerRadius: 3).fill(b == "A" ? DebugColors.argumentBadge : DebugColors.breakpoint) }
            } else if row.isWatch && row.level == 0 {
                // Watch expressions line up with the badged rows.
                Color.clear.frame(width: 13, height: 13)
            }
            if let d = model?.debug, d.editingVariable == row.id {
                // Edit Value: the value becomes a field (Return sets it).
                (Text(verbatim: row.name).foregroundStyle(c.label)
                    + Text(verbatim: row.type.map { ": \($0)" } ?? "").foregroundStyle(c.secondaryLabel)
                    + Text(verbatim: " = ").foregroundStyle(c.secondaryLabel))
                    .font(.system(size: 11))
                    .lineLimit(1)
                ValueEditField(model: model!)
            } else {
                (Text(verbatim: row.name).foregroundStyle(c.label)
                    + Text(verbatim: row.type.map { ": \($0)" } ?? "").foregroundStyle(c.secondaryLabel)
                    + Text(verbatim: " = ").foregroundStyle(c.secondaryLabel)
                    + Text(verbatim: row.value).foregroundStyle(row.isWatch && row.value == "<unavailable>" ? c.secondaryLabel : c.label))
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 18)
        .background {
            if isSelected { RoundedRectangle(cornerRadius: 4).fill(c.rowSelection).padding(.horizontal, 4) }
        }
    }
}

/// Edit Value's field in a variables row.
struct ValueEditField: View {
    var model: WorkspaceShellModel
    @FocusState private var focused: Bool

    var body: some View {
        let d = model.debug
        TextField("", text: Binding(get: { d.editText }, set: { d.editText = $0 }))
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .focused($focused)
            .onSubmit { d.commitEditing() }
            .onKeyPress(.escape) { d.cancelEditing(); return .handled }
            .padding(.horizontal, 3)
            .frame(minWidth: 80, maxWidth: 220, minHeight: 16, maxHeight: 16)
            .background {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.black.opacity(0.001))
                    .overlay { RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(DebugColors.breakpoint, lineWidth: 1) }
            }
            .onAppear { focused = true }
            .shellTarget("variable value field")
    }
}

/// A bottom bar's filter field: the funnel, the field, flat.
struct FilterField: View {
    @Binding var text: String
    var colors: ShellColors

    var body: some View {
        // The AppKit search field: a magnifying glass, a filled capsule
        // (#FFFFFF / #171717) with a hairline rim (parity §6).
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(colors.barIcon)
            TextField("Filter", text: $text).textFieldStyle(.plain).font(ShellFonts.small)
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background {
            Capsule(style: .continuous).fill(colors.searchFieldFill)
                .overlay { Capsule(style: .continuous).stroke(colors.searchFieldRim, lineWidth: 1) }
        }
    }
}

// MARK: - Console

/// The console's `(lldb)` prompt and input line (`debug.md` §Debug
/// console): Return evaluates the line; ↑ / ↓ walk the history.
struct ConsolePrompt: View {
    var model: WorkspaceShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let d = model.debug
        HStack(spacing: 6) {
            Text(verbatim: tr("(lldb)")).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(c.secondaryLabel)
            TextField("", text: Binding(get: { d.consoleInput }, set: { d.consoleInput = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .onSubmit { d.submitConsoleLine() }
                .onKeyPress(.upArrow) { d.consoleHistory(older: true); return .handled }
                .onKeyPress(.downArrow) { d.consoleHistory(older: false); return .handled }
                .shellTarget("console input")
        }
        .padding(.horizontal, 6)
        .frame(height: 20)
    }
}

/// The two toggles at the console bar's end: show or hide the variables
/// view and the console; grey, as the AppKit bar's (parity §6).
struct DebugHalvesToggles: View {
    var model: WorkspaceShellModel

    var body: some View {
        let d = model.debug
        HStack(spacing: 4) {
            Button { if d.showsConsole || !d.showsVariables { d.showsVariables.toggle() } } label: {
                BarIcon("rectangle.lefthalf.inset.filled", size: 12)
            }
            .buttonStyle(.plain).help("Show or hide the variables view").shellTarget("toggle variables")
            Button { if d.showsVariables || !d.showsConsole { d.showsConsole.toggle() } } label: {
                BarIcon("rectangle.righthalf.inset.filled", size: 12)
            }
            .buttonStyle(.plain).help("Show or hide the console").shellTarget("toggle console")
        }
    }
}
