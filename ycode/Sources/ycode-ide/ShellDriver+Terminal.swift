// XIDE_TERMINAL=<prefix>: opens the terminal, runs the commands of
// XIDE_TERMINAL_RUN (one per line; "wait 2", "key Escape", "shot" and
// "cpu 3" are for the driver) and writes <prefix>-terminal-<n>.png.
#if os(Linux)
import Foundation
import OVPlatform
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

extension ShellDriver {
    static func terminalWalk(_ app: ShellAppModel, prefix: String) async {
        guard let w = app.workspace else { say("terminal: no workspace"); return }
        w.isDebugAreaShown = true
        w.showTerminal(true)
        await pause(1.5)
        var shots = 0
        let lines = (env["XIDE_TERMINAL_RUN"] ?? "pwd").split(separator: "\n").map(String.init) + ["shot"]
        for line in lines {
            let words = line.split(separator: " ").map(String.init)
            switch words.first {
            case "wait": await pause(Double(words[1]) ?? 1)
            case "shot":
                shots += 1
                say(OpenViewsAutomation.screenshot(to: "\(prefix)-terminal-\(shots).png"))
            case "key":
                let keys: [String: OVPlatform.Key] = ["Return": .return, "Escape": .escape, "Up": .upArrow, "Down": .downArrow, "Tab": .tab, "PageUp": .pageUp]
                let ctrl = words[1].hasPrefix("Ctrl-"), name = words[1].replacingOccurrences(of: "Ctrl-", with: "")
                OpenViewsAutomation.press(keys[name] ?? .character(name.first!), modifiers: ctrl ? .control : words.contains("shift") ? .shift : [])
                await pause(0.3)
            case "select":   // columns and row of a drag, then Copy and Paste
                guard let f = frame("terminal") else { say("terminal: not on screen"); break }
                let n = words.dropFirst().compactMap(Double.init), y = f.minY + 4 + (n[2] + 0.5) * 15
                OpenViewsAutomation.pointer(.down, at: CGPoint(x: f.minX + 4 + n[0] * 7 + 3, y: y))
                OpenViewsAutomation.pointer(.moved, at: CGPoint(x: f.minX + 4 + n[1] * 7 + 3, y: y))
                await pause(0.2)
                OpenViewsAutomation.pointer(.up, at: CGPoint(x: f.minX + 4 + n[1] * 7 + 3, y: y))
                OpenViewsAutomation.press(.character("c"), modifiers: [.control, .shift])
                await pause(0.2)
                say("terminal: copied \"\(ShellClipboard.string ?? "")\"")
            case "dark":
                let before = Preferences.shared.appearance
                Preferences.shared.appearance = .dark
                await pause(1)
                shots += 1
                say(OpenViewsAutomation.screenshot(to: "\(prefix)-terminal-\(shots).png"))
                Preferences.shared.appearance = before
                await pause(0.5)
            case "paste":
                OpenViewsAutomation.press(.character("v"), modifiers: [.control, .shift])
                await pause(0.3)
            case "agent":   // on, off, stop, whole, writes, popover, list, or an agent to start
                let agent = w.agent
                switch words[1] {
                case "on": agent.turnOn()
                case "off": agent.turnOff()
                case "stop": agent.stop()
                case "whole": agent.setWholePhone(true)
                case "writes": agent.setAllowsWrites(true)
                case "popover", "list":
                    guard let f = frame(words[1] == "list" ? "agent actions" : "agent") else { say("agent: no \(words[1])"); break }
                    await OpenViewsAutomation.click(at: CGPoint(x: f.midX, y: f.midY))
                case "allow": agent.answer(true)
                default:
                    guard let which = AgentCommands.Agent.allCases.first(where: { "\($0)" == words[1] }), let line = agent.command(for: which) else { say("agent: cannot start"); break }
                    w.terminal.session?.run(([line] + words.dropFirst(2)).joined(separator: " "))
                }
                await pause(0.5)
                say("agent: \(agent.phase), question \(agent.question?.app ?? "none"), actions \(agent.actions.map { "\($0.text): \($0.outcome)" })")
            case "resize":
                OpenViewsAutomation.resize(to: CGSize(width: Double(words[1])!, height: Double(words[2])!))
                await pause(0.5)
            case "cpu":
                let c = clock(), t = Date(), n = OpenViewsAutomation.presentedFrames()
                await pause(Double(words[1]) ?? 3)
                let s = Date().timeIntervalSince(t)
                say(String(format: "terminal: cpu %.1f%% of a core, %.1f frames per second", Double(clock() - c) / Double(CLOCKS_PER_SEC) / s * 100, Double(OpenViewsAutomation.presentedFrames() - n) / s))
            default:
                OpenViewsAutomation.type(line)
                OpenViewsAutomation.press(.return)
                await pause(0.5)
            }
        }
        say("terminal text:\n" + (w.terminal.session?.frame().text ?? "no session"))
    }
}
#endif
