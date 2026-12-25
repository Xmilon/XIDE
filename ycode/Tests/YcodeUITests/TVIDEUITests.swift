import AppKit
import CYcodeTestOffscreen
import Foundation
import Testing
import YcodeBuild
import YcodeDeviceModel
@testable import YcodeIDECore
@testable import YcodeUI

private let ycodeDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Apple TVs in the macOS IDE (b7-tvos): a tvOS app's destination chooser
/// lists Ycode's Apple TVs under Simulators (an iOS app's under
/// Incompatible), and Device Hub lists them as tvOS devices with the TV
/// glyph, with Add Device ▸ Apple TV… creating one. Offscreen with the
/// guard on: nothing reaches a display. ssh is a local stand-in and the
/// launcher a script that logs its arguments. Pictures go to
/// `$YCODE_B7_SHOTS` (default `.build-ide/b7-shots`).
@MainActor
@Suite(.serialized, .mainActorQuiet, .timeLimit(.minutes(5))) struct TVIDEUITests {
    static let iosRoot = "/rr/iOS-27.2-24B8117/RuntimeRoot"
    static let tvRoot = "/rr/tvOS-27.2-24K150/RuntimeRoot"

    static let launcher = #"""
    #!/bin/sh
    R="$(dirname "$0")/.."
    echo "$@" >> "$R/launcher.log"
    [ "$1" = --device ] && [ "$3" = --control ] && { echo "ok"; exit 0; }
    case "$1" in
      --erase) rm -rf "$3"; echo "erased $3" ;;
      --device) mkdir -p "$2"; echo "ycode-simd: booted"; trap 'exit 0' INT TERM; while :; do sleep 0.2; done ;;
      list-pairs) echo '{"pairs":{}}' ;;
      *) echo "error: unknown"; exit 64 ;;
    esac
    """#

    struct Remote {
        let root: URL
        let settings: RemoteSimulatorSettings
        var log: String { (try? String(contentsOf: root.appendingPathComponent("launcher.log"), encoding: .utf8)) ?? "" }
        var devices: URL { root.appendingPathComponent("data/devices") }
    }

    func makeRemote() throws -> Remote {
        let root = ycodeDir.appendingPathComponent(".build-ide/tv-ide-\(UUID().uuidString.prefix(8))")
        let ssh = root.appendingPathComponent("bin/fake-ssh")
        try writeExecutable("""
        #!/bin/sh
        while [ $# -gt 0 ]; do
          case "$1" in
            -o) shift 2 ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        shift
        exec /bin/sh -c "$*"
        """, ssh)
        let simd = root.appendingPathComponent("bin/ycode-sim")
        try writeExecutable(Self.launcher, simd)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("data/devices"), withIntermediateDirectories: true)
        var s = RemoteSimulatorSettings(destination: "tester@fakehost", dataDirectory: root.appendingPathComponent("data").path,
                                        runtimeRoot: Self.iosRoot, simdPath: simd.path, deviceName: "dev", ssh: ssh.path)
        s.otherRuntimeRoots = [Self.tvRoot]
        s.runtimeVersion = "27.2"
        return Remote(root: root, settings: s)
    }

    /// Preferences in a scratch domain with the remote host and its two runtimes.
    func withPreferences(_ r: Remote, _ body: @MainActor (Preferences, URL) async throws -> Void) async throws {
        try #require(YcodeOffscreenIsActive(), "the offscreen guard is not installed")
        let t = TestDefaults("tv-ide")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-tv-ide-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Preferences(defaults: t.defaults, themesDirectory: dir.appendingPathComponent("Themes"))
        let old = Preferences.shared, oldStore = RemotePairsStore.shared.defaults
        Preferences.shared = p
        RemotePairsStore.shared.defaults = t.defaults
        defer {
            Preferences.shared = old
            RemotePairsStore.shared.defaults = oldStore
            NotificationCenter.default.post(name: Preferences.didChange, object: nil)
            t.remove()
            try? FileManager.default.removeItem(at: dir)
        }
        r.settings.save(p.defaults)
        RemoteSimulatorSettings.saveRuntimeVersion("27.2", root: Self.iosRoot, p.defaults)
        RemoteSimulatorSettings.saveRuntimePlatform("iOS", root: Self.iosRoot, p.defaults)
        RemoteSimulatorSettings.saveRuntimeVersion("27.2", root: Self.tvRoot, p.defaults, primary: false)
        RemoteSimulatorSettings.saveRuntimePlatform("tvOS", root: Self.tvRoot, p.defaults)
        _ = NSApplication.shared
        try await body(p, dir)
    }

    /// An app project for tvOS: the iOS App template's project, its
    /// platform settings switched to tvOS.
    func tvApp(in dir: URL) throws -> URL {
        var o = ProjectOptions()
        o.productName = "Couch"
        o.organizationIdentifier = "org.ycode.tests"
        o.testing = .none
        o.setStorage(.none)
        let url = try ProjectTemplate.app.create(platform: "iOS", options: o, in: dir)
        let pbx = url.appendingPathComponent("project.pbxproj")
        var text = try String(contentsOf: pbx, encoding: .utf8)
        for (a, b) in [("iphoneos iphonesimulator", "appletvos appletvsimulator"), ("SDKROOT = iphoneos;", "SDKROOT = appletvos;"),
                       ("IPHONEOS_DEPLOYMENT_TARGET = 18.0;", "TVOS_DEPLOYMENT_TARGET = 27.0;"), ("TARGETED_DEVICE_FAMILY = \"1,2\";", "TARGETED_DEVICE_FAMILY = 3;")] {
            text = text.replacingOccurrences(of: a, with: b)
        }
        try text.write(to: pbx, atomically: true, encoding: .utf8)
        return url
    }

    static var shotsDirectory: URL {
        ProcessInfo.processInfo.environment["YCODE_B7_SHOTS"].map { URL(fileURLWithPath: $0) } ?? ycodeDir.appendingPathComponent(".build-ide/b7-shots")
    }

    /// The view drawn offscreen over `fill` (the popover's material on screen).
    func shot(_ v: NSView, _ name: String, fill: NSColor? = nil) {
        let dir = Self.shotsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let fill, let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: out) else {
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("mac-tv-\(name).png"))
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let r = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        fill.setFill()
        r.fill()
        rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        try? out.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("mac-tv-\(name).png"))
    }

    func pump(_ s: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    @Test func aTVOSAppListsTheAppleTVsUnderSimulators() async throws {
        let r = try makeRemote()
        defer { try? FileManager.default.removeItem(at: r.root) }
        try await withPreferences(r) { _, dir in
            let wc = WorkspaceWindowController(session: WorkspaceSession(model: try WorkspaceModel(url: try tvApp(in: dir))), loadDestinations: false,
                                               startLanguageService: false, openFirstFile: false, userStateURL: nil)
            defer { wc.close() }
            wc.window?.setContentSize(NSSize(width: 1400, height: 880))
            wc.showWindow(nil)
            wc.setDestinationGroups([])
            wc.rebuildDestinationMenu()
            pump()
            let model = wc.destinationMenuModel()
            let tvs = model.rows("Simulators")
            #expect(tvs.map(\.name) == ["Apple TV 4K (3rd generation) (at 1080p) (XIDE)", "Apple TV 4K (3rd generation) (XIDE)"], "\(model.sections)")
            #expect(tvs.allSatisfy { $0.platform == "tvOS" && $0.osVersion == "27.2" })
            #expect(model.rows("Build").map(\.name) == ["Any tvOS Device (arm64)", "Any tvOS Simulator Device (arm64, x86_64)"])
            #expect(model.incompatible.contains { $0.name == "iPhone Duo (XIDE) (mismatched platform)" })
            // The pop-up's rows carry the TV glyph, not a phone.
            let items = wc.destinationPopUp.menu?.items ?? []
            _ = try #require(items.first { $0.title.hasPrefix("Apple TV 4K (3rd generation) (at 1080p)") }, "\(items.map(\.title))")
            #expect(WorkspaceWindowController.symbol(for: tvs[0]) == "tv")
            // The chooser: Simulators lists them, with the TV glyph.
            wc.session.destination = tvs[0]
            wc.rebuildDestinationMenu()
            let c = wc.showDestinationChooser()
            let rows = c.list.rows
            let s = try #require(rows.firstIndex { $0.title == "Simulators" })
            #expect(rows[(s + 1)...].prefix(1).first?.title == "Apple TV 4K (3rd generation) (XIDE)", "\(rows.map(\.title))")
            #expect(rows.contains { $0.title == "Apple TV 4K (3rd generation) (at 1080p) (XIDE)" && $0.isChecked && $0.symbol == "tv" })
            c.view.appearance = NSAppearance(named: .darkAqua)
            shot(c.view, "destination-chooser", fill: NSColor(srgbRed: 0x44 / 255.0, green: 0x44 / 255.0, blue: 0x46 / 255.0, alpha: 1))
            let expanded = wc.showDestinationChooser(expanded: true)
            expanded.view.appearance = NSAppearance(named: .darkAqua)
            shot(expanded.view, "destination-chooser-incompatible", fill: NSColor(srgbRed: 0x44 / 255.0, green: 0x44 / 255.0, blue: 0x46 / 255.0, alpha: 1))
        }
    }

    @Test func deviceHubListsAndCreatesAppleTVs() async throws {
        let r = try makeRemote()
        defer { try? FileManager.default.removeItem(at: r.root) }
        try await withPreferences(r) { p, dir in
            let wc = WorkspaceWindowController(session: WorkspaceSession(model: try WorkspaceModel(url: try tvApp(in: dir))), loadDestinations: false,
                                               startLanguageService: false, openFirstFile: false, userStateURL: dir.appendingPathComponent("state.json"))
            defer { wc.window?.close() }
            let c = DevicesController(devices: [], simulators: [])
            wc.configureYcodeRemoteDevice(c, defaults: p.defaults, ssh: r.settings.ssh)
            c.pairing.confirm = { _, _, _ in true }
            // The tvOS runtime's two Apple TVs: tvOS rows with the TV family.
            let tvRows = c.rows.filter { $0.platform == "tvOS" }
            #expect(tvRows.map(\.name) == ["Apple TV 4K (3rd generation) (at 1080p) (XIDE)", "Apple TV 4K (3rd generation) (XIDE)"])
            #expect(tvRows.allSatisfy { $0.osVersion == "27.2" && $0.isYcodeRemote })
            #expect(tvRows.compactMap(\.deviceTypeID).compactMap { DeviceFrameSpec.named(typeID: $0)?.family } == [.tv, .tv])
            // Add Device ▸ Apple TV…: enabled with a tvOS runtime.
            #expect(c.canCreateTVDevices)
            let item = try #require(DeviceHubToolbar.addItems(target: nil, hub: c).first { $0.title == "Apple TV…" })
            #expect(item.isEnabled && item.action == #selector(DevicesController.newTVDeviceChosen(_:)))
            var shown: HubDeviceForm?
            c.pairing.presentForm = { form, done in
                shown = form
                form.vision?.name.stringValue = "Living Room"
                form.vision?.selectModel("Apple TV 4K (3rd generation)")
                done(true)
            }
            c.presentNewTVDevice()
            let form = try #require(shown)
            #expect(form.kind == .newTV && form.title == "New Apple TV Simulator" && form.watch == nil)
            #expect(form.vision?.os.itemTitles == ["tvOS 27.2"])
            #expect(form.vision?.model.itemTitles == ["Apple TV 4K (3rd generation) (at 1080p)", "Apple TV 4K (3rd generation)"])
            let created = RemoteSimulatorSettings.createdDevices(p.defaults)
            #expect(created.map(\.name) == ["Living Room"] && created.map(\.typeID) == ["apple-tv-4k-3rd-gen"] && created.map(\.runtimeRoot) == [Self.tvRoot])
            let row = try #require(c.rows.first { $0.name == "Living Room" })
            #expect(row.platform == "tvOS" && row.isCreated)
            #expect(c.selected?.name == "Living Room")
            // A run destination of tvOS schemes now.
            #expect(RemoteSimulator.destinations(RemoteSimulatorSettings.load(p.defaults)).contains { $0.name == "Living Room" && $0.platform == "tvOS" })

            // Start boots it with its type on the tvOS runtime; Shut Down stops it.
            await c.start(row)?.value
            let dirPath = r.devices.appendingPathComponent(created[0].directoryName).path
            for _ in 0..<50 where !r.log.contains("--device") { try await Task.sleep(nanoseconds: 100_000_000) }
            #expect(r.log.contains("--device \(dirPath) --runtime-root \(Self.tvRoot) --device-type apple-tv-4k-3rd-gen"), "\(r.log)")
            if let booted = c.rows.first(where: { $0.name == "Living Room" }) { await c.shutDown(booted)?.value }

            // The hub window offscreen with the TV selected (its picture and Start).
            let w = c.makeWindow()
            w.isExcludedFromWindowsMenu = true
            w.setFrameAutosaveName("")
            c.splitView.autosaveName = nil
            w.appearance = NSAppearance(named: .darkAqua)
            w.setContentSize(NSSize(width: 1100, height: 760))
            w.setFrameOrigin(NSPoint(x: -6000, y: -6000))
            w.orderBack(nil)
            defer { w.orderOut(nil); w.close() }
            if let i = c.rows.firstIndex(where: { $0.name == "Apple TV 4K (3rd generation) (at 1080p) (XIDE)" }) { c.select(row: i) }
            w.contentView?.layoutSubtreeIfNeeded()
            pump(0.2)
            #expect(c.selected?.platform == "tvOS")
            if let v = w.contentView { shot(v, "hub") }
        }
    }
}
