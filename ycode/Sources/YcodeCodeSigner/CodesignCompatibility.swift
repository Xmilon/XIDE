import Foundation
import YcodeSigning

/// `ycode codesign` with codesign's own arguments, so swift-build's signing
/// tasks can run Ycode's signer where there is no `codesign` (Linux):
/// `CodesignHook` (YcodeBuild) sets `CODESIGN` to a wrapper that runs
/// `ycode codesign "$@"` (specs/ide/signing.md §10.2).
///
///     ycode codesign --force --sign <- | SHA-1 | name> [--entitlements <xcent>]
///                    [-o|--options runtime,…] [--timestamp=none] [--generate-entitlement-der]
///                    [--preserve-metadata=identifier,entitlements,flags] [--requirements <r>]
///                    [--keychain <k>] [--generate-pre-encrypt-hashes] [--deep] <path>…
///     ycode codesign --verify|-v [--deep] [--strict] <path>
///     ycode codesign --display|-d [--entitlements -|:-] <path>
///
/// Like codesign, signing one bundle does not sign the code nested in it
/// (swift-build signs each item when it is copied, then the product) unless
/// `--deep` is given. A SHA-1 or name is looked up in Ycode's identity
/// store. Errors go to standard error as `error: …`, which swift-build's
/// codesign output parser reports as build errors.
public enum CodesignCompatibility {
    /// Arguments that take a value.
    static let valued: Set<String> = ["--sign", "-s", "--entitlements", "-o", "--options", "--requirements", "-r", "--keychain",
                                      "--identifier", "-i", "--prefix", "--timestamp-url", "--team-identifier"]

    struct Arguments {
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var paths: [String] = []
    }

    static func parse(_ args: [String]) -> Arguments {
        var out = Arguments()
        var i = 0
        while i < args.count {
            let a = args[i]
            if let eq = a.firstIndex(of: "="), a.hasPrefix("--") {
                out.values[String(a[..<eq])] = String(a[a.index(after: eq)...])
            } else if valued.contains(a), i + 1 < args.count {
                out.values[a] = args[i + 1]
                i += 1
            } else if a.hasPrefix("-") && a != "-" {
                out.flags.insert(a)
            } else {
                out.paths.append(a)
            }
            i += 1
        }
        return out
    }

    /// Whether `args` are codesign's (they start with an option) rather than a `ycode codesign` verb.
    public static func handles(_ args: [String]) -> Bool { args.first?.hasPrefix("-") == true }

    public static func run(_ args: [String], store: YcodeIdentityStore = .user(), environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        let a = parse(args)
        if a.flags.contains("--verify") || a.flags.contains("-v") && a.values["--sign"] == nil && a.values["-s"] == nil {
            return a.paths.reduce(Int32(0)) { max($0, (try? CodesignCLI.verify([$1])) ?? 1) }
        }
        if a.flags.contains("--display") || a.flags.contains("-d") {
            return a.paths.reduce(Int32(0)) { max($0, (try? CodesignCLI.display([$1])) ?? 1) }
        }
        guard let identity = a.values["--sign"] ?? a.values["-s"] else { return fail("codesign: no operation (XIDE supports --sign, --verify and --display)") }
        guard !a.paths.isEmpty else { return fail("codesign: no file to sign") }
        let signer: CodeSigningIdentity?
        do { signer = try lookup(identity, store: store) } catch { return fail("error: \(error)") }
        var options: [String] = []
        if let o = a.values["-o"] ?? a.values["--options"] { options += o.split(separator: ",").map(String.init) }
        let preserve = Set((a.values["--preserve-metadata"] ?? "").split(separator: ",").map(String.init))
        var entitlements: Entitlements?
        if let path = a.values["--entitlements"] {
            guard let data = FileManager.default.contents(atPath: path) else { return fail("error: cannot read the entitlements file \(path)") }
            do { entitlements = try Entitlements.fromPropertyList(data) } catch { return fail("error: the entitlements file \(path) is not a property list: \(error)") }
        }
        for path in a.paths {
            let url = URL(fileURLWithPath: path)
            let existing = existingSignature(url)
            var e = entitlements
            if e == nil && preserve.contains("entitlements") { e = existing?.entitlements }
            var flags = CodeSignatureFlags(options: options)
            if preserve.contains("flags"), let old = existing?.codeDirectory.flags { flags.formUnion(old.subtracting([.adhoc, .linkerSigned])) }
            let bundle = BundleSigningOptions(signer: signer, entitlements: e.map { ["": $0] } ?? [:], flags: flags,
                                              deep: a.flags.contains("--deep"), digests: CodeSignerDigests.crypto)
            do { try BundleSigner.sign(url, options: bundle) } catch {
                return fail("error: \(url.lastPathComponent): \(error)")
            }
            if a.flags.contains("--force"), existing != nil { FileHandle.standardError.write(Data("\(path): replacing existing signature\n".utf8)) }
        }
        return 0
    }

    /// `-` is ad hoc; a SHA-1 or a certificate name is an identity of Ycode's store.
    static func lookup(_ identity: String, store: YcodeIdentityStore) throws -> CodeSigningIdentity? {
        if identity == "-" { return nil }
        let entries = store.entries()
        let match = IdentitySelector.isHash(identity) ? entries.first { $0.hash == identity.uppercased() }
            : entries.first { $0.name == identity } ?? entries.first { IdentitySelector.matches(identity, $0.identity) }
        guard let match else {
            throw ProductSigningError("\(identity): no identity found. Import the signing identity in Settings \u{203A} Accounts \u{203A} Manage Certificates (XIDE's identity store, \(store.directory.path)).")
        }
        return try store.signer(for: match.hash)
    }

    static func existingSignature(_ url: URL) -> MachOSignatureInfo? {
        var d: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &d) else { return nil }
        let file = d.boolValue ? BundleLayout(url).executableURL : url
        guard let file, let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return (try? MachOSignatureReader.read([UInt8](data)))?.first
    }

    static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }
}
