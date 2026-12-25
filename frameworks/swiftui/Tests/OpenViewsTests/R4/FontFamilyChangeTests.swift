import Testing
import OVText
@testable import SwiftUICore

struct FontFamilyChangeTests {
    /// XIDE's Jack theme sets code in JetBrains Mono while the app runs:
    /// texts already measured are measured again with the new face.
    @Test func textFollowsAChangeOfFamily() {
        let catalog = FontCatalog()
        catalog.addBundledFonts()
        let measurer = TypesetTextMeasurer(fonts: CatalogFontProvider(catalog: catalog))
        let code = ResolvedText("let x = 1", font: TextFont(size: 100, design: .monospaced))
        let before = measurer.measure(code, proposal: .unspecified)
        catalog.setFamilies(["JetBrains Mono"], for: .monospaced)
        #expect(catalog.face(for: FontRequest(design: .monospaced))?.familyName == "JetBrains Mono")
        #expect(measurer.measure(code, proposal: .unspecified).firstBaseline != before.firstBaseline)
        catalog.setFamilies(["No Such Font", "Noto Sans Mono"], for: .monospaced)
        #expect(measurer.measure(code, proposal: .unspecified).firstBaseline == before.firstBaseline)
    }
}
