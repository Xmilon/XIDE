import Foundation
import YcodeProject
import YcodeWorkspace

/// The scheme editor's layout and contents, shared by the macOS sheet
/// (`YcodeUI` `SchemeEditorController`) and the Linux sheet (`ycode-ide`
/// `SchemeEditorSheet`) so both draw the same rows (parity inventory P-114,
/// P-115; `specs/ide/schemes.md`). Values marked *best evidence* wait for the
/// dirty capture's measurements; each sits in one constant or table here.
public enum SchemeEditorLayout {
    /// The sheet: 1029 × 504 pt (workflows-observed.md §1).
    public static let width = 1029.0
    public static let height = 504.0
    /// Labels and controls: 11 pt (P-114, measured).
    public static let fontSize = 11.0
    /// The action list column: 199 pt, not resizable (§1).
    public static let listWidth = 199.0
    /// The right-aligned label column of a pane. *Best evidence.*
    public static let labelWidth = 200.0
    /// Row pitch of the action list: 34 pt (§1).
    public static let actionRowHeight = 34.0
    /// The bottom bar (Duplicate Scheme, Manage Schemes…, Shared, Close).
    public static let bottomBarHeight = 48.0
    /// The top bar holding the scheme pop-up and the tabs.
    public static let topBarHeight = 40.0
    /// The action list's fill (sRGB 0–255): dark #242628 (§1); the light
    /// value is *best evidence*.
    public static let listFillDark = (r: 0x24, g: 0x26, b: 0x28)
    public static let listFillLight = (r: 0xE6, g: 0xE6, b: 0xE8)
    /// The content side's fill: dark #1E1F20 (§1); light *best evidence*.
    public static let paneFillDark = (r: 0x1E, g: 0x1F, b: 0x20)
    public static let paneFillLight = (r: 0xF6, g: 0xF6, b: 0xF6)
    /// The selected action row: filled #007AFF over its full height, with
    /// white text (§1).
    public static let selectionFill = (r: 0x00, g: 0x7A, b: 0xFF)
}

/// One action of the list: title, element, glyph and its colour.
public struct SchemeActionInfo: Sendable, Equatable {
    public var title: String
    public var element: String
    public var symbol: String
    /// The glyph's colour, a system colour name (`systemBlue` …). The
    /// reference draws the glyphs in colour (P-114); the colours themselves
    /// are *best evidence*.
    public var tint: String
}

public enum SchemeEditorSpec {
    public static let actions: [SchemeActionInfo] = [
        .init(title: "Build", element: "BuildAction", symbol: "hammer.fill", tint: "systemGray"),
        .init(title: "Run", element: "LaunchAction", symbol: "play.fill", tint: "systemGreen"),
        .init(title: "Test", element: "TestAction", symbol: "checkmark.diamond.fill", tint: "systemBlue"),
        .init(title: "Profile", element: "ProfileAction", symbol: "gauge.with.dots.needle.33percent", tint: "systemPurple"),
        .init(title: "Analyze", element: "AnalyzeAction", symbol: "magnifyingglass", tint: "systemTeal"),
        .init(title: "Archive", element: "ArchiveAction", symbol: "archivebox.fill", tint: "systemBrown"),
    ]

    /// Tabs of each action's pane (P-115: Test has four).
    public static func tabs(forAction a: Int) -> [String] {
        switch a {
        case 1, 2: ["Info", "Arguments", "Options", "Diagnostics"]
        case 3: ["Info", "Arguments", "Options"]
        default: []
        }
    }

    /// An action's subtitle in the list: its configuration, or for Build
    /// "N targets" (the rows of its table).
    public static func subtitle(_ scheme: Scheme, action a: Int) -> String {
        if a == 0 { let n = buildRows(scheme).count; return "\(n) target\(n == 1 ? "" : "s")" }
        return scheme.configuration(for: actions[a].element)
    }

    /// A row of Build's targets table.
    public struct BuildRow: Equatable, Sendable {
        public var reference: Scheme.BuildableReference
        public var actions: Set<Scheme.Action>
        /// A test target of the Test action that the build action does not
        /// list: built for testing (its Test box on and fixed).
        public var isImplicit: Bool
    }

    /// Build's targets table (B7-F14-SCHEME item 4): every entry of the
    /// build action, then each test target of the Test action the build
    /// action does not list, built for Test only.
    public static func buildRows(_ s: Scheme) -> [BuildRow] {
        var rows = s.buildEntries.map { BuildRow(reference: $0.reference, actions: $0.actions, isImplicit: false) }
        for t in s.testables where !rows.contains(where: { $0.reference.blueprintIdentifier == t.reference.blueprintIdentifier }) {
            rows.append(BuildRow(reference: t.reference, actions: [.testing], isImplicit: true))
        }
        return rows
    }

    /// A Build table checkbox: an implicit test target gets its own entry
    /// (Test and the action turned on) the first time one is turned on.
    public static func setBuild(_ action: Scheme.Action, _ on: Bool, row: BuildRow, in s: inout Scheme) {
        guard row.isImplicit else { s.setBuild(action, on, blueprintIdentifier: row.reference.blueprintIdentifier); return }
        guard on, action != .testing else { return }
        s.addBuildEntry(row.reference, actions: [.testing, action])
    }

    /// Build ▸ Targets table columns.
    public static let buildColumns = ["Targets", "Analyze", "Test", "Run", "Profile", "Archive"]
    /// A scheme table column's width (workflows-observed.md §1): Build's
    /// "Targets" 517, its action columns 58 and "Archive" 62; Test's
    /// "Included" 78 and Test Plans' "Default" 76 (best evidence). nil: a
    /// flexible title column.
    /// The Build targets table's rows (workflows-observed.md §1).
    public static let buildRowHeight = 20.0

    public static func columnWidth(_ title: String) -> Double? {
        switch title {
        case "Targets": 517
        case "Analyze", "Test", "Run", "Profile": 58
        case "Archive": 62
        case "Included": 78
        case "Default": 76
        default: nil
        }
    }
    public static let buildColumnActions: [Scheme.Action] = [.analyzing, .testing, .running, .profiling, .archiving]
    /// Build ▸ Override Architectures' help link.
    public static let moreInfo = "More Info"
    public static let overrideArchitecturesHelp =
        "Use Target Settings builds the architectures each target's build settings name. Match Run Destination builds only the destination's "
        + "architecture; Universal builds every architecture the platform supports."

    // MARK: Run ▸ Options

    /// Run ▸ Options rows with their defaults (reference-ui-2.md §7). View
    /// Debugging is P-115; its place after XPC Services is *best evidence*.
    public static let runOptionRows: [(label: String, value: String)] = [
        ("Core Location", "Allow Location Simulation"), ("App Data", "None"), ("Routing App Coverage File", "None"),
        ("GameKit Configuration", "Enable Debug Mode"), ("StoreKit Configuration", "None"), ("GPU Frame Capture", "Automatically"),
        ("Persistent State", "Launch app without state restoration"), ("Document Versions", "Allow debugging when browsing versions"),
        ("Working Directory", ""), ("Background Asset Packs", "None"), ("Localization Debugging", "Show non-localized strings"),
        ("App Language", "System Language"), ("App Region", "System Region"), ("Distribution", "App Store"),
        ("Simulated Apple Foundation Models Availability", "Off"), ("XPC Services", "Debug XPC services used by app"),
        (viewDebuggingLabel, viewDebuggingTitle),
        ("Queue Debugging", "Enable backtrace recording"), ("Console", "XIDE (with Standard Input)"),
    ]
    /// Run ▸ Options rows that only apply to iOS-family apps: simulated
    /// location, app data packages, routing coverage, alternative
    /// distribution (B7-F14-SCHEME item 7). A macOS app's Options leave
    /// them out.
    public static let iOSOnlyRunOptions: Set<String> = ["Core Location", "App Data", "Routing App Coverage File", "Distribution"]

    /// The Run ▸ Options rows for a scheme whose run target supports
    /// `platforms` (`WorkspaceModel.platforms(scheme:)`): a macOS-only app
    /// gets the macOS rows only; anything else, or unknown, all rows.
    public static func runOptions(platforms: Set<String>) -> [(label: String, value: String)] {
        platforms == ["macOS"] ? runOptionRows.filter { !iOSOnlyRunOptions.contains($0.label) } : runOptionRows
    }
    public static let viewDebuggingLabel = "View Debugging"
    public static let viewDebuggingTitle = "Enable user interface debugging"
    public static let checkedByDefault: Set<String> = ["Allow Location Simulation", "Allow debugging when browsing versions",
                                                       "Debug XPC services used by app", viewDebuggingTitle]
    public static let checkboxRows: Set<String> = ["Core Location", "GameKit Configuration", "Persistent State", "Document Versions",
                                                   "Localization Debugging", "XPC Services", viewDebuggingLabel, "Queue Debugging"]

    // MARK: Diagnostics

    /// Run ▸ Diagnostics (workflows-observed.md §1, Run): rows with their
    /// defaults. API Validation and Shader Validation are checkboxes
    /// (`SchemeOptionBinding.checkboxes`); `metalValidationRow` stands for
    /// the disabled Validation radio group and Set Breakpoint.
    public static let diagnosticRows: [(section: String, title: String, on: Bool, indent: Bool)] = [
        ("Runtime Sanitization", "Address Sanitizer", false, false), ("", "Detect use of stack after return", false, true),
        ("", "Thread Sanitizer", false, false), ("", "Undefined Behavior Sanitizer", false, false),
        ("Runtime API Checking", "Main Thread Checker", true, false), ("", "Thread Performance Checker", true, false),
        ("Memory Management", "Hardware Memory Tagging", false, false), ("", "Fall back to Guard Malloc", false, true),
        ("", "Malloc Scribble", false, false), ("", "Malloc Guard Edges", false, false), ("", "Zombie Objects", false, false),
        ("", "Malloc Stack Logging", false, false), ("", "Memory Graph on Resource Exception", false, false),
        ("Metal", "API Validation", true, false),
        ("", "Include load and store actions", false, true), ("", "Log non-fatal actions", false, true),
        ("", "Shader Validation", false, false),
        ("", metalValidationRow, true, false),
        ("", "Log allocation stack traces", true, false), ("", "Detect GPU stack overflow", true, false),
        ("", "Metal Performance HUD", false, false), ("", "Log Graphics Overview", false, false),
        ("Core AI", "Include Model Debug Information", false, false),
    ]
    /// Test ▸ Diagnostics (§1, Test): no Hardware Memory Tagging, a Guard
    /// Malloc checkbox, no Metal or Core AI groups.
    public static let testDiagnosticRows: [(section: String, title: String, on: Bool, indent: Bool)] = [
        ("Runtime Sanitization", "Address Sanitizer", false, false), ("", "Detect use of stack after return", false, true),
        ("", "Thread Sanitizer", false, false), ("", "Undefined Behavior Sanitizer", false, false),
        ("Runtime API Checking", "Main Thread Checker", true, false), ("", "Thread Performance Checker", true, false),
        ("Memory Management", "Malloc Scribble", false, false), ("", "Malloc Guard Edges", false, false), ("", "Guard Malloc", false, false),
        ("", "Zombie Objects", false, false), ("", "Malloc Stack Logging", false, false),
    ]
    /// The Diagnostics rows of the Run (`LaunchAction`) or Test action.
    public static func diagnosticRows(for element: String) -> [(section: String, title: String, on: Bool, indent: Bool)] {
        element == "TestAction" ? testDiagnosticRows : diagnosticRows
    }
    /// The placeholder row for the Validation radio group.
    public static let metalValidationRow = "Validation"
    /// The Metal "Validation" radio group (§1): disabled, the first chosen.
    public static let metalValidation = ["Raise Runtime Issues on Error", "Abort on Error"]
    /// Set Breakpoint: disabled (§1); help "Create an Xcode breakpoint for
    /// shader issues" names the reference IDE; this help names none.
    public static let setBreakpoint = "Set Breakpoint"
    public static let setBreakpointHelp = "Create a breakpoint for shader issues"
    public static let metalHelp = "Metal validation checks API use (and with shader validation, shader memory access) at run time and "
        + "reports each problem as a runtime issue."

    // MARK: Arguments

    /// The accessibility labels of the "+" and "−" under each list of the
    /// Arguments tab (B7-F15-SCHEME item 4), by list ("arguments",
    /// "environment").
    public static func listButtonLabels(_ list: String) -> (add: String, remove: String) {
        list == "environment" ? ("Add environment variable", "Remove environment variable") : ("Add argument", "Remove argument")
    }

    // MARK: Test

    /// Test ▸ Info's table (§1, Test): Included, then the targets and
    /// their tests under "Test Preview".
    public static let testColumns = ["Included", "Test Preview"]

    /// The column of a scheme-editor table that takes the width the fixed
    /// columns leave: the title column (Targets, Test Preview, Test Plans),
    /// never a check or radio column (B7-F15-SCHEME item 5).
    public static func flexibleColumn(_ columns: [String]) -> Int {
        columns.firstIndex { columnWidth($0) == nil || $0 == "Targets" } ?? 0
    }
    public static let parallelChoices: [(title: String, value: Scheme.TestParallelization)] = [
        ("Swift Testing Only", .swiftTestingOnly), ("All Tests", .all), ("None", .none),
    ]
    /// A test bundle row's subtitle for its parallel mode. "Execute Swift
    /// Testing in parallel" is observed (§1); the others are *best evidence*.
    public static func parallelSubtitle(_ p: Scheme.TestParallelization) -> String {
        switch p {
        case .swiftTestingOnly: "Execute Swift Testing in parallel"
        case .all: "Execute in parallel"
        case .none: "Execute serially"
        }
    }
    /// The bundle row's button (three periods, §1); its menu holds the
    /// parallel modes (*best evidence*).
    public static let testOptionsButton = "Options..."
    public static let convertToTestPlans = "Convert to use Test Plans…"
    public static let usesRunArguments = "Use the Run action's arguments and environment variables"
    /// Test ▸ Options (§1, Test). `systemAttachmentLifetime` `keepNever`
    /// turns automatic capture off and `keepAlways` keeps captures of
    /// passing tests; `userAttachmentLifetime` `keepAlways` keeps other
    /// attachments (XcodeProj's attachment lifetimes; the mapping of the
    /// checkboxes to them is *best evidence*).
    public static let uiTesting = (label: "UI Testing", capture: "Automatically capture", choices: ["screen recording", "screenshots"],
                                   delete: "Delete if test succeeds")
    public static let attachments = (label: "Attachments", title: "Delete if test succeeds")
    public static let coverage = (label: "Code Coverage", check: "Gather coverage for", choices: ["all targets", "some targets"],
                                  note: "Requires recompilation")

    public static func capturesAutomatically(_ s: Scheme) -> Bool { s.attribute("systemAttachmentLifetime", of: "TestAction") != "keepNever" }
    public static func setCapturesAutomatically(_ on: Bool, in s: inout Scheme) {
        s.setAttribute("systemAttachmentLifetime", on ? nil : "keepNever", of: "TestAction")
    }
    public static func deletesCaptures(_ s: Scheme) -> Bool { s.attribute("systemAttachmentLifetime", of: "TestAction") != "keepAlways" }
    public static func setDeletesCaptures(_ on: Bool, in s: inout Scheme) {
        s.setAttribute("systemAttachmentLifetime", on ? nil : "keepAlways", of: "TestAction")
    }
    public static func deletesAttachments(_ s: Scheme) -> Bool { s.attribute("userAttachmentLifetime", of: "TestAction") != "keepAlways" }
    public static func setDeletesAttachments(_ on: Bool, in s: inout Scheme) {
        s.setAttribute("userAttachmentLifetime", on ? nil : "keepAlways", of: "TestAction")
    }

    // MARK: Profile

    /// Profile ▸ Options rows in the observed order (§1, Profile): each
    /// title and its attribute. Document Versions' title differs from Run's.
    public static let profileOptions: [(label: String, title: String, attribute: String, on: String?, off: String?, defaultOn: Bool)] = [
        ("Testability", "Enable testability when profiling tests", "enableTestabilityWhenProfilingTests", nil, "No", true),
        ("Persistent State", "Launch app without state restoration", "ignoresPersistentStateOnLaunch", "YES", "NO", false),
        ("Document Versions", "Allow debugging when using document Versions Browser", "debugDocumentVersioning", "YES", "NO", true),
    ]

    /// Whether a checkbox bound to `attribute` is on (absent: `defaultOn`).
    public static func flag(_ s: Scheme, _ attribute: String, of element: String, on: String?, off: String?, defaultOn: Bool) -> Bool {
        guard let v = s.attribute(attribute, of: element) else { return defaultOn }
        if let on { return v == on }
        return v != off
    }

    /// The targets an Executable pop-up lists: the scheme's build entries,
    /// then the other available targets.
    public static func executableTargets(_ s: Scheme, available: [Scheme.BuildableReference]) -> [Scheme.BuildableReference] {
        var refs: [Scheme.BuildableReference] = []
        for r in s.buildEntries.map(\.reference) + available where !refs.contains(where: { $0.blueprintIdentifier == r.blueprintIdentifier }) {
            refs.append(r)
        }
        return refs
    }

    /// Every target of the workspace's projects as a buildable reference
    /// (the "+" menus and the Executable pop-ups).
    public static func buildableTargets(projects: [String: PBXProj], container: URL) -> [Scheme.BuildableReference] {
        projects.keys.sorted().flatMap { path -> [Scheme.BuildableReference] in
            guard let proj = projects[path] else { return [] }
            let u = URL(fileURLWithPath: path)
            let base = container.pathExtension == "xcworkspace" ? container.deletingLastPathComponent() : u.deletingLastPathComponent()
            let rel = u.path.hasPrefix(base.path + "/") ? String(u.path.dropFirst(base.path.count + 1)) : u.lastPathComponent
            return proj.targets.map { t in
                Scheme.BuildableReference(blueprintIdentifier: t.id,
                                          buildableName: t.string("productReference").flatMap { proj[$0]?.string("path") } ?? t.string("name") ?? "",
                                          blueprintName: t.string("name") ?? "", referencedContainer: "container:" + rel)
            }
        }
    }
}
