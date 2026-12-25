// XIDE: Run on the user's iPhone. The build is XtoolEngine's; xtool signs and
// installs the app, and xide-phone (phone/ in this repository) opens it and
// carries what it prints. (xtool's own launch uses a service that iOS 17
// removed, and the iPhone's system log hides the text of NSLog.)

import Foundation
import YcodeBuild
import YcodeIDECore
import YcodeSubprocess

extension XtoolBuild {
    /// Destination identifiers: "xide-iphone:<udid>".
    static let phonePrefix = "xide-iphone:"
    /// The same iPhone, with the app opened inside XLauncher, where it takes
    /// none of a free account's 3 places (specs/tools/xlauncher-device.md).
    static let launcherPrefix = "xide-launcher:"

    /// The device ID of an iPhone destination.
    public static func udid(of d: Destination) -> String? {
        [phonePrefix, launcherPrefix].lazy.compactMap { p in d.identifier.flatMap { $0.hasPrefix(p) ? String($0.dropFirst(p.count)) : nil } }.first
    }

    static func isInLauncher(_ d: Destination) -> Bool { d.identifier?.hasPrefix(launcherPrefix) ?? false }

    /// The iPhones, each followed by its XLauncher when `check` (`xide-phone check`) found one there.
    static func withLaunchers(_ phones: [Destination], check: String) -> [Destination] {
        let ready = check.split(separator: "\n").compactMap { line -> String? in
            let part = line.split(separator: "\t")
            return part.count == 3 && part[1] == "ready" && part[2] != "-" ? String(part[0]) : nil
        }
        return phones.flatMap { d -> [Destination] in
            guard let id = udid(of: d), ready.contains(id) else { return [d] }
            return [d, Destination(name: "\(d.name) (in XLauncher)", specifier: d.specifier, platform: d.platform, kind: .device, identifier: launcherPrefix + id)]
        }
    }

    /// The place chosen when the user chose none: XLauncher for a tweak, which runs nowhere else, and without an Apple
    /// sign-in, which installing on the iPhone itself needs.
    static func firstPlace(_ places: [Destination], isTweak: Bool, isSignedIn: Bool) -> Destination? {
        (isTweak || !isSignedIn ? places.first(where: isInLauncher) : nil) ?? places.first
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

    /// The newest app xtool built in a project's folder.
    static func builtApp(in folder: String) -> URL? {
        let dir = URL(fileURLWithPath: folder).appendingPathComponent("xtool")
        let apps = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return apps.filter { $0.pathExtension == "app" }.max { date($0) < date($1) }
    }
}

/// Installs and opens a built app, then follows what it prints until it ends or `stop`.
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

    /// Installs `app` on the iPhone and opens it. `say` gets what to show,
    /// `line` what the app prints, `ended` whether it ended by itself (not by `stop`).
    /// With `tweaked`, `app` is a tweak's .deb, and the app with this bundle ID inside XLauncher gets it.
    func start(_ app: URL, udid: String, inLauncher: Bool = false, tweaked: String? = nil, say: @escaping (String) -> Void, line: @escaping (String) -> Void, ended: @escaping () -> Void) async throws {
        isStopped = false
        generation += 1
        let mine = generation
        guard let id = tweaked ?? NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String else {
            throw Failure.message("There is no readable Info.plist in \(app.path).")
        }
        guard let phone = Self.phoneTool(environment) else { throw Failure.message("XIDE's phone helper, xide-phone, is missing. Build it with: cargo build --release --manifest-path phone/Cargo.toml") }
        if inLauncher {
            say("XLauncher starts again: other apps open in it close. Stop closes XLauncher too.")
            try await follow([phone] + (tweaked.map { ["tweak-run", udid, app.path, $0] } ?? ["launcher-run", udid, app.path]), mine, failure: "The app did not open in XLauncher.", say: say, line: line, ended: ended)
            return
        }
        guard let xtool = XtoolBuild.tool(environment) else { throw Failure.message(XtoolBuild.missing("xtool")) }
        // An installation can wait for ever while the app is in front. (No
        // failure of its own: an app that was never installed cannot be open.)
        try? await step([phone, "stop", udid, id], failure: "", say: { _ in })
        // Its input is /dev/null, so xtool can never get a yes to a question,
        // such as whether it may delete certificates.
        try await step([xtool, "install", "--udid", udid, app.path], failure: "The app was not installed on the iPhone.", say: say)
        guard !isStopped else { throw Failure.stopped }
        try await follow([phone, "run", udid, id], mine, failure: "The app is on the iPhone, but did not open.", say: say, line: line, ended: ended)
    }

    /// What `launcher-run` and `tweak-run` print before the app opens.
    private static let launcherStages = ["[Copying]": "Copying the app to XLauncher", "[Installing]": "XLauncher installs the app",
                                         "[Copying tweak]": "Copying the tweak to XLauncher", "[Adding tweak]": "XLauncher adds the tweak to the app"]

    /// Starts xide-phone and returns when it says "opened <app>"; what comes after is the app's output.
    private func follow(_ command: [String], _ mine: Int, failure: String, say: (String) -> Void, line: @escaping (String) -> Void, ended: @escaping () -> Void) async throws {
        let out: (lines: AsyncStream<String>, status: () -> Int32)
        do { out = try spawn(command) } catch { throw Failure.message(failure + " " + error.localizedDescription) }
        var first = ""
        for await l in out.lines {
            if let stage = Self.launcherStages[l] { say(stage); continue }
            first = l
            break
        }
        guard first.hasPrefix("opened ") else {
            var said = [first]
            for await l in out.lines { said.append(l) }
            throw isStopped ? Failure.stopped : Failure.message(([failure] + said).joined(separator: "\n"))
        }
        // (An app in XLauncher goes by its name, which the guard compares without spaces.)
        lastInstalledBundleID = first.dropFirst("opened ".count).filter { !$0.isWhitespace }
        Task {
            for await l in out.lines where generation == mine {
                note(l)
                line(l)
            }
            if generation == mine, !isStopped { ended() }
        }
    }

    /// xide-phone: in PATH, beside the app, or where Cargo builds it in this repository.
    nonisolated static func phoneTool(_ environment: [String: String], beside app: URL = Bundle.main.bundleURL) -> String? {
        if let found = ShellToolchain.locate("xide-phone", environment: environment) { return found }
        var folder = app.resolvingSymlinksInPath()
        var places = [folder.path]
        while !folder.isRootFolder {
            folder.deleteLastPathComponent()
            places.append(folder.path + "/phone/target/release")
        }
        return places.lazy.compactMap { SearchPath.program("xide-phone", in: $0) }.first
    }

    /// One command to its end, for the setup.
    func once(_ args: [String], failure: String, say: @escaping (String) -> Void) async throws {
        isStopped = false
        try await step(args, failure: failure, say: say)
    }

    /// One command to its end. xtool rewrites its progress in place: each
    /// stage is said once ("Signing"), errors as they are.
    private func step(_ args: [String], failure: String, say: @escaping (String) -> Void) async throws {
        guard !isStopped else { throw Failure.stopped }
        let run: (lines: AsyncStream<String>, status: () -> Int32)
        do { run = try spawn(args) } catch { throw Failure.message(failure + " " + error.localizedDescription) }
        var stage = "", errors: [String] = [], ending = "", last = Date()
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
            } else if l.localizedCaseInsensitiveContains("error") || !errors.isEmpty {
                errors.append(l)
            } else if l.contains(where: \.isLetter) { ending = l }
        }
        if errors.isEmpty, !ending.isEmpty { errors = [ending] } // a tool that does not call it an error
        let status = run.status()
        guard !isStopped else { throw Failure.stopped }
        // (xtool's errors carry whole web requests: the start says what is wrong.)
        // xtool before 1.26 asks a server that is gone for Apple's sign-in headers.
        if status != 0, errors.contains(where: { $0.contains("X-Apple-I-MD") }) {
            throw Failure.message("This xtool is too old to sign apps. Get xtool 1.26 or later from xtool.sh.")
        }
        guard status == 0 else { throw Failure.message(([failure] + errors.map { String($0.prefix(400)) }).joined(separator: "\n")) }
    }

    private func spawn(_ args: [String]) throws -> (lines: AsyncStream<String>, status: () -> Int32) {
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
              let xtool = XtoolBuild.tool(phoneRun.environment) else { return }
        let list = await Task.detached { PackageBuildEngine.run([xtool, "devices", "--no-wait"]) }.value
        var phones = XtoolBuild.phones(fromDevices: list ?? "")
        if !phones.isEmpty, let tool = PhoneRun.phoneTool(phoneRun.environment) {
            let found = await Task.detached { PackageBuildEngine.run([tool, "check", PhoneSetup.launcherID]) }.value
            phones = XtoolBuild.withLaunchers(phones, check: found ?? "")
        }
        let all = phones + [XtoolBuild.anyDevice]
        guard let i = session.model.destinationGroups.firstIndex(where: { $0.destinations.contains(XtoolBuild.anyDevice) }) else { return }
        guard session.model.destinationGroups[i].destinations != all else { return }
        session.model.destinationGroups[i].destinations = all
        destinations = session.model.destinationGroups.flatMap(\.destinations)
        if let d = destination, d == XtoolBuild.anyDevice || (XtoolBuild.udid(of: d) != nil && !phones.contains(d)),
           let first = await firstPlace(all), destination == d { destination = first }
    }

    /// The iPhone to run on when the user has not chosen one.
    private func firstPlace(_ places: [Destination]) async -> Destination? {
        guard places.contains(where: XtoolBuild.isInLauncher) else { return places.first }
        let isTweak = TweakBuild.isProject(XtoolBuild.folder(of: BuildRequest.Container(path: session.model.url.path))), environment = phoneRun.environment
        return XtoolBuild.firstPlace(places, isTweak: isTweak, isSignedIn: await Task.detached { PhoneSetup.isSignedIn(environment) }.value)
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
            let phones = destinations.filter { XtoolBuild.udid(of: $0) != nil }
            if destination.flatMap(XtoolBuild.udid) == nil, let phone = await firstPlace(phones) { destination = phone }
        }
        guard let d = destination, let udid = XtoolBuild.udid(of: d) else {
            return fail("No iPhone is connected. Plug it in, unlock it, tap Trust, then run again.")
        }
        let folder = XtoolBuild.folder(of: BuildRequest.Container(path: session.model.url.path))
        let isTweak = TweakBuild.isProject(folder)
        if isTweak, !XtoolBuild.isInLauncher(d) {
            return fail("A tweak runs in an app inside XLauncher. At the top of the window, choose your iPhone “(in XLauncher)”, then run again.")
        }
        guard await build(.build).status == .succeeded else { return (false, "The build failed.") }
        let tweaked = isTweak ? TweakBuild.app(in: folder) : nil
        if isTweak, tweaked == nil { return fail("The .plist file names no app to change.") }
        guard let app = isTweak ? TweakBuild.builtPackage(in: folder) : XtoolBuild.builtApp(in: folder) else { return fail("xtool built no app in \(folder)/xtool.") }
        let name = app.deletingPathExtension().lastPathComponent
        debugPane = .console
        session.noteToolActivity(.running(WorkspaceSession.RunActivityText.launching(name)))
        do {
            try await run.start(app, udid: udid, inLauncher: XtoolBuild.isInLauncher(d), tweaked: tweaked) { [session] in
                session.appendConsole(L10n.text($0) + "\n", kind: .debugger)
            } line: { [session] in
                session.appendConsole($0 + "\n", kind: .target)
            } ended: { [weak self] in
                self?.remoteRunPhase(.ended, product: name, device: d.name)
            }
        } catch PhoneRun.Failure.message(let why) {
            return fail(why)
        } catch {
            remoteRunPhase(.ended, product: name, device: d.name)
            return (false, "The run was stopped.")
        }
        session.noteToolActivity(.running(WorkspaceSession.RunActivityText.running(name, on: d.name)))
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
