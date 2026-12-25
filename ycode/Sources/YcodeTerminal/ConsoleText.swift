// XIDE: plain text out of what a Windows console (ConPTY) writes. It redraws a
// screen, so a line can begin with a cursor move in place of a line feed.
struct ConsoleText {
    /// The start of a sequence whose end has not come yet.
    private var rest: [UInt8] = []
    private var atLineStart = true

    mutating func plain(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let input = rest + bytes
        rest = []
        var out: [UInt8] = [], i = 0
        func add(_ b: UInt8, _ count: Int = 1) { out += repeatElement(b, count: count); atLineStart = b == 0x0A }
        while i < input.count {
            guard input[i] == 0x1B else { add(input[i]); i += 1; continue }
            guard i + 1 < input.count else { rest = Array(input[i...]); break }
            var end = i + 1
            switch input[i + 1] {
            case UInt8(ascii: "["):
                guard let last = input[(i + 2)...].firstIndex(where: { (0x40...0x7E).contains($0) }) else { rest = Array(input[i...]); return out }
                end = last
                if input[end] == UInt8(ascii: "H"), !atLineStart { add(0x0A) }
                if input[end] == UInt8(ascii: "C") { add(0x20, min(Int(String(decoding: input[(i + 2)..<end], as: UTF8.self)) ?? 1, 500)) }
            case UInt8(ascii: "]"):   // a title: up to BEL or ESC \
                guard let last = input[(i + 2)...].firstIndex(where: { $0 == 0x07 || $0 == 0x5C }) else { rest = Array(input[i...]); return out }
                end = last
            default: break
            }
            i = end + 1
        }
        return out
    }
}
