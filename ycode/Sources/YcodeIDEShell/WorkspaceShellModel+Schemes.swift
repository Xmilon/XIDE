import Foundation
import Observation
import YcodeBuild
import YcodeIDECore
import YcodeSubprocess
import YcodeWorkspace

/// The Linux window's scheme sheets (parity inventory L-155, P-114 –
/// P-116): the scheme editor and Manage Schemes, as macOS.
@MainActor
@Observable
public final class SchemeSheetsShellModel {
    /// The scheme editor while it shows.
    public var editor: SchemeEditorShellModel?
    /// Manage Schemes while it shows (over the editor when opened from it).
    public var manage: ManageSchemesModel?
    /// Bumped when Manage Schemes changed something (the sheet redraws).
    public var manageRevision = 0
    /// Where the last action and tab are kept (`SchemeEditorMemory`):
    /// the app's preferences, none in test runs.
    @ObservationIgnored public let defaults: UserDefaults?
    /// The last action and tab (the editor reopens there, also after a
    /// relaunch, P-114).
    public var lastSelection: (action: Int, tab: Int) {
        didSet { SchemeEditorMemory.save(action: lastSelection.action, tab: lastSelection.tab, to: defaults) }
    }

    public init(defaults: UserDefaults? = SchemeEditorMemory.appDefaults) {
        self.defaults = defaults
        lastSelection = SchemeEditorMemory.load(from: defaults) ?? SchemeEditorMemory.initial
    }
}

extension WorkspaceShellModel {
    /// Product ▸ Scheme ▸ Edit Scheme… (⌘<) and the scheme chooser's Edit
    /// Scheme…: the active scheme's editor, autocreated schemes included.
    @discardableResult
    public func showSchemeEditor(named name: String? = nil, action: Int? = nil, tab: Int? = nil) -> SchemeEditorShellModel? {
        guard let s = session.model.schemeForEditing(named: name ?? scheme) else { return nil }
        let sheets = schemeSheets
        // The section and tab last shown in this workspace (B7-F14-SCHEME
        // item 3); test runs keep them per window.
        let workspace = session.model.url.path
        let start = SchemeEditorMemory.start(defaults: sheets.defaults, workspace: workspace, fallback: sheets.lastSelection)
        let e = SchemeEditorShellModel(scheme: s, configurations: session.model.configurationNames,
                                       action: action ?? start.action, tab: tab ?? start.tab)
        e.availableTargets = SchemeEditorSpec.buildableTargets(projects: session.model.projects, container: session.model.url)
        e.runPlatforms = session.model.platforms(scheme: s.name)
        e.schemeNames = session.model.schemeNames
        e.discoveredTests = session.tests
        let model = session.model
        e.testTargetOf = { t in model.targetName(compiling: t.file) ?? URL(fileURLWithPath: t.file).deletingLastPathComponent().lastPathComponent }
        e.containerDirectory = s.url.flatMap { u in
            var c = u
            while !["xcodeproj", "xcworkspace"].contains(c.pathExtension), !c.isRootFolder { c = c.deletingLastPathComponent() }
            return c.isRootFolder ? nil : c.deletingLastPathComponent()
        }
        e.onSelect = { [weak sheets] a, t in
            sheets?.lastSelection = (a, t)
            SchemeEditorMemory.save(action: a, tab: t, to: sheets?.defaults, workspace: workspace)
        }
        e.onClose = { [weak self] _ in self?.schemeSheets.editor = nil }
        e.onSwitchScheme = { [weak self, weak e] name in
            guard let self else { return }
            self.showSchemeEditor(named: name, action: e?.action, tab: e?.tab)
        }
        e.onManage = { [weak self] in self?.showManageSchemes() }
        e.onAutocreatedSaved = { [weak self] _ in self?.reloadSchemeNamesFromDisk() }
        e.onDuplicate = { [weak self] _ in self?.reloadSchemeNamesFromDisk() }
        sheets.editor = e
        return e
    }

    /// Product ▸ Scheme ▸ Manage Schemes… and the chooser's Manage Schemes….
    @discardableResult
    public func showManageSchemes() -> ManageSchemesModel? {
        guard containerKind != .package else { return nil }
        let m = ManageSchemesModel(model: session.model)
        schemeSheets.manage = m
        return m
    }

    /// Manage Schemes' Close: the toolbar lists the shown schemes in order.
    public func closeManageSchemes() {
        schemeSheets.manage = nil
        let names = session.model.visibleSchemeNames()
        if !names.isEmpty || session.model.kind != .package { session.model.schemeNames = names }
        setSchemeNames(session.model.schemeNames)
        if let s = scheme, !names.contains(s) { scheme = names.first }
    }

    /// Manage Schemes' Edit…: the selected scheme's editor (Manage
    /// Schemes closes first).
    public func editManagedScheme() {
        guard let s = schemeSheets.manage?.selectedScheme else { return }
        closeManageSchemes()
        schemeSheets.editor = nil
        showSchemeEditor(named: s.name)
    }

    /// Manage Schemes' +: the New Scheme sheet.
    public func newSchemeFromManage() {
        closeManageSchemes()
        showNewScheme()
    }

    /// Re-reads the scheme names after a scheme file was written: files
    /// and autocreated schemes, in order, the hidden ones left out.
    func reloadSchemeNamesFromDisk() {
        let names = session.model.shownSchemeNames()
        if !names.isEmpty { session.model.schemeNames = names }
        setSchemeNames(session.model.schemeNames)
    }
}

#if os(Windows)
extension WorkspaceShellModel {
    /// Lists these destination groups in place of the ones the workspace opened
    /// with (ShellRemoteRun+TV.swift has the version for simulator hosts).
    public func replaceDestinationGroups(_ groups: [DestinationGroup]) {
        session.model.destinationGroups = groups
        destinations = groups.flatMap(\.destinations)
        destination = destinations.first
    }
}
#endif
