import Foundation
import Testing
import YcodeBuild
import YcodeDeviceModel
@testable import YcodeIDECore

/// Apple TVs in the IDE's catalog (b7-tvos): the TV device types, a tvOS
/// runtime root (by its name or its `SystemVersion.plist`), its Apple TVs as
/// Device Hub rows and as run destinations of tvOS schemes, in the
/// destination menu's Simulators section (`specs/ide/destinations.md`,
/// `reference-ui-5.md` §11.4–§11.5), and Add Device ▸ Apple TV…'s choices.
@Suite struct TVDestinationTests {
    static let iosRoot = "/rt/iOS-27.2-24B8117/RuntimeRoot"
    static let tvRoot = "/rt/tvOS-27.2-24K150/RuntimeRoot"

    func settings(readPlatform: Bool = true) -> RemoteSimulatorSettings {
        var s = RemoteSimulatorSettings(destination: "tester@sim-host", dataDirectory: "/data/ycode",
                                        runtimeRoot: Self.iosRoot, simdPath: "/data/ycode/bin/ycode-sim", deviceName: "dev")
        s.otherRuntimeRoots = [Self.tvRoot]
        s.runtimeVersion = "27.2"
        s.runtimeVersions = [Self.iosRoot: "27.2", Self.tvRoot: "27.2"]
        if readPlatform { s.runtimePlatforms = [Self.iosRoot: "iOS", Self.tvRoot: "tvOS"] }
        return s
    }

    @Test func deviceTypes() {
        #expect(YcodeSimulatorDeviceType.tvs.map(\.id) == ["apple-tv-4k-3rd-gen-1080p", "apple-tv-4k-3rd-gen"])
        #expect(YcodeSimulatorDeviceType.tvs.map(\.name) == ["Apple TV 4K (3rd generation) (at 1080p)", "Apple TV 4K (3rd generation)"])
        #expect(YcodeSimulatorDeviceType.tvs.allSatisfy { $0.platform == "tvOS" && $0.isTV })
        #expect(YcodeSimulatorDeviceType.named("apple-tv-4k-3rd-gen") == .appleTV4K)
        #expect(YcodeSimulatorDeviceType.tvs(onRuntimeVersion: "27.2") == YcodeSimulatorDeviceType.tvs)
        #expect(YcodeSimulatorDeviceType.tvs(onRuntimeVersion: "15.0").isEmpty)
        // The IDE's types are the frames' types (the hub draws each one).
        for t in YcodeSimulatorDeviceType.tvs {
            #expect(DeviceFrameSpec.named(typeID: t.id)?.name == t.name)
            #expect(DeviceFrameSpec.named(typeID: t.id)?.family == .tv)
        }
        #expect(!YcodeSimulatorDeviceType.supported(onRuntimeVersion: "27.2").contains { $0.isTV })
    }

    @Test func runtimePlatformFromTheNameOrThePlist() throws {
        let s = settings(readPlatform: false)
        #expect(s.runtimePlatform(forRoot: Self.tvRoot) == "tvOS")
        #expect(s.runtimePlatform(forRoot: "/rt/tvOS_27.2.simruntime/Contents/Resources/RuntimeRoot") == "tvOS")
        #expect(s.runtimePlatform(forRoot: "/rt/AppleTVOS-27.2/RuntimeRoot") == "tvOS")
        #expect(s.runtimePlatform(forRoot: Self.iosRoot) == "iOS")
        // A checkout named after tvOS does not make its iOS runtime a TV one.
        #expect(s.runtimePlatform(forRoot: "/home/me/tvos-work/iOS-27.2/RuntimeRoot") == "iOS")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["ProductName": "Apple TVOS", "ProductVersion": "27.2"], format: .xml, options: 0)
        #expect(RemoteSimulator.productPlatform(plist: plist) == "tvOS")
        #expect(RemoteSimulator.productVersion(plist: plist) == "27.2")
    }

    @Test func aTVOSRootGivesTwoAppleTVsAndNoPhones() throws {
        let s = settings()
        #expect(s.targets.allSatisfy { $0.runtimeRoot == Self.iosRoot && $0.deviceType.platform == "iOS" })
        let tvs = s.tvTargets
        #expect(tvs.map(\.name) == ["Apple TV 4K (3rd generation) (at 1080p) (XIDE)", "Apple TV 4K (3rd generation) (XIDE)"])
        #expect(tvs.map(\.deviceDirectoryName) == ["dev-apple-tv-4k-3rd-gen-1080p-27.2", "dev-apple-tv-4k-3rd-gen-27.2"])
        #expect(s.hubTargets.suffix(2).map(\.identifier) == tvs.map(\.identifier))
        let d = tvs[0].destination
        #expect(d.platform == "tvOS" && d.specifier == "generic/platform=tvOS Simulator" && d.osVersion == "27.2")
        #expect(d.identifier == "ycode-remote-simulator:apple-tv-4k-3rd-gen-1080p@\(Self.tvRoot)" && d.isYcodeRemoteSimulator)
        #expect(tvs[0].deviceTypeArguments == ["--device-type", "apple-tv-4k-3rd-gen-1080p"])
        // The run destinations include them; the hub's row is a tvOS device.
        let rows = RemoteSimulator.destinations(s)
        #expect(rows.filter { $0.platform == "tvOS" }.map(\.name) == tvs.map(\.name))
        #expect(s.target(for: d) == tvs[0])
        let row = DeviceRow.ycodeRemote(RemoteSimulator(settings: s, target: tvs[1]), running: false)
        #expect(row.platform == "tvOS" && row.osVersion == "27.2" && row.deviceTypeID == "apple-tv-4k-3rd-gen")
        #expect(HubDevice.family(platform: row.platform, name: row.name) == .tv)
    }

    @Test func createdTVsAreTVTargetsOnly() {
        var s = settings()
        s.createdDevices = [RemoteCreatedDevice(name: "Living Room", typeID: "apple-tv-4k-3rd-gen", runtimeRoot: Self.tvRoot, directoryName: "dev-living"),
                            // On the iOS runtime a TV is not offered.
                            RemoteCreatedDevice(name: "Wrong", typeID: "apple-tv-4k-3rd-gen", runtimeRoot: Self.iosRoot, directoryName: "dev-wrong")]
        #expect(s.tvTargets.last?.name == "Living Room" && s.tvTargets.last?.isCreated == true)
        #expect(!s.tvTargets.contains { $0.name == "Wrong" })
        #expect(!s.targets.contains { $0.name == "Living Room" })
        #expect(s.newDeviceTypes(platform: "tvOS", root: Self.tvRoot) == YcodeSimulatorDeviceType.tvs)
        #expect(s.runtimeRoots(platform: "tvOS").map(\.root) == [Self.tvRoot])
    }

    /// A tvOS scheme lists the Apple TVs under Simulators; an iOS scheme
    /// lists them under Incompatible ("mismatched platform"), and the
    /// reverse for the iPhones.
    @Test func destinationMenuOfATVOSScheme() throws {
        let rows = RemoteSimulator.destinations(settings())
        let tv = DestinationMenuModel(current: nil, devices: [], simulators: rows, platforms: ["tvOS"], deploymentTargets: ["tvOS": "27.0"])
        #expect(tv.sections.map(\.title) == ["Simulators", "Build"])
        #expect(tv.rows("Simulators").map(\.name) == ["Apple TV 4K (3rd generation) (at 1080p) (XIDE)", "Apple TV 4K (3rd generation) (XIDE)"])
        #expect(tv.rows("Build").map(\.name) == ["Any tvOS Device (arm64)", "Any tvOS Simulator Device (arm64, x86_64)"])
        #expect(tv.incompatible.allSatisfy { $0.platform != "tvOS" && $0.name.hasSuffix("(mismatched platform)") }, "\(tv.incompatible.map(\.name))")
        #expect(tv.incompatible.contains { $0.platform == "iOS" })
        #expect(!tv.incompatible.isEmpty)
        // Below the deployment target: Incompatible with its reason.
        let old = DestinationMenuModel(current: nil, devices: [], simulators: rows, platforms: ["tvOS"], deploymentTargets: ["tvOS": "28.0"])
        #expect(old.rows("Simulators").isEmpty)
        #expect(old.incompatible.contains { $0.name == "Apple TV 4K (3rd generation) (XIDE) (OS version lower than deployment target)" })
        let ios = DestinationMenuModel(current: nil, devices: [], simulators: rows, platforms: ["iOS"], designedForIPad: true)
        #expect(!ios.rows("Simulators").contains { $0.platform == "tvOS" })
        #expect(ios.incompatible.filter { $0.platform == "tvOS" }.count == 2)
        // A tvOS app's default destination is an Apple TV.
        let def = DestinationCatalog.defaultDestination(platform: "tvOS", deploymentTarget: "27.0", simulators: rows,
                                                        order: DestinationMenuModel.orderedSimulators)
        #expect(def.platform == "tvOS" && def.isYcodeRemoteSimulator)
        #expect(DestinationMenuModel.platforms(supportedPlatforms: "appletvsimulator appletvos", sdkroot: nil) == ["tvOS"])
        #expect(DestinationChooser.symbol(rows.first { $0.platform == "tvOS" }!) == "tv")
    }
}
