import Foundation

/// The debug bar's buttons on both IDEs, in the reference's order with its
/// names and help texts (`specs/ide/workflows-observed.md` §8, P-129):
/// Breakpoints, continue, step over, step in, step out, then the extras.
public enum DebugBarTable {
    public struct Item: Equatable, Sendable {
        public var symbol: String
        /// The button's name (its accessibility title).
        public var name: String
        /// Its help (tooltip).
        public var help: String
        public var action: String
    }

    /// The Breakpoints button (§8: help "Deactivate Breakpoints"; while
    /// deactivated, Ycode's "Activate Breakpoints").
    public static let breakpointsName = "Breakpoints"
    public static func breakpointsHelp(active: Bool) -> String { active ? "Deactivate Breakpoints" : "Activate Breakpoints" }
    public static let breakpoints = Item(symbol: "tag", name: breakpointsName, help: breakpointsHelp(active: true), action: "toggleBreakpointsActive:")

    /// Continue (while running: Pause) and the steps (§8).
    public static let continueItem = Item(symbol: "play", name: "continue", help: "Continue program execution", action: "pauseOrContinue:")
    public static let pauseName = "pause"
    public static let pauseHelp = "Pause program execution"
    public static let stepOver = Item(symbol: "arrow.turn.down.right", name: "step over",
                                      help: "Step Over / Step Over Instruction (Hold Control) / Step Over Thread (Hold Control-Shift)",
                                      action: "stepOver:")
    public static let stepIn = Item(symbol: "arrow.down.to.line", name: "step in",
                                    help: "Step Into / Step Into Instruction (Hold Control) / Step Into Thread (Hold Control-Shift)",
                                    action: "stepInto:")
    public static let stepOut = Item(symbol: "arrow.up.to.line", name: "step out", help: "Step Out", action: "stepOut:")

    /// Every button, in order (§8's ten).
    public static let items: [Item] = [breakpoints, continueItem, stepOver, stepIn, stepOut]
        + DebugBarExtrasTable.buttons.map { Item(symbol: $0.symbol, name: $0.name, help: $0.title, action: $0.action) }

    /// The frame path's help (§8).
    public static let pathHelp = "Choose stack frame (hold Command to show full backtrace)"
    /// The thread segment's menu: 22-point rows, each with a thread icon
    /// and a submenu chevron (§8).
    public static let threadMenuRowHeight = 22.0
    public static let threadMenuSymbol = "point.3.connected.trianglepath.dotted"
    /// A thread's submenu before its stack is read (Ycode's text; the
    /// stacks are read right after the stop, so it shows only briefly).
    public static let threadStackLoading = "Loading…"
    /// The threads whose stacks are read at a stop (Ycode's bound).
    public static let threadStackLimit = 64

    /// What stays in the bar after the session stops (§8): the
    /// Breakpoints button, Line/Col, the branch and the area toggle.
    public enum StoppedItem: String, CaseIterable, Sendable {
        case breakpoints, position, branch, areaToggle
    }
    /// Whether a button shows: the steps and extras only during a session.
    public static func shows(_ action: String, debugging: Bool) -> Bool {
        action == breakpoints.action || debugging
    }
}

/// The paused debug bar's buttons after Step Out on both IDEs
/// (`workflows-observed.md` §8, P-129, L-165): Backtrace in Editor, View
/// Hierarchy, Memory Graph, Environment Overrides, Simulate Location. Every
/// one is enabled while paused (§8: View Hierarchy and Memory Graph too).
public enum DebugBarExtrasTable {
    public struct Button: Equatable, Sendable {
        public var symbol: String
        /// The help (tooltip).
        public var title: String
        public var action: String
        /// The name (accessibility title, §8).
        public var name: String
    }

    public static let buttons: [Button] = [
        Button(symbol: "list.bullet.indent", title: "Enable Backtrace in Editor", action: "toggleBacktraceInEditor:", name: "thread gallery"),
        Button(symbol: "square.3.layers.3d.down.right", title: "Debug View Hierarchy", action: "debugViewHierarchy:", name: "Debug View Hierarchy"),
        Button(symbol: "circle.hexagongrid", title: "Debug Memory Graph", action: "debugMemoryGraph:", name: "Debug Memory Graph"),
        Button(symbol: "slider.horizontal.3", title: "Environment Overrides", action: "showEnvironmentOverrides:", name: "Environment Overrides"),
        Button(symbol: "location", title: "Simulate Location", action: "simulateLocation:", name: "Simulate Location"),
    ]

    /// No button is a disabled placeholder any more (§8).
    public static let placeholderActions: Set<String> = []

    /// Environment Overrides' popover without a run on the Ycode simulator.
    public static let overridesNeedSimulator =
        "Environment overrides (Appearance, Text, Accessibility) apply to an app running on the XIDE simulator."
    /// Debug View Hierarchy's and Debug Memory Graph's notes: the capture
    /// needs a run on the Ycode simulator; with one, Ycode cannot capture
    /// yet.
    public static let viewHierarchyNeedsSimulator = "Capturing the view hierarchy needs an app running on the XIDE simulator."
    public static let memoryGraphNeedsSimulator = "Capturing the memory graph needs an app running on the XIDE simulator."
    public static let viewHierarchyNotYet = "XIDE cannot capture the view hierarchy of this run yet."
    public static let memoryGraphNotYet = "XIDE cannot capture the memory graph of this run yet."
    /// The capture buttons' actions.
    public static let captureActions: Set<String> = ["debugViewHierarchy:", "debugMemoryGraph:"]

    /// The note a capture button shows.
    public static func captureNote(_ action: String, simulatorRun: Bool) -> String? {
        switch action {
        case "debugViewHierarchy:": simulatorRun ? viewHierarchyNotYet : viewHierarchyNeedsSimulator
        case "debugMemoryGraph:": simulatorRun ? memoryGraphNotYet : memoryGraphNeedsSimulator
        default: nil
        }
    }

    /// Simulate Location's first item, and its note without such a run.
    public static let dontSimulateLocation = "Don't Simulate Location"
    public static let locationNeedsSimulator = "Location simulation needs a run on the XIDE simulator"

    /// Whether a button is enabled: while a debug session is paused
    /// (Backtrace in Editor while one runs).
    public static func isEnabled(_ action: String, debugging: Bool, paused: Bool) -> Bool {
        if placeholderActions.contains(action) { return false }
        return action == "toggleBacktraceInEditor:" ? debugging : paused || debugging
    }
}
