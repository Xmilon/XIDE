import Foundation
import YcodeSigning
import YcodeSubprocess

/// The work behind `ProductSigner.sign` (specs/ide/signing.md §10).
struct ProductSigningStep {
    let request: ProductSigningRequest
    let environment: ProductSigningEnvironment
    let digests: SigningDigests
    /// Stop after the resolver (`ProductSigner.resolve`).
    var resolveOnly = false

    var s: [String: String] { request.settings }
    func setting(_ k: String) -> String { s[k] ?? "" }
    func yes(_ k: String) -> Bool { ["YES", "yes", "true", "1"].contains(setting(k)) }

    var product: URL { request.product.standardizedFileURL }
    var targetName: String { s["TARGET_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? product.deletingPathExtension().lastPathComponent }
    var projectName: String { s["PROJECT_NAME"] ?? "" }
    var projectDir: String { s["PROJECT_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? s["SRCROOT"] ?? FileManager.default.currentDirectoryPath }
    var sdk: String { s["SDK_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? s["PLATFORM_NAME"] ?? "macosx" }
    var platform: SigningPlatform { SigningPlatform(sdk: sdk, variant: s["SDK_VARIANT"]) }

    func run() -> ProductSigningResult {
        if setting("CODE_SIGNING_ALLOWED") == "NO" { return ProductSigningResult(status: .skipped) }
        var identity = setting("CODE_SIGN_IDENTITY")
        // swift-build signs every simulator product ad hoc (signing.md §1).
        if platform.isSimulator && !identity.isEmpty { identity = "-" }
        if identity.isEmpty {
            if yes("CODE_SIGNING_REQUIRED") && !platform.isMac && !platform.isSimulator {
                return failed([SigningIssue(.error, "Code signing is required for product type '\(productTypeName)' in SDK '\(sdk)'. Choose a signing certificate in the Signing & Capabilities editor.")])
            }
            return ProductSigningResult(status: .skipped)
        }
        guard resolveOnly || FileManager.default.fileExists(atPath: product.path) else {
            return failed([SigningIssue(.error, "\(product.path): No such file or directory")])
        }
        var issues: [SigningIssue] = []
        let projectEntitlements: Entitlements?
        do { projectEntitlements = try entitlements() } catch {
            return failed([SigningIssue(.error, "\(error)")])
        }
        let signingRequest = SigningRequest(
            targetName: targetName, identity: identity, style: setting("CODE_SIGN_STYLE") == "Manual" ? .manual : .automatic,
            team: s["DEVELOPMENT_TEAM"], bundleIdentifier: bundleIdentifier,
            profileSpecifier: setting("PROVISIONING_PROFILE_SPECIFIER"), profileUUID: setting("PROVISIONING_PROFILE"),
            profileSupport: profileSupport, projectEntitlements: projectEntitlements, sdk: sdk, sdkVariant: s["SDK_VARIANT"],
            supportsEntitlements: supportsEntitlements, productType: setting("PRODUCT_TYPE"),
            signingRequiresTeam: yes("CODE_SIGNING_REQUIRES_TEAM"), debuggable: request.debuggable)
        let r = ProvisioningResolver.resolve(signingRequest, environment: environment.signing)
        issues += r.warnings.map { SigningIssue(.warning, $0) }
        guard r.errors.isEmpty, let hash = r.identityHash else {
            return failed(issues + r.errors.map { SigningIssue(.error, $0) })
        }
        let prefixes = ["AppIdentifierPrefix": r.appIdentifierPrefix ?? "", "TeamIdentifierPrefix": r.teamIdentifierPrefix ?? ""]
        let signed = Self.expand(r.signedEntitlements, prefixes)
        let simulated = Self.expand(r.simulatedEntitlements, prefixes)
        let (flags, flagIssues) = Self.flags(otherFlags: setting("OTHER_CODE_SIGN_FLAGS"), hardenedRuntime: yes("ENABLE_HARDENED_RUNTIME"))
        issues += flagIssues
        if resolveOnly {
            return ProductSigningResult(status: .signed, identityName: r.identityName ?? (hash == "-" ? ProvisioningResolver.adHocName : hash),
                                        identityHash: hash, profile: r.profile, signedEntitlements: signed, simulatedEntitlements: simulated,
                                        issues: issues)
        }
        if platform.isSimulator, !simulated.isEmpty, let exe = mainExecutable, !MachOSections.hasSection(at: exe, segment: "__TEXT", section: "__entitlements") {
            issues.append(SigningIssue(.warning, "\"\(targetName)\" was linked without its simulator entitlements (__TEXT,__entitlements); the simulator reads them there, so keychain and app group calls may fail. Build with code signing allowed, or link the entitlements with -sectcreate __TEXT __entitlements."))
        }
        var profileData: Data?
        if let path = r.profile?.path {
            guard let d = FileManager.default.contents(atPath: path) else {
                return failed(issues + [SigningIssue(.error, "Provisioning profile \"\(r.profile?.name ?? path)\" cannot be read at \(path).")])
            }
            profileData = d
        }
        let name = r.identityName ?? (hash == "-" ? ProvisioningResolver.adHocName : hash)
        var result = ProductSigningResult(status: .signed, identityName: name, identityHash: hash, profile: r.profile,
                                          signedEntitlements: signed, simulatedEntitlements: simulated)
        do {
            var signer: (any CodeSignatureSigner)?
            if hash != "-" {
                let chosen = environment.signing.identities().first { $0.hash == hash } ?? SigningIdentity(hash: hash, name: name)
                signer = try environment.loadSigner(chosen)
                if signer == nil {
                    guard let tool = environment.codesignTool else {
                        return failed(issues + [SigningIssue(.error, "No private key for the signing certificate \"\(name)\" was found. Import the identity in Settings \u{203A} Accounts \u{203A} Manage Certificates.")])
                    }
                    let (items, command) = try signWithCodesign(tool: tool, hash: hash, entitlements: signed, flags: flags, profile: profileData)
                    result.items = items
                    result.logLines = logLines(name: name, profile: r.profile, command: command)
                    result.issues = issues
                    return result
                }
            }
            var perItem = request.nestedEntitlements
            if supportsEntitlements || !signed.isEmpty { perItem[""] = signed }
            for (relative, existing) in nestedExistingEntitlements() where perItem[relative] == nil { perItem[relative] = existing }
            let options = BundleSigningOptions(signer: signer, entitlements: perItem, profiles: profileData.map { ["": $0] } ?? [:],
                                               flags: flags, deep: true, digests: digests)
            result.items = try BundleSigner.sign(product, options: options)
            var command = ["ycode", "codesign", "--force", "--sign", hash]
            if !signed.isEmpty { command += ["--entitlements", "\(product.lastPathComponent).xcent"] }
            if let o = flags.optionNames { command += ["-o", o] }
            command += ["--generate-entitlement-der", Self.escaped(product.path)]
            result.logLines = logLines(name: name, profile: r.profile, command: command.joined(separator: " "))
        } catch {
            return failed(issues + [SigningIssue(.error, "\(product.lastPathComponent): \(error)")])
        }
        result.issues = issues
        return result
    }

    func failed(_ issues: [SigningIssue]) -> ProductSigningResult {
        ProductSigningResult(status: .failed, issues: issues, logLines: header())
    }

    // MARK: Settings

    var bundleIdentifier: String {
        if let b = s["PRODUCT_BUNDLE_IDENTIFIER"], !b.isEmpty { return b }
        return BundleLayout(product).bundleIdentifier ?? targetName
    }

    var productTypeName: String {
        let t = setting("PRODUCT_TYPE")
        switch t {
        case "com.apple.product-type.application": return "Application"
        case "com.apple.product-type.app-extension": return "App Extension"
        case "com.apple.product-type.framework": return "Framework"
        case "": return product.pathExtension == "app" ? "Application" : "Product"
        default: return t
        }
    }

    /// Executables take entitlements (`MACH_O_TYPE` `mh_execute`); without
    /// the setting, apps, extensions, XPC services and bare executables do.
    var supportsEntitlements: Bool {
        if let m = s["MACH_O_TYPE"], !m.isEmpty { return m == "mh_execute" }
        if ["app", "appex", "xpc", "systemextension"].contains(product.pathExtension) { return true }
        return product.pathExtension.isEmpty && !isDirectory(product)
    }

    var profileSupport: SigningRequest.ProfileSupport {
        if platform.isSimulator { return .unsupported }
        switch setting("PROVISIONING_PROFILE_REQUIRED") {
        case "YES": return .required
        case "NO": return .optional
        default: return !platform.isMac && ["app", "appex"].contains(product.pathExtension) ? .required : .optional
        }
    }

    /// The target's entitlements: the request's, else the
    /// `CODE_SIGN_ENTITLEMENTS` file with settings expanded (the prefixes
    /// stay for the resolver's answer).
    func entitlements() throws -> Entitlements? {
        if let e = request.entitlements { return e }
        let path = setting("CODE_SIGN_ENTITLEMENTS")
        guard !path.isEmpty else { return nil }
        let url = path.isAbsolutePath ? URL(fileURLWithPath: path) : URL(fileURLWithPath: projectDir).appendingPathComponent(path)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw ProductSigningError("The file \u{201C}\(url.lastPathComponent)\u{201D} couldn\u{2019}t be opened because there is no such file. (CODE_SIGN_ENTITLEMENTS = \(path))")
        }
        let e: Entitlements
        do { e = try Entitlements.fromPropertyList(data) } catch {
            throw ProductSigningError("The entitlements file \(path) is not a property list: \(error)")
        }
        var settings = s
        settings["AppIdentifierPrefix"] = nil
        settings["TeamIdentifierPrefix"] = nil
        return Self.expand(e, settings)
    }

    // MARK: Expansion

    /// Expands `$(NAME)`, `${NAME}` and `$(NAME:modifier)` in string
    /// values (keys stay). Unknown names stay as they are.
    static func expand(_ e: Entitlements, _ settings: [String: String]) -> Entitlements {
        e.mapValues { expand($0, settings) }
    }

    static func expand(_ v: EntitlementValue, _ settings: [String: String]) -> EntitlementValue {
        switch v {
        case .string(let s): .string(expand(s, settings))
        case .array(let a): .array(a.map { expand($0, settings) })
        case .dictionary(let d): .dictionary(d.mapValues { expand($0, settings) })
        default: v
        }
    }

    static func expand(_ text: String, _ settings: [String: String]) -> String {
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i)
            if c == "$", next < text.endIndex, text[next] == "(" || text[next] == "{" {
                let close: Character = text[next] == "(" ? ")" : "}"
                if let end = text[next...].firstIndex(of: close) {
                    let inner = String(text[text.index(after: next)..<end])
                    let parts = inner.split(separator: ":", maxSplits: 1).map(String.init)
                    if let name = parts.first, let value = settings[name] {
                        out += modify(value, parts.count > 1 ? parts[1] : nil)
                        i = text.index(after: end)
                        continue
                    }
                }
            }
            out.append(c)
            i = next
        }
        return out
    }

    /// The setting modifiers entitlements files use.
    static func modify(_ value: String, _ modifier: String?) -> String {
        switch modifier {
        case "rfc1034identifier": String(value.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "-" })
        case "identifier", "c99extidentifier": String(value.map { $0.isLetter || $0.isNumber ? $0 : "_" })
        case "lower": value.lowercased()
        case "upper": value.uppercased()
        default: value
        }
    }

    // MARK: Flags

    /// `OTHER_CODE_SIGN_FLAGS` the signer honours: `-o`/`--options` (with
    /// `ENABLE_HARDENED_RUNTIME` adding `runtime`), and flags with no effect
    /// on Ycode's signer (`--timestamp`, `--deep`, `--force`,
    /// `--generate-entitlement-der`, `--strict`, `--keychain <path>`); any
    /// other flag is a warning and is ignored.
    static func flags(otherFlags: String, hardenedRuntime: Bool) -> (CodeSignatureFlags, [SigningIssue]) {
        var names: [String] = hardenedRuntime ? ["runtime"] : []
        var issues: [SigningIssue] = []
        let words = otherFlags.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        let harmless: Set<String> = ["--deep", "--force", "-f", "--generate-entitlement-der", "--strict", "--timestamp", "--timestamp=none", "-v", "--verbose"]
        while i < words.count {
            let w = words[i]
            if w == "-o" || w == "--options" {
                if i + 1 < words.count { names += words[i + 1].split(separator: ",").map(String.init) }
                i += 2
                continue
            }
            if w.hasPrefix("--options=") { names += w.dropFirst(10).split(separator: ",").map(String.init); i += 1; continue }
            if w == "--keychain" { i += 2; continue }
            if harmless.contains(w) || w.hasPrefix("--timestamp=") || w.hasPrefix("--preserve-metadata") { i += 1; continue }
            issues.append(SigningIssue(.warning, "OTHER_CODE_SIGN_FLAGS: Ycode's signer ignores \"\(w)\"."))
            i += 1
        }
        let known: Set<String> = ["runtime", "kill", "hard", "expires", "restrict", "library"]
        for n in names where !known.contains(n) { issues.append(SigningIssue(.warning, "OTHER_CODE_SIGN_FLAGS: unknown code signing option \"\(n)\".")) }
        return (CodeSignatureFlags(options: names), issues)
    }

    // MARK: Nested code

    func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    var mainExecutable: URL? { isDirectory(product) ? BundleLayout(product).executableURL : product }

    /// The entitlements nested code is signed with now, by path inside the product.
    func nestedExistingEntitlements() -> [String: Entitlements] {
        guard isDirectory(product) else { return [:] }
        var out: [String: Entitlements] = [:]
        for item in NestedCode.signingOrder(bundle: product) where item.standardizedFileURL != product {
            let relative = BundleSigner.relativePath(item, to: product)
            let file = isDirectory(item) ? BundleLayout(item).executableURL : item
            guard let file, let data = FileManager.default.contents(atPath: file.path),
                  let e = (try? MachOSignatureReader.read([UInt8](data)))?.first?.entitlements, !e.isEmpty else { continue }
            out[relative] = e
        }
        return out
    }

    // MARK: Apple's codesign (keychain identities on macOS)

    func signWithCodesign(tool: String, hash: String, entitlements: Entitlements, flags: CodeSignatureFlags,
                          profile: Data?) throws -> ([SignedItem], String) {
        let runner = CommandRunner.system
        var items: [SignedItem] = []
        if isDirectory(product) {
            for item in NestedCode.signingOrder(bundle: product) where item.standardizedFileURL != product {
                let r = runner.run(tool, ["--force", "--sign", hash, "--preserve-metadata=identifier,entitlements,flags", "--timestamp=none", item.path])
                guard r.status == 0 else { throw ProductSigningError(String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
                items.append(SignedItem(path: BundleSigner.relativePath(item, to: product), identifier: item.deletingPathExtension().lastPathComponent, cdhash: []))
            }
            if let profile {
                let layout = BundleLayout(product)
                try profile.write(to: layout.contents.appendingPathComponent(layout.macStyle ? "embedded.provisionprofile" : "embedded.mobileprovision"))
            }
        }
        var args = ["--force", "--sign", hash]
        var xcent: URL?
        if !entitlements.isEmpty {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-\(UUID().uuidString).xcent")
            try entitlements.xmlPropertyList().write(to: url)
            xcent = url
            args += ["--entitlements", url.path]
        }
        defer { if let xcent { try? FileManager.default.removeItem(at: xcent) } }
        if let o = flags.optionNames { args += ["-o", o] }
        args += ["--timestamp=none", "--generate-entitlement-der", product.path]
        let r = runner.run(tool, args)
        guard r.status == 0 else { throw ProductSigningError(String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
        items.append(SignedItem(path: "", identifier: bundleIdentifier, cdhash: []))
        let shown = ([tool] + args.map { $0 == xcent?.path ? "\(product.lastPathComponent).xcent" : Self.escaped($0) }).joined(separator: " ")
        return (items, shown)
    }

    // MARK: Log

    static func escaped(_ path: String) -> String { path.replacingOccurrences(of: " ", with: "\\ ") }

    /// `CodeSign <path> (in target 'T' from project 'P')`.
    func header() -> [String] {
        ["CodeSign \(Self.escaped(product.path)) (in target '\(targetName)' from project '\(projectName)')",
         "    cd \(Self.escaped(projectDir))"]
    }

    func logLines(name: String, profile: ProvisioningProfile?, command: String) -> [String] {
        var lines = header() + ["    ", "    Signing Identity:     \"\(name)\""]
        if let profile { lines += ["    Provisioning Profile: \"\(profile.name)\"", "                          (\(profile.uuid))"] }
        lines += ["    ", "    \(command)", ""]
        return lines
    }
}

struct ProductSigningError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

extension CodeSignatureFlags {
    /// The `--options` names of the runtime flags set, comma-separated; nil when none.
    var optionNames: String? {
        let pairs: [(CodeSignatureFlags, String)] = [(.hard, "hard"), (.kill, "kill"), (.expires, "expires"), (.libraryValidation, "library"),
                                                     (.restrict, "restrict"), (.runtime, "runtime")]
        let names = pairs.filter { contains($0.0) }.map(\.1)
        return names.isEmpty ? nil : names.joined(separator: ",")
    }
}

/// Finds a section in a Mach-O file (thin 64-bit or universal).
enum MachOSections {
    static func hasSection(at url: URL, segment: String, section: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: url.path) else { return false }
        return hasSection([UInt8](data), segment: segment, section: section)
    }

    static func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        guard o + 4 <= b.count else { return 0 }
        return UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }

    static func be32(_ b: [UInt8], _ o: Int) -> UInt32 {
        guard o + 4 <= b.count else { return 0 }
        return UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }

    static func name(_ b: [UInt8], _ o: Int) -> String {
        guard o + 16 <= b.count else { return "" }
        return String(decoding: b[o..<(o + 16)].prefix { $0 != 0 }, as: UTF8.self)
    }

    static func hasSection(_ b: [UInt8], segment: String, section: String) -> Bool {
        if be32(b, 0) == 0xCAFE_BABE {
            let n = Int(be32(b, 4))
            for i in 0..<n {
                let entry = 8 + i * 20
                let offset = Int(be32(b, entry + 8)), size = Int(be32(b, entry + 12))
                guard offset + size <= b.count else { continue }
                if hasSection(Array(b[offset..<(offset + size)]), segment: segment, section: section) { return true }
            }
            return false
        }
        guard le32(b, 0) == 0xFEED_FACF else { return false }
        let ncmds = Int(le32(b, 16))
        var at = 32
        for _ in 0..<ncmds {
            let cmd = le32(b, at), size = Int(le32(b, at + 4))
            guard size >= 8 else { return false }
            if cmd == 0x19 {
                let nsects = Int(le32(b, at + 64))
                for s in 0..<nsects {
                    let sect = at + 72 + s * 80
                    if name(b, sect) == section && name(b, sect + 16) == segment { return true }
                }
            }
            at += size
        }
        return false
    }
}
