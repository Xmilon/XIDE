import Foundation
import Testing
@testable import YcodeTerminal

#if !os(Windows)   // Unix shells; WindowsTerminalTests has the console's tests
@MainActor
@Suite struct TerminalSessionTests {
    func session(_ script: String, columns: Int = 40, rows: Int = 6) -> TerminalSession {
        let s = TerminalSession(directory: "/tmp", command: ["/bin/bash", "--norc", "--noprofile", "-c", script])
        s.setColors(foreground: TerminalColor(200, 200, 200), background: TerminalColor(10, 10, 10))
        s.resize(columns: columns, rows: rows, width: 400, height: 90)
        s.start()
        return s
    }

    @discardableResult
    func wait(_ s: TerminalSession, _ done: (TerminalFrame) -> Bool) async -> TerminalFrame {
        for _ in 0..<500 {
            let f = s.frame()
            if done(f) { return f }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let f = s.frame()
        Issue.record("timed out with: \(f.text)")
        return f
    }

    @Test func stylesAndFolder() async {
        let s = session("pwd; printf '\\e[31mred \\e[1mbold\\e[0m plain \\e[48;2;1;2;3mback\\e[0m è─x'; sleep 5")
        let f = await wait(s) { $0.text.contains("─x") }
        #expect(f.rows[0].first?.text == "/tmp")
        #expect(f.rows[1].map(\.text) == ["red", "bold", "plain", "back", "è", "─", "x"])
        #expect(f.rows[1][1].style.bold && f.rows[1][0].style.foreground != f.rows[1][1].style.foreground)
        #expect(f.rows[1][3].style.background == TerminalColor(1, 2, 3))
        #expect(f.rows[1][2].style.foreground == TerminalColor(200, 200, 200))
    }

    @Test func keysResizeAndEnd() async {
        let s = session("trap 'echo stopped; exit' INT; trap 'stty size' WINCH; echo ready; while :; do sleep 0.05; done")
        await wait(s) { $0.text.contains("ready") }
        s.resize(columns: 50, rows: 7, width: 500, height: 100)
        await wait(s) { $0.text.contains("7 50") }
        #expect(!s.press(.character("a"), modifiers: []))
        #expect(s.press(.character("c"), modifiers: .control))
        await wait(s) { $0.text.contains("stopped") && $0.text.contains("Process ended") }
        #expect(!s.isRunning)
        #expect(s.press(.named("Enter"), modifiers: []))   // starts it again
        #expect(s.isRunning)
        s.stop()
    }

    /// XIDE's setup and the agent buttons type into a terminal that was never on the screen.
    @Test func runStartsTheTerminal() async {
        let s = TerminalSession(directory: "/tmp", command: ["/bin/cat"])
        s.run("a line")
        await wait(s) { $0.text.contains("a line") }
        s.stop()
    }

    @Test func scrollbackSelectionAndPaste() async {
        let s = session("seq 1 100; cat")
        await wait(s) { $0.text.contains("100") }
        s.scroll(lines: 50, column: 0, row: 0)
        let old = s.frame()
        #expect(!old.text.contains("100"))
        let line = old.text.split(separator: "\n").first.map(String.init) ?? ""
        s.pointer(.press, column: 0, row: 0, clicks: 2)
        #expect(s.selectedText == line)
        s.paste("two\u{1b}[201~ words")
        let f = await wait(s) { $0.text.contains("words") }   // typing goes back to the end
        #expect(f.text.contains("100") && !s.hasSelection)
        s.stop()
    }

    @Test func alternateScreenAndMouse() async {
        let s = session("echo before; printf '\\e[?1049h\\e[?1000h\\e[?1006hfull'; read -rsn9 x; printf '\\e[?1049l'; printf %q \"$x\"; sleep 5")
        await wait(s) { $0.text.contains("full") && !$0.text.contains("before") }
        s.pointer(.press, column: 2, row: 1)
        let f = await wait(s) { $0.text.contains("before") && $0.text.contains("[<0") }
        #expect(f.text.contains("3"))
        s.stop()
    }

    @Test func manyLinesStayInOrder() async {
        let s = session("seq 1 200000; echo done; sleep 5")
        let f = await wait(s) { $0.text.contains("done") }
        #expect(f.text.contains("199999\n200000\ndone"))
        s.stop()
    }
}
#endif
