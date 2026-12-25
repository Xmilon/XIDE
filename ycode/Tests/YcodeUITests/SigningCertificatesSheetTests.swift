import AppKit
import CYcodeTestOffscreen
import Foundation
import Testing
import YcodeCodeSigner
import YcodeProject
import YcodeSigning
@testable import YcodeIDECore
@testable import YcodeUI

/// B7-SIGNBUILD: Settings ▸ Accounts' signing rows and the Manage
/// Certificates sheet on macOS, offscreen. Identities go into a scratch
/// Ycode identity store (an in-memory store key); the user's keychain is
/// never read or written. With `YCODE_SIGNBUILD_SHOTS` set to a folder it
/// writes `mac-<appearance>-accounts-signing.png`, `-certificates-empty`,
/// `-certificates-password`, `-certificates` and `-signing-tab` (drawn with
/// `cacheDisplay`).
@MainActor
@Suite(.serialized) struct SigningCertificatesSheetTests {
    nonisolated static let outDir = ProcessInfo.processInfo.environment["YCODE_SIGNBUILD_SHOTS"]

    static func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-signsheet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func run(_ executable: String, _ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// A self-signed `.p12` made with openssl (a test identity, never a real one).
    static func p12(in dir: URL, password: String) -> URL? {
        guard let openssl = ["/usr/bin/openssl", "/opt/homebrew/bin/openssl"].first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return nil }
        let key = dir.appendingPathComponent("key.pem").path, cert = dir.appendingPathComponent("cert.pem").path
        guard run(openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "1",
                            "-subj", "/CN=Apple Development: Ycode Test (YCODETEST1)/OU=YCODETEST1"]) == 0 else { return nil }
        let out = dir.appendingPathComponent("identity.p12")
        let args = ["pkcs12", "-export", "-inkey", key, "-in", cert, "-out", out.path, "-passout", "pass:" + password]
        guard run(openssl, args) == 0 || run(openssl, args + ["-legacy"]) == 0 else { return nil }
        return out
    }

    /// The Hello fixture turned into an iOS app with a team, hosted in a window never shown.
    static func iosEditor() throws -> ProjectEditorController {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-signtab-\(UUID().uuidString)")
        let proj = dir.appendingPathComponent("Hello.xcodeproj")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        let src = B7ProjectEditorUITests.ycode.appendingPathComponent("Tests/YcodeProjectTests/Fixtures/Hello.xcodeproj/project.pbxproj")
        let text = try String(contentsOf: src, encoding: .utf8)
            .replacingOccurrences(of: "SDKROOT = macosx;", with: "SDKROOT = iphoneos; SUPPORTED_PLATFORMS = \"iphoneos iphonesimulator\";")
            .replacingOccurrences(of: "CODE_SIGN_STYLE = Automatic;", with: "CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = YCODETEST1;")
        let pe = ProjectEditorController(model: ProjectEditorModel(proj: try PBXProj(parsing: text), xcodeprojURL: proj))
        return B7ProjectEditorUITests().host(pe)
    }

    @Test func accountsPaneHasOneCertificatesAndProfilesPlace() throws {
        let td = TestDefaults("accounts-signing")
        defer { td.remove() }
        let pane = AccountsSettingsPane(prefs: Preferences(defaults: td.defaults), keyStore: NoAppStoreConnectKeys())
        _ = pane.view
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let titles = all(pane.view).compactMap { ($0 as? NSButton)?.title }
        // One Manage Certificates…; Import Profiles… beside Download Manual Profiles, in the teams card.
        #expect(titles.filter { $0 == SigningIdentitiesPage.manageTitle }.count == 1)
        #expect(titles.filter { $0 == SigningIdentitiesPage.importProfilesTitle }.count == 1)
        let card = try #require(all(pane.view).compactMap { $0 as? AccountsProvisioningCard }.first)
        #expect(card.importProfilesButton.superview === card.downloadButton.superview)
        #expect(pane.control(NSButton.self, inRow: "Signing Certificates") == nil)
        // No window on screen: the buttons do nothing (no sheet, no panel).
        card.certificatesClicked()
        card.importProfilesClicked()
        #expect(SigningCertificatesSheetController.current == nil)
    }

    @Test func sheetImportsAskingThePassword() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = YcodeIdentityStore(directory: dir.appendingPathComponent("store"), keyProvider: .memory())
        let c = SigningCertificatesSheetController(library: StoreIdentityLibrary(store: store))
        _ = c.view
        #expect(c.table?.numberOfRows == 0 && c.emptyLabel?.isHidden == false && c.removeButton?.isEnabled == false)
        #expect(c.table?.tableColumns.map(\.title) == SigningIdentitiesPage.columns)
        #expect(c.noteLabel?.stringValue.hasPrefix("Imported identities go into XIDE's identity store") == true)
        let file = try #require(Self.p12(in: dir, password: "test-pass"), "openssl made no test identity")
        c.choose(file)
        let (alert, field) = c.makePasswordAlert()
        #expect(alert.messageText == "Enter the password for \u{201C}identity.p12\u{201D}")
        #expect(alert.buttons.map(\.title) == ["Import", "Cancel"])
        #expect(type(of: field) == NSSecureTextField.self)
        #expect(!c.submit(password: "wrong"))
        #expect(c.model.problem?.contains("is not correct") == true && c.model.password.isEmpty)
        #expect(c.makePasswordAlert().0.informativeText.contains("is not correct"))
        #expect(c.submit(password: "test-pass"))
        #expect(c.model.password.isEmpty && c.model.pendingFile == nil)
        #expect(c.table?.numberOfRows == 1 && c.emptyLabel?.isHidden == true)
        #expect(c.table?.selectedRow == 0 && c.removeButton?.isEnabled == true)
        c.removeClicked()
        #expect(c.table?.numberOfRows == 0 && store.identities().isEmpty)
    }

    @Test func signingTabShowsTheResolversError() throws {
        try #require(YcodeOffscreenIsActive(), "the offscreen guard is not installed")
        let source = SigningStatusSource.shared
        let saved = source.override
        defer { source.override = saved }
        source.override = SigningEnvironment(identities: { [] }, profiles: { [] })
        let pe = try Self.iosEditor()
        pe.select(tab: .signing)
        let all = B7ProjectEditorUITests().all(pe.content)
        let texts = all.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(texts.contains { $0.hasPrefix("No signing certificate \"Apple Development\" found") })
        #expect(all.contains { ($0 as? NSImageView)?.image?.accessibilityDescription == "Error" })
        // The whole message shows: the field is as tall as its text at the width it has.
        pe.content.layoutSubtreeIfNeeded()
        let status = try #require(all.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("No signing certificate") })
        let needed = status.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: status.frame.width, height: 10_000)).height ?? 0
        #expect(status.frame.height >= needed - 1)
    }

    @Test(.enabled(if: outDir != nil)) func shots() throws {
        _ = NSApplication.shared
        let out = URL(fileURLWithPath: try #require(Self.outDir))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let td = TestDefaults("signing-shots")
        defer { td.remove() }
        let saved = AccountsSettingsPane.defaultKeyStore
        AccountsSettingsPane.defaultKeyStore = NoAppStoreConnectKeys()
        defer { AccountsSettingsPane.defaultKeyStore = saved }
        let file = Self.p12(in: dir, password: "test-pass")
        for appearance in ["light", "dark"] {
            let look = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            let settings = SettingsWindowController(prefs: Preferences(defaults: td.defaults), components: [])
            let sw = try #require(settings.window)
            sw.appearance = look
            settings.select(try #require(SettingsWindowController.paneTitles.firstIndex(of: AccountsPage.title)))
            try AccountsPaneShotTests.write(try #require(sw.contentView?.superview), "mac-\(appearance)-accounts-signing", to: out)
            sw.close()

            let store = YcodeIdentityStore(directory: dir.appendingPathComponent("store-\(appearance)"), keyProvider: .memory())
            let c = SigningCertificatesSheetController(library: StoreIdentityLibrary(store: store))
            let w = NSWindow(contentViewController: c)
            w.appearance = look
            try AccountsPaneShotTests.write(try #require(w.contentView?.superview), "mac-\(appearance)-certificates-empty", to: out)
            if let file {
                c.choose(file)
                let (alert, field) = c.makePasswordAlert()
                field.stringValue = "test-pass"
                alert.window.appearance = look
                alert.layout()
                try AccountsPaneShotTests.write(try #require(alert.window.contentView?.superview), "mac-\(appearance)-certificates-password", to: out)
                field.stringValue = ""
                #expect(c.submit(password: "test-pass"))
                try AccountsPaneShotTests.write(try #require(w.contentView?.superview), "mac-\(appearance)-certificates", to: out)
            }
            w.close()

            let source = SigningStatusSource.shared
            let saved = source.override
            source.override = SigningEnvironment(identities: { [] }, profiles: { [] })
            let pe = try Self.iosEditor()
            pe.select(tab: .signing)
            pe.view.appearance = look
            try AccountsPaneShotTests.write(pe.view, "mac-\(appearance)-signing-tab", to: out)
            source.override = saved
        }
    }
}
