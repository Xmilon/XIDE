import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

// Building blocks of the Linux project editor's tabs (P-107), after the
// macOS editor's (`ProjectEditorViews.swift`: collapsible sections and
// small tables) at the reference's look (P-102, P-104): 11-point
// right-aligned labels, sections with a disclosure triangle and a rule
// between them, unboxed tables with column headers, an empty text, and
// borderless + / − under them.

typealias PEM = ProjectEditorMetrics

enum PEFonts {
    static let label = Font.system(size: CGFloat(PEM.labelSize))
    static let sectionTitle = Font.system(size: 12, weight: .bold)
    static let header = Font.system(size: 11, weight: .semibold)
}

/// A collapsible section: the disclosure triangle and bold title, its
/// accessories (an info button, a trash button), then its body; a rule
/// under it, before the next section (P-102).
struct PESection<Content: View>: View {
    var title: String
    var editor: ProjectEditorShellModel
    var accessories: AnyView?
    /// Drawn before the title (a capability card's badge).
    var leading: AnyView?
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    init(_ title: String, editor: ProjectEditorShellModel, accessories: AnyView? = nil, leading: AnyView? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.editor = editor
        self.accessories = accessories
        self.leading = leading
        self.content = content
    }

    var body: some View {
        let c = ShellColors(scheme)
        let collapsed = editor.isCollapsed(title)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(c.chevron)
                    .frame(width: 14, height: 18)
                if let leading { leading }
                Text(verbatim: tr(title)).font(PEFonts.sectionTitle).foregroundStyle(c.label).lineLimit(1)
                if let accessories { accessories }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { editor.toggleSection(title) }
            .accessibilityLabel(tr(title))
            .accessibilityAddTraits(.isButton)
            .shellTarget("pe section \(ProjectEditorShellModel.sectionKey(title))")
            if !collapsed {
                content().padding(.leading, 18)
            }
            Hairline(color: c.separator).padding(.top, 4)
        }
    }
}

/// A form: labels right-aligned in a column, then their controls.
struct PEFormRow<Content: View>: View {
    var label: String
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    init(_ label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        let c = ShellColors(scheme)
        HStack(alignment: .center, spacing: 8) {
            Text(verbatim: tr(label)).font(PEFonts.label).foregroundStyle(c.secondaryLabel).lineLimit(1)
                .frame(width: CGFloat(PEM.labelColumnWidth), alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 22)
    }
}

/// A text field that writes on Return or when it loses the keyboard.
struct PEField: View {
    var text: String
    var placeholder = ""
    var width = CGFloat(PEM.fieldWidth)
    var target: String
    var commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(tr(placeholder), text: $draft)
            .textFieldStyle(.roundedBorder)
            .font(PEFonts.label)
            .frame(width: width)
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { _, new in draft = new }
            .onSubmit { if draft != text { commit(draft) } }
            .onChange(of: focused) { was, now in if was && !now && draft != text { commit(draft) } }
            .shellTarget(target)
    }
}

/// A pop-up: the value, then the up-down chevrons.
struct PEPopUp: View {
    var title: String
    var choices: [String]
    /// A fixed width (the Team pop-up's 271, Host Application's 277).
    var width: CGFloat?
    var target: String
    var choose: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        Menu {
            ForEach(Array(choices.enumerated()), id: \.offset) { pair in
                if pair.element == "—" { Divider() } else { Button(trMixed(pair.element)) { choose(pair.element) } }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: trMixed(title)).font(PEFonts.label).foregroundStyle(c.label).lineLimit(1)
                if width != nil { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(c.secondaryLabel)
            }
            .padding(.horizontal, 8)
            .frame(width: width)
            .frame(height: 20)
            .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.popUpFill) }
        }
        .menuStyle(.borderlessButton)
        .hidingMenuIndicator()
        .fixedSize()
        .shellTarget(target)
    }
}

/// A segmented control with labels as wide as they are (Basic / Customized
/// / All, Combined / Levels, the scopes).
struct PESegmented: View {
    var labels: [String]
    var selection: String
    var target: String
    var choose: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        HStack(spacing: 0) {
            ForEach(labels, id: \.self) { l in
                let on = l == selection
                Text(verbatim: tr(l)).font(PEFonts.label).foregroundStyle(c.label).lineLimit(1).fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 18)
                    .background { if on { RoundedRectangle(cornerRadius: 4, style: .continuous).fill(c.segmentPill) } }
                    .contentShape(Rectangle())
                    .onTapGesture { choose(l) }
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    .shellTarget("\(target) \(l)")
            }
        }
        .padding(1)
        .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.capsuleFill) }
    }
}

/// A filter field with its funnel, in a capsule.
struct PEFilterField: View {
    var text: String
    var width: CGFloat = 180
    var help: String?
    var target: String
    var set: (String) -> Void
    @State private var draft = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)).foregroundStyle(c.tertiaryLabel)
            TextField("Filter", text: $draft)
                .textFieldStyle(.plain)
                .font(PEFonts.label)
                .onChange(of: draft) { _, v in set(v) }
        }
        .padding(.horizontal, 8)
        .frame(width: width, height: 22)
        .background { Capsule(style: .continuous).stroke(c.capsuleStroke, lineWidth: 1) }
        .help(tr(help ?? ""))
        .onAppear { draft = text }
        .shellTarget(target)
    }
}

/// A borderless symbol button (the tables' + / −, trash, info).
struct PEIconButton: View {
    var symbol: String
    var help: String
    var enabled = true
    var target: String
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(c.toolbarIcon).opacity(enabled ? 1 : 0.35)
                .frame(width: 20, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(tr(help))
        .accessibilityLabel(tr(help))
        .shellTarget(target)
    }
}

/// A table cell: a view and the column it sits in.
@MainActor
struct PECell {
    var text: String
    var view: AnyView?
    init(_ text: String) { self.text = text }
    init<V: View>(_ text: String = "", view: V) {
        self.text = text
        self.view = AnyView(view)
    }
}

/// A row of a small table: its item ID (for the selection) and cells.
@MainActor
struct PERow {
    var id: String
    var cells: [PECell]
    var indent: Int = 0
    var bold = false
}

/// A small table without a box: column headers over a line, the rows
/// (a click selects one for "−"), the empty text in the body, then the
/// borderless + / − bar (P-102, P-104).
struct PETable<Add: View>: View {
    var key: String
    var columns: [(title: String, width: CGFloat?)]
    var rows: [PERow]
    var empty: String?
    var editor: ProjectEditorShellModel
    var width = CGFloat(PEM.tableWidth)
    var showsBar = true
    var removeEnabled: Bool?
    var remove: (() -> Void)?
    var rowHeight = CGFloat(PEM.tableRowHeight)
    var headerHeight: CGFloat = 20
    /// Static text beside + / − ("Drag to reorder linked binaries").
    var barNote: String?
    @ViewBuilder var add: () -> Add
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let selected = editor.tableSelection[key]
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.offset) { pair in
                    Text(verbatim: tr(pair.element.title)).font(PEFonts.header).foregroundStyle(c.secondaryLabel).lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(width: pair.element.width, alignment: .leading)
                        .frame(maxWidth: pair.element.width == nil ? .infinity : nil, alignment: .leading)
                }
            }
            .frame(height: headerHeight)
            Hairline(color: c.separator)
            if rows.isEmpty, let empty {
                Text(verbatim: tr(empty)).font(PEFonts.label).foregroundStyle(c.tertiaryLabel)
                    .frame(maxWidth: .infinity, minHeight: CGFloat(PEM.tableRowHeight) * 2)
                    .shellTarget("pe empty \(key)")
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                    let r = pair.element
                    HStack(spacing: 0) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { col in
                            let cell = col.offset < r.cells.count ? r.cells[col.offset] : PECell("")
                            Group {
                                if let v = cell.view {
                                    v
                                } else {
                                    Text(verbatim: cell.text).font(r.bold && col.offset == 0 ? PEFonts.header : PEFonts.label)
                                        .foregroundStyle(c.label).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .padding(.leading, 6 + (col.offset == 0 ? CGFloat(r.indent) * 14 : 0))
                            .padding(.trailing, 6)
                            .frame(width: col.element.width, alignment: .leading)
                            .frame(maxWidth: col.element.width == nil ? .infinity : nil, alignment: .leading)
                        }
                    }
                    .frame(height: rowHeight)
                    .background { if selected == r.id && !r.id.isEmpty { RoundedRectangle(cornerRadius: 4).fill(c.accent.opacity(c.dark ? 0.35 : 0.2)) } }
                    .contentShape(Rectangle())
                    .onTapGesture { editor.selectTableRow(key, r.id.isEmpty ? nil : r.id) }
                    .shellTarget("pe row \(key) \(r.cells.first?.text ?? "")")
                }
            }
            if showsBar {
                HStack(spacing: 2) {
                    add()
                    PEIconButton(symbol: "minus", help: "Remove", enabled: removeEnabled ?? (selected != nil && remove != nil),
                                 target: "pe remove \(key)") { remove?() }
                    if let barNote {
                        Text(verbatim: tr(barNote)).font(PEFonts.label).foregroundStyle(c.secondaryLabel).padding(.leading, 6)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

extension PETable where Add == EmptyView {
    init(key: String, columns: [(title: String, width: CGFloat?)], rows: [PERow], empty: String?, editor: ProjectEditorShellModel,
         width: CGFloat = CGFloat(PEM.tableWidth), showsBar: Bool = false) {
        self.init(key: key, columns: columns, rows: rows, empty: empty, editor: editor, width: width, showsBar: showsBar, removeEnabled: false,
                  remove: nil, add: { EmptyView() })
    }
}

/// A vertical, top-aligned scrolling page of sections.
struct PEPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CGFloat(PEM.sectionSpacing)) { content() }
                .padding(.horizontal, CGFloat(PEM.pageInset))
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }
}
