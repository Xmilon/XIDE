import Foundation

/// Every value the Accessibility Inspector takes from outside Ycode, in one
/// place (`specs/ide/accessibility-inspector.md`, and the public
/// documentation it cites: "Accessibility Inspector", "Inspecting the
/// accessibility of the screens in your app", "Performing accessibility
/// audits for your app", "Testing system accessibility features in your
/// app", the Human Interface Guidelines, and WCAG 2.2). Each group names
/// its source; the window, the audit engine and the tests read these and
/// nothing else, so aligning with the spec is a change to this file.
public enum AXInspectorConstants {
    // MARK: Window (spec §1–§3)

    /// Ycode ▸ Open Developer Tool ▸ Accessibility Inspector (§1).
    public static let windowTitle = "Accessibility Inspector"
    public static let menuTitle = "Accessibility Inspector"
    /// The menu item's action (both IDEs' command tables).
    public static let menuAction = "showAccessibilityInspector:"

    /// The section switcher's segments (§1).
    public static let paneTitles = ["Inspection", "Audit", "Settings"]

    /// The Inspection section's groups, in order (§3.1); only Basic is
    /// open by default.
    public static let sectionTitles = ["Basic", "Actions", "Element", "Hierarchy", "Notifications"]
    public static let defaultOpenSections: Set<String> = ["Basic"]

    /// Basic's rows for the iOS family (§3.1).
    public static let basicRows = ["Label", "Value", "Traits", "Identifier", "Hint", "User Input Labels"]
    /// Element's rows (§3.1; the public `UIAccessibility` attributes).
    public static let elementRows = ["Frame", "Activation Point", "Language", "Enabled", "Focused", "Selected", "Is Accessibility Element"]
    /// The Perform button of an action row (§3.1).
    public static let perform = "Perform"

    /// Value placeholders (§3.1).
    public static let emptyString = "Empty string"
    public static let emptyArray = "Empty array"
    public static let emptyDescription = "<empty description>"
    public static let ignored = "<ignored>"
    public static let trueText = "True"
    public static let falseText = "False"

    /// The target chooser (§1, §2).
    public static let noTarget = "No target"
    public static let allProcesses = "All processes"
    public static let connecting = " (Connecting)"
    public static let targetChanged = "Target application changed."
    /// How long the target-changed note stays (§2: default 3 s).
    public static let noteSeconds = 3.0
    public static let noTargets = "No running XIDE simulators"
    /// The live source's answer for the home screen (SpringBoard is not
    /// readable yet) and for a device with no app under Ycode's UI agent.
    public static let homeScreen = "The home screen can't be inspected yet. Run an app from XIDE, then choose it."
    /// A Ycode simulator with no inspectable app in front (the target menu's
    /// second line).
    public static let homeScreenTitle = "Home Screen"
    /// §8: a simulator target whose tree the guest can't give yet.
    public static let notAvailable = "Inspection of this target is not available yet"
    public static let targetAppRequired = "Target app required"
    public static let noNotifications = "No notifications"

    /// Toolbar and navigation help (§1, §3.3): Target an element (⌥Space),
    /// Previous / Next (⌃⌘← / ⌃⌘→), Auto-navigate, Speak, first and last.
    public static let pointerHelp = "Target an element (\u{2325}Space)"
    public static let previousHelp = "Previous (\u{2303}\u{2318}\u{2190})"
    public static let nextHelp = "Next (\u{2303}\u{2318}\u{2192})"
    public static let autoNavigateHelp = "Auto-navigate"
    public static let speakHelp = "Speak"
    public static let firstHelp = "Jump to the first element"
    public static let lastHelp = "Jump to last element"
    public static let refreshHelp = "Refresh"
    public static let enableAutoInteract = "Enable Auto-Interact into Elements"
    public static let disableAutoInteract = "Disable Auto-Interact into Elements"
    /// Auto-navigate's pace (one element per interval).
    public static let autoNavigateInterval = 1.2

    /// The highlight drawn over the selected element (§1: green) and over an
    /// audit issue's element (§4.3: blue), as sRGB components 0…1.
    public static let selectionHighlight = (r: 0.20, g: 0.78, b: 0.35)
    public static let issueHighlight = (r: 0.0, g: 0.48, b: 1.0)

    // MARK: Audit (spec §4)

    public static let runAudit = "Run Audit"
    public static let auditing = "Auditing\u{2026}"
    public static let auditRunPrefix = "Audit"
    public static let screenPrefix = "Screen"
    public static let auditOptions = "Options"
    public static let groupByAudit = "Group by Audit"
    public static let groupByScreen = "Group by Screen"
    public static let showIgnored = "Show Ignored Elements"
    public static let hideIgnored = "Hide Ignored Elements"
    public static let clearResults = "Clear results?"
    public static let clear = "Clear"
    public static let cancel = "Cancel"
    public static let noIssues = "No issues found"
    public static let capture = "Capture"
    public static let fixSuggestions = "Fix suggestions"
    public static let showElement = "Show Element"
    /// §4.4 (File ▸ Save Audit Report As… in the reference; a button of the
    /// Audit section in Ycode's window).
    public static let saveReport = "Save Audit Report As\u{2026}"
    public static let reportIssue = "Issue:"
    public static let reportFix = "Fix Suggestion:"

    // MARK: Settings (spec §5, §8)

    public static let dynamicTypeTitle = "Dynamic Type"
    /// The tooltip of a switch whose simulator setting isn't known (§8).
    public static let unknownGuestSetting = "Not available for XIDE simulators yet: the simulator's setting for this is not known."

    // MARK: Color Contrast Calculator (spec §6)

    public static let calculatorTitle = "Color Contrast Calculator"
    public static let calculatorMenu = "Show Color Contrast Calculator"
    /// ⌥⌘C while the inspector's window is key.
    public static let calculatorKey = "\u{2325}\u{2318}C"

    // MARK: Hit region (HIG, "Accessibility": controls at least 44 × 44 pt on iOS and iPadOS)

    /// The smallest tappable size in points (HIG: 44 × 44 pt on iOS and
    /// iPadOS; Ycode uses it for every platform until the spec says more).
    public static func minimumHitSize(platform: String) -> Double { 44 }

    // MARK: Contrast (WCAG 2.2, success criteria 1.4.3 and 1.4.11)

    /// Minimum ratios: text (AA), large text, and user-interface parts.
    public static let minimumTextContrast = 4.5
    public static let minimumLargeTextContrast = 3.0
    public static let minimumNonTextContrast = 3.0
    /// Large text: at least 18 pt, or 14 pt bold (WCAG's definition).
    public static let largeTextSize = 18.0
    public static let largeBoldTextSize = 14.0
    /// The sRGB transfer function's linear segment (WCAG 2.2: 0.04045).
    public static let srgbLinearThreshold = 0.04045

    // MARK: Dynamic Type (HIG, "Typography": the Body style's point size at each size)

    /// Body point sizes, extra small … accessibility extra extra extra
    /// large (`ContentSize.allCases` order).
    public static let bodySizes: [Double] = [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]
    /// The average glyph advance as a fraction of the point size (Ycode's
    /// estimate for text of a system font, for the clipped-text check).
    public static let averageAdvance = 0.52
}
