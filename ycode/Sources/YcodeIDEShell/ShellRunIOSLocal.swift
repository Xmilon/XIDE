// Run on a Ycode simulator on this computer (docs/E2E-LINUX.md, specs/ide/
// run.md "Run on a Ycode simulator on this computer"): on arm64 Linux with
// /dev/kvm the Linux IDE is its own simulator host. The destination menu
// lists the devices of this machine's simulator setup (`ycrun remote setup
// --local`, the same devices `ycrun --local simctl list` shows), one row per
// device type and runtime; Run builds the scheme with the user's SDK
// (ShellIOSSimulatorEngine, so the build log and the Issue navigator work as
// for any build), signs the app ad hoc (ShellIOSSigning), copies it into the
// data folder and runs the launcher with `--install-app` and `--launch` as
// the macOS IDE does over ssh, without ssh. The launcher's lines are Ycode
// status in the console; the app's standard output and error are Target
// Output. The device shows in ycode-sim-viewer; Stop saves the device (warm
// boot) and closes the window. A second Run rebuilds incrementally and
// restores the saved device.
//
// A remote simulator host (ShellRemoteRun, over Ycode's link) is unchanged.

import Foundation
import YcodeBuild
import YcodeIDECore
import YcodeSimControl
import YcodeSimLink
import YcodeSubprocess
#if canImport(Glibc)
import Glibc
#endif

/// This machine's Ycode simulator devices as run destinations.
public enum ShellLocalSimulator {
    /// Destination identifiers: "ycode-local:<device directory>".
    public static let prefix = "ycode-local:"
    public static let groupTitle = "Ycode Simulator (This Computer)"

    /// This machine's simulator setup when devices run here (arm64 Linux
    /// with a usable /dev/kvm) and its launcher is in place; nil otherwise.
    /// `YCODE_IDE_LOCAL_SIMULATORS=0` leaves them out.
    public static func context(environment: [String: String] = ProcessInfo.processInfo.environment,
                               machine: SimMachine = .current()) -> SimHostContext? {
        guard environment["YCODE_IDE_LOCAL_SIMULATORS"] != "0", SimPlacementPolicy.localSupport(machine).supported else { return nil }
        let env = YcrunEnvironment(machine: machine, environment: environment)
        guard let ctx = try? env.context(.local), !ctx.settings.simdPath.isEmpty,
              FileManager.default.isExecutableFile(atPath: ctx.settings.simdPath) else { return nil }
        return ctx
    }

    /// A device's row: "<device> <runtime version>" under Simulators.
    public static func destination(_ d: SimDevice) -> Destination {
        Destination(name: d.name, specifier: "generic/platform=iOS Simulator", platform: d.type.platform, kind: .simulator,
                    osVersion: d.runtime.version, identifier: prefix + d.directory, deviceType: d.type.id)
    }

    /// The iOS devices, newest runtime first, then in the device types' order.
    public static func destinations(_ devices: [SimDevice]) -> [Destination] {
        let ios = devices.filter { $0.type.platform == "iOS" }
        let order = Dictionary(ios.enumerated().map { ($1.directory, $0) }, uniquingKeysWith: { a, _ in a })
        return ios.sorted { a, b in
            let c = DestinationCatalog.compareVersions(a.runtime.version ?? "0", b.runtime.version ?? "0")
            if c != .orderedSame { return c == .orderedDescending }
            return order[a.directory, default: 0] < order[b.directory, default: 0]
        }.map(destination)
    }

    /// The menu's group for this machine's devices (none when devices
    /// cannot run here, or for a package).
    public static func destinationGroups(for model: WorkspaceModel, context: SimHostContext? = nil) -> [DestinationGroup] {
        #if os(Linux)
        guard model.kind != .package, let ctx = context ?? Self.context() else { return [] }
        let rows = destinations(ctx.devices)
        return rows.isEmpty ? [] : [DestinationGroup(title: groupTitle, destinations: rows)]
        #else
        _ = model
        _ = context
        return []
        #endif
    }

    /// The device directory of a local destination.
    public static func directory(of d: Destination) -> String? {
        guard let id = d.identifier, id.hasPrefix(prefix) else { return nil }
        let dir = String(id.dropFirst(prefix.count))
        return dir.isEmpty ? nil : dir
    }

    public static func isLocal(_ d: Destination?) -> Bool { d.flatMap(directory(of:)) != nil }

    /// The destination an iOS app opens with: an iPhone of this machine on
    /// the newest runtime (27.2, else 27.1, …); nil for other products.
    public static func defaultDestination(_ groups: [DestinationGroup], model: WorkspaceModel) -> Destination? {
        guard let proj = model.projects.keys.sorted().first.flatMap({ model.projects[$0] }) else { return nil }
        return defaultDestination(groups, productPlatform: DestinationMenuModel.productPlatform(of: proj).platform)
    }

    public static func defaultDestination(_ groups: [DestinationGroup], productPlatform: String?) -> Destination? {
        guard productPlatform == "iOS" else { return nil }
        let local = groups.flatMap(\.destinations).filter(isLocal)
        // `destinations` sorted newest runtime first; the default type is an iPhone.
        return local.first { ($0.deviceType ?? "").hasPrefix("iphone") } ?? local.first
    }
}

/// The steps of a local run, for tests and the docs.
public struct ShellIOSRunPlan: Equatable, Sendable {
    public var app: String
    public var bundleID: String
    /// The copy the launcher installs: `<data>/apps/<App>.app`.
    public var installedApp: String
    public var mkdir: String
    public var copy: [String]
    /// `/bin/sh -c <launch>`: prints the shell's pid, then becomes the launcher.
    public var launch: String
    /// The app's standard output and error on this machine.
    public var stdoutFile: String
    public var stderrFile: String
    public var displaySocket: String
    public var debugSocket: String?

    /// App environment for a console run: unbuffered standard output, so
    /// `print` lines reach the console as they are written.
    public static let appEnvironment = ["NSUnbufferedIO=YES"]

    /// A run lasts until Stop: the launcher's run limit (`YCODE_SIM_TIMEOUT_MS`,
    /// 25 minutes by default, made for scripted boots) is set to a week.
    public static let runLimitMilliseconds = 7 * 24 * 3_600_000

    public static func make(app: URL, bundleID: String, remote: RemoteSimulator, shell: SimShell, debug: Bool) -> ShellIOSRunPlan {
        let installed = remote.remoteAppPath(app)
        let dev = remote.remoteDevicePath
        let env = appEnvironment.map { " '--app-env' " + RemoteSimulator.quote($0) }.joined()
        return ShellIOSRunPlan(app: app.path, bundleID: bundleID, installedApp: installed, mkdir: remote.mkdirCommand(app),
                               copy: shell.uploadArguments(localFolder: app.path, remotePath: installed),
                               launch: remote.runCommand(app: app, bundleID: bundleID, debug: debug)
                                   .replacingOccurrences(of: "; exec env ", with: "; exec env YCODE_SIM_TIMEOUT_MS=\(runLimitMilliseconds) ") + env,
                               stdoutFile: dev + "/data/tmp/ycode-app.out", stderrFile: dev + "/data/tmp/ycode-app.err",
                               displaySocket: remote.displaySocketPath, debugSocket: debug ? remote.debugSocketPath : nil)
    }
}

/// How long each step of the last local run took (the docs' timing table).
public struct ShellIOSRunTimings: Equatable, Sendable {
    public var build: Double?
    public var sign: Double?
    public var install: Double?
    /// Launcher start to the app's launched line.
    public var launch: Double?
    /// Launcher start to the device's first frame after the launch (the walk measures it).
    public var firstFrame: Double?
    public var buildWasIncremental = false

    public init() {}

    public var summary: String {
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f s", $0) } ?? "-" }
        return "build \(f(build))\(buildWasIncremental ? " (incremental)" : "") sign \(f(sign)) install \(f(install)) launch \(f(launch)) first frame \(f(firstFrame))"
    }
}

/// One local run's state: the launcher, the app's output, the device window.
@MainActor
public final class ShellLocalSimRun {
    public let device: String
    public let product: String
    public internal(set) var plan: ShellIOSRunPlan?
    public internal(set) var remote: RemoteSimulator?
    public var timings = ShellIOSRunTimings()
    /// The app's pid in the device.
    public internal(set) var launchedPID: Int?
    /// The launcher's pid (the shell that exec'ed it prints it first).
    public internal(set) var launcherPID: Int?
    public internal(set) var isRunning = false
    /// The launcher saved the device after Stop (or said it would not).
    public internal(set) var isSaved = false
    public internal(set) var exitStatus: Int32?
    var process: StreamingProcess?
    var viewer: Process?
    var tail: ShellAppOutputTail?
    var stopRequested = false
    /// The launcher's lines the console shows: its own progress
    /// (`ycode-sim: …`), the app's install and launch, and failures. The
    /// simulator's diagnostics and the device's system log stay in the run's
    /// log (`<data>/runs/<device>/logs`); the console is for the app, as in
    /// the reference.
    /// A system process of the device that stops (`fatal guest condition
    /// in <process>`) shows only when it is the app (`executable`).
    public nonisolated static func showsInConsole(_ line: String, app executable: String? = nil) -> Bool {
        if line.hasPrefix("ycode-sim:") { return true }
        if line.hasPrefix("com.apple.CoreSimulator.") { return false }   // the device's system log
        if line.hasPrefix("  crash annotation") { return false }
        if let r = line.range(of: "fatal guest condition in ") {
            guard let executable else { return false }
            return line[r.upperBound...].hasPrefix(executable + " ")
        }
        for key in ["app launch:", "app install:", "ylaunch: installed", "ylaunch: launched"] where line.contains(key) { return true }
        let l = line.lowercased()
        return ["error:", "failed", "cannot ", "fatal"].contains { l.contains($0) }
    }

    /// When the launcher started.
    public internal(set) var launchStart: Date?
    /// Lines the launcher printed (the walk reads them).
    public internal(set) var launcherLines: [String] = []

    init(device: String, product: String) {
        self.device = device
        self.product = product
    }
}

/// The runs by window, so Stop and a second Run find the first.
@MainActor
enum ShellLocalSimRuns {
    static var byWorkspace: [ObjectIdentifier: ShellLocalSimRun] = [:]
}

/// Follows the app's standard output and error files and hands new text on.
final class ShellAppOutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private let paths: [String]

    init(paths: [String]) { self.paths = paths }

    func start(interval: TimeInterval = 0.25, output: @escaping @Sendable (String) -> Void) {
        let paths = paths
        Thread.detachNewThread { [self] in
            var offsets = [UInt64](repeating: 0, count: paths.count)
            while !isStopped {
                for (i, p) in paths.enumerated() {
                    guard let h = FileHandle(forReadingAtPath: p) else { continue }
                    let size = (try? h.seekToEnd()) ?? 0
                    if size < offsets[i] { offsets[i] = 0 }   // a new run truncated it
                    if size > offsets[i] {
                        try? h.seek(toOffset: offsets[i])
                        if let d = try? h.read(upToCount: Int(size - offsets[i])), !d.isEmpty {
                            offsets[i] += UInt64(d.count)
                            output(String(decoding: d, as: UTF8.self))
                        }
                    }
                    try? h.close()
                }
                Thread.sleep(forTimeInterval: interval)
            }
        }
    }

    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

extension WorkspaceShellModel {
    /// The local run of this window, if any.
    public var localSimRun: ShellLocalSimRun? { ShellLocalSimRuns.byWorkspace[ObjectIdentifier(self)] }

    /// Product ▸ Run on a device of this computer: build (the build log and
    /// issues as for ⌘B), sign, copy, launch, show the device.
    func runOnLocalSimulator(_ d: Destination) async {
        guard let dir = ShellLocalSimulator.directory(of: d) else { return }
        let product = scheme ?? workspaceName
        await stopLocalSimulatorRun(wait: true)
        let run = ShellLocalSimRun(device: d.name, product: product)
        ShellLocalSimRuns.byWorkspace[ObjectIdentifier(self)] = run
        let session = session
        func say(_ s: String) { session.appendConsole(s, kind: .debugger) }
        func fail(_ s: String) {
            say(s.hasSuffix("\n") ? s : s + "\n")
            session.noteToolActivity(.finished(WorkspaceSession.RunActivityText.finished(product, on: d.name)))
        }

        // 1. Build, with the user's SDK (ShellIOSSimulatorEngine).
        let before = ShellRemoteRun.builtApp(derivedData: derivedDataFolder(product), scheme: product)
        let t0 = Date()
        let result = await build(.build)
        run.timings.build = Date().timeIntervalSince(t0)
        run.timings.buildWasIncremental = before != nil
        guard result.status == .succeeded, !run.stopRequested else { return }
        isDebugAreaShown = true
        debugPane = .console
        guard let appURL = ShellRemoteRun.builtApp(derivedData: derivedDataFolder(product), scheme: product), let app = AppBundle(url: appURL) else {
            return fail("\(ProductIdentity.name): the build made no .app in \(derivedDataFolder(product))/Products/Debug-iphonesimulator.")
        }
        session.noteToolActivity(.running(WorkspaceSession.RunActivityText.launching(app.executable)))

        // 2. Sign (ad hoc; the build's own signature is kept, else ProductSigner).
        let t1 = Date()
        do {
            let settings = ShellIOSSigning.settings(app: appURL, project: session.model.url.path, bundleID: app.bundleID)
            let r = try await Task.detached { try ShellIOSSigning.signer.sign(app: appURL, settings: settings) }.value
            say(ShellIOSSigning.line(r, app: appURL.lastPathComponent))
        } catch {
            return fail("\(ProductIdentity.name): signing \(appURL.lastPathComponent) failed: \(error)")
        }
        run.timings.sign = Date().timeIntervalSince(t1)

        // 3. The device and the copy the launcher installs.
        guard let ctx = await Task.detached(operation: { ShellLocalSimulator.context() }).value,
              let device = ctx.devices.first(where: { $0.directory == dir }) else {
            return fail("\(ProductIdentity.name): \(d.name) is not set up on this computer any more (`ycrun --local simctl list` lists the devices).")
        }
        let remote = ctx.remote(device)
        let debug = ShellSimulatorDebug.isEnabled()
        let plan = ShellIOSRunPlan.make(app: appURL, bundleID: app.bundleID, remote: remote, shell: ctx.shell, debug: debug)
        run.plan = plan
        run.remote = remote
        let t2 = Date()
        let copied = await Task.detached { () -> SimCommandResult in
            let m = ctx.shell.run(plan.mkdir, timeout: 60)
            guard m.ok else { return m }
            return ProcessCommandRunner().run(plan.copy, input: nil, timeout: 600)
        }.value
        guard copied.ok, !run.stopRequested else {
            return fail(run.stopRequested ? "\(ProductIdentity.name): stopped before \(app.executable) was launched." : "\(ProductIdentity.name): copying the app failed: \(copied.errorText)")
        }
        run.timings.install = Date().timeIntervalSince(t2)
        say("\(ProductIdentity.name): launching \(app.bundleID) on \(d.name)\n")
        startLauncher(run, plan: plan, app: app, appURL: appURL, device: d.name, debug: debug)
    }

    /// The derived data folder the iOS build uses for a scheme.
    func derivedDataFolder(_ scheme: String) -> String {
        ShellRemoteRun.derivedDataRoot().appendingPathComponent(scheme).path
    }

    private func startLauncher(_ run: ShellLocalSimRun, plan: ShellIOSRunPlan, app: AppBundle, appURL: URL, device: String, debug: Bool) {
        let session = session
        let proc = StreamingProcess(executable: "/bin/sh", arguments: ["-c", plan.launch])
        run.process = proc
        run.launchStart = Date()
        run.isRunning = true
        var phase = RemoteSimulator.Phase.booting
        session.noteToolActivity(.running(RemoteSimulator.status(phase, app: app.executable, device: device)))
        do {
            try proc.start(onLine: { [weak self, weak run] line in
                guard let self, let run else { return }
                run.launcherLines.append(line)
                if let pid = RemoteSimulator.remotePID(line) {
                    run.launcherPID = pid
                    return
                }
                if !run.stopRequested {
                    let next = RemoteSimulator.phase(after: line, current: phase)
                    if next != phase {
                        phase = next
                        if phase == .running { self.localAppLaunched(run, plan: plan, app: app, appURL: appURL, device: device, debug: debug, line: line) }
                        session.noteToolActivity(.running(RemoteSimulator.status(phase, app: app.executable, device: device)))
                    }
                }
                if ShellLocalSimRun.showsInConsole(line, app: app.executable) { session.appendConsole(line + "\n", kind: .debugger) }
                // The save at the stop is in place: the next run may start
                // (the launcher's device lock waits for its teardown).
                if run.stopRequested, RemoteSimulator.endsStop(line) { run.isSaved = true }
            }, onExit: { [weak self, weak run] status in
                guard let run else { return }
                run.exitStatus = status
                run.isRunning = false
                run.tail?.stop()
                if let v = run.viewer, v.isRunning { v.terminate() }
                let stopped = run.stopRequested
                if !stopped, status != 0 {
                    // What the simulator said last: the console shows only its progress and failures.
                    let tail = run.launcherLines.suffix(12).filter { !ShellLocalSimRun.showsInConsole($0, app: app.executable) }
                    if !tail.isEmpty { session.appendConsole(tail.joined(separator: "\n") + "\n", kind: .debugger) }
                }
                session.appendConsole(stopped ? "Ycode Simulator stopped\n" : "Ycode Simulator ended with status \(status)\n", kind: .debugger)
                if session.isDebuggingSimulatorStub { session.detachFromSimulatorStub() }
                guard self?.localSimRun === run else { return }
                session.noteToolActivity(.finished(status == 0 || stopped ? WorkspaceSession.RunActivityText.finished(app.executable, on: device) : "Run failed"))
            })
        } catch {
            run.isRunning = false
            session.appendConsole("\(ProductIdentity.name): the simulator did not start: \(error)\n", kind: .debugger)
            session.noteToolActivity(.finished("Run failed"))
        }
    }

    /// The app runs: its output to the console, the device window, the debugger.
    private func localAppLaunched(_ run: ShellLocalSimRun, plan: ShellIOSRunPlan, app: AppBundle, appURL: URL, device: String, debug: Bool, line: String) {
        let session = session
        run.launchedPID = line.range(of: #"pid (\d+)"#, options: .regularExpression).flatMap { Int(line[$0].dropFirst(4)) }
        if let s = run.launchStart { run.timings.launch = Date().timeIntervalSince(s) }
        let tail = ShellAppOutputTail(paths: [plan.stdoutFile, plan.stderrFile])
        run.tail = tail
        tail.start { text in Task { @MainActor in session.appendConsole(text, kind: .target) } }
        if ProcessInfo.processInfo.environment["YCODE_IDE_RUN_VIEWER"] != "0" {
            let v = Process()
            v.executableURL = URL(fileURLWithPath: SimRemoteCLI.viewerPath())
            v.arguments = ["--connect", "unix:" + plan.displaySocket]
            if (try? v.runWithSignalsUnblocked()) != nil { run.viewer = v }
        }
        guard debug, let socket = plan.debugSocket else { return }
        Task { [weak run] in
            await session.attachToSimulatorStub(socketPath: socket, app: appURL, device: device, cancelled: { run?.stopRequested ?? true })
        }
    }

    /// Stop (⌘.) for a local run: during the build or the copy nothing is
    /// launched; a running launcher saves the device (warm boot) and ends.
    /// `wait` waits for the launcher (a second Run).
    func stopLocalSimulatorRun(wait: Bool = false) async {
        guard let run = localSimRun else { return }
        run.stopRequested = true
        run.tail?.stop()
        if let v = run.viewer, v.isRunning { v.terminate() }
        guard let proc = run.process, run.isRunning else {
            ShellLocalSimRuns.byWorkspace[ObjectIdentifier(self)] = nil
            return
        }
        if session.isDebuggingSimulatorStub { session.detachFromSimulatorStub() }
        session.noteToolActivity(.running(RemoteSimulator.stoppingStatus(app: run.product, saves: run.remote?.settings.warmBoot ?? true)))
        // SIGTERM: the launcher saves the device (warm boot), then ends.
        proc.signal(SIGTERM)
        let grace = run.remote?.stopGrace ?? 150
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { proc.signal(SIGKILL) }
        guard wait else { return }
        let start = Date()
        while run.isRunning, !run.isSaved, Date().timeIntervalSince(start) < grace + 5 { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// Whether Stop applies to a local run.
    var hasLocalSimulatorRun: Bool { localSimRun?.isRunning ?? false }
}
