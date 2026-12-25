// XIDE: the iPhone guide in the phone panel: what the user does on the iPhone
// and with the Apple Account, step by step. PhoneSetup checks and installs.

import Foundation

public enum PhoneGuide: String, CaseIterable, Sendable {
    case need, account, connect, developerMode, xcode, trust, run, weekly, problems
    // What XIDE does its own way.
    case tweak, languages, xcodeProject, limits

    /// The first page under the heading "Beyond a first app".
    public static let firstExtra = PhoneGuide.tweak

    public var title: String {
        switch self {
        case .need: "What you need"
        case .account: "Get a free developer account"
        case .connect: "Connect the iPhone"
        case .developerMode: "Turn on Developer Mode"
        case .xcode: "Download Xcode"
        case .trust: "Allow your apps"
        case .run: "Run your first app"
        case .weekly: "Every 7 days"
        case .problems: "If something does not work"
        case .tweak: "Make a tweak"
        case .languages: "Use C, C++, Objective-C or Rust"
        case .xcodeProject: "Bring an Xcode project"
        case .limits: "What cannot be built here"
        }
    }

    public var symbol: String {
        switch self {
        case .need: "checklist"
        case .account: "person.crop.circle"
        case .connect: "iphone"
        case .developerMode: "hammer"
        case .xcode: "square.and.arrow.down"
        case .trust: "checkmark.shield"
        case .run: "play"
        case .weekly: "clock"
        case .problems: "questionmark.circle"
        case .tweak: "puzzlepiece.extension"
        case .languages: "chevron.left.forwardslash.chevron.right"
        case .xcodeProject: "folder"
        case .limits: "exclamationmark.triangle"
        }
    }

    public var steps: [String] {
        switch self {
        case .need: [
            "An iPhone with iOS 26 or later, and its passcode.",
            "A cable that carries data. Some cables only charge.",
            "An Apple Account. A free one is enough; you do not need the paid developer program. A second, unused account is the careful choice.",
        ]
        case .account: [
            "If you have no Apple Account, create one on Apple's account page.",
            "Turn on two-factor authentication: on the iPhone, open Settings, tap your name, then Sign-In & Security. Apple sends a code when you sign in.",
            "Open Apple's developer page, sign in and accept the agreement. You do not have to pay or join the program.",
            {
                #if os(Windows)
                "Press Set Up in XIDE, or Sign In here. XIDE asks for your account email, the password and the code. Windows keeps the sign-in locked to your user."
                #else
                "Press Set Up in XIDE, or Sign In here. XIDE asks for your account email, the password and the code. xtool keeps the sign-in on this PC."
                #endif
            }(),
        ]
        case .connect: [
            {
                #if os(Windows)
                "Open the Apple Devices app, press Agree and leave it open. Then connect the iPhone to this PC with the cable."
                #else
                "Connect the iPhone to this PC with the cable."
                #endif
            }(),
            "Unlock it.",
            "Tap Trust when the iPhone asks, and enter its passcode.",
        ]
        case .developerMode: [
            "Leave the iPhone connected: the switch appears only after XIDE has seen the iPhone.",
            "On the iPhone, open Settings, then Privacy & Security.",
            "Scroll to the end, tap Developer Mode and turn it on.",
            "Tap Restart. When the iPhone is on again, unlock it, tap Turn On and enter the passcode.",
        ]
        case .xcode: [
            "The iOS SDK is part of Xcode, and only you can download it from Apple.",
            "Open the download page, sign in with your Apple Account and download Xcode 27.2, the .xip file.",
            "Save the file in your Downloads folder and do not unpack it. XIDE finds it and does the rest.",
        ]
        case .trust: [
            "This is needed once, after the first app is installed.",
            "Connect the iPhone to the internet.",
            "On the iPhone, open Settings, General, VPN & Device Management.",
            "Tap your Apple Account under Developer App, then Trust.",
        ]
        case .run: [
            "Choose File, New, Project, then App. Choose Template also has a game, a document app, an augmented reality app, an app with a widget, a library and a tweak.",
            "Or open a project you have: if it is not made for the iPhone yet, choose Product, Make iOS Project.",
            "Choose your iPhone at the top of the window.",
            "Leave the iPhone unlocked and press Run. XIDE builds, installs and opens the app.",
            "The panel shows the iPhone live. Click to tap, drag to swipe.",
        ]
        case .weekly: [
            "With a free account, an app stops opening after 7 days. Press Run again to renew it.",
            "The iPhone keeps up to 3 of your own apps at a time. XLauncher is one of them.",
            "To use none of the 3 places, choose your iPhone “(in XLauncher)” at the top of the window: the app then runs inside XLauncher. Widgets and extensions do not work there. In XLauncher, turn on Settings, Developer, and then Debug mode in Developer tools.",
            "Do not delete an app to fix this: that also deletes its data.",
        ]
        case .problems: [
            "The iPhone is not found: unlock it, try another cable or USB port, and tap Trust.",
            "There is no Developer Mode in Settings: connect the iPhone, wait a moment, then close Settings and open it again.",
            "Untrusted Developer: follow the step Allow your apps.",
            "An installation does not end: go to the Home Screen on the iPhone and run again.",
            "The iPhone does not answer: restart it, unlock it and try again.",
        ]
        case .tweak: [
            "A tweak changes another app. It works in apps that run inside XLauncher, or on a jailbroken iPhone.",
            "Choose File, New, Project, then Choose Template. Under iOS, choose iPhone Tweak, in Swift or Objective-C.",
            "In the .plist file, write the bundle ID of the app to change. The control file has the name and the version.",
            "Choose Product, Build. The .deb file is in the project's build folder. To try it, choose your iPhone “(in XLauncher)” and press Run: XIDE adds the tweak to the app and opens it. The app must already be in XLauncher.",
            "To add it by hand, send the .deb to the iPhone. In XLauncher, touch and hold the app, open its settings and add the .deb.",
        ]
        case .languages: [
            "Open an iPhone app project and choose File, Add Code In, then the language.",
            "XIDE adds a small working example and says how to call it from Swift.",
            "To add a function, write it in the source file and declare it in the header file, in the include folder.",
            "Rust has to be installed once, from rustup.rs. XIDE runs cargo before every build.",
        ]
        case .xcodeProject: [
            "Open the .xcodeproj or .xcworkspace file and choose Product, Make iOS Project. XIDE checks first what cannot be built here, then adds one file, xtool.yml.",
            "Xcode projects are built with a test version of xtool, called xtool2. Installing them on the iPhone was not tried yet.",
            "To take an app made here to a Mac, choose Product, Create Xcode Project.",
        ]
        case .limits: [
            "Storyboards, XIB files and .metal files: only Apple's tools compile them. Make the screens in SwiftUI or in code. A new iPhone Game with Metal shows how the iPhone compiles shaders itself.",
            "SwiftData, and apps that need CocoaPods or Carthage.",
            "Asset catalogs in a package. Put pictures beside the code and list them as resources in Package.swift. In Xcode projects asset catalogs work.",
            "With a free account: push notifications, Siri, NFC, VPN and associated domains.",
            "Apps for the App Store: sending them to Apple needs a Mac and the paid program.",
        ]
        }
    }

    /// Apple's pages for the step: button title and address.
    public var links: [(title: String, url: URL)] {
        switch self {
        case .account: [("Create Apple Account", URL(string: "https://account.apple.com/account")!), ("Open Developer Page", URL(string: "https://developer.apple.com/account")!)]
        case .xcode: [("Open Download Page", PhoneSetupRunner.xcodePage!)]
        case .languages: [("Open rustup.rs", URL(string: "https://rustup.rs")!)]
        default: []
        }
    }

    /// Where the guide opens while the setup waits for this step.
    public init(for step: PhoneSetup.Step?, phone: PhoneSetup.Phone) {
        self = switch step {
        case .system, .swift, .xtool: .need
        case .sdk: .xcode
        case .account: .account
        case .iphone: phone == .developerOff ? .developerMode : .connect
        case .xlauncher: .trust
        case nil: .run
        }
    }

    /// Checked off by what the setup found; nil for steps it cannot see.
    public func isDone(_ s: PhoneSetup) -> Bool? {
        switch self {
        case .account: s.isDone(.account)
        case .connect: s.facts.phone == .developerOff || s.isDone(.iphone)
        case .developerMode: s.isDone(.iphone)
        case .xcode: s.isDone(.sdk)
        default: nil
        }
    }
}
