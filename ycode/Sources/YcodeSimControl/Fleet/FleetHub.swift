// What Device Hub shows of the fleet operations, the same on both IDEs
// (docs/beta7/b7-pool.md §6): the Pools section's rows, a device's
// Pause/Resume, Save State…, Restore State and Resource Limits… items with
// their titles and when they are on, and one read of the host that gives
// them their data. The macOS hub (`DevicesController+Fleet.swift`) and the
// Linux hub (`DeviceHubFleet.swift`) draw these; neither has fleet logic
// of its own.

import Foundation
import YcodeIDECore

/// One read of a host's fleet state.
public struct FleetHubSnapshot: Equatable, Sendable {
    public var pools: [FleetPoolStatus] = []
    public var states: [FleetState] = []
    /// Directories of paused devices.
    public var paused: Set<String> = []
    public var report = FleetLimits.HostReport()
    /// The host's name in the hub ("this computer" or ycrun's name for it).
    public var host = ""

    public init() {}

    /// The pool and member a device directory belongs to.
    public func member(_ directory: String) -> (FleetPoolStatus, FleetMember)? {
        for p in pools { if let m = p.members.first(where: { $0.directory == directory }) { return (p, m) } }
        return nil
    }

    public func limits(_ directory: String) -> FleetLimits.DeviceLimits { report.limits[directory] ?? .init() }

    /// The saved states a device can take (same type and runtime).
    public func states(for d: SimDevice) -> [FleetState] { states.filter { FleetStates.fitProblem($0, d) == nil } }
}

/// The hub's items and rows.
public enum FleetHubText {
    public static let poolsSection = "Pools"
    public static let pause = "Pause"
    public static let resume = "Resume"
    public static let saveState = "Save State…"
    public static let restoreState = "Restore State"
    public static let limits = "Resource Limits…"
    public static let returnToPool = "Return to Pool"
    public static let takeFromPool = "Take Device"
    public static let noStates = "No Saved States"
    public static let noPools = "No pools."

    /// One device action of the hub's menus.
    public struct Item: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case pause, resume, saveState, restoreState(String), limits, returnToPool(pool: String, lease: String)
        }
        public var title: String
        public var action: Action?
        public var enabled: Bool
        /// Items under this one (Restore State's states).
        public var children: [Item] = []
        /// A separator before it.
        public var separated = false
    }

    /// The fleet items of a device's menu (after Open in New Window).
    public static func items(for d: SimDevice, running: Bool, snapshot s: FleetHubSnapshot) -> [Item] {
        var out: [Item] = []
        let paused = s.paused.contains(d.directory)
        if paused {
            out.append(Item(title: resume, action: .resume, enabled: true, separated: true))
        } else {
            out.append(Item(title: pause, action: .pause, enabled: running, separated: true))
        }
        out.append(Item(title: saveState, action: .saveState, enabled: !running))
        let fitting = s.states(for: d)
        out.append(Item(title: restoreState, action: nil, enabled: !running && !fitting.isEmpty,
                        children: fitting.isEmpty ? [Item(title: noStates, action: nil, enabled: false)]
                            : fitting.map { Item(title: $0.name, action: .restoreState($0.name), enabled: !running) }))
        out.append(Item(title: limits, action: .limits, enabled: true))
        if let (p, m) = s.member(d.directory), m.state == .leased, let id = m.leaseID {
            out.append(Item(title: returnToPool, action: .returnToPool(pool: p.name, lease: id), enabled: true, separated: true))
        }
        return out
    }

    /// One row of the Pools section.
    public struct PoolRow: Equatable, Sendable {
        public var name: String
        /// "iPhone Duo · iOS 27.2".
        public var subtitle: String
        /// "2 ready · 1 leased".
        public var summary: String
        /// Each device: a dot (ready, leased, busy, failed) and its tooltip.
        public var dots: [Dot]
        /// "3.1 GB in all".
        public var memory: String
        public var canTake: Bool
    }

    public enum DotKind: String, Equatable, Sendable { case ready, leased, busy, failed, paused }
    public struct Dot: Equatable, Sendable {
        public var kind: DotKind
        public var help: String
    }

    public static func dot(_ m: FleetMember) -> DotKind {
        if m.isPaused { return .paused }
        switch m.state {
        case .ready: return .ready
        case .leased: return .leased
        case .failed: return .failed
        default: return .busy
        }
    }

    public static func rows(_ s: FleetHubSnapshot) -> [PoolRow] {
        s.pools.map { p in
            let platform = SimDeviceTypes.named(p.typeID)?.platform ?? "iOS"
            let dots = p.members.map { m -> Dot in
                let kind = FleetHubText.dot(m)
                var help = "\(FleetMember.name(pool: p.name, index: m.index)): \(m.state.rawValue)"
                if let c = m.client, m.state == .leased { help += " by \(c)" }
                if let e = m.expires, m.state == .leased { help += ", \(FleetDuration.text(Int(e.timeIntervalSinceNow.rounded()))) left" }
                return Dot(kind: kind, help: help)
            }
            let pss = p.members.reduce(UInt64(0)) { $0 + $1.pss }
            return PoolRow(name: p.name, subtitle: "\(p.typeName) · \(platform) \(p.runtimeVersion ?? "")".trimmingCharacters(in: .whitespaces),
                           summary: p.summary, dots: dots, memory: pss > 0 ? "\(FleetLimits.text(pss)) in all" : "",
                           canTake: p.members.contains { $0.state == .ready })
        }
    }

    /// The Resource Limits sheet's lines for a device.
    public static func limitsSummary(_ d: SimDevice, _ s: FleetHubSnapshot) -> String {
        let l = s.limits(d.directory)
        let host = String(format: "%@ of %@ free, load %.1f on %d CPUs", FleetLimits.text(s.report.memAvailable),
                          FleetLimits.text(s.report.memTotal), s.report.load1, s.report.cpus)
        return "\(d.name): \(l.summary). Host: \(host)." + (s.report.cgroups ? "" : " This host cannot apply limits (no systemd user manager with cgroups v2).")
    }

    /// Memory choices of the Resource Limits sheet (bytes; nil: no limit).
    public static let memoryChoices: [UInt64?] = [nil, 2 << 30, 3 << 30, 4 << 30, 6 << 30, 8 << 30, 12 << 30, 16 << 30]
    /// CPU choices (nil: no limit).
    public static let cpuChoices: [Double?] = [nil, 1, 2, 3, 4, 6, 8]

    public static func memoryTitle(_ m: UInt64?) -> String { m.map(FleetLimits.text) ?? "No Limit" }
    public static func cpuTitle(_ c: Double?) -> String { c.map { FleetLimits.DeviceLimits.cpuText($0) + ($0 == 1 ? " CPU" : " CPUs") } ?? "No Limit" }
}

/// The hub's work on one host, off the main thread.
public struct FleetHub: Sendable {
    public var host: FleetHost

    public init(host: FleetHost) { self.host = host }

    /// The host as the hub's environment names it (nil: none set up).
    public static func make(env: YcrunEnvironment = YcrunEnvironment(), host name: String? = nil) -> FleetHub? {
        let local = SimPlacementPolicy.localSupport(env.machine, macOSRunsLocally: env.macOSRunsLocally).supported
        let placement: SimPlacement = name == "this computer" || (name == nil && local) ? .local : .remote(host: name)
        return (try? FleetHost(env: env, placement: placement)).map(FleetHub.init)
    }

    public func snapshot() -> FleetHubSnapshot {
        var s = FleetHubSnapshot()
        s.host = host.ctx.entry.isLocal ? "this computer" : host.ctx.entry.name
        let ops = FleetPoolOps(host: host)
        s.pools = ((try? ops.names()) ?? []).compactMap { try? ops.status($0) }
        s.states = (try? FleetStates.list(host: host)) ?? []
        s.paused = Set(FleetPause.paused(host: host).keys)
        s.report = FleetLimits.parseReport(host.ctx.shell.run(FleetLimits.reportCommand(ctx: host.ctx), timeout: 60).text)
        return s
    }

    public func device(named name: String) -> SimDevice? {
        host.ctx.withStates().first { $0.name == name || $0.directory == name || $0.udid == name }
    }

    /// Runs one item's action; answers the banner's text.
    public func perform(_ a: FleetHubText.Item.Action, on d: SimDevice, stateName: String? = nil) -> (Bool, String) {
        do {
            switch a {
            case .pause:
                let t = try FleetPause.pause(d, host: host)
                return (true, "Paused \(d.name) in \(FleetPause.text(microseconds: t.stoppedMicroseconds))")
            case .resume:
                let t = try FleetPause.resume(d, host: host)
                return (true, "Resumed \(d.name) in \(FleetPause.text(microseconds: t.stoppedMicroseconds))")
            case .saveState:
                let name = stateName ?? FleetHub.defaultStateName(d)
                let r = try FleetStates.save(d, as: name, overwrite: false, host: host)
                return (true, "Saved \(d.name) as \(name)" + String(format: " (%.1f s)", Double(r.milliseconds) / 1000))
            case .restoreState(let name):
                let s = try FleetStates.find(name, host: host)
                let (snap, _) = try FleetStates.restore(s, into: d, host: host)
                return (true, "Restored \(name) into \(d.name)" + (snap ? "" : " (its next start is a cold boot)"))
            case .returnToPool(let pool, let lease):
                try FleetPoolOps(host: host).release(pool, lease: lease, wait: false)
                return (true, "\(d.name) is going back to \(pool)")
            case .limits:
                return (true, "")
            }
        } catch {
            return (false, "\(error)")
        }
    }

    public func take(_ pool: String) -> (Bool, String) {
        do {
            let (lease, d) = try FleetPoolOps(host: host).take(pool, ttl: nil, wait: 0, client: "device-hub")
            return (true, "Leased \(d.name) (\(lease.id))")
        } catch { return (false, "\(error)") }
    }

    public func setLimits(_ l: FleetLimits.DeviceLimits, for d: SimDevice) -> (Bool, String) {
        let file = FleetLimits.limitsFile(directory: d.directory, ctx: host.ctx)
        let cmd = l.isEmpty ? "rm -f \(shq(file))" : "mkdir -p \(shq(host.limitsDirectory)) && printf '%s' \(shq(l.fileText)) > \(shq(file))"
        let r = host.ctx.shell.run(cmd, timeout: 30)
        return r.ok ? (true, "\(d.name): \(l.summary)" + (d.state == .shutdown ? "" : " from its next start")) : (false, SimctlFormat.lastLines(r))
    }

    /// "Dev A 2026-12-10 22.41".
    public static func defaultStateName(_ d: SimDevice, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let base = String(d.name.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return String((base + "-" + f.string(from: now)).prefix(48))
    }
}
