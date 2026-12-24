// XIDE: what the live iPhone needs on this PC, checked in order. XLauncher
// (https://github.com/Xmilon/XLauncher) controls the phone and holds the apps;
// xtool signs with the user's own Apple account. XIDE stores no password or
// token: xtool keeps the sign-in.

import Foundation

public struct PhoneSetup: Equatable, Sendable {
    public enum Step: String, CaseIterable, Sendable { case xtool, sdk, account, xlauncher, ffmpeg, iphone }

    /// What was found on this PC.
    public struct Facts: Equatable, Sendable {
        public var hasXtool = false, hasSDK = false, isSignedIn = false, hasXLauncher = false, hasFFmpeg = false, hasIPhone = false
        public init() {}
    }

    public var facts: Facts
    public init(facts: Facts) { self.facts = facts }

    public func isDone(_ s: Step) -> Bool {
        switch s {
        case .xtool: facts.hasXtool
        case .sdk: facts.hasSDK
        case .account: facts.isSignedIn
        case .xlauncher: facts.hasXLauncher
        case .ffmpeg: facts.hasFFmpeg
        case .iphone: facts.hasIPhone
        }
    }

    /// The first step not done: later ones wait for it.
    public var current: Step? { Step.allCases.first { !isDone($0) } }

    public static func title(_ s: Step) -> String {
        switch s {
        case .xtool: "Install xtool"
        case .sdk: "Add the iOS SDK"
        case .account: "Sign in to your Apple Account"
        case .xlauncher: "Set up XLauncher"
        case .ffmpeg: "Install FFmpeg"
        case .iphone: "Connect your iPhone"
        }
    }

    public static func detail(_ s: Step) -> String {
        switch s {
        case .xtool: "xtool builds, signs and installs your apps. Get version 1.26 or later from xtool.sh and put it in your PATH."
        case .sdk: "xtool makes it from the Xcode.xip that you download from Apple."
        case .account: "A free Apple developer account is enough: 3 apps, renewed every 7 days. xtool asks for the sign-in and keeps it on this PC."
        case .xlauncher: "XLauncher shows and controls the iPhone, and runs your apps without using more app slots. Its setup asks for the iPhone and your team."
        case .ffmpeg: "It decodes the iPhone's live picture."
        case .iphone: "Plug it in, unlock it, tap Trust, and turn on Developer Mode in Settings, Privacy & Security."
        }
    }

    /// The command that does a step in a terminal (nil: nothing to run).
    public static func command(_ s: Step, xlauncher: String) -> String? {
        switch s {
        case .xtool, .iphone: nil
        case .sdk: "xtool setup"
        case .account: "xtool auth login"
        case .xlauncher: FileManager.default.fileExists(atPath: xlauncher)
            ? "cd '\(xlauncher)' && ./setup.sh"
            : "git clone https://github.com/Xmilon/XLauncher '\(xlauncher)' && cd '\(xlauncher)' && ./setup.sh"
        case .ffmpeg: "sudo pacman -S ffmpeg"
        }
    }

    /// XLauncher's folder: `XIDE_XLAUNCHER`, else ~/Projects/XLauncher.
    public static func xlauncherFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        environment["XIDE_XLAUNCHER"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/Projects/XLauncher"
    }

    /// Looks at this PC. It only reads: nothing is installed, and the iPhone is only listed.
    public static func check(environment: [String: String] = ProcessInfo.processInfo.environment) -> PhoneSetup {
        var f = Facts()
        let fm = FileManager.default
        if let xtool = ShellToolchain.locate("xtool", environment: environment) {
            f.hasXtool = true
            f.hasSDK = PackageBuildEngine.run([xtool, "sdk", "status"])?.contains("is installed") ?? false
            f.isSignedIn = PackageBuildEngine.run([xtool, "auth", "status"])?.contains("Logged in") ?? false
        }
        let folder = xlauncherFolder(environment: environment)
        f.hasXLauncher = fm.isExecutableFile(atPath: folder + "/tools/phone") && fm.fileExists(atPath: folder + "/tools/local.env")
        f.hasFFmpeg = ShellToolchain.locate("ffmpeg", environment: environment) != nil
        if let list = ShellToolchain.locate("idevice_id", environment: environment) {
            f.hasIPhone = !(PackageBuildEngine.run([list, "-l"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return PhoneSetup(facts: f)
    }
}
