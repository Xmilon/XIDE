// XIDE: Run on the user's iPhone. The build is XtoolEngine's; xtool signs and
// installs the app, XLauncher's phone tool opens it (xtool's own launch uses a
// service that iOS 17 removed), and idevicesyslog gives its log.

import Foundation
import YcodeBuild
import YcodeIDECore
import YcodeSubprocess

extension XtoolBuild {
    /// Destination identifiers: "xide-iphone:<udid>".
    static let phonePrefix = "xide-iphone:"

    /// The device ID of an iPhone destination.
    public static func udid(of d: Destination) -> String? {
        d.identifier.flatMap { $0.hasPrefix(phonePrefix) ? String($0.dropFirst(phonePrefix.count)) : nil }
    }

    /// The destinations of `xtool devices`: "<name> [usb]: <udid>" per line;
    /// an iPhone on the cable and on Wi-Fi is listed once.
    public static func phones(fromDevices list: String) -> [Destination] {
        var seen: Set<String> = []
        return list.split(separator: "\n").compactMap { line in
            guard let m = String(line).wholeMatch(of: /(.+) \[\w+\]: ([0-9A-Fa-f-]{20,})/), seen.insert(String(m.2)).inserted else { return nil }
            return Destination(name: String(m.1), specifier: anyDevice.specifier, platform: "iOS", kind: .device, identifier: phonePrefix + m.2)
        }
    }

    /// The bundle ID an app gets on the iPhone. xtool puts one prefix per
    /// Apple Account before it, and XLauncher, installed the same way, shows it.
    static func installedID(_ bundleID: String, xlauncher: String?) -> String {
        guard let prefix = xlauncher?.split(separator: ".").first, prefix.hasPrefix("XTL-") else { return bundleID }
        return prefix + "." + bundleID
    }

    /// The newest app xtool built in a project's folder.
    static func builtApp(in folder: String) -> URL? {
        let dir = URL(fileURLWithPath: folder).appendingPathComponent("xtool")
        let apps = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return apps.filter { $0.pathExtension == "app" }.max { date($0) < date($1) }
    }
}

/// Installs and opens a built app, then follows its log until `stop`.
@MainActor
public final class PhoneRun {
    public enum Failure: Error, Equatable { case stopped, message(String) }

    /// The app Run installed last, as the iPhone names it.
    public private(set) var lastInstalledBundleID: String?
    private var log: [String] = [], dropped = 0
    private var process: Process?
    private(set) var isStopped = false
    /// Counts the runs: what an earlier one still says no longer matters.
    private(set) var generation = 0
    let environment: [String: String]
    /// How long a step may say nothing before the user is asked to look at the iPhone.
    var patience = 20.0

    init(environment: [String: String] = ProcessInfo.processInfo.environment) { self.environment = environment }

    /// The app's log lines from a position on, and the position after them
    /// (the last 5000 are kept).
    public func consoleLines(since position: Int) -> (lines: [String], next: Int) {
        (Array(log.dropFirst(max(0, position - dropped))), dropped + log.count)
    }

    func note(_ line: String) {
        log.append(line)
        if log.count > 5500 { dropped += log.count - 5000; log.removeFirst(log.count - 5000) }
    }

    func stop() {
        isStopped = true
        if let p = process, p.isRunning { ChildSignals.send(SIGTERM, to: p.processIdentifier) }
        process = nil
    }

    /// Installs `app` on the iPhone and opens it. `say` gets what to show.
    func start(_ app: URL, udid: String, say: @escaping (String) -> Void) async throws {
        isStopped = false
        generation += 1
        guard let plist = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")), let id = plist["CFBundleIdentifier"] as? String else {
            throw Failure.message("There is no readable Info.plist in \(app.path).")
        }
        guard let xtool = ShellToolchain.locate("xtool", environment: environment) else { throw Failure.message(XtoolBuild.missing("xtool")) }
        let tools = PhoneSetup.xlauncherFolder(environment: environment) + "/tools"
        guard FileManager.default.isExecutableFile(atPath: tools + "/phone") else {
            throw Failure.message("XLauncher is not set up on this PC. Live iPhone in the editor options menu shows the steps.")
        }
        // Its input is /dev/null, so xtool can never get a yes to a question,
        // such as whether it may delete certificates.
        try await step([xtool, "install", "--udid", udid, app.path], failure: "The app was not installed on the iPhone.", say: say)
        let installed = XtoolBuild.installedID(id, xlauncher: Self.value("app", in: tools + "/local.env"))
        lastInstalledBundleID = installed
        try await step([tools + "/phone", "open", installed], failure: "The app is on the iPhone, but did not open.", say: say)
    }

    /// The app's own log until `stop`, or until the iPhone goes away.
    func followLog(of app: URL, udid: String, line: @escaping (String) -> Void) async {
        guard let tool = ShellToolchain.locate("idevicesyslog", environment: environment),
              let name = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))?["CFBundleExecutable"] as? String else {
            while !isStopped { try? await Task.sleep(nanoseconds: 500_000_000) }
            return
        }
        guard let out = try? spawn([tool, "-u", udid, "-p", name]) else { return }
        for await l in out.lines where !isStopped {
            guard let l = Self.ownLine(l, of: name) else { continue }
            note(l)
            line(l)
        }
    }

    /// A log line the app wrote itself, without the iPhone's name: not what
    /// iOS's frameworks say in its process.
    static func ownLine(_ l: String, of name: String) -> String? {
        guard let start = l.range(of: " " + name + "[") ?? l.range(of: " " + name + "(") else { return nil }
        let rest = l[start.upperBound...]
        if l[l.index(before: start.upperBound)] == "(", let end = rest.firstIndex(of: ")") {
            guard ["Foundation", "CoreFoundation"].contains(rest[..<end]) || rest[..<end].hasPrefix(name) else { return nil }
        }
        guard let text = rest.range(of: ">: ") else { return nil }
        return String(rest[text.upperBound...])
    }

    static func value(_ key: String, in file: String) -> String? {
        (try? String(contentsOfFile: file, encoding: .utf8))?.split(separator: "\n").lazy.map { $0.split(separator: "=", maxSplits: 1) }
            .first { $0.count == 2 && $0[0].trimmingCharacters(in: .whitespaces) == key }?[1].trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
    }

    /// One command to its end. xtool rewrites its progress in place: each
    /// stage is said once ("Signing"), errors as they are.
    private func step(_ args: [String], failure: String, say: @escaping (String) -> Void) async throws {
        guard !isStopped else { throw Failure.stopped }
        let run: (lines: AsyncStream<String>, status: () async -> Int32)
        do { run = try spawn(args) } catch { throw Failure.message(failure + " " + error.localizedDescription) }
        var stage = "", errors: [String] = [], last = Date()
        let patience = patience
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, Date().timeIntervalSince(last) > patience else { continue }
                say("The iPhone has not answered for a while. Unlock it, and answer any question on its screen.")
                return
            }
        }
        defer { watch.cancel() }
        for await l in run.lines {
            last = Date()
            if let m = l.firstMatch(of: /^\[([A-Z][A-Za-z ]+)\]/) {
                if stage != m.1 { stage = String(m.1); say(stage) }
            } else if l.localizedCaseInsensitiveContains("error") || !errors.isEmpty || !args[0].hasSuffix("xtool") {
                errors.append(l)
            }
        }
        let status = await run.status()
        guard !isStopped else { throw Failure.stopped }
        // (xtool's errors carry whole web requests: the start says what is wrong.)
        // xtool before 1.26 asks a server that is gone for Apple's sign-in headers.
        if status != 0, errors.contains(where: { $0.contains("X-Apple-I-MD") }) {
            throw Failure.message("This xtool is too old to sign apps. Get xtool 1.26 or later from xtool.sh.")
        }
        guard status == 0 else { throw Failure.message(([failure] + errors.map { String($0.prefix(400)) }).joined(separator: "\n")) }
    }

    private func spawn(_ args: [String]) throws -> (lines: AsyncStream<String>, status: () async -> Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: args[0])
        p.arguments = Array(args.dropFirst())
        p.environment = environment
        p.standardInput = FileHandle.nullDevice
        let pipe = try SpawnPipe(childReads: false)
        p.standardOutput = pipe.childEnd
        p.standardError = pipe.childEnd
        let exited = ProcessExit(of: p)
        try p.runWithSignalsUnblocked(closingChildEndsOf: pipe)
        process = p
        let (stream, out) = AsyncStream<String>.makeStream()
        let reader = pipe.fileHandleForReading
        Thread {
            var rest = Data()
            while case let d = reader.availableData, !d.isEmpty {
                rest += d
                // Progress lines end with a carriage return.
                while let i = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    if i > rest.startIndex { out.yield(String(decoding: rest[rest.startIndex..<i], as: UTF8.self)) }
                    rest = Data(rest[rest.index(after: i)...])
                }
            }
            if !rest.isEmpty { out.yield(String(decoding: rest, as: UTF8.self)) }
            exited.wait()
            out.finish()
        }.start()
        return (stream, { p.terminationStatus })
    }
}

extension WorkspaceShellModel {
    /// Lists the connected iPhones as destinations of an iOS project, and
    /// chooses one in place of "Any iOS Device".
    public func findPhones() async {
        guard XtoolBuild.isProject(BuildRequest.Container(path: session.model.url.path)),
              let xtool = ShellToolchain.locate("xtool", environment: phoneRun.environment) else { return }
        let list = await Task.detached { PackageBuildEngine.run([xtool, "devices", "--no-wait"]) }.value
        let phones = XtoolBuild.phones(fromDevices: list ?? "")
        guard let i = session.model.destinationGroups.firstIndex(where: { $0.destinations.contains(XtoolBuild.anyDevice) }) else { return }
        let all = phones + [XtoolBuild.anyDevice]
        guard session.model.destinationGroups[i].destinations != all else { return }
        session.model.destinationGroups[i].destinations = all
        destinations = session.model.destinationGroups.flatMap(\.destinations)
        if let d = destination, d == XtoolBuild.anyDevice || (XtoolBuild.udid(of: d) != nil && !phones.contains(d)) { destination = all[0] }
    }

    /// Product \u{25B8} Run with an iPhone (or "Any iOS Device") chosen.
    @discardableResult
    func runOnPhone() async -> (succeeded: Bool, text: String) {
        let run = phoneRun
        func fail(_ why: String) -> (Bool, String) {
            isDebugAreaShown = true
            debugPane = .console
            // (The first line is XIDE's own; a tool's error follows it.)
            session.appendConsole(why.split(separator: "\n").map { L10n.text(String($0)) }.joined(separator: "\n") + "\n", kind: .debugger)
            session.noteToolActivity(.finished("Run Failed"))
            return (false, why)
        }
        if destination.flatMap(XtoolBuild.udid) == nil {
            await findPhones()
            if let phone = destinations.first(where: { XtoolBuild.udid(of: $0) != nil }) { destination = phone }
        }
        guard let d = destination, let udid = XtoolBuild.udid(of: d) else {
            return fail("No iPhone is connected. Plug it in, unlock it, tap Trust, then run again.")
        }
        guard await build(.build).status == .succeeded else { return (false, "The build failed.") }
        let folder = XtoolBuild.folder(of: BuildRequest.Container(path: session.model.url.path))
        guard let app = XtoolBuild.builtApp(in: folder) else { return fail("xtool built no app in \(folder)/xtool.") }
        let name = app.deletingPathExtension().lastPathComponent
        debugPane = .console
        session.noteToolActivity(.running(WorkspaceSession.RunActivityText.launching(name)))
        do {
            try await run.start(app, udid: udid) { [session] in session.appendConsole(L10n.text($0) + "\n", kind: .debugger) }
        } catch PhoneRun.Failure.message(let why) {
            return fail(why)
        } catch {
            remoteRunPhase(.ended, product: name, device: d.name)
            return (false, "The run was stopped.")
        }
        session.noteToolActivity(.running(WorkspaceSession.RunActivityText.running(name, on: d.name)))
        let generation = run.generation
        Task { [session] in
            await run.followLog(of: app, udid: udid) { session.appendConsole($0 + "\n", kind: .target) }
            guard run.generation == generation, !run.isStopped else { return }
            remoteRunPhase(.ended, product: name, device: d.name)
        }
        return (true, "\(name) runs on \(d.name).")
    }
}

extension WorkspaceShellModel: AgentPhoneRun {
    public var lastInstalledBundleID: String? { phoneRun.lastInstalledBundleID }
    public func consoleLines(since position: Int) -> (lines: [String], next: Int) { phoneRun.consoleLines(since: position) }

    /// The agent's Run ends the app it started before; a build of the user's goes on.
    public func agentRun() async -> (succeeded: Bool, text: String) {
        if case .building = session.activity { return (false, "A build is already in progress. Try again when it ends.") }
        if isBusy { stop() }
        return await runOnPhone()
    }
}
