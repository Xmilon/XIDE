import Foundation
import Testing
import YcodeIDECore

struct BuiltInThemesTests {
    /// WCAG relative luminance.
    func luminance(_ c: ThemeColor) -> Double {
        func f(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.redFraction) + 0.7152 * f(c.greenFraction) + 0.0722 * f(c.blueFraction)
    }

    @Test func everyThemeIsCompleteAndReadable() throws {
        #expect(Set(EditorTheme.builtIns.map(\.name)).count == EditorTheme.builtIns.count)
        for t in EditorTheme.builtIns.dropFirst() {   // the first uses system colours
            let back = try #require(ThemeColor(hex: t.background)), text = try #require(ThemeColor(hex: t.foreground))
            for hex in [t.selection, t.currentLine, t.consoleBackground, t.consoleText] + t.tokens.values.map(Optional.some) {
                #expect(ThemeColor(hex: hex) != nil, "\(t.name): \(hex ?? "nil")")
            }
            for hex in [t.chrome, t.accent] where hex != nil { #expect(ThemeColor(hex: hex) != nil, "\(t.name): \(hex ?? "nil")") }
            for key in t.tokens.keys { #expect(SourceTokenizer.Kind(rawValue: key) != nil, "\(t.name): \(key)") }
            let a = luminance(back), b = luminance(text)
            #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4, "\(t.name): text is hard to read")
        }
    }
}
