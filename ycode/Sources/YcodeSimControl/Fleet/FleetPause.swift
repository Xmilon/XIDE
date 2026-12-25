// Pause and resume a running device (docs/beta7/b7-pool.md §2): SIGSTOP to
// the device's whole session (the launcher, ycode-simd with every vCPU
// thread, the launcher's helpers). A vCPU thread inside KVM_RUN leaves the
// guest at once (KVM returns -EINTR for the pending signal) and stops with
// the others, so the device uses no CPU while paused; its memory stays.
// SIGCONT resumes every thread where it stopped (the VMM's run loop treats
// the interrupted KVM_RUN like a kick). The guest's clocks keep running
// while paused, as across a laptop's sleep: timers that came due fire at
// the resume. Only devices ycrun started (with a pid file) can be paused.

import Foundation

public enum FleetPause {
    /// Pauses the session a pid file names and waits until every thread of it
    /// has stopped. Prints `YCRUN-PAUSED <µs to stopped> <processes> <threads>`.
    /// Exit 3: not running; 5: already paused; 6: the run has not settled yet.
    /// With warm boot the launcher watches a new run for a while (a restore
    /// must answer and draw within its time limits): a pause before the run
    /// has settled would look like a hung restore, so it waits for the
    /// launcher's settled mark (`settledFile`) and, after a restore, its first new frame.
    public static func pauseCommand(pidFile: String, pausedFile: String, settledFile: String?, log: String) -> String {
        let pid = shq(pidFile), paused = shq(pausedFile)
        let settled = settledFile.map {
            "[ -f \(shq($0)) ] || exit 6; if grep -q 'restoring the device from its snapshot' \(shq(log)) 2>/dev/null "
                + "&& ! grep -q 'restore: first new frame' \(shq(log)) 2>/dev/null; then exit 6; fi; "
        } ?? ""
        return "p=$(cat \(pid) 2>/dev/null); [ -n \"$p\" ] && kill -0 \"$p\" 2>/dev/null || exit 3; [ -f \(paused) ] && exit 5; " + settled
            + "t0=$(date +%s%N); kill -STOP -\"$p\" || exit 1; "
            + "running() { for q in $(ps -s \"$p\" -o pid=); do grep -h '^State:' /proc/$q/task/*/status 2>/dev/null; done | grep -vc 'stopped'; }; "
            + "i=0; while [ \"$(running)\" != 0 ] && [ $i -lt 2000 ]; do i=$((i+1)); done; t1=$(date +%s%N); "
            + "echo \"$t0\" > \(paused); "
            + "n=$(ps -s \"$p\" -o pid= | wc -l); th=$(for q in $(ps -s \"$p\" -o pid=); do ls /proc/$q/task 2>/dev/null; done | wc -l); "
            + "echo \"YCRUN-PAUSED $(( (t1 - t0) / 1000 )) $n $th\""
    }

    /// Resumes it. Prints `YCRUN-RESUMED <µs to running> <µs until ycode-simd's control socket answers> <seconds paused>`.
    /// Exit 3: not running; 5: not paused.
    public static func resumeCommand(pidFile: String, pausedFile: String, launcher: String, device: String) -> String {
        let pid = shq(pidFile), paused = shq(pausedFile)
        return "p=$(cat \(pid) 2>/dev/null); [ -n \"$p\" ] && kill -0 \"$p\" 2>/dev/null || exit 3; [ -f \(paused) ] || exit 5; "
            + "since=$(cat \(paused)); t0=$(date +%s%N); kill -CONT -\"$p\" || exit 1; rm -f \(paused); "
            + "stopped() { for q in $(ps -s \"$p\" -o pid=); do grep -h '^State:' /proc/$q/task/*/status 2>/dev/null; done | grep -c 'stopped'; }; "
            + "i=0; while [ \"$(stopped)\" != 0 ] && [ $i -lt 2000 ]; do i=$((i+1)); done; t1=$(date +%s%N); "
            + "\(shq(launcher)) --device \(shq(device)) --control state >/dev/null 2>&1; t2=$(date +%s%N); "
            + "echo \"YCRUN-RESUMED $(( (t1 - t0) / 1000 )) $(( (t2 - t0) / 1000 )) $(( (t0 - since) / 1000000000 ))\""
    }

    /// One command printing `YCRUN-PAUSED-DEVICE <directory> <since ns>` for each paused device whose run lives.
    public static func listCommand(root: String) -> String {
        "for f in \(shq(root))/*.paused; do [ -f \"$f\" ] || continue; d=$(basename \"$f\" .paused); "
            + "p=$(cat \(shq(root))/\"$d\".pid 2>/dev/null); if [ -n \"$p\" ] && kill -0 \"$p\" 2>/dev/null; then "
            + "printf 'YCRUN-PAUSED-DEVICE %s %s\\n' \"$d\" \"$(cat \"$f\")\"; else rm -f \"$f\"; fi; done; true"
    }

    public static func parseList(_ text: String) -> [String: Date] {
        var out: [String: Date] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("YCRUN-PAUSED-DEVICE ") {
            let p = line.split(separator: " ")
            guard p.count == 3, let ns = Double(p[2]) else { continue }
            out[String(p[1])] = Date(timeIntervalSince1970: ns / 1e9)
        }
        return out
    }

    public struct Timing: Equatable, Sendable {
        public var stoppedMicroseconds = 0
        public var answeredMicroseconds = 0
        public var processes = 0
        public var threads = 0
        public var pausedSeconds = 0
    }

    public static func parse(_ text: String) -> Timing? {
        for line in text.split(whereSeparator: \.isNewline) {
            let p = line.split(separator: " ").map(String.init)
            if p.first == "YCRUN-PAUSED", p.count == 4 {
                return Timing(stoppedMicroseconds: Int(p[1]) ?? 0, processes: Int(p[2]) ?? 0, threads: Int(p[3]) ?? 0)
            }
            if p.first == "YCRUN-RESUMED", p.count == 4 {
                return Timing(stoppedMicroseconds: Int(p[1]) ?? 0, answeredMicroseconds: Int(p[2]) ?? 0, pausedSeconds: Int(p[3]) ?? 0)
            }
        }
        return nil
    }

    /// "0.4 ms", "12 ms", "1.20 s".
    public static func text(microseconds us: Int) -> String {
        if us < 10_000 { return String(format: "%.1f ms", Double(us) / 1000) }
        if us < 1_000_000 { return "\(us / 1000) ms" }
        return String(format: "%.2f s", Double(us) / 1e6)
    }

    // MARK: Doing it

    /// Pauses a device ycrun started.
    public static func pause(_ d: SimDevice, host: FleetHost) throws -> Timing {
        guard d.state != .shutdown else { throw YcrunError("Unable to pause device in current state: Shutdown") }
        let settled = (try? host.warmInfo(d)).map { $0.runs + "/settled" }
        let r = host.ctx.shell.run(pauseCommand(pidFile: host.ctx.pidFile(d), pausedFile: host.pausedFile(d.directory),
                                                settledFile: settled, log: host.ctx.logFile(d)), timeout: 60)
        switch r.status {
        case 0: return parse(r.text) ?? Timing()
        case 6: throw YcrunError("\(d.name) is still settling after its start (the launcher watches a new run for up to a minute or two): try again shortly")
        case 3: throw YcrunError("\(d.name) was not started by ycrun (XIDE or another program runs it): only devices ycrun started can be paused")
        case 5: throw YcrunError("\(d.name) is already paused")
        default: throw YcrunError("could not pause \(d.name): \(SimctlFormat.lastLines(r))")
        }
    }

    public static func resume(_ d: SimDevice, host: FleetHost) throws -> Timing {
        let r = host.ctx.shell.run(resumeCommand(pidFile: host.ctx.pidFile(d), pausedFile: host.pausedFile(d.directory),
                                                 launcher: host.ctx.settings.simdPath, device: d.path), timeout: 120)
        switch r.status {
        case 0: return parse(r.text) ?? Timing()
        case 3: throw YcrunError("\(d.name) is not running")
        case 5: throw YcrunError("\(d.name) is not paused")
        default: throw YcrunError("could not resume \(d.name): \(SimctlFormat.lastLines(r))")
        }
    }

    /// The paused devices of a host (their directories and since when).
    public static func paused(host: FleetHost) -> [String: Date] {
        parseList(host.ctx.shell.run(listCommand(root: host.root), timeout: 30).text)
    }
}
