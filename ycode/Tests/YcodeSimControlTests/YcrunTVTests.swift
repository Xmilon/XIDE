import Foundation
import Testing
@testable import YcodeSimControl
import YcodeIDECore

/// Apple TVs in `ycrun` (b7-tvos): the TV device types, a tvOS runtime's
/// devices, `create` and `boot` of a TV, and `simctl remote`, against a
/// fake host (no ssh, no simulator).
@Suite struct YcrunTVTests {
    static let tvRoot = "/data/ycode/runtimes/tvOS-27.2-24K150/RuntimeRoot"
    static let tvDir = "ycode-device-apple-tv-4k-3rd-gen-1080p-27.2"
    static let tvName = "Apple TV 4K (3rd generation) (at 1080p) (XIDE)"

    /// The IDE's host with its iOS 27.1 runtime and a tvOS 27.2 one.
    func harness(tvBooted: Bool = true) -> Harness {
        let h = Harness()
        h.configureRemote()
        var s = RemoteSimulatorSettings.load(h.defaults)
        s.otherRuntimeRoots = [Self.tvRoot]
        s.save(h.defaults)
        RemoteSimulatorSettings.saveRuntimeVersion("27.2", root: Self.tvRoot, h.defaults, primary: false)
        RemoteSimulatorSettings.saveRuntimePlatform("tvOS", root: Self.tvRoot, h.defaults)
        h.runner.on("st() {", 0, "ycode-device Shutdown\n\(Self.tvDir) \(tvBooted ? "Booted" : "Shutdown")\n")
        return h
    }

    @Test func deviceTypesListTheAppleTVs() throws {
        let h = Harness()
        #expect(Ycrun.main(["simctl", "list", "-j", "devicetypes"], env: h.env()) == 0)
        let o = try JSONSerialization.jsonObject(with: Data(h.out.joined().utf8)) as! [String: Any]
        let tvs = (o["devicetypes"] as! [[String: Any]]).filter { $0["productFamily"] as? String == "Apple TV" }
        #expect(tvs.map { $0["identifier"] as? String } == ["apple-tv-4k-3rd-gen-1080p", "apple-tv-4k-3rd-gen"])
        #expect(tvs.allSatisfy { $0["platform"] as? String == "tvOS" })
        #expect(SimDeviceTypes.named("Apple TV 4K (3rd generation)")?.id == "apple-tv-4k-3rd-gen")
        #expect(SimDeviceTypes.named("com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-at-1080p")?.id == "apple-tv-4k-3rd-gen-1080p")
    }

    @Test func aTVOSRuntimeHasTwoAppleTVs() throws {
        let h = harness()
        #expect(Ycrun.main(["simctl", "list", "devices"], env: h.env(Harness.mac)) == 0)
        let i = try #require(h.out.firstIndex { $0.hasPrefix("-- tvOS 27.2 (") })
        #expect(h.out[i + 1].hasPrefix("    \(Self.tvName) (") && h.out[i + 1].hasSuffix("(Booted)"))
        #expect(h.out[i + 2].hasPrefix("    Apple TV 4K (3rd generation) (XIDE) ("))
        h.out = []
        #expect(Ycrun.main(["simctl", "list", "-j", "runtimes"], env: h.env(Harness.mac)) == 0)
        let o = try JSONSerialization.jsonObject(with: Data(h.out.joined().utf8)) as! [String: Any]
        let tv = try #require((o["runtimes"] as! [[String: Any]]).first { $0["identifier"] as? String == "tvOS-27-2" })
        #expect(tv["platform"] as? String == "tvOS" && tv["runtimeRoot"] as? String == Self.tvRoot)
        // The iPhone rows are unchanged; the TVs are not iOS targets.
        let s = RemoteSimulatorSettings.load(h.defaults)
        #expect(s.targets.allSatisfy { $0.deviceType.platform == "iOS" })
        #expect(s.tvTargets.map(\.deviceDirectoryName) == [Self.tvDir, "ycode-device-apple-tv-4k-3rd-gen-27.2"])
    }

    @Test func createAndBootAnAppleTV() {
        let h = harness(tvBooted: false)
        #expect(Ycrun.main(["simctl", "create", "Living Room", "apple-tv-4k-3rd-gen"], env: h.env()) == 0)
        let created = RemoteSimulatorSettings.createdDevices(h.defaults)
        #expect(created.map(\.typeID) == ["apple-tv-4k-3rd-gen"] && created.map(\.runtimeRoot) == [Self.tvRoot])
        // A TV does not run on the iOS runtime.
        #expect(Ycrun.main(["simctl", "create", "X", "apple-tv-4k-3rd-gen", "iOS-27-1"], env: h.env()) == 1)
        #expect(Ycrun.main(["simctl", "boot", Self.tvName], env: h.env()) == 0)
        let start = h.runner.commands.first { $0.contains("nohup setsid") } ?? ""
        #expect(start.contains("--runtime-root") && start.contains(Self.tvRoot) && start.contains("apple-tv-4k-3rd-gen-1080p"), "\(start)")
    }

    @Test func remotePressesGoToTheControlSocket() {
        let h = harness()
        h.runner.on("--control 'remote' 'list'", 0, "ok menu=7/41 select=7/40\n")
        #expect(Ycrun.main(["simctl", "remote", Self.tvName, "select"], env: h.env()) == 0)
        #expect(h.runner.commands.contains { $0.contains("/devices/\(Self.tvDir)' --control 'remote' 'select'") })
        #expect(Ycrun.main(["simctl", "remote", "booted", "Up", "down", "back"], env: h.env()) == 0)
        #expect(h.runner.commands.contains { $0.hasSuffix("--control 'remote' 'press' 'up' 'down' 'menu'") })
        #expect(Ycrun.main(["simctl", "remote", Self.tvName, "playpause", "600"], env: h.env()) == 0)
        #expect(h.runner.commands.contains { $0.hasSuffix("--control 'remote' 'playPause' '600'") })
        #expect(Ycrun.main(["simctl", "remote", Self.tvName, "swipe", "left", "3"], env: h.env()) == 0)
        #expect(h.runner.commands.contains { $0.hasSuffix("--control 'remote' 'swipe' 'left' '3'") })
        #expect(Ycrun.main(["simctl", "remote", Self.tvName, "list"], env: h.env()) == 0)
        #expect(h.out.last == "menu=7/41 select=7/40")
    }

    @Test func remoteRefusesWhatItCannotDo() {
        let h = harness(tvBooted: false)
        h.runner.on("--control 'remote' 'tv'", 0, "error: remote: the guest's HID bundle is not registered\n")
        // Not a TV.
        #expect(Ycrun.main(["simctl", "remote", "iPhone Duo (XIDE)", "select"], env: h.env()) == 1)
        #expect(h.err.last?.contains("is not an Apple TV") == true)
        // Not booted.
        #expect(Ycrun.main(["simctl", "remote", Self.tvName, "select"], env: h.env()) == 1)
        #expect(h.err.last?.contains("is not booted") == true)
        // Usage errors exit 64 before any host command.
        for words in [["toaster"], ["swipe", "sideways"], ["swipe", "up", "0"], ["select", "99999"], []] {
            #expect(Ycrun.main(["simctl", "remote", Self.tvName] + words, env: h.env()) == YcrunExit.usage, "\(words)")
        }
        // The device's own error is the verb's.
        let b = harness()
        b.runner.on("--control 'remote' 'tv'", 0, "error: remote: the guest's HID bundle is not registered\n")
        #expect(Ycrun.main(["simctl", "remote", "booted", "home"], env: b.env()) == 1)
        #expect(b.err.last?.contains("HID bundle is not registered") == true)
        #expect(Ycrun.main(["simctl", "help", "remote"], env: b.env()) == 0)
        #expect(b.out.last?.contains("Apple TV") == true)
    }

    @Test func controlWords() throws {
        #expect(try SimctlRemote.controlWords(["select"]) == ["remote", "select"])
        #expect(try SimctlRemote.controlWords(["enter", "250"]) == ["remote", "select", "250"])
        #expect(try SimctlRemote.controlWords(["up", "up", "select"]) == ["remote", "press", "up", "up", "select"])
        #expect(try SimctlRemote.controlWords(["press", "menu"]) == ["remote", "press", "menu"])
        #expect(try SimctlRemote.controlWords(["swipe", "Right"]) == ["remote", "swipe", "right"])
        #expect(try SimctlRemote.controlWords(["list"]) == ["remote", "list"])
        #expect(try SimctlRemote.controlWords(["volume-up", "volumedown"]) == ["remote", "press", "volumeUp", "volumeDown"])
        #expect(throws: YcrunError.self) { try SimctlRemote.controlWords(["list", "x"]) }
        #expect(throws: YcrunError.self) { try SimctlRemote.controlWords(["press"]) }
    }
}
