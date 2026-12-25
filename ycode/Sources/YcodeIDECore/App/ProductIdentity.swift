import Foundation
import YcodeRelease

/// What the app says about itself: the Welcome screen, the About window and
/// Help ▸ Report a Bug… on macOS and Linux read it from here.
public enum ProductIdentity {
    public static let name = "XIDE"
    public static let version = "0.2.0"
    public static let marketingVersion = version

    /// The Welcome screen's line.
    public static var versionText: String { "Version \(marketingVersion)" }
    /// The About window's line.
    public static var fullVersionText: String { "Version \(marketingVersion) (Ycode \(YcodeRelease.version))" }

    public static let copyright = "Copyright © 2026 Xmilon, MarcoDotIO and the Ycode contributors"
    public static let license = "MIT License"
    /// Independent of the platform vendor: a factual statement, on every About.
    public static let notAffiliated = "XIDE is based on Ycode. It is an independent project, not affiliated with or endorsed by Apple Inc."

    // swiftlint:disable force_unwrapping - literal URLs
    public static let repositoryURL = URL(string: "https://github.com/Xmilon/XIDE")!
    public static let licenseURL = URL(string: "https://github.com/Xmilon/XIDE/blob/main/LICENSE")!
    public static let noticesURL = URL(string: "https://github.com/Xmilon/XIDE/blob/main/THIRD_PARTY_NOTICES.md")!
    public static let releasesURL = URL(string: "https://github.com/Xmilon/XIDE/releases")!
    public static let helpURL = URL(string: "https://github.com/Xmilon/XIDE#readme")!
    // swiftlint:enable force_unwrapping

    /// A folder of the user's data, such as "Themes". What an older version kept under "Ycode" moves here once; if that
    /// fails, the old folder stays in use.
    public static func dataFolder(_ name: String,
                                  in support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> URL {
        let folder = support.appendingPathComponent("xide/\(name)"), old = support.appendingPathComponent("Ycode/\(name)")
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: folder.path) else { return folder }
        do {
            try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: old, to: folder)
            return folder
        } catch { return old }
    }

    /// The bug report form's Platform choice (`.github/ISSUE_TEMPLATE/bug_report.yml`).
    public static var platformOption: String {
        #if os(macOS)
        #if arch(arm64)
        return "macOS (arm64)"
        #else
        return "macOS (x86_64)"
        #endif
        #elseif os(Windows)
        return "Windows x86-64"
        #else
        #if arch(arm64)
        return "Linux arm64"
        #else
        return "Linux x86-64"
        #endif
        #endif
    }

    /// "macOS 27.2", "Ubuntu 26.04 LTS": the system's name and version,
    /// nothing that names the machine or its user.
    public static var systemVersion: String {
        #if os(macOS)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)"
        #elseif os(Windows)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "Windows \(v.patchVersion >= 22000 ? 11 : v.majorVersion) (\(v.patchVersion))"   // 11 still calls itself 10
        #else
        let release = (try? String(contentsOfFile: "/etc/os-release", encoding: .utf8)) ?? ""
        for line in release.split(separator: "\n") where line.hasPrefix("PRETTY_NAME=") {
            return line.dropFirst("PRETTY_NAME=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return "Linux"
        #endif
    }

    /// The repository's bug report form with the version and platform filled
    /// in (the form's field ids are the query's names). Nothing else goes in:
    /// no paths, project names or account names.
    public static func bugReportURL(version: String = version, platform: String = platformOption, system: String = systemVersion) -> URL {
        var c = URLComponents(url: repositoryURL.appendingPathComponent("issues/new"), resolvingAgainstBaseURL: false)
        c?.queryItems = [URLQueryItem(name: "template", value: "bug_report.yml"), URLQueryItem(name: "version", value: version),
                         URLQueryItem(name: "platform", value: platform), URLQueryItem(name: "os", value: system)]
        return c?.url ?? repositoryURL
    }
}

/// What the user is told about features that are unfinished: the same label
/// and reasons wherever they meet one.
public enum ExperimentalNotice {
    public static let label = "Experimental"
    /// The simulator and everything that runs on it.
    public static let simulator = "The XIDE simulator is experimental. It needs a Linux arm64 host with KVM and a simulator runtime you obtain yourself; "
        + "XIDE does not include one."
    public static let simulatorSetup = "Add a host in Settings ▸ Components ▸ Simulator Host, or pair one with `ycode sim remote pair`."
    /// The runtime wizard (`runtime-onboarding.md` §11.6, #55).
    public static let runtimes = "Simulator runtimes are Apple software. XIDE includes none and shares none; it gets one from Apple for you only when you ask, or uses one you have."
    public static let headset = "Viewing a device in a headset is experimental. It needs a Linux PC running the viewer and an OpenXR headset."
    public static let profiler = "Gauge, the profiler, is experimental. It records CPU samples and a few other tracks, and only apps on the XIDE simulator."
    public static let interfaceBuilder = "This editor is experimental: it shows and edits common properties, and may not show every object in the file."
}

/// The app icon's geometry and colours, in the 1024-point space of its source
/// `packaging/icon/ycode-icon.svg`, for views that draw it (a test keeps them
/// and the SVG in agreement): a plum field, an X of a cream and a coral chevron.
public enum ProductIconGeometry {
    public static let side = 1024.0
    public static let fieldTop = "#3A2157", fieldBottom = "#1F1033", chevronColor = "#FFF3DC", caretColor = "#FF7A59"
    /// The field: x and y from `fieldMin` to `fieldMax`, each corner one cubic
    /// from `cornerStart` along the edge, with the control point `cornerControl`
    /// from the corner along that edge.
    public static let fieldMin = 100.0, fieldMax = 924.0, cornerStart = 219.0, cornerControl = 92.0
    public static let strokeWidth = 98.0
    public static let chevron = [(322.0, 244.0), (512.0, 440.0), (702.0, 244.0)]
    public static let caret = [(322.0, 780.0), (512.0, 584.0), (702.0, 780.0)]
}

/// The app icon's small master (`packaging/icon/ycode-icon-small.svg`, for
/// 16 to 32 pixels): a larger field and thicker marks. The project
/// navigator's top row shows it at 16 points (`LanguageLogos`, row 192).
public enum ProductIconSmallGeometry {
    public static let side = 1024.0
    public static let fieldTop = ProductIconGeometry.fieldTop, fieldBottom = ProductIconGeometry.fieldBottom
    public static let chevronColor = ProductIconGeometry.chevronColor, caretColor = ProductIconGeometry.caretColor
    /// The field from 40 to 984, each corner a cubic from 224 along the edge
    /// with its control 93 from the corner.
    public static let fieldMin = 40.0, fieldMax = 984.0, cornerStart = 224.0, cornerControl = 93.0
    public static let strokeWidth = 150.0
    public static let chevron = [(270.0, 168.0), (512.0, 418.0), (754.0, 168.0)]
    public static let caret = [(270.0, 856.0), (512.0, 606.0), (754.0, 856.0)]
}
