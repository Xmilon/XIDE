import Foundation
import Testing
import YcodeBuild
@testable import YcodeIDECore

/// B7-RT272: the 27.2 runtimes (iOS 27.2 24B8117, watchOS 27.2 24S118,
/// visionOS 27.2 24N120) next to 27.0 and 27.1 in the destination menu and
/// Device Hub's targets. The iOS 27.2 runtime is not restricted to one
/// iPhone, so it offers both the iPhone Duo and the iPhone 18 Pro; 27.1
/// keeps the iPhone Duo only and 27.0 the iPhone 18 Pro only. No network.
@MainActor
@Suite struct Runtime272Tests {
    static let ios272 = "/rt/iOS-27.2-24B8117/RuntimeRoot"
    static let ios271 = "/rt/iOS-27.1-24A94401/RuntimeRoot"
    static let ios270 = "/rt/iOS-27.0-24A434/RuntimeRoot"
    static let watch272 = "/rt/watchOS-27.2-24S118/RuntimeRoot"
    static let xr272 = "/rt/xrOS-27.2-24N120/RuntimeRoot"

    func settings() -> RemoteSimulatorSettings {
        var s = RemoteSimulatorSettings(destination: "tester@sim-host", dataDirectory: "/data/ycode",
                                        runtimeRoot: Self.ios271, simdPath: "/data/ycode/bin/ycode-sim")
        s.otherRuntimeRoots = [Self.ios272, Self.ios270, Self.watch272, Self.xr272]
        return s
    }

    @Test func phonesPerRuntimeRelease() {
        #expect(YcodeSimulatorDeviceType.phones(onRuntimeVersion: "27.0").map(\.id) == ["iphone-18-pro"])
        #expect(YcodeSimulatorDeviceType.phones(onRuntimeVersion: "27.1").map(\.id) == ["iphone-duo"])
        #expect(YcodeSimulatorDeviceType.phones(onRuntimeVersion: "27.1.1").map(\.id) == ["iphone-duo"])
        #expect(YcodeSimulatorDeviceType.phones(onRuntimeVersion: "27.2").map(\.id) == ["iphone-duo", "iphone-18-pro"])
        #expect(YcodeSimulatorDeviceType.supported(onRuntimeVersion: "27.2").map(\.id)
            == ["iphone-duo", "iphone-18-pro", "ipad-a16", "ipad-pro-13-m5"])
        // 27.0 and 27.1 are unchanged.
        #expect(YcodeSimulatorDeviceType.supported(onRuntimeVersion: "27.1").map(\.id) == ["iphone-duo", "ipad-a16", "ipad-pro-13-m5"])
        #expect(YcodeSimulatorDeviceType.supported(onRuntimeVersion: "27.0").map(\.id) == ["iphone-18-pro", "ipad-a16", "ipad-pro-13-m5"])
    }

    @Test func versionsAndPlatformsFromRuntimeFolders() {
        #expect(RemoteSimulatorSettings.version(inPath: Self.ios272) == "27.2")
        #expect(RemoteSimulatorSettings.version(inPath: Self.watch272) == "27.2")
        #expect(RemoteSimulatorSettings.version(inPath: Self.xr272) == "27.2")
        #expect(RemoteSimulatorSettings.version(inPath: "/rt/tvOS-27.2-24K150/RuntimeRoot") == "27.2")
        let s = settings()
        #expect(s.runtimePlatform(forRoot: Self.ios272) == "iOS")
        #expect(s.runtimePlatform(forRoot: Self.watch272) == "watchOS")
        #expect(s.runtimePlatform(forRoot: Self.xr272) == "visionOS")
        // A tvOS root is not taken for an iOS runtime (no iOS rows); since
        // b7-tvos it gives its Apple TVs as hub targets.
        let tv = "/rt/tvOS-27.2-24K150/RuntimeRoot"
        var withTV = settings()
        withTV.otherRuntimeRoots.append(tv)
        #expect(withTV.runtimePlatform(forRoot: tv) == "tvOS")
        #expect(!withTV.targets.contains { $0.runtimeRoot == tv })
        #expect(withTV.hubTargets.filter { $0.runtimeRoot == tv }.map(\.deviceType.id) == ["apple-tv-4k-3rd-gen-1080p", "apple-tv-4k-3rd-gen"])
    }

    @Test func destinationRowsForEveryRuntime() {
        let s = settings()
        let titles = RemoteSimulator.destinations(s).map { DestinationMenuModel.submenuTitle($0) }
        #expect(titles.contains("iPhone Duo (XIDE) 27.2"))
        #expect(titles.contains("iPhone 18 Pro (XIDE) 27.2"))
        #expect(titles.contains("iPad Pro 13-inch (M5) (XIDE) 27.2"))
        #expect(titles.contains("iPhone Duo (XIDE) 27.1"))
        #expect(titles.contains("iPhone 18 Pro (XIDE) 27.0"))
        #expect(!titles.contains("iPhone 18 Pro (XIDE) 27.1"))
        let t = s.targets
        let phone272 = t.first { $0.runtimeRoot == Self.ios272 && $0.deviceType == .iPhone18Pro }
        #expect(phone272?.deviceDirectoryName == "ycode-device-iphone-18-pro-27.2")
        #expect(t.first { $0.runtimeRoot == Self.ios272 && $0.deviceType == .iPhoneDuo }?.deviceDirectoryName == "ycode-device-iphone-duo-27.2")
        // The primary row stays the first runtime's default type.
        #expect(t[0].isPrimary && t[0].runtimeRoot == Self.ios271 && t[0].deviceType == .iPhoneDuo)
    }

    @Test func hubTargetsHaveTheWatchAndVisionRuntimes() {
        let s = settings()
        let watches = s.watchTargets.filter { $0.runtimeRoot == Self.watch272 }
        #expect(watches.first?.deviceType.id == "apple-watch-series-12-46mm")
        #expect(watches.allSatisfy { $0.runtimeVersion == "27.2" })
        #expect(watches.map(\.deviceType.id).contains("apple-watch-ultra-4-49mm"))
        let visions = s.visionTargets.filter { $0.runtimeRoot == Self.xr272 }
        #expect(visions.map(\.deviceType.id) == ["vision-pro"])
        #expect(visions.first?.runtimeVersion == "27.2")
        let hub = s.hubTargets
        #expect(hub.contains { $0.runtimeRoot == Self.watch272 } && hub.contains { $0.runtimeRoot == Self.xr272 })
    }

    @Test func deviceHubNewDeviceTypesOnTheNewRuntimes() {
        let s = settings()
        #expect(s.newDeviceTypes(platform: "iOS", root: Self.ios272).map(\.id) == ["iphone-duo", "iphone-18-pro"])
        #expect(s.newDeviceTypes(platform: "iOS", root: Self.ios271).map(\.id) == ["iphone-duo"])
        #expect(s.newDeviceTypes(platform: "watchOS", root: Self.watch272).first?.id == "apple-watch-series-12-46mm")
        #expect(s.newDeviceTypes(platform: "visionOS", root: Self.xr272).map(\.id) == ["vision-pro"])
        #expect(s.runtimeRoots(platform: "iOS").map(\.version) == ["27.1", "27.2", "27.0"])
    }
}
