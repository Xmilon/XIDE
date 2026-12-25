import Foundation
import YcodeAssistant

/// The Ycode skill: a short Markdown file for agents that load skills
/// (Claude Code reads `.claude/skills/<name>/SKILL.md`; other agents the
/// same file under `.agents/skills/`), describing Ycode's MCP tools and
/// the build-and-run workflow. Written into a project only when the user
/// asks (the IDE's Install Ycode Skill, `ycode mcp install-skill`).
public enum AgentSkill {
    /// Where the skill goes, relative to the workspace folder.
    public static let paths = [".claude/skills/ycode/SKILL.md", ".agents/skills/ycode/SKILL.md"]

    /// The skill's text for a tool list.
    public static func markdown(tools: [MCPTool]) -> String {
        func firstSentence(_ s: String) -> String {
            guard let r = s.range(of: ". ") else { return s }
            return String(s[..<r.lowerBound]) + "."
        }
        let rows = tools.map { "- `\($0.name)`\($0.writes ? " (writes)" : ""): \(firstSentence($0.description))" }.joined(separator: "\n")
        return """
        ---
        name: ycode
        description: Build, test, run and inspect this Swift / Apple-platform project through XIDE's MCP tools (the "ycode" MCP server): builds with structured issues, tests, runs on this computer or the XIDE Simulator with screenshots, the simulator screen as text with taps, typing and waits, SwiftUI preview images, String Catalog translations. Use it whenever you change or check code in this workspace.
        ---

        # XIDE

        XIDE is an IDE for Apple platforms that runs on Linux and Windows. Its MCP server gives you the IDE's
        build system, tests, run destinations and project model. Start it with `ycode mcp` (stdio), or let the
        IDE attach it to you in agent mode.

        ## Workflow

        1. `workspace_describe` (or `workspace_open` with the project's path): schemes, targets, destinations.
        2. Read with `file_read` / `search` / `symbol_search`; change with `file_edit` (exact text) or `file_write`.
        3. `build`, then `issues` for every error with its file and line; fix and build again until it succeeds.
        4. `test` (all, or `tests: ["Suite/name"]`); read failures and fix.
        5. `run` (on this computer: its output; on an XIDE Simulator destination: the app launches on the
           remote device), then `simulator_screenshot` to see the screen and `simulator_logs` for its console.
        6. For SwiftUI views, `preview_render` returns the preview as an image.
        7. To use the app as a tester would: `device_launch_app` (or `ui_snapshot`) gives the screen as text,
           one accessibility element per line with a reference like `@e12`; `ui_tap`, `ui_type`, `ui_scroll`,
           `ui_press` act on a reference, a label or a query and return the next screen; `ui_wait` waits for
           something to appear, disappear or read a text; `ui_expect` checks it. References stay while the
           element does; take a new snapshot when an action says one went away. Text an app draws as pixels
           is not in the snapshot: use `device_screenshot` for that. The same tools run without the IDE
           from `ycrun mcp`, and from the shell as `ycrun ui …`.

        Paths are relative to the workspace folder. Writes are refused when the server is read-only
        (`ycode mcp --allow-writes` allows them); in XIDE each change is shown to the user as a
        proposal and the tool answers once they accept or reject it, so wait for the answer and do not
        retry a rejected change unchanged.

        ## Tools

        \(rows)

        """
    }

    /// Writes the skill into `folder` (both locations); the files written.
    @discardableResult
    public static func install(into folder: URL, tools: [MCPTool]) throws -> [URL] {
        let text = markdown(tools: tools)
        var written: [URL] = []
        for p in paths {
            let url = folder.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            written.append(url)
        }
        return written
    }
}
