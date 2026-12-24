import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// Project ▸ Info (`reference-ui-3.md` §1.11; the macOS `projectInfoView`):
/// Configurations (a disclosure row per configuration, + duplicates, −
/// removes), "Use [config] for command-line builds", Parallelize; then
/// Localizations (+ / − / Set Default in the table's bar, P-106) and Use
/// Base Internationalization.
struct ProjectEditorProjectInfo: View {
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let _ = editor.revision
        let info = editor.projectInfo
        PEPage {
            PESection("Configurations", editor: editor) {
                VStack(alignment: .leading, spacing: 8) {
                    PETable(key: "Configurations", columns: [("    Name", 338), ("Based on Configuration File", 296)],
                            rows: editor.configurationLines.map { l in
                                let first: PECell = l.isConfiguration
                                    ? PECell(l.title, view: HStack(spacing: 2) {
                                        Image(systemName: l.isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(c.chevron).frame(width: 12)
                                        Text(verbatim: l.title).font(PEFonts.label).foregroundStyle(c.label)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { editor.toggleConfiguration(l.name) })
                                    : PECell(l.title)
                                return PERow(id: l.isConfiguration ? l.name : "", cells: [first, PECell(l.detail)], indent: l.isConfiguration ? 0 : 1)
                            },
                            empty: nil, editor: editor, width: 634,
                            remove: { if let n = editor.tableSelection["Configurations"] { editor.removeConfiguration(n) } },
                            rowHeight: 19) {
                        Menu {
                            ForEach(info.configurations, id: \.self) { n in
                                Button("Duplicate \u{201C}\(n)\u{201D} Configuration") { editor.duplicateConfiguration(n) }
                            }
                        } label: {
                            Image(systemName: "plus").font(.system(size: 12)).frame(width: 20, height: 18)
                        }
                        .menuStyle(.borderlessButton)
                        .hidingMenuIndicator()
                        .fixedSize()
                        .shellTarget("pe add configuration")
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: tr("Use")).font(PEFonts.label).foregroundStyle(c.label)
                        PEPopUp(title: info.commandLineConfiguration ?? info.configurations.first ?? "", choices: info.configurations,
                                target: "pe command line configuration") { editor.setCommandLineConfiguration($0) }
                            .help("Building this project with the xcodebuild command-line tool will build this configuration by default.")
                        Text(verbatim: tr("for command-line builds")).font(PEFonts.label).foregroundStyle(c.label)
                    }
                    // §4: the checkbox's title, then a grey suffix.
                    HStack(spacing: 4) {
                        Toggle(tr(ProjectEditorShellModel.parallelizeParts.title),
                               isOn: Binding(get: { info.parallelizeCommandLine }, set: { editor.setParallelizeCommandLine($0) }))
                            .toggleStyle(.checkbox).font(PEFonts.label)
                            .shellTarget("pe parallelize")
                        Text(verbatim: tr(ProjectEditorShellModel.parallelizeParts.suffix)).font(PEFonts.label).foregroundStyle(c.secondaryLabel)
                    }
                }
            }
            PESection("Localizations", editor: editor) {
                VStack(alignment: .leading, spacing: 8) {
                    PETable(key: "Localizations", columns: [("Localization", 233), ("Default", 53), ("Resources", 348)],
                            rows: editor.localizationRows.map { r in
                                PERow(id: r.code, cells: [PECell(r.name), PECell(r.isDefault ? ProjectEditorModel.defaultLocalizationMark : ""),
                                                          PECell(r.resources)])
                            },
                            empty: nil, editor: editor, width: 634, removeEnabled: editor.canRemoveSelectedLocalization,
                            remove: { if let code = editor.tableSelection["Localizations"] { editor.removeLocalization(code) } }) {
                        Menu {
                            ForEach(editor.addableLocalizations, id: \.code) { l in Button(l.title) { editor.addLocalization(l.code) } }
                        } label: {
                            Image(systemName: "plus").font(.system(size: 12)).frame(width: 20, height: 18)
                        }
                        .menuStyle(.borderlessButton)
                        .hidingMenuIndicator()
                        .fixedSize()
                        .shellTarget("pe add localization")
                        // P-106: Set Default in the table's bar.
                        Button { if let code = editor.tableSelection["Localizations"] { editor.setDevelopmentRegion(code) } } label: {
                            Text(verbatim: tr("Set Default")).font(PEFonts.label)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(editor.canSetSelectedLocalizationDefault ? c.label : c.tertiaryLabel)
                        .disabled(!editor.canSetSelectedLocalizationDefault)
                        .padding(.horizontal, 4)
                        .shellTarget("pe set default localization")
                    }
                    Toggle("Use Base Internationalization", isOn: Binding(get: { info.usesBaseInternationalization },
                                                                          set: { editor.setUsesBaseInternationalization($0) }))
                        .toggleStyle(.checkbox).font(PEFonts.label)
                        .help("Choosing this option moves the interface files from the development region into the Base localization folder.")
                        .shellTarget("pe base internationalization")
                }
            }
        }
        .shellTarget("pe project info")
    }
}

/// Project ▸ Package Dependencies (`reference-ui-3.md` §1.12): "Packages
/// (N items)", Name | Location | Dependency Rule, "Add packages here",
/// + (the Add Package sheet) / −.
struct ProjectEditorPackages: View {
    var editor: ProjectEditorShellModel

    var body: some View {
        let _ = editor.revision
        let rows = editor.packageRows
        PEPage {
            PESection(ProjectEditorModel.packagesHeader(count: rows.count), editor: editor) {
                PETable(key: "Packages", columns: [("Name", 160), ("Location", 300), ("Dependency Rule", nil)],
                        rows: rows.map { PERow(id: $0.id, cells: [PECell($0.name), PECell($0.location), PECell($0.rule)]) },
                        empty: ProjectEditorModel.packagesEmptyText, editor: editor, width: CGFloat(PEM.wideTableWidth),
                        remove: { if let id = editor.tableSelection["Packages"] { editor.removePackage(id) } }) {
                    PEIconButton(symbol: "plus", help: "Add a package", target: "pe add package") { editor.showAddPackage() }
                }
            }
        }
        .shellTarget("pe packages")
    }
}

/// The New Target sheet (L-152): the template chooser (platform tabs,
/// filter, the grid), then "Choose options for your new target:" with
/// Product Name and, for a test bundle, Target to be Tested; Cancel,
/// Previous, Next / Finish, as the New File sheet's (720 × 480).
struct ProjectEditorNewTargetSheet: View {
    @Bindable var sheet: NewTargetShellModel
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme
    @FocusState private var nameFocused: Bool

    typealias M = TemplateChooserMetrics

    var body: some View {
        let c = ShellColors(scheme)
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: tr(sheet.heading)).font(.system(size: CGFloat(M.headingSize))).foregroundStyle(c.label)
            Group {
                if sheet.isOptionsStep { options(c) } else { chooser(c) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let e = sheet.error { Text(verbatim: tr(e)).font(.system(size: 11)).foregroundStyle(c.error) }
            HStack(spacing: 8) {
                Button("Cancel") { editor.cancelNewTarget() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered).shellTarget("new target cancel")
                Spacer()
                Button("Previous") { sheet.previous() }.disabled(!sheet.isPreviousEnabled).buttonStyle(.bordered).shellTarget("new target previous")
                Button { sheet.next() } label: { Text(verbatim: tr(sheet.nextTitle)).frame(minWidth: 72) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .frame(width: 96)
                    .disabled(!sheet.isNextEnabled)
                    .shellTarget("new target next")
            }
        }
        .padding(.top, 14)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(width: CGFloat(M.sheetWidth), height: CGFloat(M.sheetHeight))
        .background(c.content)
        .shellTarget("new target sheet")
    }

    func chooser(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PlatformTabs(tabs: sheet.tabs, selection: sheet.platform) { sheet.setPlatform($0) }
                    .shellTarget("new target tabs")
                Spacer(minLength: 8)
                TextField("Filter", text: Binding(get: { sheet.filter }, set: { sheet.setFilter($0) }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: CGFloat(M.filterWidth))
                    .shellTarget("new target filter")
            }
            TemplateGrid(sections: sheet.sections, selectedKey: sheet.selected?.title, key: \.title,
                         select: { sheet.select($0.title) }, choose: { _ in sheet.next() })
                .shellTarget("new target grid")
        }
    }

    func options(_ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: CGFloat(M.rowSpacing)) {
            row("Product Name:", c) {
                TextField("", text: $sheet.productName).textFieldStyle(.roundedBorder).frame(width: CGFloat(M.fieldWidth))
                    .focused($nameFocused)
                    .onSubmit { if sheet.isNextEnabled { sheet.next() } }
                    .shellTarget("new target name")
            }
            if sheet.asksForHost {
                row("Target to be Tested:", c) {
                    Picker("", selection: Binding(get: { sheet.hostTarget ?? "None" }, set: { sheet.hostTarget = $0 == "None" ? nil : $0 })) {
                        ForEach(sheet.hostTargets.isEmpty ? ["None"] : sheet.hostTargets, id: \.self) { Text(verbatim: trMixed($0)).tag($0) }
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: CGFloat(M.fieldWidth), height: CGFloat(M.rowHeight))
                    .shellTarget("new target host")
                }
            }
        }
        .padding(.top, CGFloat(M.optionsTop))
        .frame(maxWidth: .infinity)
        .onAppear { nameFocused = true }
    }

    func row<V: View>(_ label: String, _ c: ShellColors, @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: CGFloat(M.labelGap)) {
            Text(verbatim: tr(label)).font(.system(size: 13)).foregroundStyle(c.label)
                .frame(width: CGFloat(M.labelColumnWidth), alignment: .trailing)
            content()
        }
        .frame(height: CGFloat(M.rowHeight))
    }
}

/// The capability library (P-098, P-099; `workflows-observed.md` §5):
/// 681 × 504 with a top bar (a filter glyph, the untitled "Capabilities"
/// search with the caret on open, "Switch to Icon View" and "Hide
/// Details"), the 272-pt list of 48-pt rows with the first row selected,
/// the 370-pt detail pane (image, bold centred title, left-aligned
/// description) and the error banner. Return in the search or a double
/// click adds; Escape closes. A panel inside the workspace window
/// (`CapabilityLibraryLayer.swift`, owner decision 2026-12-15).
struct ProjectEditorCapabilityLibrary: View {
    var library: CapabilityLibraryShellModel
    var editor: ProjectEditorShellModel
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme
    private typealias M = ProjectEditorSheetMetrics

    var body: some View {
        let c = ShellColors(scheme)
        let dark = scheme == .dark
        let divider = dark ? M.rgb(0x4D4D4E) : c.separator
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 17)).foregroundStyle(c.secondaryLabel)
                    .frame(width: M.libraryGlyphSize, height: M.libraryGlyphSize)
                // The field shows the library's filter (kept between openings).
                TextField(tr(library.title), text: Binding(get: { library.filter }, set: { library.setFilter($0) }))
                    .textFieldStyle(.plain).font(.system(size: M.librarySearchFontSize))
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .onSubmit { if library.add() { editor.closeCapabilityLibrary() } }
                    .frame(height: M.librarySearchHeight)
                    .shellTarget("capability filter")
                Toggle(isOn: Binding(get: { library.showsIconView }, set: { library.showsIconView = $0 })) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 12))
                }
                .toggleStyle(.button).buttonStyle(.plain).frame(width: M.libraryToggleSize, height: M.libraryToggleSize)
                .help(tr(CapabilityLibraryShellModel.iconViewHelp))
                .shellTarget("capability icon view")
                Toggle(isOn: Binding(get: { library.hidesDetails }, set: { library.hidesDetails = $0 })) {
                    Image(systemName: "sidebar.right").font(.system(size: 12))
                }
                .toggleStyle(.button).buttonStyle(.plain).frame(width: M.libraryToggleSize, height: M.libraryToggleSize)
                .help(tr(CapabilityLibraryShellModel.hideDetailsHelp))
                .shellTarget("capability hide details")
                // Escape closes it (no visible Cancel in the reference).
                Button("") { editor.closeCapabilityLibrary() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain).frame(width: 0, height: 0).opacity(0)
            }
            .padding(.horizontal, 8)
            Rectangle().fill(divider).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(library.items, id: \.name) { cap in
                            let on = library.selected == cap
                            let added = library.isPresent(cap) || !cap.canAdd
                            // A multicolour badge; the selection is the
                            // rounded fill inset 10 pt (§5), not the accent:
                            // the text and the badge keep their colours.
                            HStack(spacing: 8) {
                                PECapabilityBadge(capability: cap, side: CapabilityBadge.rowSide)
                                    .frame(width: M.libraryRowIconWidth, height: M.libraryRowIconHeight)
                                Text(verbatim: cap.name).font(.system(size: 13))
                                    .foregroundStyle(added ? c.secondaryLabel : c.label)
                                    .lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 4)
                            .frame(height: M.libraryRowHeight - 4)
                            .background {
                                if on {
                                    RoundedRectangle(cornerRadius: CGFloat(CapabilityCatalog.selectionCornerRadius), style: .continuous)
                                        .fill(M.rgb(Int(CapabilityCatalog.selectionFill(dark: dark))))
                                        .shellTarget("capability selection")
                                }
                            }
                            .padding(.vertical, 2)
                            .padding(.horizontal, M.librarySelectionInset)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { library.selected = cap; if library.add(cap) { editor.closeCapabilityLibrary() } }
                            .onTapGesture { library.selected = cap }
                            .shellTarget("capability \(cap.name)")
                        }
                    }
                }
                .frame(width: M.libraryListWidth)
                .overlay {
                    // The filter matches nothing (§5).
                    if library.items.isEmpty {
                        Text(verbatim: tr(CapabilityCatalog.noMatchesText)).font(.system(size: CGFloat(CapabilityCatalog.noMatchesFontSize)))
                            .foregroundStyle(c.secondaryLabel)
                            .shellTarget("capability no matches")
                    }
                }
                if !library.hidesDetails {
                    Rectangle().fill(dark ? M.rgb(0x4C4C4D) : c.separator).frame(width: 1)
                    VStack(alignment: .leading, spacing: 8) {
                        if let s = library.selected {
                            PECapabilityBadge(capability: s, side: CapabilityBadge.detailSide)
                                .frame(width: M.libraryImageWidth, height: M.libraryImageHeight).frame(maxWidth: .infinity)
                            Text(verbatim: s.name).font(.system(size: CGFloat(CapabilityCatalog.detailTitleSize), weight: .bold)).foregroundStyle(c.label)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                                .shellTarget("capability title")
                            // The description, left-aligned under the centred title.
                            Text(verbatim: tr(CapabilityCatalog.detailText(s))).font(.system(size: 12)).foregroundStyle(c.secondaryLabel)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .shellTarget("capability description")
                            if let note = s.serviceNote {
                                Text(verbatim: tr(note)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .shellTarget("capability service note")
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, CGFloat(CapabilityCatalog.detailPadding))
                    .padding(.top, 20)
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            if let e = library.error ?? library.addError.map({ [$0] }) {
                Rectangle().fill(dark ? M.rgb(0x4C4C4E) : c.separator).frame(height: 1)
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(c.warning)
                        .frame(width: M.libraryGlyphSize, height: M.libraryGlyphSize)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(e.enumerated()), id: \.offset) { pair in
                            Text(verbatim: pair.element).font(.system(size: 11, weight: pair.offset == 0 ? .bold : .regular)).foregroundStyle(c.label)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .shellTarget("capability error")
            }
        }
        .frame(width: CGFloat(M.libraryWidth), height: CGFloat(M.libraryHeight))
        .background(dark ? M.rgb(0x383839) : c.content)
        .shellTarget("capability library")
    }
}

/// The Add Package sheet: the location, the dependency rule and its
/// versions, then (after Add Package fetched it) the products to link and
/// the target; Cancel, Add Package.
struct ProjectEditorAddPackageSheet: View {
    @Bindable var sheet: AddPackageShellModel
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: tr("Add Package Dependency")).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
            TextField("Package URL or local path", text: $sheet.location).textFieldStyle(.roundedBorder).frame(width: 440)
                .disabled(sheet.fetchedProducts != nil)
                .shellTarget("add package location")
            HStack(spacing: 6) {
                Text(verbatim: tr("Dependency Rule:")).font(.system(size: 12)).foregroundStyle(c.label)
                PEPopUp(title: sheet.rule.title, choices: AddPackageShellModel.Rule.allCases.map(\.title), target: "add package rule") { t in
                    if let r = AddPackageShellModel.Rule.allCases.first(where: { $0.title == t }) { sheet.setRule(r) }
                }
                TextField("", text: $sheet.value).textFieldStyle(.roundedBorder).frame(width: 120)
                if sheet.rule == .range {
                    Text(verbatim: tr("to")).font(.system(size: 12)).foregroundStyle(c.label)
                    TextField("", text: $sheet.upper).textFieldStyle(.roundedBorder).frame(width: 120)
                }
            }
            if let products = sheet.fetchedProducts {
                Text(verbatim: tr("Choose package products:")).font(.system(size: 12)).foregroundStyle(c.label)
                ForEach(products, id: \.self) { p in
                    Toggle(p, isOn: Binding(get: { sheet.checkedProducts.contains(p) },
                                            set: { if $0 { sheet.checkedProducts.insert(p) } else { sheet.checkedProducts.remove(p) } }))
                        .toggleStyle(.checkbox)
                }
                HStack(spacing: 6) {
                    Text(verbatim: tr("Add to Target:")).font(.system(size: 12)).foregroundStyle(c.label)
                    PEPopUp(title: sheet.target, choices: sheet.targets, target: "add package target") { sheet.target = $0 }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if let e = sheet.error { Text(verbatim: tr(e)).font(.system(size: 11)).foregroundStyle(c.error).lineLimit(2) }
                Spacer()
                Button("Cancel") { editor.cancelAddPackage() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                Button(tr(sheet.addTitle)) { Task { _ = await sheet.add() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!sheet.canAdd)
                    .shellTarget("add package add")
            }
        }
        .padding(20)
        .frame(width: 620, height: 380)
        .background(c.content)
        .shellTarget("add package sheet")
    }
}

/// The capability library's size (P-099: ≈ 680 × 500).
enum ProjectEditorSheetMetrics {
    /// The capability library (`workflows-observed.md` §5).
    static let libraryWidth = CapabilityCatalog.panelSize.width
    static let libraryHeight = CapabilityCatalog.panelSize.height
    static let libraryGlyphSize: CGFloat = 34
    static let librarySearchHeight = CGFloat(CapabilityCatalog.searchFieldSize.height)
    /// The search's "large grey placeholder": open best-evidence size.
    static let librarySearchFontSize: CGFloat = 20
    static let libraryToggleSize: CGFloat = 18
    static let libraryListWidth = CGFloat(CapabilityCatalog.listWidth)
    static let libraryRowHeight = CGFloat(CapabilityCatalog.rowHeight)
    static let libraryRowIconWidth = CGFloat(CapabilityCatalog.rowIconWidth)
    static let libraryRowIconHeight: CGFloat = 24
    static let librarySelectionInset = CGFloat(CapabilityCatalog.selectionInset)
    static let libraryImageWidth = CGFloat(CapabilityCatalog.detailImageSize.width)
    static let libraryImageHeight = CGFloat(CapabilityCatalog.detailImageSize.height)

    /// A dark-appearance colour the reference was observed with.
    static func rgb(_ v: Int) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// A capability's multicolour badge (`CapabilityBadge`, B7-F14-SETTINGS
/// item 6): the symbol in white on a rounded square of its colour, as the
/// macOS `CapabilityBadgeView` draws it.
struct PECapabilityBadge: View {
    var capability: CapabilityDefinition
    var side: Double

    var body: some View {
        let b = CapabilityCatalog.badge(capability)
        let rgb = Color(red: Double((b.color >> 16) & 0xFF) / 255, green: Double((b.color >> 8) & 0xFF) / 255, blue: Double(b.color & 0xFF) / 255)
        ZStack {
            RoundedRectangle(cornerRadius: CGFloat(side * CapabilityBadge.cornerFraction), style: .continuous).fill(rgb)
            Image(systemName: ProjectEditorMetrics.capabilitySymbol(capability))
                .font(.system(size: CGFloat(side * CapabilityBadge.glyphFraction * 0.8), weight: .semibold))
                .foregroundStyle(Color.white)
        }
        .frame(width: CGFloat(side), height: CGFloat(side))
    }
}
