// XIDE: agent mode with a stand-in for the phone tool.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import YcodeAssistant
import YcodeIDEShell
@testable import YcodeMCP

@MainActor
private final class StandInRun: AgentPhoneRun {
    var lastInstalledBundleID: String? = "x.mine"
    func agentRun() async -> (succeeded: Bool, text: String) { (true, "installed") }
    func consoleLines(since position: Int) -> (lines: [String], next: Int) { (Array(["a", "b"].dropFirst(position)), 2) }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[String]] = []
    func add(_ c: [String]) { lock.withLock { all.append(c) } }
    var list: [[String]] { lock.withLock { all } }
}

@MainActor
struct AgentModeTests {
    private let run = StandInRun(), calls = Calls()
    private let runtime = FileManager.default.temporaryDirectory.appendingPathComponent("xide-test-\(UUID().uuidString)")

    /// A window over a copy of the sample, with agent mode on. `phone` answers a run of the phone tool.
    private func start(_ sample: TempSample, phone: @escaping @Sendable ([String]) async -> AgentModeModel.PhoneOutput = { _ in .init(succeeded: true, text: "seen") })
        throws -> (AgentModeModel, AgentModeServer) {
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        let window = try WorkspaceShellModel(url: sample.url)
        let suite = "xide-agent-\(UUID().uuidString)"
        let agent = AgentModeModel(project: sample.url, defaults: UserDefaults(suiteName: suite)!, environment: ["XDG_RUNTIME_DIR": runtime.path])
        agent.phoneRun = run
        var made: AgentModeServer?
        agent.connect = { let s = try AgentModeServer(model: window, agent: $0); made = s; return s }
        let calls = calls
        agent.runPhone = { lines in
            calls.add(lines)
            let out = await phone(lines)
            if out.succeeded, let shot = lines.last?.dropFirst(5) { try? Data("jpeg".utf8).write(to: URL(fileURLWithPath: String(shot))) }
            return out
        }
        #expect(!agent.isOn)
        agent.turnOn()
        return (agent, try #require(made))
    }

    private var files: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: runtime.path)) ?? [] }

    @Test func limitsEveryRunToTheAppBeingBuilt() async throws {
        let sample = try TempSample(); defer { sample.remove(); try? FileManager.default.removeItem(at: runtime) }
        let (agent, server) = try start(sample)
        let r = try await server.host.server.callTool("phone_act", ["commands": ["tap Hi", "home"]])
        #expect(!r.isToolError && r.resultText == "seen" && r["content"]?.array?.last?["type"]?.string == "image")
        #expect(calls.list.count == 1 && calls.list[0].first == "only x.mine" && Array(calls.list[0][1...3]) == ["tap Hi", "home", "still 1.5"])
        for bad in ["lock", "shot /etc/x", "only x.other", "careful", "home\nshot /etc/x", "open"] {
            #expect(try await server.host.server.callTool("phone_act", ["commands": [.string(bad)]]).isToolError, "\(bad)")
        }
        run.lastInstalledBundleID = nil
        #expect(try await server.host.server.callTool("phone_screenshot").isToolError)
        #expect(calls.list.count == 1)
        #expect(agent.actions.first?.outcome == .done && agent.actions.last?.outcome == .refused)
        #expect(try await server.host.server.callTool("phone_logs", ["since": 1]).resultText.hasPrefix("b\n"))
    }

    @Test func asksForOtherAppsOnlyWithTheWholePhone() async throws {
        let sample = try TempSample(); defer { sample.remove(); try? FileManager.default.removeItem(at: runtime) }
        let (agent, server) = try start(sample) { lines in
            lines[0].contains("x.bank") ? .init(succeeded: true, text: "") : .init(succeeded: false, text: "tap 0.5 0.5: guard: ask x.bank")
        }
        #expect(try await server.host.server.callTool("phone_see").isToolError)
        #expect(agent.question == nil)
        agent.setWholePhone(true)
        for allowed in [false, true] {
            let call = Task { try await server.host.server.callTool("phone_see") }
            while agent.question == nil { await Task.yield() }
            #expect(agent.question?.app == "x.bank")
            agent.answer(allowed)
            #expect(try await call.value.isToolError)
        }
        #expect(calls.list.last?.first == "careful x.mine")
        #expect(try await !server.host.server.callTool("phone_see").isToolError)
        #expect(calls.list.last?.first == "careful x.bank x.mine")
    }

    @Test func stopEndsARunningCommandAndTheToken() async throws {
        let sample = try TempSample(); defer { sample.remove(); try? FileManager.default.removeItem(at: runtime) }
        let (agent, server) = try start(sample) { _ in
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch {}
            return .init(succeeded: true, text: "late")
        }
        let first = files
        #expect(first.contains { $0.hasSuffix("/claude.json") })
        for f in first {
            let mode = try FileManager.default.attributesOfItem(atPath: runtime.appendingPathComponent(f).path)[.posixPermissions] as? Int
            #expect(mode == (f.contains("/") ? 0o600 : 0o700), "\(f)")
        }
        #expect(!(agent.command(for: .claude) ?? "").contains(server.token))
        let mcp = server.host.server, began = Date()
        let tool = try #require(mcp.tools.first { $0.name == "phone_see" })
        let calling = Task { await mcp.run(tool, MCPToolCall(name: "phone_see", arguments: [:], progress: .none)) }
        while calls.list.isEmpty { await Task.yield() }
        // A second call waits for its turn and must not start after Stop.
        let second = Task { await mcp.run(tool, MCPToolCall(name: "phone_see", arguments: [:], progress: .none)) }
        await Task.yield()
        agent.stop()
        #expect(await calling.value.isError)
        #expect(await second.value.isError)
        #expect(Date().timeIntervalSince(began) < 10 && calls.list.count == 1)
        #expect(agent.phase == .stopped && agent.command(for: .claude) == nil && mcp.tools.isEmpty)
        #expect(files == [])
        var r = URLRequest(url: URL(string: server.address)!)
        r.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 2
        await #expect(throws: (any Error).self) { _ = try await URLSession.shared.data(for: r) }
    }

    @Test func aTouchPausesUntilContinue() async throws {
        let sample = try TempSample(); defer { sample.remove(); try? FileManager.default.removeItem(at: runtime) }
        let (agent, server) = try start(sample)
        agent.userTouchedPhone()
        #expect(try await server.host.server.callTool("phone_screenshot").isToolError)
        #expect(try await server.host.server.callTool("phone_run").isToolError)
        #expect(calls.list.isEmpty)
        agent.resume()
        #expect(try await !server.host.server.callTool("phone_screenshot").isToolError)
        agent.turnOff()
        #expect(files.isEmpty && agent.phase == .off)
    }

    @Test func modernListsSayHowLongTheyMayBeKept() async throws {
        let server = MCPServer()
        for (params, isModern) in [(["_meta": modernMeta] as AnyJSON, true), ([:], false)] {
            let r = try await server.handle(method: "tools/list", params: params, connection: .init())
            #expect((r["ttlMs"]?.int == 0) == isModern && (r["cacheScope"]?.string == "private") == isModern)
        }
    }

    @Test func filesNeedTheirOwnSwitch() async throws {
        let sample = try TempSample(); defer { sample.remove(); try? FileManager.default.removeItem(at: runtime) }
        let (agent, server) = try start(sample)
        let file: [String: AnyJSON] = ["path": "New.txt", "content": "x"]
        #expect(try await server.host.server.callTool("file_write", file).isToolError)
        agent.setAllowsWrites(true)
        #expect(try await !server.host.server.callTool("file_write", file).isToolError)
        #expect(try await server.host.server.callTool("file_write", ["path": "../out.txt", "content": "x"]).isToolError)
        #expect(sample.read("New.txt") == "x")
    }
}
