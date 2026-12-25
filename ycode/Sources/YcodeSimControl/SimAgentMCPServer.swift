// `ycrun mcp`: the simulator tools (SimAgentTools.swift) as a Model Context
// Protocol server over stdio — newline-delimited JSON-RPC 2.0, the MCP
// specification's stdio transport — for agents that want the simulator
// without the IDE (`ycode mcp` serves the same tools next to its own).

import Foundation

public enum SimAgentMCPServer {
    /// Protocol revisions this server speaks, newest first.
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public static let help = """
        usage: ycrun mcp [--device <device>]
        Serves XIDE's simulator tools (ui_snapshot, ui_tap, ui_type, ui_wait, ui_expect, device_launch_app, …)
        over stdio as an MCP server. Register it with an agent, e.g. `claude mcp add ycode-sim -- ycrun mcp`.
        --device sets the default device (a UDID or a name; default the first booted one).
        """

    public static func main(_ arguments: [String], env: YcrunEnvironment, request: SimPlacementRequest) -> Int32 {
        var device: String?
        var a = arguments
        while let f = a.first {
            a.removeFirst()
            switch f {
            case "--device", "-d":
                guard let v = a.first else { env.err("ycrun mcp: --device needs a device"); return YcrunExit.usage }
                device = v
                a.removeFirst()
            case "-h", "--help": env.out(help); return YcrunExit.ok
            default: env.err("ycrun mcp: unknown argument \(f)\n" + help); return YcrunExit.usage
            }
        }
        // Stdout carries the protocol only: anything the tools would print goes to stderr.
        var quiet = env
        quiet.out = env.err
        quiet.ask = nil
        let server = Session(env: quiet, request: request, device: device)
        let write: (Data) -> Void = { d in
            var line = d
            line.append(0x0A)
            env.outData(line)
        }
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let reply = server.handle(Data(line.utf8)) { write(reply) }
        }
        return YcrunExit.ok
    }

    /// One client's session: answers one JSON-RPC message (nil for notifications).
    public final class Session {
        let env: YcrunEnvironment
        let request: SimPlacementRequest
        let device: String?
        let version: String

        public init(env: YcrunEnvironment, request: SimPlacementRequest = SimPlacementRequest(), device: String? = nil,
                    version: String = "1.0") {
            self.env = env
            self.request = request
            self.device = device
            self.version = version
        }

        static func encode(_ o: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        }

        static func error(_ id: Any, _ code: Int, _ message: String) -> Data {
            encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
        }

        public func handle(_ data: Data) -> Data? {
            guard let o = try? JSONSerialization.jsonObject(with: data) else { return Self.error(NSNull(), -32700, "Parse error") }
            if let batch = o as? [Any] {
                let replies = batch.compactMap { m -> Any? in
                    guard let d = try? JSONSerialization.data(withJSONObject: m), let r = handle(d) else { return nil }
                    return try? JSONSerialization.jsonObject(with: r)
                }
                return replies.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: replies, options: [.sortedKeys])
            }
            guard let m = o as? [String: Any], let method = m["method"] as? String else {
                return Self.error((o as? [String: Any])?["id"] ?? NSNull(), -32600, "Invalid Request")
            }
            guard let id = m["id"], !(id is NSNull) else { return nil }  // a notification
            let params = m["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                let asked = params["protocolVersion"] as? String ?? ""
                let v = SimAgentMCPServer.protocolVersions.contains(asked) ? asked : SimAgentMCPServer.protocolVersions[0]
                return Self.encode(["jsonrpc": "2.0", "id": id, "result": [
                    "protocolVersion": v,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "ycrun", "title": "XIDE simulator tools", "version": version],
                    "instructions": SimAgentTools.instructions,
                ] as [String: Any]])
            case "ping":
                return Self.encode(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
            case "tools/list":
                return Self.encode(["jsonrpc": "2.0", "id": id, "result": ["tools": SimAgentTools.all.map(Self.listing)]])
            case "tools/call":
                guard let name = params["name"] as? String else { return Self.error(id, -32602, "tools/call needs a name") }
                guard SimAgentTools.all.contains(where: { $0.name == name }) else { return Self.error(id, -32602, "Unknown tool: \(name)") }
                var args = params["arguments"] as? [String: Any] ?? [:]
                if args["device"] == nil, let device { args["device"] = device }
                let out = SimAgentTools.call(name, arguments: args, env: env, request: request)
                return Self.encode(["jsonrpc": "2.0", "id": id, "result": Self.result(out)])
            default:
                return Self.error(id, -32601, "Method not found: \(method)")
            }
        }

        static func listing(_ t: SimAgentTool) -> [String: Any] {
            [
                "name": t.name, "title": t.title, "description": t.description,
                "inputSchema": (try? JSONSerialization.jsonObject(with: t.inputSchema)) ?? [String: Any](),
                "annotations": ["title": t.title, "readOnlyHint": t.readOnly, "destructiveHint": t.destructive,
                                "idempotentHint": t.readOnly, "openWorldHint": false],
            ]
        }

        /// A CallToolResult: the text (and picture) as content, the JSON as structuredContent.
        public static func result(_ out: SimAgentToolOutput) -> [String: Any] {
            var content: [[String: Any]] = [["type": "text", "text": out.text]]
            if let png = out.png { content.append(["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]) }
            var r: [String: Any] = ["content": content, "isError": out.isError]
            if let s = out.structured, let o = try? JSONSerialization.jsonObject(with: s) as? [String: Any] { r["structuredContent"] = o }
            return r
        }
    }
}
