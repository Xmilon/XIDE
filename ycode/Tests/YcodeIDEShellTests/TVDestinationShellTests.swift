// Apple TVs in the Linux IDE (b7-tvos): a simulator host's TV is a tvOS
// row of the destination chooser, listed for tvOS apps (and chosen as their
// default destination) and left out for iOS apps; Device Hub over ycrun's
// host lists a tvOS runtime's Apple TVs as tvOS devices with the TV family.
// One to one with the macOS IDE (`TVIDEUITests`). Commands go to a fake
// runner; nothing logs in anywhere.

import Foundation
import Testing
import YcodeBuild
import YcodeDeviceModel
import YcodeIDECore
@testable import YcodeIDEShell
import YcodeSimControl
import YcodeSimLink

@MainActor
@Suite(.serialized) struct TVDestinationShellTests {
    static let tvRuntime = "/rt/tvOS-27.2-24K150/RuntimeRoot"

    func groups() -> [DestinationGroup] {
        let mine = Destination(name: "My Computer", specifier: "platform=Linux", platform: "Linux", kind: .mac)
        let phone = ShellRemoteRun.destination(host: "sim-host", device: LinkDeviceInfo(name: "iPhone-18-Pro", deviceType: "iphone-18-pro",
                                                                                    runtime: "/rt/iOS-27.2-24B8117/RuntimeRoot", state: "shutdown"))
        let tv = ShellRemoteRun.destination(host: "sim-host", device: LinkDeviceInfo(name: "Apple-TV-4K", deviceType: "apple-tv-4k-3rd-gen-1080p",
                                                                                 runtime: Self.tvRuntime, state: "running"))
        let offline = ShellRemoteRun.offlineDestination(host: "pi")
        return [DestinationGroup(title: "My Computer", destinations: [mine]), DestinationGroup(title: "sim-host", destinations: [phone, tv]),
                DestinationGroup(title: "pi", destinations: [offline])]
    }

    /// Run on a TV builds with the tvOS script into Debug-appletvsimulator;
    /// a phone keeps the iOS script; each script's variable overrides it.
    @Test func runOnATVBuildsForTheTVOSSimulator() throws {
        let g = groups(), root = URL(fileURLWithPath: "/opt/ycode")
        let tv = ShellRemoteRun.buildRecipe(for: g[1].destinations[1], packageRoot: root, environment: [:])
        #expect(tv.script == "/opt/ycode/scripts/ycode-tvos-build-linux" && tv.productsFolder == "Debug-appletvsimulator"
                && tv.platformName == "tvOS Simulator" && tv.variable == "YCODE_TVOS_BUILD")
        let phone = ShellRemoteRun.buildRecipe(for: g[1].destinations[0], packageRoot: root, environment: ["YCODE_TVOS_BUILD": "/x"])
        #expect(phone.script == "/opt/ycode/scripts/ycode-ios-build-linux" && phone.productsFolder == "Debug-iphonesimulator")
        #expect(ShellRemoteRun.buildRecipe(for: g[1].destinations[1], packageRoot: root, environment: ["YCODE_TVOS_BUILD": "/x"]).script == "/x")
        let dd = FileManager.default.temporaryDirectory.appendingPathComponent("tv-recipe-\(getpid())")
        defer { try? FileManager.default.removeItem(at: dd) }
        try FileManager.default.createDirectory(at: dd.appendingPathComponent("Products/Debug-appletvsimulator/TVHello.app"), withIntermediateDirectories: true)
        #expect(ShellRemoteRun.builtApp(derivedData: dd.path, scheme: "TVHello", productsFolder: tv.productsFolder)?.lastPathComponent == "TVHello.app")
        #expect(ShellRemoteRun.builtApp(derivedData: dd.path, scheme: "TVHello") == nil)
    }

    @Test func aHostsAppleTVIsATVOSRow() throws {
        let g = groups()
        let tv = g[1].destinations[1], phone = g[1].destinations[0]
        #expect(tv.platform == "tvOS" && tv.specifier == "generic/platform=tvOS Simulator" && tv.osVersion == "27.2")
        #expect(tv.name == "Apple-TV-4K (sim-host)" && ShellRemoteRun.target(of: tv)?.device == "Apple-TV-4K")
        #expect(phone.platform == "iOS" && phone.specifier == "generic/platform=iOS Simulator")
        // By its runtime when the type is not one Ycode knows.
        #expect(ShellRemoteRun.isTV(LinkDeviceInfo(name: "x", deviceType: "future-tv", runtime: Self.tvRuntime, state: "shutdown")))
        #expect(!ShellRemoteRun.isTV(LinkDeviceInfo(name: "x", deviceType: "iphone-duo", runtime: "/rt/iOS-27.1/RuntimeRoot", state: "shutdown")))
        #expect(DestinationChooser.symbol(tv) == "tv")
    }

    @Test func aTVOSAppListsTheTVsAndStartsOnOne() throws {
        let g = groups()
        let tvOnly = ShellRemoteRun.groups(g, forPlatform: "tvOS")
        #expect(tvOnly[1].destinations.map(\.platform) == ["tvOS"])
        #expect(tvOnly[2].destinations.count == 1, "a host's offline row stays")
        #expect(tvOnly[0].destinations.isEmpty, "this computer cannot run a tvOS app")
        let iosOnly = ShellRemoteRun.groups(g, forPlatform: "iOS")
        #expect(iosOnly[1].destinations.map(\.platform) == ["iOS"])
        #expect(ShellRemoteRun.defaultDestination(g, productPlatform: "tvOS") == g[1].destinations[1])
        #expect(ShellRemoteRun.defaultDestination(g, productPlatform: "iOS") == g[1].destinations[0])
        // The chooser: the TV under Simulators with the TV glyph.
        let sections = DestinationChooser.sections(groups: tvOnly, current: nil)
        let sims = try #require(sections.first { $0.title == "Simulators" })
        #expect(sims.destinations.map(\.name).first == "Apple-TV-4K (sim-host)")
        let list = DestinationChooser.list(sections: sections, incompatible: [], current: g[1].destinations[1], expanded: false)
        #expect(list.rows.contains { $0.title == "Apple-TV-4K (sim-host)" && $0.symbol == "tv" && $0.trailing == "27.2" && $0.isChecked })
    }

    @Test func deviceHubListsTheAppleTVs() async throws {
        let suite = "ycode-tv-hub-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SimHostStore(ide: defaults, file: dir.appendingPathComponent("hosts.json"), environment: ["HOME": "/home/me"])
        var e = SimHostEntry(name: "sim-host", destination: "me@sim-host", dataDirectory: "/data/ycode",
                             runtimeRoot: "/data/ycode/runtimes/iOS-27.2-24B8117/RuntimeRoot")
        let tvRoot = "/data/ycode/runtimes/tvOS-27.2-24K150/RuntimeRoot"
        e.otherRuntimeRoots = [tvRoot]
        e.runtimeVersions = [e.runtimeRoot: "27.2", tvRoot: "27.2"]
        e.runtimePlatforms = [e.runtimeRoot: "iOS", tvRoot: "tvOS"]
        try store.save(e, makeDefault: true)
        let runner = DeviceHubSimHostTests.Runner()
        runner.on("st() {", 0, "")
        let env = YcrunEnvironment(machine: SimMachine(os: .linux, architecture: "x86_64", kvm: .absent), store: store, runner: runner,
                                   environment: ["HOME": "/home/me", "PATH": "/usr/bin"], out: { _ in }, err: { _ in }, sleep: { _ in },
                                   background: { _ in {} }, ssh: "/usr/bin/ssh", rsync: "/usr/bin/rsync", macOSRunsLocally: false,
                                   executable: "/opt/ycode/bin/ycrun")
        let hub = DeviceHubShellModel(backend: DeviceHubSimHostBackend(environment: env))
        await hub.refresh()?.value
        let tvs = hub.rows.compactMap(\.device).filter { $0.family == .tv }
        #expect(tvs.map(\.name).sorted() == ["Apple TV 4K (3rd generation) (XIDE)", "Apple TV 4K (3rd generation) (at 1080p) (XIDE)"],
                "\(hub.rows.compactMap(\.device).map(\.name))")
        #expect(tvs.allSatisfy { $0.platform == "tvOS" && $0.osTitle == "tvOS 27.2" && $0.subtitle == "Simulator" })
        let tvDevices = hub.devices.filter { $0.spec.family == .tv }
        #expect(tvDevices.map(\.deviceType).sorted() == ["apple-tv-4k-3rd-gen", "apple-tv-4k-3rd-gen-1080p"])
        #expect(hub.devices.filter { $0.platform == "iOS" }.allSatisfy { $0.spec.family != .tv })
    }
}
