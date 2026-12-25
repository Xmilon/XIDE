// XIDE: what running apps on the iPhone needs on this PC and on the iPhone,
// checked in order. PhoneSetupRunner downloads and installs it. xtool signs
// with the user's own Apple account and keeps the sign-in; XIDE stores no
// password or token.

import Foundation
import YcodeAppleID
import YcodeIOSKit
import YcodeSubprocess

public struct PhoneSetup: Equatable, Sendable {
    /// On Windows `xtool` is the linker, the one thing that XIDE's own xide-ios still needs.
    public enum Step: String, CaseIterable, Sendable { case system, swift, xtool, sdk, account, iphone, xlauncher }

    public enum Phone: Equatable, Sendable { case none, untrusted, developerOff, ready(udid: String) }

    /// What was found.
    public struct Facts: Equatable, Sendable {
        public var hasSystem = false, hasSwift = false, hasXtool = false, hasSDK = false, isSignedIn = false, hasXLauncher = false
        public var phone = Phone.none
        public init() {}
    }

    public var facts: Facts
    public init(facts: Facts) { self.facts = facts }

    public func isDone(_ s: Step) -> Bool {
        switch s {
        case .system: facts.hasSystem
        case .swift: facts.hasSwift
        case .xtool: facts.hasXtool
        case .sdk: facts.hasSDK
        case .account: facts.isSignedIn
        case .iphone: if case .ready = facts.phone { true } else { false }
        case .xlauncher: facts.hasXLauncher
        }
    }

    /// The first step not done: later ones wait for it.
    public var current: Step? { Step.allCases.first { !isDone($0) } }

    public static func title(_ s: Step) -> String {
        switch s {
        case .system: "System packages"
        case .swift: "Swift"
        #if os(Windows)
        case .xtool: "LLVM"
        #else
        case .xtool: "xtool"
        #endif
        case .sdk: "iOS SDK"
        case .account: "Account email"
        case .iphone: "iPhone"
        case .xlauncher: "XLauncher"
        }
    }

    /// What the step is, or what the user has to do in it.
    public func detail(_ s: Step) -> String {
        switch s {
        #if os(Windows)
        case .system: "Microsoft's C++ build tools (about 7 GB), Git, LLVM and Apple Devices, Apple's app that talks to iPhones over the cable. Windows asks for your permission."
        case .swift: "The Swift compiler, from swift.org."
        case .xtool: "Its linker puts your apps together."
        #else
        case .system: "The service that talks to iPhones over the cable, a C compiler and a few libraries, from your system's own packages. Your PC asks for your password."
        case .swift: "The Swift compiler, from swift.org. The download is about 1.1 GB."
        case .xtool: "It builds, signs and installs your apps."
        #endif
        case .sdk: "It is part of Xcode, which only you can download, with your Apple Account. Save Xcode 27.2, as a .xip file, in your Downloads folder and leave it there: XIDE finds it and does the rest."
        #if os(Windows)
        case .account: "The email and password of your Apple Account. A free one is enough: 3 apps, renewed every 7 days. Windows keeps the sign-in locked to your user."
        #else
        case .account: "The email and password of your Apple Account. A free one is enough: 3 apps, renewed every 7 days. xtool keeps the sign-in on this PC."
        #endif
        case .iphone:
            switch facts.phone {
            #if os(Windows)
            case .none: "The Apple Devices app opens: press Agree in it and leave it open. Then connect the iPhone with the cable, unlock it and tap Trust."
            #else
            case .none: "Connect it with the cable and unlock it."
            #endif
            case .untrusted: "Unlock it and tap Trust."
            case .developerOff: "On the iPhone, open Settings, Privacy & Security, Developer Mode, and turn it on. The iPhone restarts."
            case .ready: "Connected."
            }
        case .xlauncher: "Apps you add to it need no app slot of their own. If the iPhone asks, allow the app in Settings, General, VPN & Device Management."
        }
    }

    /// Looks at this PC and the iPhone. It installs nothing.
    public static func check(environment: [String: String] = ProcessInfo.processInfo.environment) -> PhoneSetup {
        var f = Facts()
        #if os(Windows)
        let found = IOSTools.searchEnvironment(environment)
        f.hasSwift = SearchPath.find("swift", environment: found) != nil
        f.hasSystem = SetupTools.missingForAll(found).allSatisfy { $0 == SetupTools.llvm } && SetupTools.hasAppleDevices(found)
        f.hasXtool = IOSTools.linker(found) != nil
        f.hasSDK = IPhoneSDK.standard(environment).isInstalled
        f.isSignedIn = isSignedIn(environment)
        #else
        f.hasSwift = ShellToolchain.locate("swift", environment: environment) != nil
        f.hasSystem = SetupTools.hasSystemPackages(hasSwift: f.hasSwift, environment: environment)
        if let xtool = ShellToolchain.locate("xtool", environment: environment), isNewEnough(PackageBuildEngine.run([xtool, "--version"])) {
            f.hasXtool = true
            f.hasSDK = PackageBuildEngine.run([xtool, "sdk", "status"])?.contains("is installed") ?? false
            f.isSignedIn = isSignedIn(environment)
        }
        #endif
        if let phone = PhoneRun.phoneTool(environment) { read(PackageBuildEngine.run([phone, "check", launcherID]) ?? "", into: &f) }
        return PhoneSetup(facts: f)
    }

    /// Whether an Apple Account is signed in on this PC, as installing an app on the iPhone needs.
    static func isSignedIn(_ environment: [String: String]) -> Bool {
        #if os(Windows)
        return !AppleIDAccounts.user(environment: environment).accounts().isEmpty
        #else
        guard let xtool = ShellToolchain.locate("xtool", environment: environment) else { return false }
        return PackageBuildEngine.run([xtool, "auth", "status"])?.contains("Logged in") ?? false
        #endif
    }

    static let launcherID = "com.example.XLauncher"

    /// "xtool 1.26.0": older ones ask a server for Apple's sign-in headers that is gone.
    static func isNewEnough(_ version: String?) -> Bool {
        guard let m = version?.firstMatch(of: /(\d+)\.(\d+)/), let major = Int(m.1), let minor = Int(m.2) else { return false }
        return (major, minor) >= (1, 26)
    }

    /// `xide-phone check`: "<udid>\t<state>\t<app or ->" per iPhone; the first ready one counts.
    static func read(_ output: String, into f: inout Facts) {
        for line in output.split(separator: "\n") {
            let part = line.split(separator: "\t")
            guard part.count == 3 else { continue }
            switch part[1] {
            case "ready":
                f.phone = .ready(udid: String(part[0]))
                f.hasXLauncher = part[2] != "-"
                return
            case "developer-off": f.phone = .developerOff
            default: if f.phone == .none { f.phone = .untrusted }
            }
        }
    }
}
