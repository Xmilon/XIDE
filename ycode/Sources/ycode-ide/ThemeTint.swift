import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// What a theme gives the windows around the editor
/// (`EditorTheme.chrome`, `accent` and `picture`).
final class ThemeTint: Equatable, Sendable {
    /// The chrome colour less the grey it stands for (`ShellColors.content`, 38).
    let cast: DarkCast
    let accent: Color?
    /// Drawn behind the project window (`ThemeBackdrop`).
    let picture: Image?
    private let source: [String?]

    /// Nil when `theme` leaves the windows as they are. `known` is given
    /// back while nothing changed, so that its picture is read once.
    @MainActor static func of(_ theme: EditorTheme, known: ThemeTint? = nil) -> ThemeTint? {
        guard let chrome = ThemeColor(hex: theme.chrome) else { return nil }
        // Only a name: a theme from somewhere else reaches no other folder.
        let file = theme.picture.map { Preferences.shared.themesDirectory.appendingPathComponent(($0 as NSString).lastPathComponent) }
        let date = file.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
        let source = [theme.chrome, theme.accent, file?.path, date.map { "\($0.timeIntervalSince1970)" }]
        if let known, known.source == source { return known }
        return ThemeTint(chrome: chrome, accent: ThemeColor(hex: theme.accent), picture: date == nil ? nil : file, source: source)
    }

    private init(chrome c: ThemeColor, accent: ThemeColor?, picture: URL?, source: [String?]) {
        cast = DarkCast(red: Double(c.red) - 38, green: Double(c.green) - 38, blue: Double(c.blue) - 38)
        self.accent = accent?.color
        self.picture = picture.flatMap { try? Data(contentsOf: $0) }.flatMap { Image(encoded: $0) }
        self.source = source
    }

    static func == (a: ThemeTint, b: ThemeTint) -> Bool { a === b }

    /// A dark window's colour (components 0–255) in the theme.
    func color(_ r: Double, _ g: Double, _ b: Double) -> Color { cast.color(r, g, b) }
}

/// The theme's picture, filling the project window under its panes.
struct ThemeBackdrop: View {
    var body: some View {
        if let picture = ShellPreferences.shared.tint?.picture {
            picture.resizable().scaledToFill()
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension ShellColors {
    var hasPicture: Bool { theme?.picture != nil }

    /// A pane or bar of the project window: tinted glass over the theme's
    /// picture, else `color`.
    func glass(_ color: Color) -> Color { hasPicture ? color.opacity(0.6) : color }

    /// The editor's background: the theme's picture itself, else its colour.
    func editorBackground(_ palette: SourcePalette) -> Color { hasPicture ? .clear : palette.background.color }
}
