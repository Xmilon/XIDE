import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeWorkspace

/// The scheme editor sheet (parity inventory L-155, P-114, P-115), one to
/// one with the macOS sheet: the scheme pop-up over the action list in a
/// darker column, the tabs, the pane's right-aligned 11-pt rows, and the
/// bottom bar (Duplicate Scheme, Manage Schemes…, Shared, Close). The rows
/// come from `SchemeEditorShellModel`; sizes from `SchemeEditorLayout`.
struct SchemeEditorSheet: View {
    typealias L = SchemeEditorLayout
    var model: WorkspaceShellModel
    var editor: SchemeEditorShellModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let c = ShellColors(colorScheme)
        let dark = colorScheme == .dark
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                actionColumn(c, dark: dark)
                Rectangle().fill(c.separator).frame(width: 1)
                VStack(spacing: 0) {
                    tabBar
                        .frame(height: CGFloat(L.topBarHeight))
                    ScrollView {
                        pane(c)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(rgb(dark ? L.paneFillDark : L.paneFillLight))
            }
            Rectangle().fill(c.separator).frame(height: 1)
            bottomBar(c)
                .frame(height: CGFloat(L.bottomBarHeight) - 1)
        }
        .font(.system(size: CGFloat(L.fontSize)))
        .frame(width: CGFloat(L.width), height: CGFloat(L.height))
        .shellTarget("scheme editor sheet")
    }

    func rgb(_ v: (r: Int, g: Int, b: Int)) -> Color {
        Color(.sRGB, red: Double(v.r) / 255, green: Double(v.g) / 255, blue: Double(v.b) / 255)
    }

    // MARK: Action list

    func actionColumn(_ c: ShellColors, dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: Binding(get: { editor.scheme.name }, set: { editor.switchScheme(to: $0) })) {
                ForEach(editor.schemeNames.contains(editor.scheme.name) ? editor.schemeNames : [editor.scheme.name] + editor.schemeNames, id: \.self) {
                    Text(verbatim: tr($0)).tag($0)
                }
            }
            .labelsHidden()
            .frame(maxWidth: CGFloat(L.listWidth) - 20, alignment: .leading)
            .padding(.leading, 12)
            .frame(height: CGFloat(L.topBarHeight))
            .shellTarget("scheme editor scheme")
            ForEach(Array(editor.actions.enumerated()), id: \.offset) { pair in
                actionRow(pair.offset, pair.element, c)
            }
            Spacer(minLength: 0)
        }
        .frame(width: CGFloat(L.listWidth))
        .frame(maxHeight: .infinity)
        .background(rgb(dark ? L.listFillDark : L.listFillLight))
    }

    func actionRow(_ i: Int, _ a: SchemeActionInfo, _ c: ShellColors) -> some View {
        let selected = editor.action == i
        let open = editor.expandedActions.contains(i)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button { editor.setExpanded(!open, action: i) } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(selected && !open ? Color.white.opacity(0.85) : c.secondaryLabel)
                        .frame(width: 10)
                }
                .buttonStyle(.plain)
                Image(systemName: a.symbol).font(.system(size: 13)).foregroundStyle(selected && !open ? Color.white : tint(a.tint))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: tr(a.title)).font(.system(size: CGFloat(L.fontSize) + 1, weight: .medium))
                        .foregroundStyle(selected && !open ? Color.white : c.label)
                    Text(verbatim: tr(editor.subtitle(i))).font(.system(size: CGFloat(L.fontSize) - 1))
                        .foregroundStyle(selected && !open ? Color.white.opacity(0.85) : c.secondaryLabel)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: CGFloat(L.actionRowHeight))
            .background { if selected && !open { rgb(L.selectionFill) } }
            .contentShape(Rectangle())
            .onTapGesture { editor.select(action: i) }
            .shellTarget("scheme action \(a.title)")
            if open {
                ForEach(["Pre-actions", a.title, "Post-actions"], id: \.self) { t in
                    Text(verbatim: tr(t)).foregroundStyle(c.label)
                        .padding(.leading, 42)
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        .background { if selected && t == a.title { RoundedRectangle(cornerRadius: 5).fill(c.rowSelection).padding(.horizontal, 6) } }
                        .contentShape(Rectangle())
                        .onTapGesture { editor.select(action: i) }
                }
            }
        }
    }

    func tint(_ name: String) -> Color {
        switch name {
        case "systemGreen": .green
        case "systemBlue": .blue
        case "systemPurple": .purple
        case "systemTeal": .teal
        case "systemBrown": .brown
        default: .gray
        }
    }

    // MARK: Tabs

    @ViewBuilder
    var tabBar: some View {
        if editor.tabs.isEmpty {
            Spacer()
        } else {
            Picker("", selection: Binding(get: { editor.tab }, set: { editor.select(action: editor.action, tab: $0) })) {
                ForEach(Array(editor.tabs.enumerated()), id: \.offset) { Text(verbatim: tr($0.element)).tag($0.offset) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            .shellTarget("scheme editor tabs")
        }
    }

    // MARK: Pane

    func pane(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(editor.rows) { r in
                row(r, c)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    func row(_ r: SchemeEditorShellModel.Row, _ c: ShellColors) -> some View {
        switch r.control {
        case .table(let t):
            table(r.id, t, c).padding(.trailing, 16)
        case .list(let list):
            ArgumentsListView(editor: editor, list: list, colors: c, enabled: r.isEnabled)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: tr(r.label)).foregroundStyle(c.label)
                    .frame(width: CGFloat(L.labelWidth), alignment: .trailing)
                control(r, c)
                    .disabled(!r.isEnabled)
                Spacer(minLength: 0)
            }
            .shellTarget("scheme row \(r.id)")
        }
    }

    @ViewBuilder
    func control(_ r: SchemeEditorShellModel.Row, _ c: ShellColors) -> some View {
        switch r.control {
        case .check(let title, let on):
            Toggle(tr(title), isOn: Binding(get: { on }, set: { editor.setCheck(r.id, $0) }))
                .toggleStyle(.checkbox)
        case .popUp(let titles, let selected):
            Picker("", selection: Binding(get: { selected }, set: { editor.choose(r.id, $0) })) {
                ForEach(Array(titles.enumerated()), id: \.offset) { Text(verbatim: trMixed($0.element)).tag($0.offset) }
            }
            .labelsHidden()
            .fixedSize()
        case .radios(let titles, let selected):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(titles.enumerated()), id: \.offset) { pair in
                    Button { editor.choose(r.id, pair.offset) } label: {
                        HStack(spacing: 5) {
                            RadioMark(on: pair.offset == selected, colors: c)
                            Text(verbatim: trMixed(pair.element)).foregroundStyle(c.label)
                        }
                    }
                    .buttonStyle(.plain)
                    .shellTarget("scheme radio \(r.id).\(pair.offset)")
                }
            }
        case .field(let value, let placeholder):
            SchemeTextField(value: value, placeholder: placeholder) { editor.setText(r.id, $0) }
                .frame(width: 260)
        case .checkField(let title, let on, let value, let placeholder):
            HStack(spacing: 6) {
                Toggle(tr(title), isOn: Binding(get: { on }, set: { editor.setCheck(r.id, $0) })).toggleStyle(.checkbox)
                SchemeTextField(value: value, placeholder: placeholder) { editor.setText(r.id, $0) }
                    .frame(width: 260)
                    .disabled(!on)
            }
        case .text(let s):
            Text(verbatim: trMixed(s)).foregroundStyle(c.secondaryLabel).frame(maxWidth: 520, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .note(let s):
            Text(verbatim: tr(s)).font(.system(size: 10)).foregroundStyle(c.secondaryLabel).frame(maxWidth: 520, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .button(let title):
            Button(tr(title)) { editor.press(r.id) }
                .buttonStyle(.bordered)
        case .table, .list:
            EmptyView()
        }
    }

    // MARK: Tables

    /// A target / testable table: OpenViews `Table` (B7-OPENVIEWS #54) with
    /// the first column flexible and the check / pop-up columns resizable
    /// within limits, then the +, − and filter bar.
    func table(_ id: String, _ t: SchemeEditorShellModel.Table, _ c: ShellColors) -> some View {
        VStack(spacing: 0) {
            if t.rows.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(t.columns.enumerated()), id: \.offset) { pair in
                        Text(verbatim: tr(pair.element)).font(.system(size: CGFloat(L.fontSize), weight: .medium)).foregroundStyle(c.secondaryLabel)
                            .frame(maxWidth: pair.offset == SchemeEditorSpec.flexibleColumn(t.columns) ? .infinity : Self.tableColumnWidth(pair.element) ?? 90,
                                   alignment: pair.offset == SchemeEditorSpec.flexibleColumn(t.columns) ? .leading : .center)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                Rectangle().fill(c.separator).frame(height: 1)
                Text(verbatim: tr(t.empty)).foregroundStyle(c.tertiaryLabel).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                Table(t.rows, selection: Binding(get: { selectedRow[id] }, set: { selectedRow[id] = $0 })) {
                    TableColumnForEach(Array(t.columns.enumerated()), id: \.offset) { pair in
                        let fixed = Self.tableColumnWidth(pair.element)
                        TableColumn(pair.element) { (r: SchemeEditorShellModel.TableRow) in
                            cell(id, r, pair.offset, r.cells.indices.contains(pair.offset) ? r.cells[pair.offset] : .empty, c)
                                .frame(maxWidth: .infinity, alignment: fixed == nil ? .leading : .center)
                                .shellTarget(fixed == nil ? "scheme table \(id) row \(r.id)" : "scheme table \(id) row \(r.id) col \(pair.offset)")
                        }
                        .width(min: fixed ?? 160, ideal: fixed, max: fixed)
                        .alignment(fixed == nil ? .leading : .center)
                    }
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true))
                .frame(height: min(t.rows.reduce(28) { $0 + Self.rowHeight($1) }, 240))
            }
            Rectangle().fill(c.separator).frame(height: 1)
            HStack(spacing: 2) {
                Menu {
                    ForEach(Array(t.addChoices.enumerated()), id: \.offset) { pair in
                        Button(trMixed(pair.element.0)) { editor.add(id, pair.element.1) }
                    }
                } label: { Image(systemName: "plus").frame(width: 20, height: 18) }
                .hidingMenuIndicator()
                .fixedSize()
                .disabled(!t.canAdd)
                .shellTarget("scheme table \(id) plus")
                Button { if let s = selectedRow[id] { editor.remove(id, s); selectedRow[id] = nil } } label: {
                    Image(systemName: "minus").frame(width: 20, height: 18)
                }
                .buttonStyle(.plain)
                .disabled(selectedRow[id] == nil)
                .shellTarget("scheme table \(id) minus")
                Spacer()
                SchemeTextField(value: t.filter, placeholder: "Filter", live: true) { editor.setFilter(id, $0) }
                    .frame(width: 160)
            }
            .padding(4)
        }
        .overlay { RoundedRectangle(cornerRadius: 4).stroke(c.separator) }
    }

    @State private var selectedRow: [String: String] = [:]

    /// A table row's height: 24, or 32 when a cell has a subtitle line.
    static func rowHeight(_ r: SchemeEditorShellModel.TableRow) -> CGFloat {
        r.cells.contains { cell in
            switch cell {
            case .text(_, let sub?), .textWithMenu(_, let sub?, _, _, _): !sub.isEmpty
            default: false
            }
        } ? 32 : 24
    }

    /// A check / radio column's width (`SchemeEditorSpec.columnWidth`);
    /// nil: the flexible title column (Targets flexes on Linux so the
    /// sheet's narrower content column keeps every check column visible).
    static func tableColumnWidth(_ title: String) -> CGFloat? {
        title == "Targets" ? nil : SchemeEditorSpec.columnWidth(title).map { CGFloat($0) }
    }

    /// A table's title cell: disclosure, title and subtitle, indented.
    func textCell(_ r: SchemeEditorShellModel.TableRow, _ title: String, _ subtitle: String?, _ c: ShellColors) -> some View {
        HStack(spacing: 4) {
            if r.isExpandable {
                Button { editor.setRowExpanded(r.id, !r.isExpanded) } label: {
                    Image(systemName: r.isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(c.secondaryLabel).frame(width: 12)
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title).font(.system(size: CGFloat(L.fontSize), weight: r.isBold ? .bold : .regular))
                    .foregroundStyle(r.isEnabled ? c.label : c.tertiaryLabel)
                if let subtitle { Text(verbatim: subtitle).font(.system(size: 10)).foregroundStyle(c.secondaryLabel) }
            }
        }
        .padding(.leading, CGFloat(r.depth) * 16)
    }

    @ViewBuilder
    func cell(_ table: String, _ r: SchemeEditorShellModel.TableRow, _ column: Int, _ cell: SchemeEditorShellModel.Cell, _ c: ShellColors) -> some View {
        switch cell {
        case .text(let title, let subtitle):
            textCell(r, title, subtitle, c)
        case .textWithMenu(let title, let subtitle, let menu, let items, let selected):
            HStack(spacing: 4) {
                textCell(r, title, subtitle, c)
                Spacer(minLength: 8)
                Menu {
                    ForEach(Array(items.enumerated()), id: \.offset) { it in
                        Button { editor.setCell(table, row: r.id, column: column, choice: it.offset) } label: {
                            if it.offset == selected { Label(trMixed(it.element), systemImage: "checkmark") } else { Text(verbatim: trMixed(it.element)) }
                        }
                    }
                } label: { Text(verbatim: trMixed(menu)).font(.system(size: CGFloat(L.fontSize))) }
                .fixedSize()
                .shellTarget("scheme table \(table) row \(r.id) options")
            }
        case .check(let on):
            Toggle("", isOn: Binding(get: { on }, set: { editor.setCell(table, row: r.id, column: column, check: $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!r.isEnabled || r.fixedColumns.contains(column))
        case .popUp(let titles, let selected):
            Picker("", selection: Binding(get: { selected }, set: { editor.setCell(table, row: r.id, column: column, choice: $0) })) {
                ForEach(Array(titles.enumerated()), id: \.offset) { Text(verbatim: trMixed($0.element)).tag($0.offset) }
            }
            .labelsHidden()
            .fixedSize()
        case .radio(let on):
            Button { editor.setCell(table, row: r.id, column: column, check: true) } label: {
                RadioMark(on: on, colors: c)
            }
            .buttonStyle(.plain)
        case .empty:
            Color.clear.frame(width: 1, height: 1)
        }
    }

    // MARK: Bottom bar

    func bottomBar(_ c: ShellColors) -> some View {
        HStack(spacing: 8) {
            Button("Duplicate Scheme") { editor.duplicate() }
                .buttonStyle(.bordered)
                .shellTarget("scheme editor duplicate")
            Button("Manage Schemes…") { editor.onManage?() }
                .buttonStyle(.bordered)
                .shellTarget("scheme editor manage")
            Toggle("Shared", isOn: Binding(get: { editor.scheme.isShared }, set: { try? editor.setShared($0) }))
                .toggleStyle(.checkbox)
                .disabled(editor.scheme.url == nil)
                .padding(.leading, 4)
                .shellTarget("scheme editor shared")
            Spacer()
            Button("Close") { editor.close() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .shellTarget("scheme editor close")
                .background {
                    // Escape and ⌘. close the sheet as Close does (the first
                    // ends an edit in progress), as macOS.
                    Button("") { editor.escapePressed() }.keyboardShortcut(.cancelAction).frame(width: 0, height: 0).opacity(0)
                    Button("") { editor.escapePressed() }.keyboardShortcut(".", modifiers: .command).frame(width: 0, height: 0).opacity(0)
                }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
    }
}

/// A text field that reports its text when committed (or on every key for
/// a filter).
struct SchemeTextField: View {
    var value: String
    var placeholder: String
    var live = false
    var commit: (String) -> Void
    @State private var text: String?

    var body: some View {
        TextField(tr(placeholder), text: Binding(get: { text ?? value }, set: { text = $0; if live { commit($0) } }))
            .textFieldStyle(.roundedBorder)
            .onSubmit { commit(text ?? value) }
    }
}

/// Arguments Passed On Launch / Environment Variables (Run, Test and
/// Profile ▸ Arguments): a checkbox and the fields per 19-pt row, + / −,
/// without a box (P-114). "+" commits the row in editing and adds one,
/// already in editing (`SchemeEditorShellModel.addListRow`).
struct ArgumentsListView: View {
    var editor: SchemeEditorShellModel
    var list: String
    var colors: ShellColors
    var enabled: Bool
    @FocusState private var focused: Bool

    var body: some View {
        let c = colors
        let rows = editor.listRows(list)
        let columns = SchemeEditorShellModel.listColumns[list] ?? []
        let selected = editor.listSelection[list]
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: tr(SchemeEditorShellModel.listTitles[list] ?? "")).font(.system(size: CGFloat(SchemeEditorLayout.fontSize), weight: .semibold))
                .foregroundStyle(c.label)
            VStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    Text(verbatim: tr(SchemeEditorShellModel.listEmpty[list] ?? "")).foregroundStyle(c.tertiaryLabel).frame(maxWidth: .infinity, minHeight: 44)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                    row(pair.offset, pair.element, columns, selected == pair.offset, c)
                    Rectangle().fill(c.separator).frame(height: 1)
                }
            }
            HStack(spacing: 2) {
                Button { editor.addListRow(list); focused = true } label: { Image(systemName: "plus").frame(width: 26, height: 19) }
                    .buttonStyle(.plain)
                    .help("Add items")
                    .accessibilityLabel(tr(SchemeEditorSpec.listButtonLabels(list).add))
                    .shellTarget("scheme list \(list) plus")
                Button { editor.removeSelectedListRow(list) } label: { Image(systemName: "minus").frame(width: 26, height: 19) }
                    .buttonStyle(.plain)
                    .help("Remove items")
                    .accessibilityLabel(tr(SchemeEditorSpec.listButtonLabels(list).remove))
                    .disabled(rows.isEmpty || selected == nil)
                    .shellTarget("scheme list \(list) minus")
            }
        }
        .padding(.trailing, 16)
        .opacity(enabled ? 1 : 0.5)
        .disabled(!enabled)
        .shellTarget("scheme list \(list)")
    }

    func row(_ i: Int, _ r: SchemeEditorShellModel.ListRow, _ columns: [String], _ isSelected: Bool, _ c: ShellColors) -> some View {
        HStack(spacing: 6) {
            Toggle("", isOn: Binding(get: { r.enabled }, set: { on in
                var all = editor.listRows(list)
                guard all.indices.contains(i) else { return }
                all[i].enabled = on
                editor.setListRows(list, all)
            }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            ForEach(Array(columns.indices), id: \.self) { f in
                field(i, f, f < r.fields.count ? r.fields[f] : "", columns[f], c)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: CGFloat(SchemeEditorShellModel.listRowHeight))
        .background { if isSelected { c.rowSelection } }
        .contentShape(Rectangle())
        .onTapGesture { editor.commitListEdit(); editor.listSelection[list] = i }
        .shellTarget("scheme list \(list) row \(i)")
    }

    @ViewBuilder
    func field(_ row: Int, _ f: Int, _ value: String, _ placeholder: String, _ c: ShellColors) -> some View {
        if let e = editor.listEdit, e.list == list, e.row == row, e.field == f {
            TextField(tr(placeholder), text: Binding(get: { editor.listEdit?.text ?? "" }, set: { editor.updateListEdit($0) }))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { editor.commitListEdit() }
                .onAppear { focused = true }
                .shellTarget("scheme list \(list) field \(row) \(f)")
        } else {
            Text(verbatim: value).foregroundStyle(c.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { editor.beginListEdit(list, row: row, field: f) }
                .shellTarget("scheme list \(list) cell \(row) \(f)")
        }
    }
}

/// Manage Schemes (P-116; `specs/ide/workflows-observed.md` §2), as macOS:
/// "Autocreate schemes" and "Autocreate Schemes Now" at the top, the Show /
/// Scheme / Container / Shared table, and under it + / −, the action menu,
/// the filter, Edit… and Close.
struct ManageSchemesSheet: View {
    var model: WorkspaceShellModel
    var manage: ManageSchemesModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmsRemove = false
    @State private var importing = false

    static func width(_ column: Int) -> CGFloat {
        CGFloat(ManageSchemesModel.columnWidths[ManageSchemesModel.columns[column]] ?? 80)
    }

    var body: some View {
        let c = ShellColors(colorScheme)
        let revision = model.schemeSheets.manageRevision
        let rows = revision >= 0 ? manage.rows : []
        let has = manage.selectedScheme != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle(tr(ManageSchemesModel.autocreateTitle), isOn: Binding(get: { manage.autocreates }, set: { on in
                    try? manage.setAutocreates(on)
                    manage.reload()
                    bump()
                }))
                .toggleStyle(.checkbox)
                .shellTarget("manage schemes autocreate")
                Spacer()
                Button(tr(ManageSchemesModel.autocreateNowTitle)) { manage.autocreateNow(); bump() }
                    .buttonStyle(.bordered)
                    .frame(width: 182)
                    .disabled(manage.autocreates)
                    .shellTarget("manage schemes autocreate now")
            }
            manageTable(rows, c)
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(c.separator) }
                .padding(.horizontal, -10)
            HStack(spacing: 0) {
                Button { model.newSchemeFromManage() } label: { Image(systemName: "plus").frame(width: 26, height: 22) }
                    .buttonStyle(.plain)
                    .help("New Scheme")
                    .shellTarget("manage schemes plus")
                Button { confirmsRemove = true } label: { Image(systemName: "minus").frame(width: 26, height: 22) }
                    .buttonStyle(.plain)
                    .help("Delete Scheme")
                    .disabled(!has)
                    .shellTarget("manage schemes minus")
                actionMenu
                Spacer().frame(width: 4)
                SchemeTextField(value: manage.filter, placeholder: "Filter", live: true) { manage.filter = $0; manage.selection = nil; bump() }
                    .frame(width: 182)
                    .shellTarget("manage schemes filter")
                Spacer(minLength: 8)
                Button("Edit…") { model.editManagedScheme() }
                    .buttonStyle(.bordered)
                    .frame(width: 98)
                    .disabled(!has)
                    .shellTarget("manage schemes edit")
                Spacer().frame(width: 8)
                Button("Close") { model.closeManageSchemes() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .frame(width: 98)
                    .shellTarget("manage schemes close")
            }
        }
        .font(.system(size: 11))
        .padding(EdgeInsets(top: 16, leading: 20, bottom: 14, trailing: 20))
        .frame(width: CGFloat(ManageSchemesModel.size.width), height: CGFloat(ManageSchemesModel.size.height))
        .alert("Are you sure you want to delete the scheme \u{201C}\(manage.selectedScheme?.name ?? "")\u{201D}?", isPresented: $confirmsRemove) {
            Button("Delete", role: .destructive) { try? manage.removeSelected(); bump() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The scheme file is deleted. This cannot be undone.") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { _ = try? manage.importScheme(from: url); bump() }
        }
        .fileDialogConfirmationLabel("Import")
        .shellTarget("manage schemes sheet")
    }

    /// The action menu (an ellipsis in a circle): `ManageSchemesModel`'s
    /// groups, each item enabled as the model says.
    var actionMenu: some View {
        Menu {
            ForEach(Array(ManageSchemesModel.actionGroups.enumerated()), id: \.offset) { g in
                if g.offset > 0 { Divider() }
                ForEach(g.element, id: \.self) { a in
                    Button(tr(a.rawValue)) { pick(a) }
                        .disabled(!manage.isEnabled(a))
                }
            }
        } label: {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.8), lineWidth: 1).frame(width: 14, height: 14)
                Image(systemName: "ellipsis").font(.system(size: 8))
            }
            .frame(width: 30, height: 22)
        }
        .hidingMenuIndicator()
        .fixedSize()
        .shellTarget("manage schemes actions")
    }

    /// An action menu item; Import... asks for the file first.
    func pick(_ a: ManageSchemesModel.Action) {
        if a == .importScheme { importing = true; return }
        try? manage.perform(a)
        bump()
    }

    func bump() { model.schemeSheets.manageRevision += 1 }

    /// One Manage Schemes row for `Table`: identified by its index and name.
    struct Item: Identifiable {
        var index: Int
        var row: ManageSchemesModel.Row
        var id: String { "\(index) \(row.name)" }
    }

    /// Show / Scheme / Container / Shared on OpenViews `Table` (B7-OPENVIEWS
    /// #54); a double click edits the scheme.
    func manageTable(_ rows: [ManageSchemesModel.Row], _ c: ShellColors) -> some View {
        let items = rows.enumerated().map { Item(index: $0.offset, row: $0.element) }
        let selection = Binding<String?>(get: { manage.selection.flatMap { i in items.indices.contains(i) ? items[i].id : nil } },
                                         set: { id in manage.selection = items.firstIndex { $0.id == id }; bump() })
        return Table(items, selection: selection) {
            TableColumn(ManageSchemesModel.columns[0]) { (it: Item) in
                Toggle("", isOn: Binding(get: { it.row.isShown }, set: { try? manage.setShown($0, name: it.row.name); bump() }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .shellTarget("manage schemes show \(it.row.name)")
            }
            .width(Self.width(0))
            .alignment(.center)
            TableColumn(ManageSchemesModel.columns[1]) { (it: Item) in
                Text(verbatim: it.row.name).foregroundStyle(c.label)
                    .shellTarget("manage schemes row \(it.row.name)")
            }
            .width(min: 120, ideal: Self.width(1))
            TableColumn(ManageSchemesModel.columns[2]) { (it: Item) in
                HStack(spacing: 4) {
                    Image(systemName: "doc.text").foregroundStyle(c.accent)
                    Text(verbatim: trMixed(ManageSchemesModel.containerTitle(it.row.container))).foregroundStyle(c.label)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)).foregroundStyle(c.secondaryLabel)
                }
            }
            .width(min: 100, ideal: Self.width(2))
            TableColumn(ManageSchemesModel.columns[3]) { (it: Item) in
                Toggle("", isOn: Binding(get: { it.row.isShared }, set: { try? manage.setShared($0, name: it.row.name); bump() }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .shellTarget("manage schemes shared \(it.row.name)")
            }
            .width(Self.width(3))
            .alignment(.center)
        }
        .tableStyle(.bordered(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { _ in EmptyView() } primaryAction: { ids in
            guard let id = ids.first, let i = items.firstIndex(where: { $0.id == id }) else { return }
            manage.selection = i
            model.editManagedScheme()
        }
        .frame(maxHeight: .infinity)
    }
}

/// The two scheme sheets on the workspace view.
struct SchemeSheets: ViewModifier {
    var model: WorkspaceShellModel

    func body(content: Content) -> some View {
        let s = model.schemeSheets
        return content
            .sheet(isPresented: Binding(get: { s.editor != nil && s.manage == nil }, set: { if !$0, s.manage == nil, let e = s.editor { e.close() } })) {
                if let e = s.editor { SchemeEditorSheet(model: model, editor: e) }
            }
            .sheet(isPresented: Binding(get: { s.manage != nil }, set: { if !$0 { model.closeManageSchemes() } })) {
                if let m = s.manage { ManageSchemesSheet(model: model, manage: m) }
            }
    }
}

/// A radio button's mark, drawn (no symbol lookup): an outlined circle, or
/// a filled accent circle with a white dot when chosen.
struct RadioMark: View {
    var on: Bool
    var colors: ShellColors

    var body: some View {
        ZStack {
            if on {
                Circle().fill(colors.accent)
                Circle().fill(Color.white).frame(width: 5, height: 5)
            } else {
                Circle().stroke(colors.secondaryLabel, lineWidth: 1)
            }
        }
        .frame(width: 13, height: 13)
    }
}
