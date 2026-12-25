import Foundation
import SwiftUI
import YcodeBuild
import YcodeDeviceModel
import YcodeIDECore
import YcodeIDEShell
import YcodeSimLink
#if os(Linux)
import OVPlatform
#endif

// B7-TVOS's walk of Apple TVs as run destinations and Device Hub rows in the
// Linux IDE (b7-tvos; `specs/ide/destinations.md`), started from ShellDriver:
//
//   YCODE_IDE_B7TVIDE=<p>  open a tvOS app (made from the iOS App template's
//                          project, switched to tvOS, in a temporary folder),
//                          list a stand-in host's two Apple TVs and an iPhone
//                          (the rows ShellRemoteRun makes of a host's
//                          devices), open the destination chooser: the TVs
//                          under Simulators, the 1080p one checked; then
//                          Device Hub on the in-process stand-in host with
//                          the TVs and the iPhone, a TV selected: its row's
//                          TV glyph and its picture.
//                          Photographs <p>-tvide-*.png; prints one
//                          "tvide: …" line per check and "tvide: ok" or
//                          "tvide: FAILED …".

#if os(Linux)
@MainActor
enum B7TVOSIDEDriver {
    static var say: (String) -> Void { ShellDriver.say }
    static let runtime = "/stand-in/tvOS-27.2-24K150/RuntimeRoot"

    /// A tvOS app project in a new temporary folder.
    static func makeTVApp() throws -> String {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ycode-tvide-\(getpid())")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var o = ProjectOptions()
        o.productName = "Couch"
        o.organizationIdentifier = "org.ycode.walk"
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
        return url.path
    }

    static func run(_ app: ShellAppModel, prefix: String) async {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) {
            say("tvide: \(what) \(ok ? "yes" : "NO")")
            if !ok { failures.append(what) }
        }
        func shot(_ name: String, window: Int? = nil) async {
            await ShellDriver.pause(0.8)
            let path = "\(prefix)-tvide-\(name).png"
            say("tvide \(name): " + (window.map { OpenViewsAutomation.screenshot($0, to: path) } ?? OpenViewsAutomation.screenshot(to: path)))
        }
        do {
            check(app.open(path: try makeTVApp()), "the tvOS app opened")
        } catch {
            say("tvide: FAILED the project: \(error)")
            return
        }
        check(await DeviceHubDriver.waitFor(20) { app.workspace?.session.model.projects.isEmpty == false }, "the workspace loaded")
        guard let w = app.workspace else { say("tvide: FAILED no workspace"); return }
        await ShellDriver.pause(1)

        // The stand-in host's devices as ShellRemoteRun lists a host's.
        func device(_ name: String, _ type: String, _ rt: String) -> Destination {
            ShellRemoteRun.destination(host: "stand-in", device: LinkDeviceInfo(name: name, deviceType: type, runtime: rt, state: "shutdown"))
        }
        let host = DestinationGroup(title: "XIDE Simulator, \(ExperimentalNotice.label) (stand-in)", destinations: [
            device("iPhone-18-Pro", "iphone-18-pro", "/stand-in/iOS-27.2-24B8117/RuntimeRoot"),
            device("Apple-TV-4K-1080p", YcodeSimulatorDeviceType.appleTV4K1080p.id, runtime),
            device("Apple-TV-4K", YcodeSimulatorDeviceType.appleTV4K.id, runtime),
        ])
        let mine = w.session.model.destinationGroups.first.map { [$0] } ?? []
        w.replaceDestinationGroups(mine + [host])
        say("tvide: destinations \(w.destinations.map { "\($0.name) [\($0.platform)]" })")
        check(w.destinations.filter { $0.platform == "tvOS" }.count == 2, "the two Apple TVs listed")
        check(!w.destinations.contains { $0.name.hasPrefix("iPhone") }, "the iPhone left out for a tvOS app")
        check(w.destination?.name == "Apple-TV-4K-1080p (stand-in)", "the 1080p TV is the default")
        await ShellDriver.click("tb destination")
        await ShellDriver.pause(0.6)
        let rows = w.popovers.list.rows
        say("tvide: chooser " + rows.map { $0.kind == .separator ? "—" : "\($0.title)\($0.symbol.map { " [\($0)]" } ?? "")" }.joined(separator: " | "))
        if let s = rows.firstIndex(where: { $0.title == "Simulators" }) {
            check(rows[(s + 1)...].contains { $0.title == "Apple-TV-4K (stand-in)" && $0.symbol == "tv" }, "a TV under Simulators with the TV glyph")
        } else {
            check(false, "a Simulators heading")
        }
        await shot("destinations")
        OpenViewsAutomation.press(.escape)
        await ShellDriver.pause(0.3)

        // Device Hub: the TVs and the iPhone on the stand-in host.
        let tvs = [DeviceHubDevice(host: "stand-in", name: "Apple TV 4K (3rd generation) (at 1080p) (XIDE)",
                                   deviceType: YcodeSimulatorDeviceType.appleTV4K1080p.id, runtime: runtime, state: "shutdown"),
                   DeviceHubDevice(host: "stand-in", name: "Apple TV 4K (3rd generation) (XIDE)",
                                   deviceType: YcodeSimulatorDeviceType.appleTV4K.id, runtime: runtime, state: "shutdown"),
                   DeviceHubDevice(host: "stand-in", name: "iPhone 18 Pro (XIDE)", deviceType: "iphone-18-pro",
                                   runtime: "/stand-in/iOS-27.2-24B8117/RuntimeRoot", state: "shutdown")]
        let hub = app.deviceHub
        hub.backend = DeviceHubStandInBackend(devices: tvs)
        app.performMenuAction("showDevices:")
        check(await DeviceHubDriver.waitFor(5) { OpenViewsAutomation.windowIndex(sceneID: ShellAppModel.deviceHubWindowID) != nil }, "hub window shown")
        hub.refresh()
        check(await DeviceHubDriver.waitFor(20) { hub.loaded && hub.devices.count == 3 }, "the three devices listed")
        let rowsShown = hub.rows.compactMap(\.device)
        say("tvide: hub rows \(rowsShown.map { "\($0.name) [\($0.platform) \($0.family) \($0.shortVersion)]" })")
        check(rowsShown.filter { $0.family == .tv && $0.platform == "tvOS" && $0.shortVersion == "27.2" }.count == 2, "two tvOS rows with the TV family")
        check(await DeviceHubDriver.click("hub row \(tvs[0].name)"), "the 1080p TV's row clicked")
        check(hub.selectedID == tvs[0].id && hub.selectedIsTV, "the TV selected")
        await shot("hub", window: DeviceHubDriver.window)
        say(failures.isEmpty ? "tvide: ok" : "tvide: FAILED \(failures)")
    }
}
#endif
