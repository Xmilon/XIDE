// xtool.yml, the file that makes a Swift package an iPhone app. The keys are
// xtool's (https://xtool.sh, MIT). Only the YAML that such a file needs is
// read: maps, lists and plain or quoted values.

import Foundation

public struct AppManifest: Equatable, Sendable {
    public struct Extension: Equatable, Sendable {
        public var product: String
        public var bundleID: String?
        public var infoPath: String
        public var resources: [String] = []
        public var entitlementsPath: String?
    }

    public var bundleID: String?
    public var orgID: String?
    public var product: String?
    public var infoPath: String?
    public var entitlementsPath: String?
    public var iconPath: String?
    public var resources: [String] = []
    public var extensions: [Extension] = []

    public init(_ text: String) throws {
        guard case .map(let m) = try YAML.parse(text) else { throw IOSKitError("xtool.yml is empty.") }
        func one(_ m: [String: YAML], _ key: String) throws -> String? {
            switch m[key] {
            case nil: nil
            case .text(let s): s
            default: throw IOSKitError("xtool.yml: \u{201C}\(key)\u{201D} must be one value.")
            }
        }
        func list(_ m: [String: YAML], _ key: String) throws -> [YAML] {
            switch m[key] {
            case nil: []
            case .list(let l): l
            default: throw IOSKitError("xtool.yml: \u{201C}\(key)\u{201D} must be a list.")
            }
        }
        func texts(_ m: [String: YAML], _ key: String) throws -> [String] {
            try list(m, key).map { if case .text(let s) = $0 { s } else { throw IOSKitError("xtool.yml: \u{201C}\(key)\u{201D} must be a list of paths.") } }
        }
        guard try one(m, "version") == "1" else { throw IOSKitError("xtool.yml: XIDE reads version 1.") }
        bundleID = try one(m, "bundleID")
        orgID = try one(m, "orgID")
        guard bundleID != nil || orgID != nil else { throw IOSKitError("xtool.yml must have a bundleID or an orgID.") }
        product = try one(m, "product")
        infoPath = try one(m, "infoPath")
        entitlementsPath = try one(m, "entitlementsPath")
        iconPath = try one(m, "iconPath")
        if let iconPath, !iconPath.hasSuffix(".png") { throw IOSKitError("xtool.yml: the icon must be a .png file.") }
        resources = try texts(m, "resources")
        extensions = try list(m, "extensions").map {
            guard case .map(let e) = $0, let product = try one(e, "product"), let info = try one(e, "infoPath") else {
                throw IOSKitError("xtool.yml: each extension needs a product and an infoPath.")
            }
            return Extension(product: product, bundleID: try one(e, "bundleID"), infoPath: info, resources: try texts(e, "resources"),
                             entitlementsPath: try one(e, "entitlementsPath"))
        }
    }
}

enum YAML: Equatable {
    case text(String), list([YAML]), map([String: YAML])

    static func parse(_ text: String) throws -> YAML {
        var lines: [(number: Int, indent: Int, text: String)] = []
        for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            let content = withoutComment(line).trimmingCharacters(in: .whitespaces)
            if content.isEmpty || content == "---" { continue }
            lines.append((i + 1, line.prefix { $0 == " " }.count, content))
        }
        guard !lines.isEmpty else { return .map([:]) }
        var at = 0
        let value = try block(&lines, &at, lines[0].indent)
        guard at == lines.count else { throw problem(lines[at].number) }
        return value
    }

    static func problem(_ line: Int) -> IOSKitError { IOSKitError("XIDE cannot read line \(line) of xtool.yml.") }

    static func withoutComment(_ line: String) -> String {
        var quote: Character?, last: Character = " "
        for i in line.indices {
            let c = line[i]
            if let q = quote { if c == q { quote = nil } }
            else if c == "\"" || c == "'", " [,-:".contains(last) { quote = c }
            else if c == "#", last == " " || last == "\t" { return String(line[..<i]) }
            last = c
        }
        return line
    }

    private static func block(_ lines: inout [(number: Int, indent: Int, text: String)], _ at: inout Int, _ indent: Int) throws -> YAML {
        var list: [YAML] = [], map: [String: YAML] = [:]
        let isList = lines[at].text == "-" || lines[at].text.hasPrefix("- ")
        while at < lines.count, lines[at].indent >= indent {
            let l = lines[at]
            guard l.indent == indent else { throw problem(l.number) }
            guard (l.text == "-" || l.text.hasPrefix("- ")) == isList else {
                if isList { break }   // a list may stand at the indent of its key; the next key ends it
                throw problem(l.number)
            }
            if isList {
                let rest = l.text.dropFirst().drop { $0 == " " }
                if rest.isEmpty {
                    at += 1
                    guard at < lines.count, lines[at].indent > indent else { throw problem(l.number) }
                    list.append(try block(&lines, &at, lines[at].indent))
                } else if key(String(rest)) != nil {
                    // "- key: value": a map that starts on the line of its dash.
                    lines[at] = (l.number, indent + l.text.count - rest.count, String(rest))
                    list.append(try block(&lines, &at, lines[at].indent))
                } else {
                    list.append(try value(String(rest), l.number))
                    at += 1
                }
                continue
            }
            guard let (name, rest) = key(l.text), map[name] == nil else { throw problem(l.number) }
            at += 1
            if !rest.isEmpty {
                map[name] = try value(rest, l.number)
            } else if at < lines.count, lines[at].indent > indent || lines[at].indent == indent && lines[at].text.hasPrefix("- ") {
                map[name] = try block(&lines, &at, lines[at].indent)
            }
        }
        return isList ? .list(list) : .map(map)
    }

    private static func key(_ s: String) -> (String, String)? {
        guard let m = s.wholeMatch(of: /([A-Za-z_][A-Za-z0-9_]*):(?:\s+(.*))?/) else { return nil }
        return (String(m.1), String(m.2 ?? "").trimmingCharacters(in: .whitespaces))
    }

    private static func value(_ s: String, _ line: Int) throws -> YAML {
        if s.hasPrefix("["), s.hasSuffix("]") {
            let inner = s.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            return .list(inner.isEmpty ? [] : try inner.split(separator: ",").map { try value($0.trimmingCharacters(in: .whitespaces), line) })
        }
        for q in ["\"", "'"] where s.hasPrefix(q) {
            let inner = s.dropFirst().dropLast()
            guard s.count > 1, s.hasSuffix(q), !inner.contains(q), !inner.contains("\\") else { throw problem(line) }
            return .text(String(inner))
        }
        guard let c = s.first, !"[]{}&*!|>%@`,?".contains(c) else { throw problem(line) }
        return .text(s)
    }
}
