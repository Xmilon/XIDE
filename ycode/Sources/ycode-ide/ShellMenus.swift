import SwiftUI
import YcodeBuild
import YcodeIDECore
import YcodeIDEShell

/// The menu bar (`specs/ide/menus.md`): the AppKit IDE's menus from the
/// core's `CommandTable` — Ycode, File, Edit, View, Find, Navigate, Editor,
/// Product, Debug, Integrate, Window, Help — with the same items, order,
/// separators, submenus, titles (dynamic ones through `MenuTitles`) and
/// shortcuts. What each item shows and does is `ShellMenuModel`'s (the
/// menu-bar parity test reads the same model). The toolkit keeps its own
/// Undo, Redo and pasteboard items (they act on the focused text), Quit and
/// the window list; alternates (shown while ⌥ is held) are left out.
struct ShellMenus: Commands {
    var app: ShellAppModel

    init(app: ShellAppModel) {
        self.app = app
        // Edit ▸ Paste ▸ Paste and Paste and Preserve Formatting read the
        // clipboard through the model's hook (P-213).
        MenuCoverage.readClipboard = { ShellClipboard.string }
    }

    /// Edit-menu actions the toolkit's own items perform.
    static let toolkitEditActions = ShellMenuModel.toolkitEditActions

    static func items(_ menu: String) -> [MenuItemSpec] {
        CommandTable.menus.first { $0.0 == menu }?.1 ?? []
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            MenuSpecItems(app: app, items: Self.items("Ycode").filter { if case .command(let c) = $0 { return c.action != "terminate:" }; return true })
        }
        CommandGroup(replacing: .appVisibility) {}
        CommandGroup(replacing: .newItem) { MenuSpecItems(app: app, items: Self.items("File")) }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .printItem) {}
        CommandGroup(after: .textEditing) {
            MenuSpecItems(app: app, items: Self.items("Edit").filter {
                if case .command(let c) = $0 { return !ShellMenuModel.toolkitEditActions.contains(c.action) }
                return true
            })
        }
        CommandGroup(replacing: .toolbar) {}
        CommandGroup(replacing: .sidebar) { MenuSpecItems(app: app, items: Self.items("View")) }
        CommandMenu("Find") { MenuSpecItems(app: app, items: Self.items("Find")) }
        CommandMenu("Navigate") { MenuSpecItems(app: app, items: Self.items("Navigate")) }
        // The focused editor's own Editor menu (property list, asset catalog;
        // with no editor, the first block, P-006).
        CommandMenu("Editor") { EditorMenuItems(app: app) }
        CommandMenu("Product") { MenuSpecItems(app: app, items: Self.items("Product")) }
        CommandMenu("Debug") { MenuSpecItems(app: app, items: Self.items("Debug")) }
        CommandMenu("Integrate") { MenuSpecItems(app: app, items: Self.items("Integrate")) }
        CommandGroup(replacing: .windowSize) { MenuSpecItems(app: app, items: Self.items("Window")) }
        CommandGroup(replacing: .help) { MenuSpecItems(app: app, items: Self.items("Help")) }
    }
}

/// The Editor menu's items. A view of its own, so that only it follows the
/// focused editor and not the whole menu bar.
struct EditorMenuItems: View {
    var app: ShellAppModel
    var body: some View { MenuSpecItems(app: app, items: ShellMenuModel.items("Editor", app: app)) }
}

/// Menu items from the core's table (recursively for submenus).
struct MenuSpecItems: View {
    var app: ShellAppModel
    var items: [MenuItemSpec]
    #if !os(macOS)
    @Environment(\.isClosedMenu) private var isClosedMenu
    #endif

    var body: some View {
        #if !os(macOS)
        // The menu bar has about 500 items and nearly all follow the
        // workspace: built while closed, each click would build them again.
        if isClosedMenu { MenuSpecShortcuts(app: app, items: items) } else { MenuSpecRows(app: app, items: items) }
        #else
        MenuSpecRows(app: app, items: items)
        #endif
    }
}

#if !os(macOS)
/// The shortcuts of a closed menu's commands, submenus included.
struct MenuSpecShortcuts: View {
    var app: ShellAppModel
    var items: [MenuItemSpec]
    @Environment(\.openSettings) private var openSettings
    @Environment(\.windowControls) private var windowControls
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Settings ▸ Shortcuts: a changed shortcut registers them again.
        let _ = ShellPreferences.shared.revision
        CommandShortcuts(Self.commands(items).compactMap { c in
            guard let shortcut = ShellShortcut(command: KeyBindings.effective(c))?.keyboardShortcut else { return nil }
            return .init(shortcut, isEnabled: { [app] in
                let pass = ShellMenuModel.Pass(app)
                return !ShellMenuModel.shown([.command(c)], in: pass).isEmpty && ShellMenuModel.isEnabled(c, in: pass)
            }, action: { [app, openSettings, windowControls, openWindow] in
                MenuCommandRow.perform(c, app: app, openSettings: openSettings, windowControls: windowControls, openWindow: openWindow)
            })
        })
    }

    static func commands(_ items: [MenuItemSpec]) -> [MenuCommand] {
        items.flatMap { i -> [MenuCommand] in
            switch i {
            case .command(let c): return c.isAlternate ? [] : [c]
            case .submenu(_, let sub): return commands(sub)
            default: return []
            }
        }
    }
}
#endif

/// The rows of an open menu.
struct MenuSpecRows: View {
    var app: ShellAppModel
    var items: [MenuItemSpec]
    #if !os(macOS)
    @Environment(\.windowControls) private var windowControls
    #endif

    var body: some View {
        // Settings ▸ Shortcuts: a changed shortcut rebuilds the items.
        let _ = ShellPreferences.shared.revision
        // The menu context and Integrate's state, once for this menu's items.
        let pass = ShellMenuModel.Pass(app)
        ForEach(Array(ShellMenuModel.shown(items, in: pass).enumerated()), id: \.offset) { pair in
            view(pair.element, pass)
        }
    }

    /// The menu has glyph rows (P-013): every title then starts after the
    /// glyph column, as AppKit lays the menu out.
    var reservesGlyph: Bool { ShellMenuModel.reservesGlyph(items) }

    func view(_ spec: MenuItemSpec, _ pass: ShellMenuModel.Pass) -> AnyView {
        switch spec {
        case .separator:
            return AnyView(Divider())
        case .label(let t):
            return AnyView(Button(tr(t)) {}.disabled(true))
        case .submenu(let title, let sub):
            // Product ▸ Destination (P-014): headings, versions, Incompatible (DestinationMenuItems.swift).
            if title == "Destination", let w = app.workspace {
                return AnyView(Menu { DestinationMenuItems(app: app, model: w, items: sub) } label: { MenuItemLabel(title: title, symbol: nil, reservesGlyph: reservesGlyph) })
            }
            return AnyView(Menu {
                if title == "Scheme", let w = app.workspace {
                    ForEach(w.schemes, id: \.self) { s in Button(s) { w.scheme = s } }
                    if !w.schemes.isEmpty { Divider() }
                }
                // File ▸ Open Recent: the recent workspaces, newest first
                // (same-named ones with their folder), then Clear Menu.
                if title == "Open Recent" {
                    ForEach(Array(zip(app.recent, RecentProjects.menuTitles(app.recent)).enumerated()), id: \.offset) { pair in
                        Button(pair.element.1) { app.open(path: pair.element.0.path) }
                    }
                    if !app.recent.isEmpty { Divider() }
                }
                MenuSpecItems(app: app, items: ShellMenuModel.submenuItems(title, sub, app: app))
            } label: {
                MenuItemLabel(title: title, symbol: nil, reservesGlyph: reservesGlyph)
            }.disabled(sub.isEmpty))
        case .command(let c):
            let title = windowTitle(c) ?? ShellMenuModel.title(c, in: pass)
            return AnyView(MenuCommandRow(app: app, command: c, title: title, symbol: ShellMenuModel.symbol(c), reservesGlyph: reservesGlyph,
                                          shortcut: ShellShortcut(command: KeyBindings.effective(c))?.keyboardShortcut,
                                          isEnabled: ShellMenuModel.isEnabled(c, in: pass), isOn: ShellMenuModel.checked(c, app: app)))
        }
    }

    /// The full-screen item's title from the menu's window ("Exit Full
    /// Screen" while it is full screen); nil for other items.
    func windowTitle(_ c: MenuCommand) -> String? {
        #if !os(macOS)
        guard c.action == "toggleWorkspaceFullScreen:" else { return nil }
        return MenuCoverage.fullScreenTitle(windowControls?.isFullScreen ?? false)
        #else
        return nil
        #endif
    }
}

/// A menu item's title, after its glyph (OpenViews' own artwork) or an empty
/// glyph column.
struct MenuItemLabel: View {
    var title: String
    var symbol: String?
    var reservesGlyph: Bool

    /// The glyph column's width (AppKit's menu image size).
    static let glyphWidth: CGFloat = 16

    var body: some View {
        if reservesGlyph {
            Label {
                Text(tr(title))
            } icon: {
                if let symbol { Image(systemName: symbol).frame(width: Self.glyphWidth) } else { Color.clear.frame(width: Self.glyphWidth, height: 1) }
            }
        } else {
            Text(tr(title))
        }
    }
}

/// One command's item. No stored closures: the toolkit never finds two
/// closures equal, so with one, every item of the menu bar would be built
/// again after each click in the window.
struct MenuCommandRow: View {
    var app: ShellAppModel
    var command: MenuCommand
    var title: String
    var symbol: String?
    var reservesGlyph: Bool
    var shortcut: KeyboardShortcut?
    var isEnabled: Bool
    /// The checkmark; nil for items without one.
    var isOn: Bool?
    @Environment(\.openSettings) private var openSettings
    #if !os(macOS)
    /// The menu's window (OpenViews round 2): full screen, zoom, minimise, raise.
    @Environment(\.windowControls) private var windowControls
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        let label = MenuItemLabel(title: title, symbol: symbol, reservesGlyph: reservesGlyph)
        if let isOn {
            Toggle(isOn: Binding(get: { isOn }, set: { _ in perform(command) })) { label }
                .keyboardShortcut(shortcut)
                .disabled(!isEnabled)
        } else {
            Button { perform(command) } label: { label }
                .keyboardShortcut(shortcut)
                .disabled(!isEnabled)
        }
    }

    func perform(_ c: MenuCommand) {
        #if !os(macOS)
        Self.perform(c, app: app, openSettings: openSettings, windowControls: windowControls, openWindow: openWindow)
        #else
        Self.perform(c, app: app, openSettings: openSettings)
        #endif
    }

    #if !os(macOS)
    static func perform(_ c: MenuCommand, app: ShellAppModel, openSettings: OpenSettingsAction, windowControls: WindowControls?, openWindow: OpenWindowAction) {
        switch c.action {
        // View ▸ Enter / Exit Full Screen and the Window menu's window items
        // (P-213, OpenViews round 2).
        case "toggleWorkspaceFullScreen:": windowControls?.toggleFullScreen()
        case "performMiniaturize:": windowControls?.minimize()
        case "performZoom:": windowControls?.zoom()
        case "arrangeInFront:": windowControls?.bringToFront()
        // Edit ▸ Format ▸ Show Fonts / Show Colors and Ycode ▸ Show All
        // (owner decision 17): the toolkit's panels; this app's minimised
        // windows back. Hide Others stays disabled (no back end allows it).
        case "orderFrontFontPanel:": openWindow(id: FontPanelWindow.id)
        case "orderFrontColorPanel:": openWindow(id: ColorPanelWindow.id)
        case "unhideAllApplications:": ApplicationWindows.showAll()
        default: perform(c, app: app, openSettings: openSettings)
        }
    }
    #endif

    /// The view layer's own actions (`ShellAppModel.viewLayerActions`),
    /// else the model's.
    static func perform(_ c: MenuCommand, app: ShellAppModel, openSettings: OpenSettingsAction) {
        switch c.action {
        case "showSettings:": openSettings()
        case "chooseTheme:":
            ShellSettingsModel.shared.select(.appearance)
            openSettings()
        case "showBehaviorsSettings:":
            ShellSettingsModel.shared.select(.behaviors)
            openSettings()
        // Window ▸ Downloads: Settings ▸ Components (B6-TABS, P-034, L-011).
        case "showDownloads:":
            ShellSettingsModel.shared.select(.components)
            openSettings()
        default: ShellMenuModel.perform(c, app: app)
        }
    }
}
