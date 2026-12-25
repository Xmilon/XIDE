import Foundation
import YcodeAssistant
import YcodeIDECore
import YcodeSimControl
import YcodeSimShare

/// `simulator_share` (docs/beta7/b7-share.md): share a running Ycode
/// Simulator device by link, as Device Hub's Share… and `ycrun share` do.
/// The tool runs `ycrun share … --json`; links open Ycode's web viewer.
extension YcodeMCPHost {
    var shareTools: [MCPTool] {
        [
            tool("simulator_share", "Share simulator",
                 "Shares a running XIDE Simulator device by link: anyone with the link sees its screen live in a web browser, and with mode control also touches, types and presses its buttons. "
                    + "Actions: start (start sharing and make a link), link (another link), list (links and who is connected), revoke (a link id, or all), stop. "
                    + "Links expire (default 1 hour, at most 7 days). The server listens on this computer only unless network is true (then HTTPS with a self-signed certificate; tell the user its fingerprint).",
                 input: Schema.object([
                     "action": Schema.string("What to do.", oneOf: ["start", "link", "list", "revoke", "stop"]),
                     "simulator": Schema.string("The device's name or id (default: the first running one; see simulator_list)."),
                     "mode": Schema.string("What the link allows (default watch).", oneOf: ["watch", "control"]),
                     "expiresInMinutes": Schema.integer("How long the link lasts (default 60, at most 10080).", minimum: 1),
                     "network": Schema.boolean("Share on the network (every interface, HTTPS) instead of this computer only."),
                     "linkId": Schema.string("For revoke: the link's id, or all."),
                 ], required: ["action"]),
                 output: Schema.output(["ok": Schema.bool]), annotations: MCPToolAnnotations(readOnly: false)) { h, call in
                try await h.simulatorShare(call)
            },
        ]
    }

    func simulatorShare(_ call: MCPToolCall) async throws -> MCPToolResult {
        let action = try call.require("action")
        let runner = SharePanelModel.ycrunRunner()
        var args = ["share", action]
        let device = call.string("simulator")
        let minutes = call.int("expiresInMinutes") ?? 60
        guard (1...10080).contains(minutes) else { throw MCPToolError("expiresInMinutes is from 1 to 10080 (a week)") }
        switch action {
        case "start":
            args += try shareTarget(device)
            args += ["--mode", call.string("mode") ?? "watch", "--expires", "\(minutes * 60)"]
            if call.bool("network") == true { args += ["--bind", "all"] }
        case "link":
            args += (device.map { [$0] } ?? []) + ["--mode", call.string("mode") ?? "watch", "--expires", "\(minutes * 60)"]
        case "list":
            args += device.map { [$0] } ?? []
        case "revoke":
            guard let id = call.string("linkId") else { throw MCPToolError("revoke needs linkId (a link's id, or all)") }
            args += (device.map { [$0] } ?? []) + [id]
            if device == nil, let only = ShareControlClient.servers().first, ShareControlClient.servers().count == 1 { args.insert(only.info.device, at: 2) }
        case "stop":
            args.append(device ?? "all")
        default:
            throw MCPToolError("action is start, link, list, revoke or stop")
        }
        args.append("--json")
        let r = await runner(args)
        let line = r.output.split(separator: "\n").last.map(String.init) ?? ""
        guard let json = try? AnyJSON.parse(line) else {
            throw MCPToolError(r.status == 127 ? "ycrun was not found (set YCODE_YCRUN, or put ycrun on the PATH)" : "ycrun share \(action) failed (status \(r.status))")
        }
        if r.status != 0 || json["ok"] == .bool(false) { throw MCPToolError(json["error"]?.string ?? "ycrun share \(action) failed") }
        var summary = "Done."
        if let url = json["link"]?["url"]?.string {
            summary = "Link (\(json["link"]?["mode"]?.string ?? "watch")): \(url)"
            if let f = json["server"]?["fingerprint"]?.string { summary += "\nCertificate SHA-256: \(f)" }
        }
        return .structured(json, summary: summary)
    }

    /// `start`'s device arguments: the IDE's simulator host (its display
    /// socket over ssh) when one is set up, else ycrun's own placement.
    private func shareTarget(_ name: String?) throws -> [String] {
        guard let settings = remoteSimulator, settings.isConfigured else { return [name ?? "booted"] }
        let r = try remote(named: name)
        return ["--udid", SimDevice.udid(path: r.remoteDevicePath), "--name", r.destination.name,
                "--ssh", settings.destination, "--remote-socket", r.displaySocketPath]
    }
}
