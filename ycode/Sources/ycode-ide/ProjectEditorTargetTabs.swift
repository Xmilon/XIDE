import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// General (`reference-ui-3.md` §1.4; the macOS `generalView`): Supported
/// Destinations, Minimum Deployments, Identity, Deployment Info, App Icons
/// and Launch Screen, Frameworks, Libraries, and Embedded Content,
/// Development Assets, Supported Intents.
struct ProjectEditorGeneral: View {
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = editor.revision
        PEPage {
            ForEach(editor.generalSections, id: \.self) { title in
                PESection(title, editor: editor, accessories: accessories(title)) { section(title) }
            }
        }
        .shellTarget("pe general")
    }

    func accessories(_ title: String) -> AnyView? {
        guard title == "Minimum Deployments" else { return nil }
        let c = ShellColors(scheme)
        return AnyView(Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(c.secondaryLabel))
    }

    @ViewBuilder
    func section(_ title: String) -> some View {
        switch title {
        case "Supported Destinations":
            PETable(key: title, columns: [("Destination", 260), ("SDK", nil)],
                    rows: editor.destinations.map { PERow(id: $0.name, cells: [PECell($0.name), PECell($0.sdk)]) },
                    empty: nil, editor: editor,
                    remove: { if let d = editor.tableSelection[title] { editor.removeDestination(d) } }) {
                Menu {
                    ForEach(editor.addableDestinations, id: \.self) { d in Button(d) { editor.addDestination(d) } }
                } label: {
                    Image(systemName: "plus").font(.system(size: 12)).frame(width: 20, height: 18)
                }
                .menuStyle(.borderlessButton)
                .hidingMenuIndicator()
                .fixedSize()
                .help("Add a destination")
                .shellTarget("pe add destination")
            }
        case "Minimum Deployments": minimumDeployments
        case "Identity": identity
        case "Deployment Info" where editor.isTestTarget:
            // §4: a test bundle's Deployment Info is the app's Minimum
            // Deployments (the platform's version and "+").
            minimumDeployments
        case "Deployment Info": deploymentInfo
        case "App Icons and Launch Screen":
            appIcons
        case "Frameworks, Libraries, and Embedded Content":
            PETable(key: title, columns: [("Name", CGFloat(PEM.frameworksNameWidth)), ("Embed", CGFloat(PEM.frameworksEmbedWidth))],
                    rows: editor.frameworkRows.map { r in
                        PERow(id: r.name, cells: [PECell(r.name),
                                                  PECell(r.embed, view: PEPopUp(title: r.embed, choices: ProjectEditorShellModel.embedChoices,
                                                                                 target: "pe embed \(r.name)") { _ in })])
                    },
                    empty: ProjectEditorModel.generalEmptyTexts[title], editor: editor,
                    width: CGFloat(PEM.frameworksNameWidth + PEM.frameworksEmbedWidth), removeEnabled: false, remove: nil) {
                PEIconButton(symbol: "plus", help: "Add", enabled: false, target: "pe add framework") {}
            }
        default:
            otherSection(title)
        }
    }

    var minimumDeployments: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(editor.minimumDeployments.enumerated()), id: \.offset) { pair in
                let d = pair.element
                PEFormRow(d.sdk) {
                    PEPopUp(title: d.value.isEmpty ? "—" : d.value, choices: ProjectEditorModel.deploymentVersions, target: "pe deployment \(d.sdk)") {
                        editor.setSetting(d.setting, $0)
                    }
                    if pair.offset == 0 {
                        Menu {
                            ForEach(editor.addableDeploymentSDKs, id: \.self) { s in Button(s) { editor.addDeploymentPlatform(s) } }
                        } label: {
                            Image(systemName: "plus").font(.system(size: 12)).frame(width: 20, height: 18)
                        }
                        .menuStyle(.borderlessButton)
                        .hidingMenuIndicator()
                        .fixedSize()
                        .disabled(editor.addableDeploymentSDKs.isEmpty)
                        .help("Add a platform")
                        .shellTarget("pe add deployment")
                    }
                }
            }
        }
    }

    @ViewBuilder
    var appIcons: some View {
        VStack(alignment: .leading, spacing: 4) {
            PEFormRow("App Icon") {
                PEField(text: editor.resolved("ASSETCATALOG_COMPILER_APPICON_NAME"), placeholder: "AppIcon", target: "pe app icon") {
                    editor.setSetting("ASSETCATALOG_COMPILER_APPICON_NAME", $0)
                }
            }
            PEFormRow("App Icons Source") {
                Toggle("Include all app icon assets", isOn: Binding(get: { editor.resolved("ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS") == "YES" },
                                                                     set: { editor.setSetting("ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS", $0 ? "YES" : "") }))
                    .toggleStyle(.checkbox).font(PEFonts.label)
                    .shellTarget("pe app icons source")
            }
            if editor.hasIOSDestination {
                PEFormRow("Launch Screen File") {
                    PEField(text: editor.resolved("INFOPLIST_KEY_UILaunchStoryboardName"), placeholder: "Storyboard Base Name", target: "pe launch screen") {
                        editor.setSetting("INFOPLIST_KEY_UILaunchStoryboardName", $0)
                    }
                }
            }
        }
    }

    @ViewBuilder
    func otherSection(_ title: String) -> some View {
        switch title {
        case "Testing":
            if let t = editor.testingSection {
                VStack(alignment: .leading, spacing: 4) {
                    PEFormRow("Host Application") {
                        PEPopUp(title: t.hostApplication ?? ProjectEditorModel.noHostApplication, choices: t.choices, width: CGFloat(PEM.hostPopUpWidth),
                                target: "pe host application") {
                            editor.setHostApplication($0)
                        }
                    }
                    if t.showsAllowTestingHostAPIs {
                        PEFormRow("") {
                            Toggle(tr(ProjectEditorModel.allowTestingHostAPIsTitle),
                                   isOn: Binding(get: { t.allowsTestingHostAPIs }, set: { editor.setAllowsTestingHostAPIs($0) }))
                                .toggleStyle(.checkbox).font(PEFonts.label)
                                .disabled(t.hostApplication == nil)
                                .shellTarget("pe allow testing host")
                        }
                    }
                }
            }
        case "Frameworks and Libraries":
            // §4: Name 374 | Embed 151, "−" disabled.
            PETable(key: title, columns: [("Name", CGFloat(PEM.frameworksNameWidth)), ("Embed", CGFloat(PEM.frameworksEmbedWidth))],
                    rows: editor.frameworkRows.map { PERow(id: $0.name, cells: [PECell($0.name), PECell($0.embed)]) },
                    empty: ProjectEditorModel.frameworksAndLibrariesEmptyText, editor: editor,
                    width: CGFloat(PEM.frameworksNameWidth + PEM.frameworksEmbedWidth), removeEnabled: false, remove: nil) {
                PEIconButton(symbol: "plus", help: "Add", enabled: false, target: "pe add framework") {}
            }
        case "Supported Intents":
            PETable(key: title, columns: [("Class Name", nil)], rows: [],
                    empty: ProjectEditorModel.generalEmptyTexts[title], editor: editor, removeEnabled: false, remove: nil) {
                PEIconButton(symbol: "plus", help: "Add supported intent", enabled: false, target: "pe add intent") {}
            }
        default:
            PETable(key: title, columns: [("Name", nil)], rows: [], empty: ProjectEditorModel.generalEmptyTexts[title], editor: editor,
                    removeEnabled: false, remove: nil) {
                PEIconButton(symbol: "plus", help: "Add", enabled: false, target: "pe add \(title)") {}
            }
        }
    }

    /// Identity: App Category, Display Name, Bundle Identifier, Version,
    /// Build; each row's "+" (add the key to Info) or "→" (show the setting).
    var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ProjectEditorModel.identityRows, id: \.setting) { row in
                PEFormRow(row.title) {
                    switch row.title {
                    case "App Category":
                        PEPopUp(title: editor.appCategoryTitle, choices: ["None", "—"] + ProjectEditorModel.appCategories.map(\.title),
                                target: "pe app category") { editor.chooseAppCategory($0) }
                    case "Version", "Build":
                        PEField(text: editor.resolved(row.setting), placeholder: row.title, width: 120, target: "pe identity \(row.title)") {
                            editor.setSetting(row.setting, $0)
                        }
                    default:
                        PEField(text: editor.resolved(row.setting), placeholder: row.title, target: "pe identity \(row.title)") {
                            editor.setSetting(row.setting, $0)
                        }
                    }
                    let inInfo = editor.identityRowInInfo(row)
                    PEIconButton(symbol: inInfo ? "arrow.right.circle" : "plus.circle",
                                 help: inInfo ? "Show \(row.setting) in Build Settings" : "Add \(row.infoKey) to Info",
                                 target: "pe identity accessory \(row.title)") {
                        if inInfo { editor.revealSetting(row.setting) } else { editor.addIdentityKeyToInfo(row) }
                    }
                }
            }
        }
    }

    var deploymentInfo: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(editor.deploymentInfoDevices, id: \.self) { device in
                let on = editor.orientations(device: device)
                PEFormRow("\(device) Orientation") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(ProjectEditorModel.orientations, id: \.value) { o in
                            Toggle(tr(o.title), isOn: Binding(get: { on.contains(o.value) }, set: { editor.setOrientation(o.value, device: device, on: $0) }))
                                .toggleStyle(.checkbox).font(PEFonts.label)
                                .shellTarget("pe orientation \(device) \(o.title)")
                        }
                    }
                }
            }
            PEFormRow("Status Bar Style") {
                PEPopUp(title: "Default", choices: ["Default", "Dark Content", "Light Content"], target: "pe status bar style") { _ in }
                Toggle("Hide during application launch", isOn: Binding(get: { editor.resolved("INFOPLIST_KEY_UIStatusBarHidden") == "YES" },
                                                                        set: { editor.setSetting("INFOPLIST_KEY_UIStatusBarHidden", $0 ? "YES" : "") }))
                    .toggleStyle(.checkbox).font(PEFonts.label)
            }
        }
    }
}

/// Signing & Capabilities (`reference-ui-3.md` §1.5; the macOS
/// `signingView`): "+ Capability" and the All / configuration scope, the
/// Signing section (automatic signing, Team, Bundle Identifier, a box per
/// platform), then the capabilities with their trash buttons.
struct ProjectEditorSigning: View {
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let _ = editor.revision
        PEPage {
            HStack(spacing: 10) {
                Button { editor.showCapabilityLibrary() } label: {
                    Text(verbatim: tr("+ Capability")).font(PEFonts.label)
                }
                .buttonStyle(.bordered)
                .shellTarget("pe add capability")
                PESegmented(labels: editor.signingScopes, selection: editor.signingScope, target: "pe signing scope") { editor.setSigningScope($0) }
            }
            PESection("Signing", editor: editor) {
                VStack(alignment: .leading, spacing: 6) {
                    PEFormRow("") {
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("Automatically manage signing", isOn: Binding(get: { editor.isAutomaticSigning }, set: { editor.setAutomaticSigning($0) }))
                                .toggleStyle(.checkbox).font(PEFonts.label)
                                .shellTarget("pe automatic signing")
                            Text(verbatim: tr(ProjectEditorModel.automaticSigningCaption)).font(.system(size: 10)).foregroundStyle(c.secondaryLabel)
                        }
                    }
                    PEFormRow("Team") {
                        PEPopUp(title: editor.selectedTeam, choices: editor.teamChoices, width: CGFloat(PEM.signingFieldWidth), target: "pe team") { editor.setTeam($0) }
                    }
                    PEFormRow("Bundle Identifier") {
                        PEField(text: editor.signingResolved("PRODUCT_BUNDLE_IDENTIFIER"), placeholder: "Bundle Identifier", width: CGFloat(PEM.signingFieldWidth),
                                target: "pe signing bundle") {
                            editor.setSetting("PRODUCT_BUNDLE_IDENTIFIER", $0)
                        }
                    }
                    ForEach(editor.signingBoxes, id: \.platform) { b in signingBox(b, c) }
                }
            }
            if editor.capabilities.isEmpty {
                Text(verbatim: tr(ProjectEditorModel.emptyCapabilitiesText)).font(PEFonts.label).foregroundStyle(c.secondaryLabel)
                    .shellTarget("pe capabilities empty")
            }
            // P-099: App Sandbox shows its options; the others their keys;
            // service-backed ones carry Ycode's note.
            let options = editor.sandboxOptions
            ForEach(editor.capabilities, id: \.name) { cap in
                PESection(cap.name, editor: editor,
                          accessories: AnyView(PEIconButton(symbol: "trash", help: "Delete capability", target: "pe remove capability \(cap.name)") {
                              editor.removeCapability(cap)
                          }), leading: AnyView(PECapabilityBadge(capability: cap, side: CapabilityBadge.cardSide))) {
                    VStack(alignment: .leading, spacing: 4) {
                        if cap.name == Capability.appSandbox.rawValue {
                            ForEach(CapabilityCatalog.appSandboxOptions, id: \.rawValue) { o in
                                Toggle(tr(o.rawValue), isOn: Binding(get: { options.contains(o) }, set: { editor.setSandboxOption(o, on: $0) }))
                                    .toggleStyle(.checkbox).font(PEFonts.label)
                                    .shellTarget("pe sandbox option \(o.rawValue)")
                            }
                        } else {
                            Text(verbatim: (cap.entitlements.map(\.key) + cap.settings.map(\.name)).joined(separator: ", "))
                                .font(.system(size: 10)).foregroundStyle(c.secondaryLabel)
                        }
                        if let note = cap.serviceNote {
                            Text(verbatim: tr(note)).font(.system(size: 11)).foregroundStyle(c.secondaryLabel)
                                .fixedSize(horizontal: false, vertical: true).frame(width: 520, alignment: .leading)
                                .shellTarget("pe capability service note")
                        }
                    }
                }
            }
        }
        .shellTarget("pe signing")
    }

    func signingBox(_ b: ProjectEditorModel.SigningBox, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: b.platform).font(PEFonts.header).foregroundStyle(c.secondaryLabel)
            VStack(alignment: .leading, spacing: 4) {
                PEFormRow("Provisioning Profile") { Text(verbatim: b.provisioningProfile).font(PEFonts.label).foregroundStyle(c.label) }
                PEFormRow("Signing Certificate") {
                    PEPopUp(title: ProjectEditorModel.certificateSelection(b), choices: ProjectEditorShellModel.certificateTitles(b),
                            target: "pe certificate \(b.platform)") { editor.setSigningCertificate($0, platform: b.platform) }
                        .disabled(!editor.certificateIsEditable(b))
                }
                if !b.status.isEmpty {
                    PEFormRow("Status") {
                        // B7-SIGNBUILD: resolver errors are a red octagon (macOS: xmark.octagon.fill), warnings the triangle.
                        if b.statusIsError {
                            IssueOctagon().fill(c.error).frame(width: 12, height: 12)
                                .overlay { IssueCross().stroke(Color.white, style: StrokeStyle(lineWidth: 1.4, lineCap: .round)).frame(width: 5, height: 5) }
                                .shellTarget("pe signing status error \(b.platform)")
                        } else {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(c.warning)
                        }
                        Text(verbatim: tr(b.status.joined(separator: "\n"))).font(PEFonts.label).foregroundStyle(c.label)
                            .fixedSize(horizontal: false, vertical: true).frame(width: 360, alignment: .leading)
                    }
                }
            }
            .padding(8)
            .background { RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(c.separator, lineWidth: 1) }
        }
        .shellTarget("pe signing box \(b.platform)")
    }
}

/// Info (`reference-ui-3.md` §1.7; the macOS `infoView`): the target
/// properties (Key | Type | Value, containers expand in place), then the
/// collapsed type sections with + / −.
struct ProjectEditorInfo: View {
    var editor: ProjectEditorShellModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let _ = editor.revision
        PEPage {
            PESection(editor.infoSectionTitle, editor: editor) {
                PETable(key: "info", columns: [("Key", 260), ("Type", 100), ("Value", nil)],
                        rows: editor.infoLines.map { line in
                            let keyCell: PECell = line.item.isContainer
                                ? PECell(line.item.key, view: HStack(spacing: 2) {
                                    Image(systemName: line.isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(c.chevron).frame(width: 12)
                                    Text(verbatim: line.item.key).font(PEFonts.label).foregroundStyle(c.label).lineLimit(1)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { editor.toggleInfoKey(line.path) }
                                .help(line.item.rawKey))
                                : PECell(line.item.key)
                            return PERow(id: line.path, cells: [keyCell, PECell(line.item.type), PECell(line.item.value)], indent: line.depth)
                        },
                        empty: nil, editor: editor, width: CGFloat(PEM.wideTableWidth))
            }
            ForEach(editor.infoTypeSections, id: \.key) { s in
                PESection(s.title, editor: editor) {
                    PETable(key: s.key, columns: [("Key", 260), ("Type", 100), ("Value", nil)],
                            rows: editor.infoTypeLines(s.key).map { l in
                                let keyCell: PECell = l.isEntry
                                    ? PECell(l.key, view: HStack(spacing: 2) {
                                        Image(systemName: l.isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(c.chevron).frame(width: 12)
                                        Text(verbatim: l.key).font(PEFonts.label).foregroundStyle(c.label).lineLimit(1)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { editor.toggleInfoEntry(s.key, index: l.index) })
                                    : PECell(l.key)
                                return PERow(id: String(l.index), cells: [keyCell, PECell(l.type), PECell(l.value)], indent: l.isEntry ? 0 : 1)
                            },
                            empty: "No \(ProjectEditorShellModel.sectionKey(s.title))", editor: editor, width: CGFloat(PEM.wideTableWidth),
                            removeEnabled: true, remove: { editor.removeInfoTypeEntry(s.key) }) {
                        PEIconButton(symbol: "plus", help: "Add", target: "pe info add \(s.key)") { editor.addInfoTypeEntry(s.key) }
                    }
                }
            }
        }
        .shellTarget("pe info")
    }
}
