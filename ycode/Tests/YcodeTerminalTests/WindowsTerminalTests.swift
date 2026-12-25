#if os(Windows)
import Foundation
import Testing
@testable import YcodeTerminal

/// The terminal and the sign-in's prompts over a Windows console.
@MainActor
@Suite(.serialized) struct WindowsTerminalTests {
    func session(_ script: String) -> TerminalSession {
        let s = TerminalSession(directory: "C:/Windows", command: ["powershell.exe", "-NoProfile", "-Command", script])
        s.setColors(foreground: TerminalColor(200, 200, 200), background: TerminalColor(10, 10, 10))
        s.resize(columns: 40, rows: 6, width: 400, height: 90)
        return s
    }

    @discardableResult
    func wait(_ s: TerminalSession, _ done: (TerminalFrame) -> Bool) async -> TerminalFrame {
        for _ in 0..<3000 {
            let f = s.frame()
            if done(f) { return f }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let f = s.frame()
        Issue.record("timed out with: \(f.text)")
        return f
    }

    @Test func stylesAndFolder() async {
        let s = session("$e = [char]27; (Get-Location).Path; \"$e[31mred $e[0mplain\"; Start-Sleep 20")
        s.start()
        let f = await wait(s) { $0.text.contains("plain") }
        #expect(f.rows[0].first?.text == "C:\\Windows")
        #expect(f.rows[1].map(\.text) == ["red", "plain"])
        #expect(f.rows[1].first?.style.foreground != f.rows[1].last?.style.foreground)
        s.stop()
    }

    @Test func typingResizeAndEnd() async {
        let s = session("while ($l = Read-Host) { \"$([Console]::WindowWidth) got $l\" }")
        s.start()
        s.resize(columns: 50, rows: 7, width: 500, height: 100)
        s.run("a word")
        await wait(s) { $0.text.contains("50 got a word") }
        #expect(s.press(.named("Enter"), modifiers: []))
        await wait(s) { $0.text.contains("Process ended") }
        #expect(!s.isRunning)
        #expect(s.press(.named("Enter"), modifiers: []))   // starts it again
        #expect(s.isRunning)
        s.stop()
    }

    @Test func manyLinesStayInOrder() async {
        let s = session("1..5000; 'done'; Start-Sleep 20")
        s.start()
        let f = await wait(s) { $0.text.contains("done") }
        #expect(f.text.contains("4999\n5000\ndone"))
        s.stop()
    }

    @Test(.timeLimit(.minutes(2))) func everyEndOfAPromptedProgramIsSeen() async {
        for _ in 0..<20 {
            let p = PromptedProcess(["cmd.exe", "/c", "echo done& exit 3"], environment: ProcessInfo.processInfo.environment)
            var text = ""
            for await bytes in p.output { text += String(decoding: bytes, as: UTF8.self) }
            #expect(text.contains("done") && p.exitCode == 3)
        }
    }

    @Test(.timeLimit(.minutes(2))) func aPromptIsAnswered() async {
        let script = "$a = Read-Host Password -AsSecureString; exit [Net.NetworkCredential]::new('', $a).Password.Length"
        let p = PromptedProcess(["powershell.exe", "-NoProfile", "-Command", script], environment: ProcessInfo.processInfo.environment)
        var text = "", answered = false
        for await bytes in p.output {
            text += String(decoding: bytes, as: UTF8.self)
            if !answered, text.contains("Password: ") { answered = true; p.answer("secret") }
        }
        #expect(p.exitCode == 6 && !text.contains("secret"))
    }
}
#endif
