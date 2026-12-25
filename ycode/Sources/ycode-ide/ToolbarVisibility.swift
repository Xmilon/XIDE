import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// View ▸ Show / Hide Toolbar (⌥⌘T) on Linux (beta 7, B7-CARRY), as the
/// macOS window hides its `NSToolbar`: the four toolbar bands (navigator,
/// center, inspector, and the band a slide pins to the window) give way to
/// one empty title-bar band for the window buttons, and the columns start
/// under it (`WorkspaceChrome.topBandHeight`).
///
/// OpenViews draws the window buttons centred on the window's title-bar
/// band and moves the window on presses there; the band follows the
/// toolbar through `WindowControls.titleBarHeight` (52 shown, 32 hidden).
@MainActor
enum ShellTitleBar {
    #if !os(macOS)
    /// Sets the window's title-bar band height (the buttons' centre and the
    /// move area follow).
    static var setHeight: ((WindowControls?, CGFloat) -> Void)? = { $0?.titleBarHeight = $1 }
    #else
    static let setHeight: ((Never?, CGFloat) -> Void)? = nil
    #endif

    /// The band at the top of each column now.
    static func bandHeight(toolbarShown: Bool) -> CGFloat {
        guard !toolbarShown, setHeight != nil else { return CGFloat(WorkspaceChrome.toolbarHeight) }
        return CGFloat(WorkspaceChrome.titleBarHeightWithoutToolbar)
    }
}

/// The empty band shown in place of a column's toolbar while the toolbar
/// is hidden.
struct HiddenToolbarBand: View {
    /// Points less than the band (the columns' bands are one point shorter
    /// than the center's: the separator under them).
    var inset: CGFloat = 0

    var body: some View {
        Color.clear
            .frame(height: ShellTitleBar.bandHeight(toolbarShown: false) - inset)
            .shellTarget("hidden toolbar band")
    }
}

#if !os(macOS)
/// Keeps the window's title-bar band in step with the toolbar.
struct TitleBarFollowsToolbar: ViewModifier {
    var model: WorkspaceShellModel
    @Environment(\.windowControls) private var windowControls

    func body(content: Content) -> some View {
        content
            .onChange(of: model.isToolbarShown) { _, shown in
                ShellTitleBar.setHeight?(windowControls, shown ? CGFloat(WorkspaceChrome.toolbarHeight)
                                                                : ShellTitleBar.bandHeight(toolbarShown: false))
            }
    }
}
#else
struct TitleBarFollowsToolbar: ViewModifier {
    var model: WorkspaceShellModel
    func body(content: Content) -> some View { content }
}
#endif
