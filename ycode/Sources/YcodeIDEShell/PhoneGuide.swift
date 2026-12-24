// XIDE: the iPhone guide in the phone panel: what the user does on the iPhone
// and with the Apple Account, step by step. PhoneSetup checks and installs.

import Foundation

public enum PhoneGuide: String, CaseIterable, Sendable {
    case need, account, connect, developerMode, xcode, trust, run, weekly, problems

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
            "Press Set Up in XIDE. The terminal asks for the account and the code. xtool keeps the sign-in on this PC.",
        ]
        case .connect: [
            "Connect the iPhone to this PC with the cable.",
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
            "Open the download page, sign in with your Apple Account and download Xcode 27.1.",
            "Save the file in your Downloads folder and do not unpack it. XIDE finds it and does the rest.",
        ]
        case .trust: [
            "This is needed once, after the first app is installed.",
            "Connect the iPhone to the internet.",
            "On the iPhone, open Settings, General, VPN & Device Management.",
            "Tap your Apple Account under Developer App, then Trust.",
        ]
        case .run: [
            "Open a project. If it is not made for the iPhone yet, choose Product, Make iOS Project.",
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
        }
    }

    /// Apple's pages for the step: button title and address.
    public var links: [(title: String, url: URL)] {
        switch self {
        case .account: [("Create Apple Account", URL(string: "https://account.apple.com/account")!), ("Open Developer Page", URL(string: "https://developer.apple.com/account")!)]
        case .xcode: [("Open Download Page", PhoneSetupRunner.xcodePage!)]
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
