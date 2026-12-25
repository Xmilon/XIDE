import Foundation
import YcodeCodeSigner
import YcodeSigning
import YcodeSubprocess

/// `archive` (the `.xcarchive` bundle) and `-exportArchive`.
/// See `specs/xcodebuild/archive.md`.
enum Archives {
    // MARK: archive

    /// `-archivePath` (with `.xcarchive` added when missing), else
    /// `~/Library/Developer/Xcode/Archives/<yyyy-MM-dd>/<scheme> <M-d-yy, h.mm a>.xcarchive`.
    static func archivePath(_ inv: Invocation, scheme: String, home: String, cwd: String, date: Date) -> String {
        if var p = inv.value("-archivePath") {
            if !p.isAbsolutePath { p = cwd + "/" + p }
            p = URL(fileURLWithPath: p).standardizedFileURL.path
            return p.hasSuffix(".xcarchive") ? p : p + ".xcarchive"
        }
        let day = DateFormatter(), stamp = DateFormatter()
        for f in [day, stamp] { f.locale = Locale(identifier: "en_US_POSIX") }
        day.dateFormat = "yyyy-MM-dd"
        stamp.dateFormat = "M-d-yy, h.mm a"
        return home + "/Library/Developer/Xcode/Archives/" + day.string(from: date) + "/\(scheme) \(stamp.string(from: date)).xcarchive"
    }

    /// After a successful `archive` build: collects the installed products
    /// and dSYMs into the archive and writes its `Info.plist`.
    static func assemble(_ inv: Invocation, plan: Plan, context ctx: XcodebuildContext, created: Date) throws(XcodebuildFailure) -> String {
        guard let scheme = plan.scheme, let locations = plan.archiveLocations else {
            throw XcodebuildFailure("archive requires a scheme.", exitCode: ExitCode.usage)
        }
        let path = archivePath(inv, scheme: scheme.name, home: ctx.home, cwd: ctx.cwd, date: created)
        let fm = FileManager.default
        let archive = URL(fileURLWithPath: path)
        let products = archive.appendingPathComponent("Products"), dsyms = archive.appendingPathComponent("dSYMs")
        do {
            if fm.fileExists(atPath: path) { try fm.removeItem(at: archive) }
            try fm.createDirectory(at: products, withIntermediateDirectories: true)
            try fm.createDirectory(at: dsyms, withIntermediateDirectories: true)
            for item in (try? fm.contentsOfDirectory(atPath: locations.dstroot)) ?? [] {
                try fm.copyItem(atPath: locations.dstroot + "/" + item, toPath: products.appendingPathComponent(item).path)
            }
            // dSYMs next to the built products (DWARF_DSYM_FOLDER_PATH).
            for dir in (try? fm.contentsOfDirectory(atPath: locations.symroot)) ?? [] {
                for item in (try? fm.contentsOfDirectory(atPath: locations.symroot + "/" + dir)) ?? [] where item.hasSuffix(".dSYM") {
                    let dest = dsyms.appendingPathComponent(item)
                    if !fm.fileExists(atPath: dest.path) { try fm.copyItem(atPath: locations.symroot + "/" + dir + "/" + item, toPath: dest.path) }
                }
            }
            var info: [String: Any] = ["ArchiveVersion": 2, "CreationDate": created, "Name": scheme.name, "SchemeName": scheme.name]
            if let app = applicationProperties(products: products.path) { info["ApplicationProperties"] = app }
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: archive.appendingPathComponent("Info.plist"))
        } catch {
            throw XcodebuildFailure("Could not write the archive at \(path): \(error)", exitCode: ExitCode.software)
        }
        return path
    }

    /// `ApplicationProperties` for an archive holding one application under
    /// `Products/Applications`: a macOS app (`Contents/`) or a flat iOS,
    /// tvOS, watchOS or visionOS bundle.
    static func applicationProperties(products: String) -> [String: Any]? {
        let apps = ((try? FileManager.default.contentsOfDirectory(atPath: products + "/Applications")) ?? []).filter { $0.hasSuffix(".app") }.sorted()
        guard let app = apps.first else { return nil }
        let bundle = products + "/Applications/" + app
        let flat = !FileManager.default.fileExists(atPath: bundle + "/Contents")
        let plist = (FileManager.default.contents(atPath: bundle + (flat ? "/Info.plist" : "/Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        var props: [String: Any] = [
            "ApplicationPath": "Applications/" + app,
            "CFBundleIdentifier": plist["CFBundleIdentifier"] as? String ?? "",
            "CFBundleShortVersionString": plist["CFBundleShortVersionString"] as? String ?? "",
            "CFBundleVersion": plist["CFBundleVersion"] as? String ?? "",
            // Ad hoc ("Sign to Run Locally") signatures have no identity or team.
            "SigningIdentity": "",
            "Team": "",
        ]
        if let exe = plist["CFBundleExecutable"] as? String {
            let path = bundle + (flat ? "/" : "/Contents/MacOS/") + exe
            let archs = MachO.architectures(path)
            if !archs.isEmpty { props["Architectures"] = archs }
            let signer = signingIdentity(executable: path)
            props["SigningIdentity"] = signer.name
            props["Team"] = signer.team
        }
        return props
    }

    /// The identity (leaf certificate's common name) and team an executable
    /// is signed with; empty strings for an ad hoc or missing signature.
    static func signingIdentity(executable: String) -> (name: String, team: String) {
        guard let data = FileManager.default.contents(atPath: executable),
              let info = (try? MachOSignatureReader.read([UInt8](data)))?.first, !info.cms.isEmpty else { return ("", "") }
        let team = info.codeDirectory.teamIdentifier ?? ""
        guard let cms = try? CMSSignedData(der: info.cms), let leaf = cms.certificates.first,
              let cert = try? CodeSigningCertificate(der: leaf) else { return ("", team) }
        return (cert.commonName ?? "", team.isEmpty ? cert.organizationalUnit ?? "" : team)
    }

    // MARK: - The -exportArchive action

    /// `-exportArchive`: limited to archives of applications signed ad hoc,
    /// exported with method `mac-application` (a copy of the application).
    static func export(_ inv: Invocation, context ctx: XcodebuildContext) -> Int32 {
        let console = ctx.console
        func fail(_ message: String, _ code: Int32) -> Int32 {
            console.out("** EXPORT FAILED **")
            console.out()
            console.err("error: " + message)
            console.err()
            return code
        }
        func absolute(_ p: String) -> String { URL(fileURLWithPath: p.isAbsolutePath ? p : ctx.cwd + "/" + p).standardizedFileURL.path }
        let archive = absolute(inv.value("-archivePath") ?? "")
        let fm = FileManager.default
        guard fm.fileExists(atPath: archive + "/Info.plist") else {
            return fail("error: archive not found at path '\(PathText.withoutPrivatePrefix(archive))'", ExitCode.dataError)
        }
        let optionsPath = absolute(inv.value("-exportOptionsPlist") ?? "")
        guard let data = fm.contents(atPath: optionsPath),
              let options = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            let why = fm.fileExists(atPath: optionsPath) ? "it is not a property list" : "the file does not exist"
            return fail("Couldn't load -exportOptionsPlist \(URL(fileURLWithPath: optionsPath).lastPathComponent): \(why).", ExitCode.software)
        }
        guard let exportPath = inv.value("-exportPath").map(absolute) else {
            return fail("The flag -exportPath is required when specifying -exportArchive. Distribution driver requires destination path.", ExitCode.usage)
        }
        let info = fm.contents(atPath: archive + "/Info.plist").flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        let name = info["Name"] as? String ?? URL(fileURLWithPath: archive).deletingPathExtension().lastPathComponent
        guard let app = info["ApplicationProperties"] as? [String: Any], let appPath = app["ApplicationPath"] as? String else {
            return fail("exportArchive: the archive has no application to export (only application archives can be exported).", ExitCode.software)
        }
        if let contents = ArchiveContents.read(URL(fileURLWithPath: archive)), contents.isFlatBundle {
            return exportFlat(contents, options: options, exportPath: exportPath, inv: inv, context: ctx, fail: fail)
        }
        let method = options["method"] as? String ?? "debugging"
        let team = (app["Team"] as? String ?? "") + (options["teamID"] as? String ?? "")
        guard method == "mac-application" else {
            if team.isEmpty { return fail("exportArchive No Team Found in Archive", ExitCode.software) }
            return fail("exportArchive: ycodebuild exports only with method mac-application (ad hoc signing) yet.", ExitCode.software)
        }
        let certificate = options["signingCertificate"] as? String
        // Another certificate: an identity from the keychain (a kind such as
        // "Developer ID Application", a full name or a SHA-1 hash), of the
        // options' team when given. Read-only; see specs/ide/signing.md §5.
        var identity: SigningIdentity?
        if let c = certificate, c != "-" {
            let teamID = (options["teamID"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let found = IdentitySelector.candidates(c, team: teamID, in: Keychain.identities(), now: Date()).first else {
                return fail("exportArchive: No signing certificate \"\(c)\" found\(teamID.map { " for team \"\($0)\"" } ?? "") in the keychain.", ExitCode.software)
            }
            identity = found
        }
        let source = archive + "/Products/" + appPath
        let dest = exportPath + "/" + URL(fileURLWithPath: appPath).lastPathComponent
        do {
            try fm.createDirectory(atPath: exportPath, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest) { try fm.removeItem(atPath: dest) }
            try fm.copyItem(atPath: source, toPath: dest)
        } catch {
            return fail("exportArchive: could not copy the application: \(error)", ExitCode.software)
        }
        // An explicit ad hoc certificate re-signs an application that is
        // not signed ad hoc already.
        if certificate == "-", !isAdHocSigned(dest), !resignAdHoc(dest) {
            return fail("exportArchive: codesign failed for \(dest).", ExitCode.software)
        }
        // With an identity, every nested item is signed before its container.
        if let identity, let why = CodesignCommand.resign(bundle: URL(fileURLWithPath: dest), identity: identity.hash) {
            return fail("exportArchive: \(why).", ExitCode.software)
        }
        console.out("Exported \(name) to: \(PathText.withoutPrivatePrefix(exportPath))")
        console.out("** EXPORT SUCCEEDED **")
        console.out()
        return 0
    }

    /// `-exportArchive` of an iOS (tvOS, watchOS, visionOS) archive
    /// (`specs/ide/distribution.md` §5–§9): an `.ipa` re-signed for the
    /// method, or (destination `upload`) an upload to App Store Connect with
    /// the key named by `-authenticationKey*`. Every failure exits 70.
    static func exportFlat(_ archive: ArchiveContents, options plist: [String: Any], exportPath: String, inv: Invocation, context ctx: XcodebuildContext,
                           fail: (String, Int32) -> Int32) -> Int32 {
        let console = ctx.console
        let options: ExportOptions
        do {
            options = try ExportOptions.decode(plist)
            _ = try ArchiveExporter.check(options, archive: archive)
        } catch {
            return fail(error.printed, ExitCode.software)
        }
        let env = commandLineSigning(ctx)
        let out = URL(fileURLWithPath: exportPath)
        func announce(_ r: ExportResult?) {
            if let f = r?.logsFolder { console.err("Created bundle at path \"\(PathText.withoutPrivatePrefix(f.path))\"") }
        }
        func log(_ line: String) { if line.hasPrefix("Command line name") { console.out(line) } }
        guard options.destination == "upload" else {
            do {
                let r = try ArchiveExporter.export(archive, options: options, to: out, signing: env, log: log)
                announce(r)
            } catch {
                return fail(error.printed, ExitCode.software)
            }
            console.out("Exported \(archive.name) to: \(PathText.withoutPrivatePrefix(exportPath))")
            console.out("** EXPORT SUCCEEDED **")
            console.out()
            return 0
        }
        let dryRun = inv.flags.contains("--dry-run")
        let key = CommandLineAPIKey.resolve(path: inv.value("-authenticationKeyPath"), keyID: inv.value("-authenticationKeyID"),
                                            issuerID: inv.value("-authenticationKeyIssuerID"), cwd: ctx.cwd, environment: ctx.environment)
        guard let key = key ?? (dryRun ? AppStoreConnectKey(keyID: "DRYRUNKEY", issuerID: "dry-run", keyFile: URL(fileURLWithPath: "/dev/null")) : nil) else {
            return fail(DistributionValues.Message.uploadNeedsKey + "\n  Pass -authenticationKeyPath, -authenticationKeyID and -authenticationKeyIssuerID, or add a key in Settings ▸ Accounts.", ExitCode.software)
        }
        if !dryRun {
            do { try key.validate() } catch { return fail("exportArchive \(error)", ExitCode.software) }
        }
        let local = AppStoreConnectDistribution.localIssues(archive)
        for w in local where w.severity == .warning { console.err("warning: \(w.message)") }
        if let first = local.first(where: { $0.severity == .error }) { return fail("exportArchive \(first.message)", ExitCode.software) }
        // The one place a live request can start: an explicit command-line
        // upload. Tests and --dry-run use other transports.
        let transport: any AppStoreConnectTransport = dryRun ? AppStoreConnectDryRun { console.out($0) } : (UploadTransport.override ?? URLSessionTransport())
        var asc = AppStoreConnectDistribution(key: key, transport: transport)
        if dryRun {
            asc.tokenPlaceholder = AppStoreConnectDryRun.token
            asc.pollInterval = 0
            console.out("[dry run] nothing is sent to App Store Connect; responses are made up")
        }
        let progress: @Sendable (String) -> Void = { console.out($0) }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-upload-\(UUID().uuidString)/\(archive.appName).ipa")
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
        do {
            let ascCopy = asc
            let check = try AppStoreConnectDistribution.blocking {
                await ascCopy.check(archive, manageBuildNumber: options.manageAppVersionAndBuildNumber, progress: progress)
            }
            if let e = check.issues.first(where: { $0.severity == .error }) { return fail("exportArchive \(e.message)", ExitCode.software) }
            let r = try ArchiveExporter.export(archive, options: options, to: out, signing: env, stagingPackage: staging, build: check.build, log: log)
            announce(r)
            let issues = AppStoreConnectDistribution.packageIssues(staging, appName: archive.appName).filter { $0.severity == .error }
            if let e = issues.first { return fail("exportArchive \(e.message)", ExitCode.software) }
            guard options.method != "validation" else {
                console.out("Validated \(archive.name) (\(archive.version) (\(check.build))) locally; App Store Connect has no public validation service, so no server checks were run.")
                console.out("** EXPORT SUCCEEDED **")
                console.out()
                return 0
            }
            let platform = DistributionValues.platformValues[archive.platform] ?? "IOS"
            console.out("Uploading \(staging.lastPathComponent) (\((try? FileManager.default.attributesOfItem(atPath: staging.path)[.size] as? Int) ?? 0) bytes)")
            let result = try AppStoreConnectDistribution.blocking {
                try await ascCopy.upload(package: staging, appID: check.appID ?? "", version: archive.version, build: check.build, platform: platform,
                                         progress: progress)
            }
            for i in result.issues { console.err("\(i.severity.rawValue): \(i.message)") }
            if result.state == "FAILED" { return fail("exportArchive App Store Connect could not process the upload.", ExitCode.software) }
            console.out("Uploaded \(archive.name) (\(archive.version) (\(check.build))) to App Store Connect: build upload \(result.buildUploadID), \(result.state)")
        } catch let e as ExportError {
            return fail(e.printed, ExitCode.software)
        } catch {
            return fail("exportArchive \(error)", ExitCode.software)
        }
        console.out("** EXPORT SUCCEEDED **")
        console.out()
        return 0
    }

    /// The command line's signing environment: identities from the
    /// keychain on macOS (unless `YCODE_EXPORT_NO_KEYCHAIN` is set), and
    /// from the PKCS #12 files in `YCODE_EXPORT_P12` (`:`-separated; the
    /// password in `YCODE_P12_PASSWORD` or the file `YCODE_P12_PASSWORD_FILE`);
    /// the installed profiles (`YCODE_PROVISIONING_PROFILES` replaces the
    /// folders).
    static func commandLineSigning(_ ctx: XcodebuildContext) -> ExportSigningEnvironment {
        if let v = ExportSigningOverride.value { return v }
        let env = ctx.environment
        // The user's identities (Ycode's identity store; the keychain on
        // macOS unless YCODE_EXPORT_NO_KEYCHAIN) and installed profiles.
        var base = ExportSigningEnvironment.user(.user(store: .user(environment: env), environment: env))
        if env["YCODE_EXPORT_NO_KEYCHAIN"] != nil { base.identities.removeAll { $0.signer == nil } }
        var password = env["YCODE_P12_PASSWORD"] ?? ""
        if let f = env["YCODE_P12_PASSWORD_FILE"], let s = try? String(contentsOfFile: f, encoding: .utf8) { password = s.trimmingCharacters(in: .newlines) }
        for path in (env["YCODE_EXPORT_P12"] ?? "").split(separator: ":").map(String.init) where !path.isEmpty {
            if let id = try? CodeSigningIdentity.load(pkcs12: URL(fileURLWithPath: path), password: password) {
                base.identities.append(ExportIdentity(identity: id.certificate.signingIdentity, signer: id))
            } else {
                ctx.console.err("warning: the identity file \(URL(fileURLWithPath: path).lastPathComponent) could not be read")
            }
        }
        return base
    }

    static func codesign(_ args: [String]) -> (status: Int32, output: String) {
        TestActions.run("/usr/bin/codesign", args, environment: ProcessInfo.processInfo.environment) { _ in }
    }

    static func isAdHocSigned(_ bundle: String) -> Bool {
        codesign(["-dv", bundle]).output.contains("Signature=adhoc")
    }

    static func resignAdHoc(_ bundle: String) -> Bool {
        codesign(["--force", "--sign", "-", "--preserve-metadata=identifier,entitlements,flags", bundle]).status == 0
    }
}

/// The HTTP layer `-exportArchive` uploads through: tests set a mock here;
/// unset, an upload the user starts uses URLSession.
public enum UploadTransport {
    @TaskLocal public static var override: (any AppStoreConnectTransport)?
}

/// The signing environment `-exportArchive` uses instead of the keychain
/// and profile folders (tests; the IDE passes its own to `ArchiveExporter`).
public enum ExportSigningOverride {
    @TaskLocal public static var value: ExportSigningEnvironment?
}

/// Architectures of a Mach-O file, in the order the file lists them.
enum MachO {
    static func architectures(_ path: String) -> [String] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let head = [UInt8](h.readData(ofLength: 4096))
        guard head.count >= 8 else { return [] }
        func be32(_ o: Int) -> UInt32 { head[o..<o + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        func le32(_ o: Int) -> UInt32 { head[o..<o + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
        func name(_ cpu: UInt32, _ sub: UInt32) -> String {
            switch cpu {
            case 0x0100_0007: return "x86_64"
            case 0x0100_000C: return (sub & 0xFF) == 2 ? "arm64e" : "arm64"
            case 7: return "i386"
            case 12: return "armv7"
            default: return "unknown"
            }
        }
        let magic = be32(0)
        if magic == 0xCAFE_BABE || magic == 0xCAFE_BABF {
            let n = Int(be32(4))
            let size = magic == 0xCAFE_BABE ? 20 : 32
            return (0..<n).compactMap { i in
                let o = 8 + i * size
                return o + 8 <= head.count ? name(be32(o), be32(o + 4)) : nil
            }
        }
        if le32(0) == 0xFEED_FACF || le32(0) == 0xFEED_FACE { return [name(le32(4), le32(8))] }
        return []
    }
}
