import Foundation
import YcodePlist
import YcodeProject

// P-099: the capability library's content as one data table, and the
// add / remove edits for any entry. UI-free: the macOS panel and the Linux
// panel list `CapabilityCatalog.shown`.

/// A value written into the entitlements file.
public enum EntitlementValue: Equatable, Sendable {
    case bool(Bool)
    case string(String)
    case strings([String])

    var item: PropertyListItem {
        switch self {
        case .bool(let b): .bool(b)
        case .string(let s): .string(s)
        case .strings(let a): .array(a.map { .string($0) })
        }
    }
}

/// One capability of the library.
public struct CapabilityDefinition: Equatable, Sendable {
    public var name: String
    /// Ycode's own one-line description (after Apple's public capability
    /// and entitlement documentation, level 1).
    public var summary: String
    /// Platforms that offer it ("iOS", "macOS", "watchOS", "tvOS", "visionOS").
    public var platforms: Set<String>
    /// Entitlements written with their initial values.
    public var entitlements: [EntitlementKey]
    /// Build settings written (name, value).
    public var settings: [SettingValue]
    /// Info.plist keys written through `INFOPLIST_KEY_*` (generated
    /// Info.plist) — none of the entries needs one today.
    public var symbol: String
    /// The library's group (nil until the dirty capture gives the
    /// reference's grouping; the list is alphabetical meanwhile).
    public var group: String?
    /// Needs an Apple service (App ID registration, a provisioning profile
    /// with the entitlement) even when Ycode writes everything. Computed
    /// from the entitlement keys (`signing.md` §4.2: only `com.apple.security.*`
    /// entitlements need no profile on the Mac) unless set.
    public var requiresAppleService: Bool
    /// From the public documentation, not yet confirmed by the dirty
    /// capture (name, order, grouping).
    public var isPendingCapture: Bool

    public struct EntitlementKey: Equatable, Sendable {
        public var key: String
        public var value: EntitlementValue
    }

    public struct SettingValue: Equatable, Sendable {
        public var name: String
        public var value: String
        /// The value removing the capability writes; nil deletes the key.
        /// Hardened Runtime writes NO and keeps the key
        /// (`workflows-observed.md` §5, level 2).
        public var removedValue: String?
    }

    init(_ name: String, _ summary: String, _ platforms: Set<String>, symbol: String, entitlements: [(String, EntitlementValue)] = [],
         settings: [(String, String)] = [], removedSettings: [String: String] = [:], service: Bool? = nil, pending: Bool = true) {
        self.name = name
        self.summary = summary
        self.platforms = platforms
        self.symbol = symbol
        self.entitlements = entitlements.map { EntitlementKey(key: $0.0, value: $0.1) }
        self.settings = settings.map { SettingValue(name: $0.0, value: $0.1, removedValue: removedSettings[$0.0]) }
        group = nil
        requiresAppleService = service ?? entitlements.contains { !$0.0.hasPrefix("com.apple.security.") }
        isPendingCapture = pending
    }

    /// Ycode knows what the capability writes (entitlements or settings).
    /// A name the reference lists whose payload is not specified yet is
    /// listed (option (b)) but cannot be added.
    public var writesSomething: Bool { !entitlements.isEmpty || !settings.isEmpty }
    public var canAdd: Bool { writesSomething }

    /// The note the library and the capability's section show: for a
    /// service-backed capability (owner decision 14, option (b)), or for a
    /// listed name whose payload Ycode does not know yet.
    public var serviceNote: String? {
        if !writesSomething && !requiresAppleService { return CapabilityCatalog.notYetSupportedNote }
        return requiresAppleService ? CapabilityCatalog.serviceNote : nil
    }
}

/// The capability library's content.
public enum CapabilityCatalog {
    /// Owner decision 14 (P-099), still open. `.full` is option (b): every
    /// capability, service-backed ones with an honest note. `.entitlementOnly`
    /// is option (a): only those that need no Apple service. Changing the
    /// decision is this one line.
    public enum Listing: Sendable { case full, entitlementOnly }
    public static let listing: Listing = .full

    /// The note on service-backed capabilities (Ycode's own wording).
    public static let serviceNote =
        "XIDE writes this capability\u{2019}s entitlements, but it can\u{2019}t register the Apple service behind it. "
            + "Register the service for your App ID in your developer account before you sign for a device or distribute."

    /// The note on a listed capability Ycode cannot add yet.
    public static let notYetSupportedNote =
        "XIDE lists this capability but doesn\u{2019}t know yet what it writes, so it can\u{2019}t add it."

    static let all5: Set<String> = ["iOS", "macOS", "watchOS", "tvOS", "visionOS"]
    static let ios: Set<String> = ["iOS"]
    static let mac: Set<String> = ["macOS"]
    static let iosMac: Set<String> = ["iOS", "macOS"]

    /// Every capability, alphabetical. The six of `specs/ide/project-editor.md`
    /// (App Sandbox and its options, Hardened Runtime) are confirmed; the
    /// rest come from Apple's public capability documentation and wait for
    /// the dirty capture's names, order and grouping (`isPendingCapture`).
    public static let all: [CapabilityDefinition] = [
        .init("5G Network Slicing", "Routes the app\u{2019}s traffic over a network slice for its category.", ios, symbol: "antenna.radiowaves.left.and.right",
              entitlements: [("com.apple.developer.networking.slicing.appcategory", .strings([]))]),
        .init("Access Wi-Fi Information", "Reads the name of the Wi-Fi network the device is joined to.", ios, symbol: "wifi",
              entitlements: [("com.apple.developer.networking.wifi-info", .bool(true))]),
        .init("App Attest", "Proves to your server that requests come from a genuine copy of the app.", iosMac, symbol: "checkmark.shield",
              entitlements: [("com.apple.developer.devicecheck.appattest-environment", .string("development"))]),
        .init("App Groups", "Shares containers and preferences between apps and extensions of one team.", all5, symbol: "square.stack.3d.up",
              entitlements: [("com.apple.security.application-groups", .strings([]))]),
        .init("App Sandbox", "Restricts the app to its own container and the resources it declares.", mac, symbol: "shippingbox",
              entitlements: [("com.apple.security.app-sandbox", .bool(true))], pending: false),
        .init("Apple Events", "Sends Apple events to other apps to automate them.", mac, symbol: "arrow.left.arrow.right",
              entitlements: [("com.apple.security.automation.apple-events", .bool(true))]),
        .init("Apple Pay", "Takes payments for physical goods and services.", ["iOS", "macOS", "watchOS", "visionOS"], symbol: "creditcard",
              entitlements: [("com.apple.developer.in-app-payments", .strings([]))]),
        .init("Associated Domains", "Links the app to your websites for universal links, shared credentials and more.", all5, symbol: "link",
              entitlements: [("com.apple.developer.associated-domains", .strings([]))]),
        .init("AutoFill Credential Provider", "Offers the user\u{2019}s passwords from the app when another app asks for them.", iosMac, symbol: "key",
              entitlements: [("com.apple.developer.authentication-services.autofill-credential-provider", .bool(true))]),
        .init("Background Modes", "Keeps the app running in the background for the modes it declares.", ["iOS", "watchOS", "tvOS", "visionOS"],
              symbol: "arrow.clockwise", settings: [("INFOPLIST_KEY_UIBackgroundModes", "")], service: false),
        .init("ClassKit", "Shares the app\u{2019}s activities and progress with schoolwork apps.", iosMac, symbol: "graduationcap",
              entitlements: [("com.apple.developer.ClassKit-environment", .string("development"))]),
        .init("Communication Notifications", "Shows calls and messages with the sender\u{2019}s picture and name.", iosMac, symbol: "bubble.left",
              entitlements: [("com.apple.developer.usernotifications.communication", .bool(true))]),
        .init("Custom Network Protocol", "Lets the app implement its own network protocol with the system\u{2019}s help.", ios, symbol: "network",
              entitlements: [("com.apple.developer.networking.custom-protocol", .bool(true))]),
        .init("Data Protection", "Encrypts the app\u{2019}s files while the device is locked.", ["iOS", "watchOS", "visionOS"], symbol: "lock.doc",
              entitlements: [("com.apple.developer.default-data-protection", .string("NSFileProtectionComplete"))]),
        .init("Declared Age Range", "Asks for the user\u{2019}s age range to tailor the app\u{2019}s content.", ios, symbol: "person.badge.shield.checkmark",
              entitlements: [("com.apple.developer.declared-age-range", .bool(true))]),
        .init("Default Calling App", "Lets the user choose the app for phone calls.", ios, symbol: "phone",
              entitlements: [("com.apple.developer.calling-app", .bool(true))]),
        .init("Default Messaging App", "Lets the user choose the app for messages.", ios, symbol: "message",
              entitlements: [("com.apple.developer.messaging-app", .bool(true))]),
        .init("Default Navigation App", "Lets the user choose the app for directions.", ios, symbol: "location",
              entitlements: [("com.apple.developer.navigation-app", .bool(true))]),
        .init("Driver Extension", "Lets the app install and talk to drivers that run outside the kernel.", iosMac, symbol: "cpu",
              entitlements: [("com.apple.developer.driverkit", .bool(true))]),
        .init("Extended Virtual Addressing", "Gives the app a larger virtual address space.", ios, symbol: "memorychip",
              entitlements: [("com.apple.developer.kernel.extended-virtual-addressing", .bool(true))]),
        .init("Family Controls (Development)", "Lets parents manage a child\u{2019}s device and app usage through the app.", ios, symbol: "person.2",
              entitlements: [("com.apple.developer.family-controls", .bool(true))]),
        .init("FileProvider Testing Mode", "Runs a file provider extension in its testing mode.", iosMac, symbol: "folder",
              entitlements: [("com.apple.developer.fileprovider.testing-mode", .bool(true))]),
        .init("Fonts", "Installs fonts for use by other apps.", ios, symbol: "textformat",
              entitlements: [("com.apple.developer.user-fonts", .strings(["app-usage"]))]),
        .init("Game Center", "Adds leaderboards, achievements and multiplayer.", all5, symbol: "trophy",
              entitlements: [("com.apple.developer.game-center", .bool(true))]),
        .init("Game Controllers", "Declares the game controllers the app supports.", ["iOS", "macOS", "tvOS", "visionOS"], symbol: "gamecontroller",
              settings: [("INFOPLIST_KEY_GCSupportsControllerUserInteraction", "YES")], service: false),
        .init("Group Activities", "Shares an activity with people in a call.", ["iOS", "macOS", "tvOS", "visionOS"], symbol: "person.3",
              entitlements: [("com.apple.developer.group-session", .bool(true))]),
        .init("Hardened Runtime", "Protects the process from code injection and memory tampering.", mac, symbol: "lock.shield",
              settings: [("ENABLE_HARDENED_RUNTIME", "YES")], removedSettings: ["ENABLE_HARDENED_RUNTIME": "NO"], pending: false),
        .init("Head Pose", "Reads the position of the user\u{2019}s head from supported headphones.", ios, symbol: "headphones",
              entitlements: [("com.apple.developer.coremotion.head-pose", .bool(true))]),
        .init("HealthKit", "Reads and writes the user\u{2019}s health data with their permission.", ["iOS", "watchOS", "visionOS"], symbol: "heart",
              entitlements: [("com.apple.developer.healthkit", .bool(true)), ("com.apple.developer.healthkit.access", .strings([]))]),
        .init("HomeKit", "Controls home accessories.", ["iOS", "watchOS", "tvOS", "visionOS"], symbol: "house",
              entitlements: [("com.apple.developer.homekit", .bool(true))]),
        .init("Hotspot", "Joins and configures Wi-Fi networks.", ios, symbol: "wifi.router",
              entitlements: [("com.apple.developer.networking.HotspotConfiguration", .bool(true))]),
        .init("iCloud", "Stores data in the user\u{2019}s cloud storage and syncs it across devices.", all5, symbol: "cloud",
              entitlements: [("com.apple.developer.icloud-container-identifiers", .strings([])), ("com.apple.developer.icloud-services", .strings([]))]),
        .init("ID Verifier - Display Only", "Reads identity documents for display.", ios, symbol: "person.text.rectangle",
              entitlements: [("com.apple.developer.proximity-reader.identity.display", .bool(true))]),
        .init("In-App Purchase", "Sells digital content and subscriptions in the app.", all5, symbol: "cart", service: true),
        .init("Increased Memory Limit", "Asks the system for more memory than the default limit.", ios, symbol: "memorychip",
              entitlements: [("com.apple.developer.kernel.increased-memory-limit", .bool(true))]),
        .init("Inter-App Audio", "Shares audio with other apps on the device.", ios, symbol: "speaker.wave.2",
              entitlements: [("inter-app-audio", .bool(true))]),
        .init("Journaling Suggestions", "Offers moments from the user\u{2019}s day as journaling suggestions.", ios, symbol: "book",
              entitlements: [("com.apple.developer.journal.allow", .strings(["suggestions"]))]),
        .init("Keychain Sharing", "Shares keychain items between the team\u{2019}s apps.", all5, symbol: "key.horizontal",
              entitlements: [("keychain-access-groups", .strings([]))]),
        .init("Location Push Service Extension", "Answers location requests that arrive as push notifications.", ios, symbol: "location.circle",
              entitlements: [("com.apple.developer.location.push", .bool(true))]),
        .init("Low Latency HLS", "Plays live streams with low latency.", ["iOS", "macOS", "tvOS"], symbol: "play.rectangle",
              entitlements: [("com.apple.developer.coremedia.hls.low-latency", .bool(true))]),
        .init("Maps", "Offers routing for the transport modes the app supports.", ios, symbol: "map",
              settings: [("INFOPLIST_KEY_MKDirectionsApplicationSupportedModes", "")], service: true),
        .init("Matter Allow Setup Payload", "Reads a Matter accessory\u{2019}s setup payload during pairing.", ios, symbol: "dot.radiowaves.left.and.right",
              entitlements: [("com.apple.developer.matter.allow-setup-payload", .bool(true))]),
        .init("Media Device Discovery", "Finds media devices on the network for the app\u{2019}s extension.", ios, symbol: "tv.and.mediabox",
              entitlements: [("com.apple.developer.media-device-discovery-extension", .bool(true))]),
        .init("Messages Collaboration", "Starts collaboration on shared content from a conversation.", iosMac, symbol: "person.2.wave.2",
              entitlements: [("com.apple.developer.shared-with-you.collaboration", .bool(true))]),
        .init("Multipath", "Uses Wi-Fi and cellular at once for one connection.", ios, symbol: "point.3.connected.trianglepath.dotted",
              entitlements: [("com.apple.developer.networking.multipath", .bool(true))]),
        .init("NFC Tag Reading", "Reads NFC tags.", ios, symbol: "wave.3.right",
              entitlements: [("com.apple.developer.nfc.readersession.formats", .strings(["TAG"]))]),
        .init("Network Extensions", "Builds VPN, content filter and DNS extensions.", iosMac, symbol: "network.badge.shield.half.filled",
              entitlements: [("com.apple.developer.networking.networkextension", .strings([]))]),
        .init("On Demand Install Capable", "Marks an App Clip that can be installed on demand.", ios, symbol: "square.and.arrow.down",
              entitlements: [("com.apple.developer.on-demand-install-capable", .bool(true))]),
        .init("Personal VPN", "Configures and starts a personal VPN.", iosMac, symbol: "lock.rectangle",
              entitlements: [("com.apple.developer.networking.vpn.api", .strings(["allow-vpn"]))]),
        .init("Push Notifications", "Receives remote notifications.", all5, symbol: "bell",
              entitlements: [("aps-environment", .string("development"))]),
        .init("Push to Talk", "Sends and receives push-to-talk audio.", ios, symbol: "mic",
              entitlements: [("com.apple.developer.push-to-talk", .bool(true))]),
        .init("Sensitive Content Analysis", "Detects sensitive images and video on the device.", iosMac, symbol: "eye.slash",
              entitlements: [("com.apple.developer.sensitivecontentanalysis.client", .strings(["analysis"]))]),
        .init("Shared with You", "Shows content shared with the user in conversations.", iosMac, symbol: "person.2.crop.square.stack",
              entitlements: [("com.apple.developer.shared-with-you", .bool(true))]),
        .init("Sign In with Apple", "Lets people sign in with their account.", all5, symbol: "person.crop.circle.badge.checkmark",
              entitlements: [("com.apple.developer.applesignin", .strings(["Default"]))]),
        .init("Siri", "Handles requests the user makes by voice.", ["iOS", "macOS", "watchOS", "visionOS"], symbol: "waveform",
              entitlements: [("com.apple.developer.siri", .bool(true))]),
        .init("Spatial Audio Profile", "Uses the user\u{2019}s personalized spatial audio profile.", ios, symbol: "ear",
              entitlements: [("com.apple.developer.spatial-audio.profile-access", .bool(true))]),
        .init("System Extension", "Installs system extensions.", mac, symbol: "puzzlepiece.extension",
              entitlements: [("com.apple.developer.system-extension.install", .bool(true))]),
        .init("Tap to Pay on iPhone", "Accepts contactless payments on the device.", ios, symbol: "creditcard.viewfinder",
              entitlements: [("com.apple.developer.proximity-reader.payment.acceptance", .bool(true))]),
        .init("Time Sensitive Notifications", "Delivers notifications that break through Focus.", ["iOS", "macOS", "watchOS", "visionOS"],
              symbol: "clock.badge.exclamationmark", entitlements: [("com.apple.developer.usernotifications.time-sensitive", .bool(true))]),
        .init("User Management", "Supports several users on a shared device.", ["tvOS"], symbol: "person.2.circle",
              entitlements: [("com.apple.developer.user-management", .strings([]))]),
        .init("Wallet", "Adds and reads passes.", ["iOS", "watchOS"], symbol: "wallet.pass",
              entitlements: [("com.apple.developer.pass-type-identifiers", .strings(["$(TeamIdentifierPrefix)*"]))]),
        .init("Virtualization", "Runs virtual machines with the Virtualization framework.", mac, symbol: "square.on.square",
              entitlements: [("com.apple.security.virtualization", .bool(true))]),
        .init("WeatherKit", "Reads weather forecasts and conditions.", all5, symbol: "cloud.sun",
              entitlements: [("com.apple.developer.weatherkit", .bool(true))]),
        .init("Wireless Accessory Configuration", "Sets up Wi-Fi accessories.", ios, symbol: "dot.radiowaves.right",
              entitlements: [("com.apple.external-accessory.wireless-configuration", .bool(true))]),
    ]

    // MARK: The reference's lists (P-099)

    /// The macOS app target's library: 80 names in the reference's order
    /// (`workflows-observed.md` §5, level 3: interop facts; they do not
    /// decide owner decision 14).
    public static let macOSNames: [String] = [
        "Account Creation Requires Phone Number", "App Attest Opt-In", "App Data", "App Groups", "App Sandbox", "App Transport Security Exception",
        "Apple Events", "Apple Pay", "Associated Domains", "AutoFill Credential Provider", "Bluetooth", "Bluetooth (While In Use)", "Calendars",
        "Calendars (Write Only)", "Camera", "Claim USB Accessory", "ClassKit", "Communication Notifications", "Contacts", "Custom Network Protocol",
        "Declared Age Range", "Desktop Folder", "Documents Folder", "Downloads Folder", "Driver Extension",
        "DriverKit Allow Any UserClient (development)", "DriverKit Family MIDI (development)", "EnergyKit", "EnergyKit LoadEvents",
        "Enhanced Security", "File Provider Domain", "File Provider Presence", "FileProvider Testing Mode", "Focus Status", "FSKit Module",
        "FSKit Mounter", "Game Center", "Game Controllers", "Group Activities", "Hardened Runtime", "Head Pose", "iCloud",
        "iCloud Extended Share Access", "Keychain Sharing", "Local Network", "Location (Always)", "Location Push Service Extension",
        "Managed App Installation UI", "Maps", "Matter Allow Setup Payload", "MDM Managed Associated Domains", "Media Extension Format Reader",
        "Media Extension Video Decoder", "Media Library", "Messages Collaboration", "Microphone", "Motion", "Nearby Interaction",
        "Nearby Interaction Allow Once", "Network Extensions", "Network Topology Observation", "Network Volumes", "Personal VPN", "Photo Library",
        "Push Notifications", "Reminders", "Removable Volumes", "Sensitive Content Analysis", "Shared with You", "Sign In with Apple",
        "Spatial Audio Profile", "Speech Recognition", "Suggested Actions", "Sustained Execution", "System Administration", "System Extension",
        "Time Sensitive Notifications", "Virtualization", "VMNet", "WeatherKit"
    ]

    /// The iOS app target's library in the reference's order, as far as
    /// the capture saw (§5: the spec counts 124 but names 120).
    public static let iOSNames: [String] = [
        "5G Network Slicing", "Access Wi-Fi Information", "Accessibility Merchant API Control", "Accessory Data Provider",
        "Accessory Setup Extension", "Accessory Transport Extension", "Accessory Transport Security", "Account Creation Requires Phone Number",
        "App Attest", "App Attest Opt-In", "App Groups", "App Transport Security Exception", "Apple Pay", "Associated Domains",
        "AutoFill Credential Provider", "Background GPU Access", "Background Modes", "Bluetooth", "Bluetooth (While In Use)", "Calendars",
        "Calendars (Write Only)", "Camera", "Carrier-Constrained Network Category and Optimized", "ClassKit", "Communication Notifications",
        "Contacts", "Critical Messaging", "Data Protection", "Declared Age Range", "Default Calling App", "Default Carrier Messaging App",
        "Default Dialer App", "Default Messaging App", "Default Navigation App", "Default Translation App", "Device Discovery Pairing Access",
        "Digital Credentials API - Mobile Document Provider", "Driver Extension", "DriverKit Communicates with Drivers",
        "DriverKit Family MIDI (development)", "EnergyKit", "EnergyKit LoadEvents", "Enhanced Security", "Extended Virtual Addressing", "Face ID",
        "Fall Detection Notifications", "Family Controls (Development)", "Family Controls App and Website Usage", "FileProvider Testing Mode",
        "FinanceKit Transaction Picker UI", "Fonts", "Foveated Streaming Session", "Game Center", "Game Controllers", "GameKit Friend List",
        "Group Activities", "Head Pose", "HealthKit", "HealthKit Estimate Recalibration", "HomeKit", "Hotspot", "iCloud",
        "iCloud Extended Share Access", "ID Verifier - Display Only", "Increased Debugging Memory Limit", "Increased Memory Limit",
        "Inter-App Audio", "Journaling Suggestions", "Keychain Sharing", "Local Network", "Location (Always)", "Location (When In Use)",
        "Location Push Service Extension", "Low-Latency Streaming", "Manage Thread Network Credentials (development)", "Managed App Installation UI",
        "Maps", "Matter Allow Setup Payload", "MDM Managed Associated Domains", "Media Library", "Media Sharing Extension", "Messages Collaboration",
        "Microphone", "Motion", "Multipath", "Multitasking Camera Access", "Nearby Interaction", "Nearby Interaction Allow Once",
        "Network Extensions", "Network Topology Observation", "NFC Scan", "NFC Tag Reading", "Personal VPN", "Photo Library",
        "Photo Library (Add Only)", "Push Notifications", "Push to Talk", "Reminders", "Sensitive Content Analysis", "SensorKit Reader Access",
        "Shallow Depth and Pressure", "Shared with You", "Side Button Access", "Sign In with Apple", "SIM Inserted for Wireless Carriers", "Siri",
        "Spatial Audio Profile", "Speech Recognition", "StoreKit External Purchases or Offers", "Suggested Actions", "Sustained Execution",
        "System Extension", "Tap to Share", "Time Sensitive Notifications", "Trust Insights", "User Tracking", "VoIP", "Wallet",
        "Wallet Financial Data", "Wallet Identity"
    ]
    /// The capture's iOS list may stop early after "Wallet Identity"; the
    /// catalog's iOS entries that sort after it are appended as best
    /// evidence (`iOSTailIsPendingCapture`).
    public static let iOSListMayBeIncomplete = true
    public static let iOSTailIsPendingCapture = true
    static let iOSTail: [String] = all.filter { $0.platforms.contains("iOS") && $0.name.localizedCaseInsensitiveCompare("Wallet Identity") == .orderedDescending }
        .map(\.name).filter { !iOSNames.contains($0) }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

    /// The list for one platform, in the reference's order; nil where the
    /// capture has no list (watchOS, tvOS, visionOS keep the catalog's).
    public static func referenceNames(platform: String) -> [String]? {
        switch platform {
        case "macOS": macOSNames
        case "iOS": iOSNames + iOSTail
        default: nil
        }
    }

    /// Names the reference lists that `all` has no entry for. Each writes
    /// its payload from `listedPayloads` (B7-F15-CAPLIB item 5); a name in
    /// `payloadUnknown` is listed with `notYetSupportedNote` and cannot be
    /// added.
    public static let listedOnly: [CapabilityDefinition] = {
        let known = Set(all.map(\.name))
        var seen = Set<String>()
        return (macOSNames + iOSNames).filter { !known.contains($0) && seen.insert($0).inserted }.map { name in
            var p = Set<String>()
            if macOSNames.contains(name) { p.insert("macOS") }
            if iOSNames.contains(name) { p.insert("iOS") }
            // Each with its own description and glyph (B7-F14-SETTINGS item 6).
            let payload = listedPayloads[name] ?? Payload()
            return CapabilityDefinition(name, listedOnlySummaries[name] ?? "", p, symbol: glyph(name.lowercased()),
                                        entitlements: payload.entitlements, settings: payload.settings,
                                        service: payload.entitlements.isEmpty ? false : nil, pending: true)
        }
    }()

    /// Every definition: the catalog's and the listed-only names.
    public static var everything: [CapabilityDefinition] { all + listedOnly }

    /// The App Sandbox's options: the four sandbox capabilities Ycode
    /// already writes (`project-editor.md`), shown inside the App Sandbox
    /// section rather than as library entries.
    public static let appSandboxOptions: [Capability] = [.incomingNetwork, .outgoingNetwork, .userSelectedFilesRead, .userSelectedFilesReadWrite]

    /// The entries the library shows under the current listing: option
    /// (b) every entry; option (a) only those that need no Apple service
    /// and whose payload Ycode writes.
    public static var shown: [CapabilityDefinition] {
        listing == .full ? everything : everything.filter { !$0.requiresAppleService && $0.writesSomething }
    }

    /// The library's list for a target's platforms. One platform with a
    /// captured list: that list's order. Otherwise alphabetical (ignoring
    /// case) over the platforms. Filtered by name (case-insensitive
    /// substring).
    public static func library(platforms: Set<String>, filter: String = "") -> [CapabilityDefinition] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        let pool = shown
        func keep(_ d: CapabilityDefinition) -> Bool { q.isEmpty || d.name.localizedCaseInsensitiveContains(q) }
        if platforms.count == 1, let platform = platforms.first, let names = referenceNames(platform: platform) {
            let byName = Dictionary(pool.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            return names.compactMap { byName[$0] }.filter(keep)
        }
        // A platform with a captured list offers its names; others offer
        // the catalog entries that name the platform.
        func offered(_ d: CapabilityDefinition, on p: String) -> Bool {
            referenceNames(platform: p)?.contains(d.name) ?? d.platforms.contains(p)
        }
        return pool.filter { d in platforms.isEmpty || platforms.contains { offered(d, on: $0) } }
            .filter(keep).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func definition(named name: String) -> CapabilityDefinition? { everything.first { $0.name == name } }

    // MARK: Library look (P-099)

    /// The library is 681 × 504, about centred over the workspace window
    /// (`workflows-observed.md` §5). The reference draws it as a separate
    /// dialog window; Ycode shows it as a panel inside the workspace window
    /// on both macOS and Linux (owner decision, 2026-12-15).
    public static let panelSize = (width: 681.0, height: 504.0)
    public static let isSeparateWindow = false
    public static let isInWindowPanel = true
    /// List rows are 48 pt in a 272-pt list; each row's icon is about
    /// 34 × 24. The detail pane is 370 pt.
    public static let rowHeight = 48.0
    public static let rowGlyphSize = 24.0
    public static let rowIconWidth = 34.0
    public static let listWidth = 272.0
    public static let detailWidth = 370.0
    /// The selection is a rounded fill inset 10 pt from both list edges,
    /// not the system's blue highlight; the row's text and glyph keep their
    /// colours on it. #2E4661 was observed in the dark appearance; the
    /// light one is Ycode's own (the same muted blue, light).
    public static let selectionFillHex = "#2E4661"
    public static let selectionFillLightHex = "#D5DEEA"
    public static let selectionInset = 10.0
    public static let selectionCornerRadius = 6.0
    public static func selectionFill(dark: Bool) -> UInt32 { dark ? 0x2E4661 : 0xD5DEEA }
    /// The list's text while the filter matches nothing.
    public static let noMatchesText = "No Matches"
    public static let noMatchesFontSize = 13.0
    /// The detail pane's side padding: the description spans the rest.
    public static let detailPadding = 16.0
    /// The detail pane is centred, its title bold at about 15 pt; the
    /// image is about 71 × 62.
    public static let detailTitleSize = 15.0
    public static let detailImageSize = (width: 71.0, height: 62.0)
    /// The top bar: a filter glyph (34 × 34), a borderless search field
    /// (557 × 36) with a large grey placeholder and the caret on open, and
    /// the "Switch to Icon View" and "Hide Details" toggles (18 × 18).
    public static let searchPlaceholder = "Capabilities"
    public static let searchFieldSize = (width: 557.0, height: 36.0)
    public static let barToggleTitles = ["Switch to Icon View", "Hide Details"]
    /// The first row is selected on open; Return adds the selected
    /// capability and closes the window; Escape closes it; the filter text
    /// is kept between openings.
    public static let selectsFirstRowOnOpen = true
    public static let keepsFilterText = true
    /// The window opens in one step (no animation).
    public static let animates = false
    /// The banner under the list when the target has no team (§5); the
    /// list is complete even with it.
    public static let noTeamBannerTitle = "Error Loading Capabilities"
    public static let noTeamBannerText = "No development team is set. Select a team in the Signing & Capabilities editor."
    /// The footer's warning heading is bold; its text follows on the next line.
    public static let footerHeadingIsBold = true
}

extension Capability {
    /// The catalog entry of an entitlement-only capability (the sandbox
    /// options map to App Sandbox's entry for their summary and glyph).
    public var definition: CapabilityDefinition? {
        CapabilityCatalog.definition(named: rawValue)
    }
}

extension ProjectEditorModel {
    /// The platforms a target's capabilities apply to.
    public func capabilityPlatforms(target: String, configuration: String) -> Set<String> {
        Set(supportedDestinations(target: target, configuration: configuration).map(\.sdk))
    }

    /// Catalog entries present on a target: every entitlement key in its
    /// entitlements file and every setting at its value.
    public func presentCapabilities(target: String, configuration: String) -> [CapabilityDefinition] {
        let ents = entitlements(target: target, configuration: configuration)
        let s = resolve(target: target, configuration: configuration)?.settings
        return CapabilityCatalog.everything.filter { d in
            guard !d.entitlements.isEmpty || !d.settings.isEmpty else { return false }
            let entsOK = d.entitlements.allSatisfy { e in ents.contains { $0.key == e.key } }
            let setsOK = d.settings.allSatisfy { st in
                st.value.isEmpty ? (s?.isAssigned(st.name, inLevels: ["target", "target-xcconfig"]) ?? false) : s?[st.name] == st.value
            }
            return entsOK && setsOK
        }
    }

    /// Adds a catalog capability: its entitlements (keys already present
    /// keep their values) and settings. The entitlements file is created
    /// as for the sandbox capabilities.
    public mutating func addCapability(_ d: CapabilityDefinition, target: String, configuration: String) throws {
        if let c = Capability(rawValue: d.name) {
            try addCapability(c, target: target, configuration: configuration)
            return
        }
        for s in d.settings where !s.value.isEmpty { setSetting(s.name, s.value, target: target) }
        if let owner = self.target(named: target)?.id {
            // An empty list the user fills in (Background Modes, Maps): the
            // key is assigned an empty value, which generates nothing.
            for s in d.settings where s.value.isEmpty { proj.setBuildSetting(s.name, .string(""), inListOf: owner) }
        }
        guard !d.entitlements.isEmpty else { return }
        let url = try entitlementsFile(target: target, configuration: configuration)
        var doc = (try? PropertyListDocument(data: Data(contentsOf: url))) ?? PropertyListDocument(root: .dictionary([]))
        guard case .dictionary(var dict) = doc.root else { return }
        for e in d.entitlements where !dict.contains(where: { $0.key == e.key }) {
            dict.append(PropertyListEntry(key: e.key, value: e.value.item))
        }
        doc.root = .dictionary(dict)
        try doc.data().write(to: url, options: .atomic)
    }

    /// Removes a catalog capability's entitlements and settings.
    public mutating func removeCapability(_ d: CapabilityDefinition, target: String, configuration: String) throws {
        if let c = Capability(rawValue: d.name) {
            try removeCapability(c, target: target, configuration: configuration)
            return
        }
        for s in d.settings { setSetting(s.name, s.removedValue ?? "", target: target) }
        guard !d.entitlements.isEmpty, let url = entitlementsURL(target: target, configuration: configuration),
              var doc = try? PropertyListDocument(data: Data(contentsOf: url)), case .dictionary(var dict) = doc.root else { return }
        let keys = Set(d.entitlements.map(\.key))
        dict.removeAll { keys.contains($0.key) }
        doc.root = .dictionary(dict)
        try doc.data().write(to: url, options: .atomic)
    }

    /// The target's entitlements file, created (`<Target>/<Target>.entitlements`,
    /// referenced from the main group, `CODE_SIGN_ENTITLEMENTS` set) when
    /// it has none.
    mutating func entitlementsFile(target: String, configuration: String) throws -> URL {
        if let existing = entitlementsURL(target: target, configuration: configuration) { return existing }
        let rel = "\(target)/\(target).entitlements"
        let url = proj.projectDirectory(xcodeprojURL: xcodeprojURL).appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try PropertyListDocument(root: .dictionary([])).xml().write(to: url, atomically: true, encoding: .utf8)
        }
        proj.addFileReference(path: rel, to: proj.project?.string("mainGroup") ?? "")
        setSetting("CODE_SIGN_ENTITLEMENTS", rel, target: target)
        return url
    }
}
