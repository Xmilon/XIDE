import Foundation
import YcodeBuild
import YcodeIDECore
import YcodeProfiler
#if canImport(Glibc)
import Glibc
#endif

/// Gauge on Linux (L-158, `specs/ide/profiler.md` §5–§6): the profiler's
/// window opens on a trace file (the command line, File ▸ Open) and on
/// Product ▸ Profile. On this computer ("My Computer") Profile builds with
/// the Profile action's configuration, launches the product under
/// `LinuxRecorder` and loads the trace when the run ends; any other
/// destination says Gauge cannot profile it yet, as the macOS IDE does for
/// its own host.
extension ShellAppModel {
    /// The Gauge window's scene id.
    public static let gaugeWindowID = "gauge"

    /// Opens (or brings forward) the Gauge window.
    public func showGauge() {
        gauge.wantsWindow = true
        openWindow(Self.gaugeWindowID)
    }

    /// Opens a `.gaugetrace` in the Gauge window. False (and a notice;
    /// the window says why too) when it cannot be read.
    @discardableResult
    public func openGaugeTrace(_ path: String) -> Bool {
        let ok = gauge.open(traceAt: path)
        if !ok { notice = ShellNotice("Cannot Open", "\((path as NSString).lastPathComponent) is not a Gauge trace Ycode can read.") }
        showGauge()
        return ok
    }

    /// Whether Gauge can profile a run on `destination` from this IDE.
    public static func canProfile(_ destination: Destination?) -> Bool {
        #if os(Linux)
        destination == nil || destination == ShellBuildSetup.hostDestination
        #else
        false
        #endif
    }

    /// Product ▸ Profile (⌘I) and Perform Action ▸ Profile Without
    /// Building (⌃⌘I).
    public func profile(building: Bool, rate: Int = GaugeSettings.sampleRate) {
        guard let w = workspace else { return }
        let session = w.session
        guard Self.canProfile(w.destination) else {
            session.appendConsole("\(ProductIdentity.name): Gauge: \(GaugeProfiling.unavailable)\n", kind: .debugger)
            notice = ShellNotice(GaugeTexts.unavailableTitle, GaugeProfiling.unavailable)
            return
        }
        var built = session.model.buildRequest(scheme: session.scheme, destination: w.destination, action: .build)
        built.configuration = session.configuration(for: "ProfileAction")
        let request = built
        let engine = session.engine
        let g = gauge
        let device = (w.destination ?? ShellBuildSetup.hostDestination).name
        let run = GaugeRun()
        g.onStop = { run.stop() }
        g.onRecord = { [weak self] in self?.profile(building: building, rate: rate) }
        g.beginRecording(target: "\(session.scheme ?? session.model.displayName) on \(device)", rate: rate)
        showGauge()
        Task {
            if building {
                let result = await session.buildFor(.profiling)
                guard result.status == .succeeded else { g.fail("the build failed"); return }
            }
            guard let exe = await Task.detached(operation: { engine.executablePath(for: request) }).value,
                  FileManager.default.isExecutableFile(atPath: exe) else {
                g.fail("no product to profile")
                return
            }
            g.beginRecording(target: "\((exe as NSString).lastPathComponent) on \(device)", rate: rate)
            session.appendConsole("\(ProductIdentity.name): Gauge: recording \(exe)\n", kind: .debugger)
            let outcome = await Task.detached { GaugeRun.record(exe: exe, rate: rate, run: run) }.value
            switch outcome {
            case .success(let (trace, url)):
                g.load(trace, url: url)
                session.appendConsole("\(ProductIdentity.name): Gauge: \(trace.samples.count) samples\(url.map { ", saved to \($0.path)" } ?? "")\n", kind: .debugger)
            case .failure(let e):
                g.fail("\(e)")
            }
        }
    }
}

/// Why a destination cannot be profiled from the Linux IDE.
public enum GaugeProfiling {
    #if os(Windows)
    public static let unavailable = "Gauge cannot record programs on Windows yet."
    #else
    public static let unavailable = "Gauge records programs on this computer (experimental); "
        + "it cannot record apps on a Ycode simulator from the Linux IDE yet. Choose My Computer."
    #endif
}

/// One profiled run on this computer: the recorder's pid for Stop.
final class GaugeRun: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: Int32?
    private var stopped = false

    /// Stop: the program gets SIGINT, as `ycode profile record --seconds` does.
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        #if os(Linux)
        if let pid { _ = kill(pid, SIGINT) }
        #endif
    }

    /// The recorder said which process it records ("recording pid N …").
    func noteLog(_ line: String) {
        guard line.hasPrefix("recording pid "), let n = Int32(line.dropFirst("recording pid ".count).prefix { $0.isNumber }) else { return }
        lock.lock()
        pid = n
        let stopNow = stopped
        lock.unlock()
        #if os(Linux)
        if stopNow { _ = kill(n, SIGINT) }
        #endif
    }

    /// Records `exe` until it ends; the trace is saved under Ycode's data
    /// folder (`$XDG_DATA_HOME/ycode/gauge`).
    static func record(exe: String, rate: Int, run: GaugeRun) -> Result<(GaugeTrace, URL?), Error> {
        var o = LinuxRecordOptions(command: [exe])
        o.rate = rate
        o.agentPath = agentPath()
        do {
            let trace = try LinuxRecorder.record(o) { run.noteLog($0) }
            let url = traceURL(for: exe)
            if let url {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? GaugeTraceCodec.write(trace, to: url)) == nil { return .success((trace, nil)) }
            }
            return .success((trace, url))
        } catch {
            return .failure(error)
        }
    }

    /// `libYcodeGaugeAgent.so` beside the IDE (the in-process sampler,
    /// when perf_event_open is not allowed).
    static func agentPath() -> String? {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let candidate = exe.deletingLastPathComponent().appendingPathComponent("libYcodeGaugeAgent.so").path
        return FileManager.default.fileExists(atPath: candidate) ? candidate : nil
    }

    static func traceURL(for exe: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let home = environment["HOME"], !home.isEmpty else { return nil }
        let data = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/share"
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return URL(fileURLWithPath: data).appendingPathComponent("ycode/gauge")
            .appendingPathComponent("\((exe as NSString).lastPathComponent)-\(f.string(from: Date())).gaugetrace")
    }
}
