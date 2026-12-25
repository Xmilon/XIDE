// XIDE: agent mode. An AI agent in the terminal gets the window's tools and
// the user's iPhone. Every phone call passes through this model, which can
// refuse, pause and stop it. It stops mistakes, not a malicious agent: an
// agent with a terminal can run any command on this PC.
import Foundation
import Observation
import YcodeSubprocess

/// Run on the iPhone, as the toolbar does it. The agent has no other way to
/// install an app.
@MainActor
public protocol AgentPhoneRun: AnyObject {
    /// Builds, installs and opens the app; the text says how it went.
    func agentRun() async -> (succeeded: Bool, text: String)
    /// The app Run installed last: the only one the agent may use by default.
    var lastInstalledBundleID: String? { get }
    /// The app's console lines from a position on, and the position after them.
    func consoleLines(since position: Int) -> (lines: [String], next: Int)
}

/// The server the agent talks to (YcodeMCP's, made by the app).
@MainActor
public protocol AgentConnection: AnyObject {
    var address: String { get }
    var token: String { get }
    func setAllowsWrites(_ allowed: Bool)
    /// Ends the server; its token is worth nothing afterwards.
    func close()
}

@MainActor
@Observable
public final class AgentModeModel {
    public enum Phase: Equatable, Sendable { case off, on, paused, stopped, failed(String) }

    public enum Outcome: Equatable, Sendable { case running, done, failed, refused, stopped }

    public struct Action: Identifiable, Equatable, Sendable {
        public let id: Int
        public let text: String
        public internal(set) var outcome = Outcome.running
        public internal(set) var picture: URL?
    }

    public struct Question: Identifiable, Equatable, Sendable {
        public let id: Int
        /// The app's bundle ID.
        public let app: String
    }

    public struct Answer: Equatable, Sendable {
        public var text: String
        public var picture: Data?
        public var isError: Bool
        public init(text: String, picture: Data? = nil, isError: Bool = false) { self.text = text; self.picture = picture; self.isError = isError }
    }

    /// What the phone tool printed, and whether every command ran.
    public struct PhoneOutput: Equatable, Sendable {
        public var succeeded: Bool
        public var text: String
        public init(succeeded: Bool, text: String) { self.succeeded = succeeded; self.text = text }
    }

    public private(set) var phase = Phase.off
    public private(set) var actions: [Action] = []
    public private(set) var question: Question?
    /// The agent may change the project's files.
    public private(set) var allowsWrites: Bool
    /// The agent may use more than the app being built.
    public private(set) var wholePhone: Bool

    @ObservationIgnored public weak var phoneRun: AgentPhoneRun?
    /// Makes the server; the app sets it.
    @ObservationIgnored public var connect: (@MainActor (AgentModeModel) throws -> AgentConnection)?
    /// Runs xide-phone; tests replace it. Cancelling the task ends the tool.
    @ObservationIgnored public var runPhone: @Sendable ([String]) async -> PhoneOutput = AgentModeModel.phoneTool
    /// The question must be seen: called when one appears.
    @ObservationIgnored public var onQuestion: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    @ObservationIgnored private let runtimeFolder: URL
    @ObservationIgnored private var connection: AgentConnection?
    /// Holds the connection files and small pictures; only the user can read it.
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var allowedApps: Set<String> = []
    @ObservationIgnored private var asking: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var work: Task<PhoneOutput, Never>?
    /// Stop, pause and off end what was started before them.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastID = 0
    @ObservationIgnored private var isBusy = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    /// `project` is the folder the switches belong to.
    public init(project: URL, defaults: UserDefaults, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.defaults = defaults
        key = "xide.agent." + project.standardizedFileURL.path
        runtimeFolder = environment["XDG_RUNTIME_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        allowsWrites = defaults.bool(forKey: key + ".writes")
        wholePhone = defaults.bool(forKey: key + ".wholePhone")
    }

    // MARK: Switches

    public var isOn: Bool { switch phase { case .on, .paused: true; default: false } }

    public func turnOn() {
        guard !isOn, let connect else { return }
        do {
            let c = try connect(self)
            c.setAllowsWrites(allowsWrites)
            connection = c
            folder = try AgentCommands.write(address: c.address, token: c.token, in: runtimeFolder)
            actions = []
            phase = .on
        } catch {
            closeConnection()
            phase = .failed(error.localizedDescription)
        }
    }

    public func turnOff() { end(.off) }

    /// Cuts the phone and the tools at once; the agent must be connected again.
    public func stop() { if isOn { end(.stopped) } }

    public func pause() {
        guard phase == .on else { return }
        phase = .paused
        cancelWork()
    }

    public func resume() { if phase == .paused { phase = .on } }

    /// The user touched the phone view.
    public func userTouchedPhone() { pause() }

    public func setAllowsWrites(_ on: Bool) {
        allowsWrites = on
        defaults.set(on, forKey: key + ".writes")
        connection?.setAllowsWrites(on)
    }

    public func setWholePhone(_ on: Bool) {
        wholePhone = on
        defaults.set(on, forKey: key + ".wholePhone")
        allowedApps = []
        cancelWork()
    }

    /// The terminal line that starts an agent with this connection.
    public func command(for agent: AgentCommands.Agent) -> String? {
        guard isOn, let folder else { return nil }
        return AgentCommands.line(agent, in: folder)
    }

    private func end(_ p: Phase) {
        phase = p
        cancelWork()
        closeConnection()
        allowedApps = []
    }

    private func cancelWork() {
        generation += 1
        work?.cancel()
        answer(false)
    }

    private func closeConnection() {
        connection?.close()
        connection = nil
        if let folder {
            #if os(Windows)
            // A virus scanner may hold new files for a moment. The token in a file that still stays is of no use: its server has stopped.
            for wait in [0, 0.05, 0.1, 0.2, 0.4] {
                Thread.sleep(forTimeInterval: wait)
                if (try? FileManager.default.removeItem(at: folder)) != nil { break }
            }
            #else
            try? FileManager.default.removeItem(at: folder)
            #endif
        }
        folder = nil
        for i in actions.indices { actions[i].picture = nil }
    }

    // MARK: The user's yes

    public func answer(_ allowed: Bool) {
        question = nil
        asking?.resume(returning: allowed)
        asking = nil
    }

    private func ask(_ app: String) async -> Bool {
        lastID += 1
        question = Question(id: lastID, app: app)
        onQuestion()
        return await withCheckedContinuation { asking = $0 }
    }

    // MARK: The phone

    /// Commands an agent may use; the tool has more (it can lock the iPhone, write files and lift the limits).
    static let commands: Set<String> = ["tap", "double", "hold", "drag", "move", "scroll", "flick", "pinch", "type", "paste", "key", "home", "switcher", "back",
                                        "notifications", "controls", "volume-up", "volume-down", "open", "see", "where", "tree", "until", "still", "wait"]

    static func problem(_ commands: [String]) -> String? {
        if commands.isEmpty { return "commands must not be empty." }
        if commands.count > 40 { return "At most 40 commands in one call." }
        for c in commands {
            let words = c.split(whereSeparator: \.isWhitespace)
            guard !c.contains(where: \.isNewline), let name = words.first, Self.commands.contains(String(name)) else { return "Not a command: \(c)" }
            if name == "open", words.count != 2 { return "open needs one bundle ID." }
        }
        return nil
    }

    private var closed: Answer? {
        switch phase {
        case .on: nil
        case .paused: Answer(text: "The user is using the iPhone, so your access is paused. Wait until they press Continue in XIDE.", isError: true)
        default: Answer(text: "The user stopped agent mode. Do not try again.", isError: true)
        }
    }

    private static let interrupted = "The user stopped or paused this. Some of the commands may already have run."

    /// The commands in one run of the phone tool, which checks the app in
    /// front before each of them, then a picture. `title` is for the list.
    public func usePhone(_ commands: [String], title: String) async -> Answer {
        // One at a time: the iPhone has one screen.
        while isBusy { await withCheckedContinuation { waiting.append($0) } }
        isBusy = true
        defer {
            isBusy = false
            let w = waiting
            waiting = []
            for c in w { c.resume() }
        }
        if let closed { return closed }
        let id = begin(title)
        if !commands.isEmpty, let p = Self.problem(commands) { return finish(id, .refused, Answer(text: p, isError: true)) }
        var allowed = allowedApps
        if let own = phoneRun?.lastInstalledBundleID { allowed.insert(own) }
        guard wholePhone || !allowed.isEmpty else {
            return finish(id, .refused, Answer(text: "You may only use the app being built, and it is not installed yet. Call phone_run first.", isError: true))
        }
        guard let folder else { return finish(id, .stopped, Answer(text: Self.interrupted, isError: true)) }
        let picture = folder.appendingPathComponent("action-\(id).jpg")
        let limit = ([wholePhone ? "careful" : "only"] + allowed.sorted()).joined(separator: " ")
        let now = generation
        let lines = [limit] + commands + (commands.isEmpty ? [] : ["still 1.5"]) + ["shot \(picture.path)"]
        let run = runPhone
        let task = Task { await run(lines) }
        work = task
        let out = await task.value
        work = nil
        guard now == generation else {
            try? FileManager.default.removeItem(at: picture)
            return finish(id, .stopped, Answer(text: Self.interrupted, isError: true))
        }
        if out.succeeded {
            guard let data = try? Data(contentsOf: picture) else { return finish(id, .failed, Answer(text: "The iPhone gave no picture.", isError: true)) }
            return finish(id, .done, Answer(text: out.text, picture: data), picture: picture)
        }
        guard let app = Self.refusedApp(out.text) else {
            return finish(id, out.text.contains("guard: ") ? .refused : .failed, Answer(text: out.text, isError: true))
        }
        guard wholePhone else {
            return finish(id, .refused, Answer(text: out.text + "\nYou may only use the app being built: \(allowed.sorted().joined(separator: ", ")).", isError: true))
        }
        let yes = await ask(app)
        guard now == generation else { return finish(id, .stopped, Answer(text: Self.interrupted, isError: true)) }
        guard yes else { return finish(id, .refused, Answer(text: "The user does not allow \(app).", isError: true)) }
        allowedApps.insert(app)
        return finish(id, .refused, Answer(text: out.text + "\nThe user has now allowed \(app). The commands before this one already ran: look at the screen, then go on from there.", isError: true))
    }

    /// The app in "...: guard: ask BUNDLE_ID", the last line of a refused run.
    static func refusedApp(_ text: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).last, let r = line.range(of: "guard: ask ", options: .backwards) else { return nil }
        let app = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return app.isEmpty ? nil : app
    }

    public func runApp() async -> Answer {
        if let closed { return closed }
        let id = begin("Run on iPhone")
        guard let phoneRun else { return finish(id, .failed, Answer(text: "Run on iPhone is not available in this project.", isError: true)) }
        let now = generation
        let r = await phoneRun.agentRun()
        guard now == generation else { return finish(id, .stopped, Answer(text: Self.interrupted, isError: true)) }
        return finish(id, r.succeeded ? .done : .failed, Answer(text: r.text, isError: !r.succeeded))
    }

    public func logs(since position: Int) -> Answer {
        if let closed { return closed }
        guard let phoneRun else { return Answer(text: "Run on iPhone is not available in this project.", isError: true) }
        let r = phoneRun.consoleLines(since: position)
        return Answer(text: (r.lines + ["(next position: \(r.next))"]).joined(separator: "\n"))
    }

    // MARK: The list

    private func begin(_ text: String) -> Int {
        lastID += 1
        actions.append(Action(id: lastID, text: text))
        if actions.count > 50 {
            if let old = actions.removeFirst().picture { try? FileManager.default.removeItem(at: old) }
        }
        return lastID
    }

    private func finish(_ id: Int, _ outcome: Outcome, _ a: Answer, picture: URL? = nil) -> Answer {
        if let i = actions.firstIndex(where: { $0.id == id }) {
            actions[i].outcome = outcome
            actions[i].picture = picture
        }
        return a
    }

    /// `xide-phone do`, which waits for its turn at the iPhone: the first one on the cable, as everywhere in XIDE.
    static let phoneTool: @Sendable ([String]) async -> PhoneOutput = { commands in
        guard let path = PhoneRun.phoneTool(ProcessInfo.processInfo.environment) else {
            return PhoneOutput(succeeded: false, text: "XIDE's phone helper, xide-phone, is missing.")
        }
        guard let udid = PackageBuildEngine.run([path, "devices"])?.split(separator: "\n").first?.split(separator: "\t").last else {
            return PhoneOutput(succeeded: false, text: "No iPhone is connected with the cable.")
        }
        let tool = URL(fileURLWithPath: path)
        var said: [String] = []
        do {
            for try await line in StreamingSubprocess.lines(tool, ["do", String(udid)] + commands) { said.append(line) }
            return PhoneOutput(succeeded: !Task.isCancelled, text: said.joined(separator: "\n"))
        } catch let e as StreamingSubprocess.ExitError {
            said.append(e.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            said.append("The phone tool did not start: \(error.localizedDescription)")
        }
        return PhoneOutput(succeeded: false, text: said.joined(separator: "\n"))
    }
}

/// Small scripts that start an agent with XIDE's tools, so neither the
/// agent's settings nor the shell's history get the token.
public enum AgentCommands {
    public enum Agent: String, CaseIterable, Sendable { case claude = "Claude Code", codex = "Codex", opencode = "opencode", other = "Other" }

    static func write(address: String, token: String, in runtime: URL) throws -> URL {
        let folder = runtime.appendingPathComponent("xide-\(UUID().uuidString.prefix(8).lowercased())")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        func put(_ name: String, _ text: String) throws {
            guard fm.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        // The address and the token are ours: digits, letters, ":", "/" and "." only.
        let env = "export XIDE_MCP_URL='\(address)' XIDE_MCP_TOKEN='\(token)'\n"
        #if os(Windows)
        try put("env.ps1", "$env:XIDE_MCP_URL='\(address)'; $env:XIDE_MCP_TOKEN='\(token)'\n")
        #else
        try put("env", env)
        #endif
        try put("claude.json", #"{"mcpServers":{"xide":{"type":"http","url":"\#(address)","headers":{"Authorization":"Bearer \#(token)"}}}}"#)
        try put("claude", "exec claude --mcp-config '\(folder.path)/claude.json' \"$@\"\n")
        try put("codex", env + #"exec codex -c 'mcp_servers.xide.url="\#(address)"' -c 'mcp_servers.xide.bearer_token_env_var="XIDE_MCP_TOKEN"' "$@""# + "\n")
        // Its background service would not see this environment.
        try put("opencode", env + #"export OPENCODE_CONFIG_CONTENT='{"mcp":{"servers":{"xide":{"type":"remote","url":"\#(address)","headers":{"Authorization":"Bearer {env:XIDE_MCP_TOKEN}"}}}}}'"#
            + "\nexec opencode \"$@\" --standalone\n")
        return folder
    }

    static func line(_ agent: Agent, in folder: URL) -> String {
        #if os(Windows)
        // For PowerShell. Git for Windows' sh runs the scripts; PowerShell's own may be forbidden, so its text is run.
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        if agent == .other { return "Get-Content -Raw \(quoted(folder.path + "/env.ps1")) | Invoke-Expression" }
        return "& \(quoted(SearchPath.find("sh") ?? "sh")) \(quoted(folder.path + "/" + "\(agent)"))"
        #else
        switch agent {
        case .claude: "sh \(folder.path)/claude"
        case .codex: "sh \(folder.path)/codex"
        case .opencode: "sh \(folder.path)/opencode"
        case .other: ". \(folder.path)/env"
        }
        #endif
    }
}
