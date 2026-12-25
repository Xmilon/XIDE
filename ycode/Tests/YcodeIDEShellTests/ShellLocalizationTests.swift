import Foundation
import Testing
import YcodeIDECore
@testable import YcodeIDEShell

/// The Italian table's lookups (ShellLocalization.swift). That every text has
/// an entry is ycode/Tools/l10n/check-italian.py's check.
@Suite struct ShellLocalizationTests {
    let table = StringsTable([
        "Close": "Chiudi", "Build": "Compila", "Close %@": "Chiudi %@", "Close Tab %@": "Chiudi la scheda %@",
        "%@ of %@": "%2$@: %1$@", "No %@ Data": "Nessun dato: %^@", "%@ file": "%@ documento", "%@ files": "%@ documenti", "100%%": "100%%",
    ])

    @Test func finishedTextsFindTheirEntry() {
        #expect(table.text("Close") == "Chiudi")
        #expect(table.text("Close main.swift") == "Chiudi main.swift")
        #expect(table.text("Close Tab a") == "Chiudi la scheda a")   // the more specific key
        #expect(table.text("3 of 7") == "7: 3")
        #expect(table.text("1 file") == "1 documento")
        #expect(table.text("2 files") == "2 documenti")
        #expect(table.text("100%") == "100%")
        #expect(table.text("Something else") == nil)
    }

    @Test func partsAndDecorations() {
        #expect(table.text("\u{2713} Close:") == "\u{2713} Chiudi:")
        #expect(StringsTable(["Test %@": "Prova di %@", "Test Name": "Nome"]).text("Test Name:") == "Nome:")
        #expect(table.text("Close\nBuild") == "Chiudi\nCompila")
        #expect(table.text("Close \u{25B8} Build") == "Chiudi \u{25B8} Compila")
        #expect(table.text("No Build Data") == "Nessun dato: Compila")   // %^@: an interface word
        #expect(table.text("Close Build") == "Chiudi Build")             // %@: a name, as it is
    }

    @Test func namesMatchNoPattern() {
        #expect(table.word("Close main.swift") == nil)
        #expect(table.word("Close") == "Chiudi")
    }

    @Test func systemLanguage() {
        func system(_ e: [String: String]) -> String { L10n.language(.system, environment: e) }
        #expect(system(["LANG": "it_IT.UTF-8"]) == "it")
        #expect(system(["LANG": "de_DE.UTF-8"]) == "en")
        #expect(system(["LANG": "en_US.UTF-8", "LANGUAGE": "it:en"]) == "it")
        #expect(system(["LANG": "C.UTF-8", "LANGUAGE": "it"]) == "en")
        #expect(system(["LANG": "it_IT.UTF-8", "LC_ALL": "en_GB.UTF-8"]) == "en")
        #expect(system([:]) == "en")
        #expect(L10n.language(.english, environment: ["LANG": "it_IT.UTF-8"]) == "en")
        #expect(L10n.language(.italian, environment: [:]) == "it")
    }

    @Test func theShippedTable() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/ycode-ide/Languages/it.lproj/Localizable.strings").standardized
        let it = try #require(StringsTable(contentsOf: url))
        #expect(it.text("Settings\u{2026}") == "Impostazioni\u{2026}")
        #expect(it.text("Close \u{201C}main.swift\u{201D}")?.contains("main.swift") == true)
        #expect(it.text("Line Endings") == "Fine riga")   // not "Line %@"
        #expect(it.text("2 Tests, 1 Failing") == "2 test, non riusciti: 1")
    }

    @Test func theInterfaceSaysXIDEAndKeepsCreditsAndFiles() {
        #expect(L10n.named("Welcome to Ycode") == "Welcome to XIDE" && L10n.named("Ycode") == "XIDE")
        #expect(L10n.named("Quit Ycode. Let agents use Ycode's tools") == "Quit XIDE. Let agents use XIDE's tools")
        for same in ["Copyright the Ycode contributors", "XIDE is based on Ycode.", "Version 0.2.0 (Ycode 1.0.0-beta.7)", "Open Ycode.swift", "~/Ycode/a", "/srv/Ycode", "YcodeKit", "Ycode-1"] { #expect(L10n.named(same) == same) }
    }

    /// New texts say XIDE themselves: the string literals of the interface and
    /// its models, and the Italian table. Kept: stored names and version lines.
    @Test func noTextSaysYcode() throws {
        let kept = ["(Ycode ", "\"Ycode Default\"", "\"Ycode Paper\"", "\"Ycode Dusk\"", "\"Ycode High Contrast\"", "\"Ycode.", "Ycode Test", "name=Ycode Simulator",
                    "contains(\"Ycode\")", "Ycode(?!"]
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardized
        var files = 0
        for folder in ["YcodeIDEShell", "ycode-ide", "YcodeUI", "YcodeIDECore"] {
            let all = try #require(FileManager.default.enumerator(at: sources.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let url as URL in all where ["swift", "strings"].contains(url.pathExtension) {
                files += 1
                var inBlock = false   // """ … """, where "#" starts a script's comment
                for (n, line) in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                    let start = line.drop { $0 == " " }
                    let comment = start.hasPrefix(inBlock ? "#" : "//") || start.hasPrefix("/*")
                    if line.components(separatedBy: "\"\"\"").count % 2 == 0 { inBlock.toggle() }
                    guard !comment, line.contains("Ycode"), let code = line.components(separatedBy: " // ").first else { continue }
                    #expect(L10n.named(code) == code || kept.contains { code.contains($0) }, "\(url.lastPathComponent):\(n + 1) says Ycode")
                }
            }
        }
        #expect(files > 100)
    }
}
