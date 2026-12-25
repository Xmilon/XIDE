import Testing
@testable import YcodeTerminal

/// Plain text out of a Windows console's output (compiled everywhere).
@Suite struct ConsoleTextTests {
    /// The text of `input`, given in pieces of `size` bytes: a sequence may be cut anywhere.
    func plain(_ input: String, pieces size: Int) -> String {
        var console = ConsoleText(), out: [UInt8] = []
        let bytes = Array(input.utf8)
        for start in stride(from: 0, to: bytes.count, by: size) { out += console.plain(bytes[start..<min(start + size, bytes.count)]) }
        return String(decoding: out, as: UTF8.self)
    }

    @Test(arguments: [1, 2, 3, 1000]) func sequencesAreTakenOut(size: Int) {
        #expect(plain("\u{1b}[?25l\u{1b}[31mred\u{1b}[0m è\r\n", pieces: size) == "red è\r\n")
        #expect(plain("\u{1b}]0;a title\u{7}one\u{1b}]0;b\u{1b}\\ two", pieces: size) == "one two")
        #expect(plain("a\u{1b}[3Cb\u{1b}[Cc", pieces: size) == "a   b c")
        #expect(plain("Password:\u{1b}[2;1Hnext", pieces: size) == "Password:\nnext")
        #expect(plain("line\n\u{1b}[2;1Hnext", pieces: size) == "line\nnext")
    }
}
