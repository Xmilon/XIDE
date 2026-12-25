// `ycrun simctl remote <device> …` (Ycode only; b7-tvos): an Apple TV's
// remote from the command line. The words go to the running device's
// control socket as its `remote` command (`docs/beta7/b7-tvos.md` §2.2), the
// way `ui` and `location` reach the launcher: `<launcher> --device D
// --control remote …`, here or on the device's host.
//
//   remote <device> <button> [<hold ms>]      one press (held for <hold ms>)
//   remote <device> <button> <button> …       presses in order
//   remote <device> press <button> …          the same, spelled out
//   remote <device> swipe up|down|left|right [<n>]
//   remote <device> list                      the buttons and their usages

import Foundation

public enum SimctlRemote {
    public static let usage = "remote <device> <button> [<hold ms>] | <button> <button>… | press <button>… | swipe up|down|left|right [<n>] | list"

    public static let help = """
        usage: ycrun simctl remote <device> <button> [<hold ms>]
               ycrun simctl remote <device> <button> <button>…
               ycrun simctl remote <device> swipe up|down|left|right [<n>]
               ycrun simctl remote <device> list
        Presses an Apple TV's remote buttons on a booted Apple TV (XIDE only).
        Buttons: \(buttons.joined(separator: ", ")) (also back, home, play, enter).
        """

    /// The remote's buttons, as the control socket names them.
    public static let buttons = ["menu", "tv", "playPause", "select", "up", "down", "left", "right", "volumeUp", "volumeDown"]

    /// The button a word names (the control socket's aliases), nil if none.
    public static func button(_ word: String) -> String? {
        switch word.lowercased() {
        case "menu", "back": "menu"
        case "tv", "home": "tv"
        case "playpause", "play", "pause", "play-pause": "playPause"
        case "select", "enter", "ok", "click": "select"
        case "up", "down", "left", "right": word.lowercased()
        case "volumeup", "volume-up": "volumeUp"
        case "volumedown", "volume-down": "volumeDown"
        default: nil
        }
    }

    /// The control command for the words after the device: `remote …`.
    public static func controlWords(_ w: [String]) throws -> [String] {
        guard let first = w.first else { throw YcrunError.usage(usage) }
        switch first {
        case "list":
            guard w.count == 1 else { throw YcrunError.usage(usage) }
            return ["remote", "list"]
        case "swipe":
            guard (2...3).contains(w.count), ["up", "down", "left", "right"].contains(w[1].lowercased()),
                  w.count == 2 || Int(w[2]).map({ (1...200).contains($0) }) == true else { throw YcrunError.usage(usage) }
            return ["remote", "swipe", w[1].lowercased()] + w.dropFirst(2)
        case "press":
            return ["remote", "press"] + (try names(Array(w.dropFirst())))
        default:
            // One button and a hold time, else several buttons in order.
            if w.count == 2, let ms = Int(w[1]) {
                guard (0...10_000).contains(ms), let b = button(first) else { throw YcrunError.usage(usage) }
                return ["remote", b, String(ms)]
            }
            let bs = try names(w)
            return bs.count == 1 ? ["remote", bs[0]] : ["remote", "press"] + bs
        }
    }

    static func names(_ words: [String]) throws -> [String] {
        guard !words.isEmpty, words.count <= 200 else { throw YcrunError.usage(usage) }
        return try words.map { w in
            guard let b = button(w) else { throw YcrunError.usage("unknown remote button `\(w)`; the buttons are \(buttons.joined(separator: ", "))") }
            return b
        }
    }
}

extension Simctl {
    /// `remote <device> …`: the words go to the booted Apple TV's control socket.
    func remote(_ a: [String]) throws {
        guard a.count >= 2 else { throw YcrunError.usage(SimctlRemote.usage) }
        let words = try SimctlRemote.controlWords(Array(a.dropFirst()))
        let ctx = try context()
        try requireLauncher(ctx)
        let d = try device(a[0], in: ctx)
        guard d.type.isTV else { throw YcrunError("\(d.name) is not an Apple TV: the remote is a TV's") }
        guard d.state == .booted else { throw YcrunError("\(d.name) is not booted: `ycrun simctl boot \(a[0])` first") }
        let r = ctx.shell.run("exec \(shq(ctx.settings.simdPath)) --device \(shq(d.path)) --control" + words.map { " " + shq($0) }.joined(), timeout: 120)
        let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.ok, !text.hasPrefix("error") else { throw YcrunError(text.isEmpty ? SimctlFormat.lastLines(r) : SimctlFormat.reply(text)) }
        // `list` prints the buttons; a press prints nothing, as simctl's verbs.
        if words.last == "list" { env.out(SimctlFormat.reply(text)) }
    }
}
