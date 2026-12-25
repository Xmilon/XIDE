import Foundation
import YcodeIDECore
import YcodeStrings

/// The interface's language (Settings ▸ General ▸ Language). The models keep
/// their texts in English, because texts are also identifiers (menu actions,
/// shell targets, comparisons, tests); a view passes a text through
/// `L10n.text` where it draws it. The table is
/// `<language>.lproj/Localizable.strings` (English text = Italian text); in
/// English there is no table and every text comes back unchanged.
public enum L10n {
    /// The table in use; nil in English. Set once at launch.
    public nonisolated(unsafe) private(set) static var table: StringsTable?

    /// Reads the table of the language in effect. `directories`: where the
    /// `.lproj` folders may be (a build folder and an installed copy both keep
    /// SwiftPM's resource folder next to the binary).
    @MainActor
    public static func start(directories: [URL], preference: Preferences.Language = Preferences.shared.language,
                             environment: [String: String] = ProcessInfo.processInfo.environment) {
        let code = language(preference, environment: environment)
        table = code == "en" ? nil : directories.lazy.compactMap {
            StringsTable(contentsOf: $0.appendingPathComponent("\(code).lproj/Localizable.strings"))
        }.first
        table?.missingLog = environment["XIDE_L10N_LOG"]
    }

    /// "en" or "it": the choice, or the first of the desktop's languages Ycode has.
    public static func language(_ preference: Preferences.Language, environment: [String: String]) -> String {
        switch preference {
        case .english: return "en"
        case .italian: return "it"
        case .system:
            let locale = ["LC_ALL", "LC_MESSAGES", "LANG"].lazy.compactMap { environment[$0] }.first { !$0.isEmpty } ?? "C"
            // gettext's rule: LANGUAGE counts only outside the C locale.
            guard locale != "C", locale != "POSIX", !locale.hasPrefix("C.") else { return "en" }
            let wanted = (environment["LANGUAGE"] ?? "").split(separator: ":").map(String.init) + [locale]
            return wanted.map { String($0.prefix { $0 != "_" && $0 != "-" && $0 != "." }) }.first { ["en", "it"].contains($0) } ?? "en"
        }
    }

    /// `english` as the interface shows it.
    public static func text(_ english: String) -> String { named(table?.text(english) ?? english) }

    /// Stored names (the theme "Ycode Dusk") and texts merged from the project
    /// XIDE is based on still say "Ycode"; the interface shows this app's
    /// name. Credits, Ycode's version, file names and paths keep theirs.
    public static func named(_ text: String) -> String {
        guard text.utf8.count <= 1200, text.contains("Ycode"), !text.contains("Ycode contributors"), !text.contains("based on Ycode"), !text.contains("basato su Ycode") else { return text }
        return text.replacing(/(^|[^\w\/.\-])Ycode(?! \d|[\w\/\-]|\.\w)/) { "\($0.1)\(ProductIdentity.name)" }
    }

    /// Only whole entries of the table: for lists that mix interface words
    /// with names of the user's (a name never fits a pattern such as "Open %@").
    public static func word(_ english: String) -> String { table?.word(english) ?? english }
}

/// A strings table looked up by finished English text. A key with `%@`
/// ("Close “%@”") also matches texts the models have already filled in; the
/// matched parts go into the translation as they are, except where it has
/// `%^@`, which marks a part that is itself an interface word.
public final class StringsTable: @unchecked Sendable {
    private struct Pattern {
        var parts: [[UInt8]]
        var weight: Int
        var value: String
    }

    private var entries: [String: String] = [:]
    private var patterns: [Pattern] = []
    private let lock = NSLock()
    private var cache: [String: String] = [:]
    private var logged: Set<String> = []
    /// A file that gets every text without a translation, one per line
    /// (`XIDE_L10N_LOG`): finds what ycode/Tools/l10n cannot see.
    var missingLog: String?

    public convenience init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url), let entries = try? StringsFile.parse(data) else { return nil }
        self.init(Dictionary(entries.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 }))
    }

    public init(_ table: [String: String]) {
        for (key, value) in table {
            let parts = key.components(separatedBy: "%@").map { $0.replacingOccurrences(of: "%%", with: "%") }
            if parts.count == 1 {
                entries[parts[0]] = value.replacingOccurrences(of: "%%", with: "%")
            } else if parts.contains(where: Self.hasWord) {
                patterns.append(Pattern(parts: parts.map { Array($0.utf8) }, weight: parts.reduce(0) { $0 + $1.utf8.count }, value: value))
            }
        }
        // The most specific pattern wins; the value makes the order stable.
        patterns.sort { ($0.weight, $1.value) > ($1.weight, $0.value) }
    }

    private static func hasWord(_ s: String) -> Bool {
        var run = 0
        for c in s.unicodeScalars {
            run = c.properties.isAlphabetic ? run + 1 : 0
            if run == 2 { return true }
        }
        return false
    }

    public func word(_ s: String) -> String? { entries[s] ?? decorated(s) { entries[$0] } }

    public func text(_ s: String) -> String? {
        // Longer texts are documents and logs, not interface.
        guard !s.isEmpty, s.utf8.count <= 1200 else { return nil }
        if let exact = entries[s] { return exact }
        lock.lock()
        defer { lock.unlock() }
        if let known = cache[s] { return known }
        let found = path(s) ?? decorated(s) { entries[$0] } ?? lookUp(s) ?? decorated(s, lookUp) ?? parts(s)
        if found == nil { logMissing(s) }
        if cache.count > 4000 { cache.removeAll() }
        cache[s] = found ?? s
        return found
    }

    private func lookUp(_ s: String) -> String? { entries[s] ?? matched(s) }

    /// "✓ Title", "Title:" and spaces around a title.
    private func decorated(_ s: String, _ find: (String) -> String?) -> String? {
        let lead = s.prefix { "✓•+ \n".contains($0) }
        let rest = s.dropFirst(lead.count)
        let tail = String(rest.reversed().prefix { ": \n".contains($0) }.reversed())
        guard !lead.isEmpty || !tail.isEmpty, rest.count > tail.count else { return nil }
        return find(String(rest.dropLast(tail.count))).map { lead + $0 + tail }
    }

    /// The steps of a menu path ("View ▸ Navigators"), when all are entries.
    private func path(_ s: String) -> String? {
        let all = s.components(separatedBy: " ▸ ")
        let new = all.compactMap { entries[$0] }
        return all.count > 1 && new.count == all.count ? new.joined(separator: " ▸ ") : nil
    }

    /// The lines of a text, each on its own.
    private func parts(_ s: String) -> String? {
        let all = s.components(separatedBy: "\n")
        guard all.count > 1 else { return nil }
        let new = all.map { $0.isEmpty ? nil : lookUp($0) ?? decorated($0, lookUp) }
        guard new.contains(where: { $0 != nil }) else { return nil }
        return zip(all, new).map { $1 ?? $0 }.joined(separator: "\n")
    }

    private func matched(_ s: String) -> String? {
        let text = Array(s.utf8)
        for p in patterns {
            guard text.count >= p.weight, text.starts(with: p.parts[0]), let args = Self.arguments(text, p.parts) else { continue }
            return fill(p.value, args)
        }
        return nil
    }

    /// What stands at the placeholders between `parts`; nil when they do not fit.
    private static func arguments(_ text: [UInt8], _ parts: [[UInt8]]) -> [String]? {
        guard let last = parts.last, text.count >= last.count, text[(text.count - last.count)...].elementsEqual(last) else { return nil }
        let end = text.count - last.count
        var at = parts[0].count, out: [String] = []
        guard at <= end else { return nil }
        for part in parts.dropFirst().dropLast() {
            var i = at
            while i + part.count <= end, !text[i..<(i + part.count)].elementsEqual(part) { i += 1 }
            guard i + part.count <= end else { return nil }
            out.append(String(decoding: text[at..<i], as: UTF8.self))
            at = i + part.count
        }
        out.append(String(decoding: text[at..<end], as: UTF8.self))
        // "Remove %@" is not "Remove " with nothing after it.
        return out.contains { !$0.isEmpty } ? out : nil
    }

    /// `%@`, `%2$@`, `%^@`, `%2$^@` and `%%`.
    private func fill(_ format: String, _ args: [String]) -> String {
        var out = "", next = 0
        var rest = Substring(format)
        while let percent = rest.firstIndex(of: "%") {
            out += rest[..<percent]
            rest = rest[rest.index(after: percent)...]
            if rest.first == "%" { out += "%"; rest = rest.dropFirst(); continue }
            var index = next
            let digits = rest.prefix { $0.isNumber }
            if let n = Int(digits), rest.dropFirst(digits.count).first == "$" {
                index = n - 1
                rest = rest.dropFirst(digits.count + 1)
            }
            let isWord = rest.first == "^"
            if isWord { rest = rest.dropFirst() }
            guard rest.first == "@" else { out += "%"; continue }
            rest = rest.dropFirst()
            next = index + 1
            guard args.indices.contains(index) else { continue }
            out += isWord ? lookUp(args[index]) ?? decorated(args[index], lookUp) ?? args[index] : args[index]
        }
        return out + rest
    }

    private func logMissing(_ s: String) {
        guard let missingLog, Self.hasWord(s), logged.insert(s).inserted else { return }
        try? logged.sorted().joined(separator: "\n").write(toFile: missingLog, atomically: true, encoding: .utf8)
    }
}
