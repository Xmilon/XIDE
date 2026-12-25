// `ycrun ui`, the simulator agent tools and `ycrun mcp` against a fake host
// (docs/beta7/b7-simagent.md §4–§5). The live run is SimAgentLiveTests.

import Foundation
import Testing
@testable import YcodeSimControl
import YcodeSimFeatures

@Suite struct SimAgentTests {
    static let screen: AXSnapshot = {
        let field = AXElement(ref: AXRef(4), role: .searchField, label: "Search", placeholder: "Search",
                              frame: AXFrame(x: 16, y: 140, width: 370, height: 36), traits: [.searchField])
        let general = AXElement(ref: AXRef(5), role: .cell, label: "General", frame: AXFrame(x: 0, y: 300, width: 402, height: 52), traits: [.button])
        let window = AXElement(ref: AXRef(1), role: .window, frame: AXFrame(x: 0, y: 0, width: 402, height: 874),
                               isAccessibilityElement: false, children: [field, general])
        return AXSnapshot(sequence: 3, app: AXApp(bundleID: "com.apple.Preferences", name: "Settings", pid: 412),
                          screen: AXScreen(width: 402, height: 874, scale: 3), elements: [window])
    }()

    static func reply(_ r: AXActionResult) -> String { "ok " + r.jsonString() + "\n" }

    func booted() -> Harness {
        let h = Harness()
        h.configureRemote()
        h.runner.on("st() {", 0, "ycode-device Booted\n")
        return h
    }

    /// The action JSON a control command carried.
    static func action(in command: String) -> AXAction? {
        guard let r = command.range(of: "'agent' 'act' '") else { return nil }
        let b64 = command[r.upperBound...].prefix { $0 != "'" }
        var s = b64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s).flatMap { try? AXAction.decode($0) }
    }

    @Test func snapshotPrintsTheScreenAsText() {
        let h = booted()
        h.runner.on("'agent' 'act'", 0, Self.reply(AXActionResult(ok: true, message: "8 elements", snapshot: Self.screen, milliseconds: 41)))
        #expect(Ycrun.main(["ui", "snapshot"], env: h.env()) == 0)
        let text = h.out.joined(separator: "\n")
        #expect(text.hasPrefix("8 elements · 41 ms"))
        #expect(text.contains("@e5 cell \"General\" [button] @0,300 402x52"))
        #expect(Self.action(in: h.runner.commands.last { $0.contains("'agent'") } ?? "") == .snapshot)
    }

    @Test func tapTargetsAreReferencesPointsOrLabels() throws {
        for (args, want) in [(["@e5"], AXAction.tap(.element(AXQuery(ref: AXRef(5))), count: 1)),
                             (["201", "326"], .tap(.point(x: 201, y: 326), count: 1)),
                             (["General", "--count", "2"], .tap(.element(AXQuery(label: "General")), count: 2)),
                             (["--id", "wifi"], .tap(.element(AXQuery(identifier: "wifi")), count: 1))] {
            let h = booted()
            h.runner.on("'agent' 'act'", 0, Self.reply(AXActionResult(ok: true, message: "tapped", snapshot: Self.screen)))
            #expect(Ycrun.main(["ui", "tap"] + args, env: h.env()) == 0, "\(args)")
            #expect(Self.action(in: h.runner.commands.last { $0.contains("'agent'") } ?? "") == want, "\(args)")
        }
    }

    @Test func typeWaitAndExpectCarryTheirOptions() {
        let h = booted()
        h.runner.on("'agent' 'act'", 0, Self.reply(AXActionResult(ok: true, message: "ok", snapshot: Self.screen)))
        #expect(Ycrun.main(["ui", "type", "wifi", "--into", "--role", "searchField", "--submit"], env: h.env()) == 0)
        #expect(Self.action(in: h.runner.commands.last ?? "") == .type("wifi", into: .element(AXQuery(role: .searchField)), replace: false, submit: true))
        #expect(Ycrun.main(["ui", "wait", "--contains", "Wi", "--text", "^Wi-Fi$", "--timeout", "5"], env: h.env()) == 0)
        #expect(Self.action(in: h.runner.commands.last ?? "") == .wait(AXCondition(.text, AXQuery(labelContains: "Wi"), text: "^Wi-Fi$"), timeout: 5))
        #expect(Ycrun.main(["ui", "expect", "General", "--gone"], env: h.env()) == 0)
        #expect(Self.action(in: h.runner.commands.last ?? "") == .expect(AXCondition(.gone, AXQuery(label: "General"))))
    }

    @Test func aFailedCheckExitsOneWithTheReason() {
        let h = booted()
        h.runner.on("'agent' 'act'", 0, Self.reply(AXActionResult(ok: false, message: "\"Bluetooth\" exists: no element matches \"Bluetooth\"", snapshot: Self.screen)))
        #expect(Ycrun.main(["ui", "expect", "Bluetooth"], env: h.env()) == 1)
        #expect(h.err.joined().contains("no element matches"))
        h.out = []
        #expect(Ycrun.main(["ui", "--json", "expect", "Bluetooth"], env: h.env()) == 1)
        #expect(h.out.first?.hasPrefix("{") == true)
    }

    @Test func deviceErrorsAndUsageErrorsAreReadable() {
        let h = booted()
        h.runner.on("'agent' 'act'", 0, "error: no app with XIDE's UI agent is running\n")
        #expect(Ycrun.main(["ui", "snapshot"], env: h.env()) == 1)
        #expect(h.err.joined().contains("no app with XIDE's UI agent is running"))
        #expect(Ycrun.main(["ui", "tap"], env: h.env()) == YcrunExit.usage)
        #expect(Ycrun.main(["ui", "frobnicate"], env: h.env()) == YcrunExit.usage)
    }

    @Test func launchAndLogsUseTheAgentCommands() {
        let h = booted()
        h.runner.on("'agent' 'launch' 'com.apple.Preferences'", 0, "ok {\"agent\":true,\"milliseconds\":900,\"pid\":412}\n")
        #expect(Ycrun.main(["ui", "launch", "com.apple.Preferences"], env: h.env()) == 0)
        #expect(h.out.last?.contains("412") == true)
        h.runner.on("'agent' 'logs'", 0, "ok {\"app\":[\"/d/tmp/ycode-ui-com.apple.Preferences.out\"],\"crashes\":[]}\n")
        h.runner.on("tail -n 50", 0, "hello\n")
        #expect(Ycrun.main(["ui", "logs", "--lines", "50"], env: h.env()) == 0)
        #expect(h.out.last == "hello\n")
        #expect(Ycrun.main(["ui", "logs", "--follow"], env: h.env()) == 0)
        #expect(h.foregrounds.last?.last?.contains("tail -n 100 -F") == true)
    }

    // MARK: MCP

    static func rpc(_ s: SimAgentMCPServer.Session, _ o: [String: Any]) -> [String: Any]? {
        let d = try! JSONSerialization.data(withJSONObject: o)
        return s.handle(d).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    @Test func mcpServerInitializesAndListsTheTools() {
        let h = booted()
        let s = SimAgentMCPServer.Session(env: h.env())
        let i = Self.rpc(s, ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26", "capabilities": [:]]])
        let result = i?["result"] as? [String: Any]
        #expect(result?["protocolVersion"] as? String == "2025-03-26")
        #expect((result?["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect(Self.rpc(s, ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        let list = (Self.rpc(s, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let names = Set(list.compactMap { $0["name"] as? String })
        for n in ["ui_snapshot", "ui_tap", "ui_type", "ui_swipe", "ui_scroll", "ui_wait", "ui_expect", "ui_press",
                  "device_launch_app", "device_logs", "device_crash_reports", "device_screenshot"] {
            #expect(names.contains(n), "\(n)")
        }
        for t in list { #expect((t["inputSchema"] as? [String: Any])?["type"] as? String == "object") }
        #expect((Self.rpc(s, ["jsonrpc": "2.0", "id": 3, "method": "nope"])?["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test func mcpToolCallsReturnTheScreenAndStructuredResult() throws {
        let h = booted()
        h.runner.on("'agent' 'act'", 0, Self.reply(AXActionResult(ok: true, message: "tapped @e5", snapshot: Self.screen, milliseconds: 300)))
        let s = SimAgentMCPServer.Session(env: h.env())
        let r = Self.rpc(s, ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "ui_tap", "arguments": ["target": "@e5"]]])
        let result = try #require(r?["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(text.hasPrefix("tapped @e5 · 300 ms"))
        #expect(text.contains("@e4 searchField \"Search\""))
        #expect((result["structuredContent"] as? [String: Any])?["ok"] as? Bool == true)
        #expect(Self.action(in: h.runner.commands.last ?? "") == .tap(.element(AXQuery(ref: AXRef(5))), count: 1))
        // A tool error is a result the model reads, not a protocol error.
        let bad = Self.rpc(s, ["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": ["name": "ui_tap", "arguments": [:]]])
        let br = try #require(bad?["result"] as? [String: Any])
        #expect(br["isError"] as? Bool == true)
    }

    // MARK: B7-SIMFIX (docs/beta7/b7-simfix.md §2, §4)

    @Test func launchLeavesAccessibilityToTheDevice() {
        let h = booted()
        h.runner.on("'agent' 'launch' 'com.example.MacroApp'", 0, "ok {\"agent\":true,\"milliseconds\":900,\"pid\":90}\n")
        #expect(Ycrun.main(["ui", "launch", "com.example.MacroApp"], env: h.env()) == 0)
        #expect(!h.runner.commands.contains { $0.contains("--settings") })
    }

    @Test func deviceFoldersTheSettingsDoNotListAreFound() {
        let listing = "A\t/home/me/run/devices/ycode-macros-iphone\tiphone-duo\t\n"
            + "L\t/data/ycode/devices/other\tiphone-18-pro\tAAAA-BBBB\n"
        #expect(SimAgentClient.folderMatch("../devices/ycode-macros-iphone", listing: listing)?.path == "/home/me/run/devices/ycode-macros-iphone")
        #expect(SimAgentClient.folderMatch("aaaa-bbbb", listing: "L\t/data/ycode/devices/other\tiphone-18-pro\tAAAA-BBBB\n")?.path
                == "/data/ycode/devices/other")
        let computed = SimDevice.udid(path: "/data/ycode/devices/other")
        #expect(SimAgentClient.folderMatch(computed, listing: "L\t/data/ycode/devices/other\t\t\n")?.udid == computed)
        #expect(SimAgentClient.folderMatch("nope", listing: "L\t/data/ycode/devices/other\t\t\n") == nil)
        #expect(SimAgentClient.folderListing("x'y", data: "/data/ycode").contains("a='x'\\''y'"))

        // ycrun ui --device <folder name> on a device the launcher started.
        let h = booted()
        h.runner.on("f() {", 0, "N\t/data/ycode/devices/ycode-macros-iphone\tiphone-duo\tUDID-1\n")
        h.runner.on("'agent' 'act'", 0, Self.reply(AXActionResult(ok: true, message: "8 elements", snapshot: Self.screen)))
        #expect(Ycrun.main(["ui", "--device", "ycode-macros-iphone", "snapshot"], env: h.env()) == 0)
        #expect(h.runner.commands.contains { $0.contains("--device '/data/ycode/devices/ycode-macros-iphone' --control 'agent' 'act'") })
    }

    @Test func anUnknownDeviceIsExplained() {
        let h = booted()
        h.runner.on("f() {", 0, "")
        #expect(Ycrun.main(["ui", "--device", "ghost", "snapshot"], env: h.env()) != 0)
        let err = h.err.joined(separator: "\n")
        #expect(err.contains("Invalid device: ghost"))
        #expect(err.contains("/data/ycode/devices") && err.contains("--device /path/to/device"))
    }

}
