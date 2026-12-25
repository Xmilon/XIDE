import Foundation
import Testing
@testable import YcodeTerminal

#if !os(Windows)   // Unix shells; WindowsTerminalTests has the console's tests
/// The sign-in card waits for the end of each program it runs.
@Suite struct PromptedProcessTests {
    @Test(.timeLimit(.minutes(1))) func everyEndIsSeen() async {
        for command in [["/bin/true"], ["/bin/sh", "-c", "echo done"], ["/bin/sh", "-c", "printf 'Password: '; read a; [ \"$a\" = secret ]"]] {
            for _ in 0..<60 {
                let p = PromptedProcess(command, environment: ["PATH": "/usr/bin:/bin"])
                for await bytes in p.output where String(decoding: bytes, as: UTF8.self).contains("Password: ") { p.answer("secret") }
                #expect(p.exitCode == 0)
            }
        }
    }
}
#endif
