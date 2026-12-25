// The share server's relay: one display-stream connection to the device
// (display-stream.md), fanned out to every browser watching through a link,
// and the controllers' input merged back into it.
//
// - The upstream connects when the first viewer arrives and closes 10 s
//   after the last one leaves. The device serves one viewer at a time
//   (§1.1): while someone watches a share, the device's own window in Ycode
//   shows that another viewer has the device. When that window takes the
//   display back, the share pauses (it never takes it again by itself); a
//   viewer's Resume asks for it again.
// - Encoding: H.264 when every viewer decodes it (WebCodecs) and the device
//   offers it, else JPEG tiles, else zlib. A joining viewer gets the device's
//   hello, its status and display state, then frames from the next full one
//   (a keyframe request, at most every 250 ms).
// - Input: each viewer numbers its own events; the relay renumbers them for
//   the device and gives each viewer back its own numbers in the frames'
//   input sequence, so input → screen latency works per viewer. Touches of
//   several controllers are merged: each finger gets its own slot, and every
//   message lists every finger down. A viewer that leaves has its fingers
//   cancelled and its keys and buttons released.

import Foundation
import YcodeDisplayStream

/// A viewer as the relay sees it.
final class ShareRelayViewer: @unchecked Sendable {
    let id: Int
    let mode: ShareMode
    /// "h264", "jpeg", "zlib" — what the browser decodes.
    var decoders: Set<String>
    /// The sound codecs it plays when sound is on ("opus", "pcm").
    var audioCodecs: [String]
    var wantsAudio = false
    var downscale = 1
    /// Queues a message (type byte + payload) for the browser; false when dropped.
    let deliver: (_ message: [UInt8], _ kind: ShareOutbox.Kind) -> Bool
    let notify: (_ json: String) -> Void

    var waitingForFull = true
    var sequenceMap: [(up: UInt32, mine: UInt32)] = []
    var fingers: [UInt8: UInt8] = [:]
    var keysDown: Set<UInt16> = []
    var buttonsDown: Set<UInt8> = []
    var screenshots: [UInt32: UInt32] = [:]
    var inputTimes: [Date] = []

    init(id: Int, mode: ShareMode, decoders: Set<String>, audioCodecs: [String],
         deliver: @escaping ([UInt8], ShareOutbox.Kind) -> Bool, notify: @escaping (String) -> Void) {
        self.id = id
        self.mode = mode
        self.decoders = decoders
        self.audioCodecs = audioCodecs
        self.deliver = deliver
        self.notify = notify
    }

    /// The viewer's own number for the newest of its events the device had received at an upstream sequence.
    func mine(upTo up: UInt32) -> UInt32 {
        var best: UInt32 = 0
        for p in sequenceMap where p.up <= up { best = max(best, p.mine) }
        return best
    }
}

public final class ShareRelay: @unchecked Sendable {
    let opener: ShareUpstreamOpener
    let log: (String) -> Void
    private let lock = NSLock()
    private var viewers: [Int: ShareRelayViewer] = [:]
    private var transport: DisplayTransport?
    private var running = false
    private var stopped = false
    private var paused = false
    private var hello: DisplayServerHello?
    private var helloMessage: [UInt8]?
    private var statusMessage: [UInt8]?
    private var displayStateMessage: [UInt8]?
    private var lastPhase = "connecting"
    private var sentSettings: DisplayClientHello?
    private var upSequence: UInt32 = 0
    private var slots: [UInt8: (viewer: Int, finger: UInt8, x: Float, y: Float)] = [:]
    private var lastKeyframeRequest = Date.distantPast
    private var idleSince: Date?
    private var screenshotToken: UInt32 = 0
    /// Constant QP for H.264 (display-stream.md §14: a LAN client wants constant QP).
    public var videoQP = 24
    /// How long the upstream stays after the last viewer leaves.
    public var linger: TimeInterval = 10
    /// Input events a viewer may send per second.
    public static let inputRateLimit = 240

    init(opener: ShareUpstreamOpener, log: @escaping (String) -> Void) {
        self.opener = opener
        self.log = log
    }

    /// "idle" (no viewer), "connecting", "live", "paused", "stopped".
    public var state: String {
        lock.withLock {
            if stopped { return "stopped" }
            if paused { return "paused" }
            if viewers.isEmpty && transport == nil { return "idle" }
            return transport != nil && hello != nil && lastPhase == "live" ? "live" : "connecting"
        }
    }

    public var deviceHello: DisplayServerHello? { lock.withLock { hello } }

    // MARK: Viewers

    func add(_ v: ShareRelayViewer) {
        let (start, cached, isPaused) = lock.withLock { () -> (Bool, [[UInt8]], Bool) in
            viewers[v.id] = v
            idleSince = nil
            let cached = [helloMessage, statusMessage, displayStateMessage].compactMap { $0 }
            let start = !running && !stopped
            if start { running = true }
            return (start, cached, paused)
        }
        for m in cached { _ = v.deliver(m, .control) }
        if isPaused { v.notify(Self.pausedNotice) }
        if start {
            let t = Thread { [weak self] in self?.connectionLoop() }
            t.name = "share-upstream"
            t.start()
        } else {
            settingsChanged()
            requestKeyframe(force: true)
        }
    }

    func remove(_ id: Int) {
        let v = lock.withLock { () -> ShareRelayViewer? in
            let v = viewers.removeValue(forKey: id)
            if viewers.isEmpty { idleSince = Date() }
            return v
        }
        guard let v else { return }
        release(v)
        settingsChanged()
    }

    func update(_ id: Int, _ change: (ShareRelayViewer) -> Void) {
        guard let v = lock.withLock({ viewers[id] }) else { return }
        lock.withLock { change(v) }
        settingsChanged()
        requestKeyframe(force: true)
    }

    /// A viewer asks for the device again after its own window took it back.
    func resume() {
        let start = lock.withLock { () -> Bool in
            guard paused, !stopped else { return false }
            paused = false
            let s = !running
            if s { running = true }
            return s
        }
        guard start else { return }
        log("share: a viewer resumed the stream")
        broadcastNotice("{\"type\":\"resumed\"}")
        let t = Thread { [weak self] in self?.connectionLoop() }
        t.name = "share-upstream"
        t.start()
    }

    func stop() {
        let t = lock.withLock { () -> DisplayTransport? in
            stopped = true
            defer { transport = nil }
            return transport
        }
        t?.close()
        opener.close()
    }

    static let pausedNotice = "{\"type\":\"paused\",\"reason\":\"The device’s own window in XIDE took the screen back. Resume to watch again.\"}"

    private func broadcastNotice(_ json: String) {
        for v in lock.withLock({ Array(viewers.values) }) { v.notify(json) }
    }

    // MARK: The upstream

    private func connectionLoop() {
        var announced = false
        while true {
            let go = lock.withLock { () -> Bool in
                if stopped || paused { running = false; return false }
                if viewers.isEmpty, let since = idleSince, Date().timeIntervalSince(since) >= linger {
                    running = false
                    return false
                }
                return true
            }
            guard go else { break }
            let t: DisplayTransport
            do {
                t = try opener.open()
            } catch {
                if !announced { log("share: the device's display is not reachable yet: \(error)"); announced = true }
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            announced = false
            lock.withLock {
                transport = t
                sentSettings = nil
                for v in viewers.values { v.waitingForFull = true }
            }
            log("share: connected to the device's display")
            readLoop(t)
            let wasPaused = lock.withLock { () -> Bool in
                transport = nil
                hello = nil
                lastPhase = "connecting"
                return paused
            }
            t.close()
            if wasPaused {
                opener.close()
                broadcastNotice(Self.pausedNotice)
                continue
            }
            if lock.withLock({ stopped }) { break }
            broadcastNotice("{\"type\":\"reconnecting\"}")
            Thread.sleep(forTimeInterval: 1)
        }
        // Idle: drop the ssh forward too.
        if lock.withLock({ viewers.isEmpty }) { opener.close() }
        // A viewer may have arrived while we were stopping.
        let restart = lock.withLock { () -> Bool in
            guard !running, !stopped, !paused, !viewers.isEmpty else { return false }
            running = true
            return true
        }
        if restart { connectionLoop() }
    }

    private func readLoop(_ t: DisplayTransport) {
        var buffer: [UInt8] = []
        var start = 0
        while let chunk = t.receive(max: 256 << 10) {
            buffer += chunk
            while buffer.count - start >= 4 {
                var n = 0
                for i in 0..<4 { n |= Int(buffer[start + i]) << (8 * i) }
                guard n >= 1, n <= DisplayStream.maxMessageSize else { return }
                guard buffer.count - start >= 4 + n else { break }
                let message = Array(buffer[(start + 4)..<(start + 4 + n)])
                start += 4 + n
                handle(message, transport: t)
            }
            if start > 0 && (start == buffer.count || start > 4 << 20) {
                buffer.removeFirst(start)
                start = 0
            }
            if lock.withLock({ stopped }) { return }
            // Linger: close once nobody has watched for a while.
            let idle = lock.withLock { () -> Bool in
                guard viewers.isEmpty, let since = idleSince else { return false }
                return Date().timeIntervalSince(since) >= linger
            }
            if idle { return }
        }
    }

    private func handle(_ message: [UInt8], transport t: DisplayTransport) {
        guard let type = message.first else { return }
        let payload = message[1...]
        switch type {
        case DisplayMessageType.hello.rawValue:
            guard case .hello(let h)? = try? DisplayMessage.decode(type: type, payload: payload) else { return }
            lock.withLock {
                hello = h
                helloMessage = message
            }
            broadcast(message, .control)
            settingsChanged()
        case DisplayMessageType.status.rawValue:
            if case .status(let s)? = try? DisplayMessage.decode(type: type, payload: payload) { lock.withLock { lastPhase = s.phase } }
            lock.withLock { statusMessage = message }
            broadcast(message, .control)
        case DisplayMessageType.displayState.rawValue:
            lock.withLock { displayStateMessage = message }
            broadcast(message, .control)
        case DisplayMessageType.notice.rawValue:
            let text = String(decoding: payload, as: UTF8.self)
            if text == DisplayNotice.takenOver {
                lock.withLock { paused = true }
                log("share: the device's own window took the display back; paused")
                t.close()
                return
            }
            broadcast(message, .control)
        case DisplayMessageType.frame.rawValue:
            frame(message)
        case DisplayMessageType.audio.rawValue:
            for v in lock.withLock({ viewers.values.filter(\.wantsAudio) }) { _ = v.deliver(message, .audio) }
        case DisplayMessageType.screenshot.rawValue:
            guard message.count >= 5 else { return }
            let token = UInt32(message[1]) | UInt32(message[2]) << 8 | UInt32(message[3]) << 16 | UInt32(message[4]) << 24
            let target = lock.withLock { () -> (ShareRelayViewer, UInt32)? in
                for v in viewers.values { if let mine = v.screenshots.removeValue(forKey: token) { return (v, mine) } }
                return nil
            }
            guard let (v, mine) = target else { return }
            var m = message
            withUnsafeBytes(of: mine.littleEndian) { for i in 0..<4 { m[1 + i] = $0[i] } }
            _ = v.deliver(m, .control)
        default:
            break
        }
    }

    private func frame(_ message: [UInt8]) {
        // Payload: seq 8, guest 8, ns 8, input sequence 4, w 2, h 2, encoding 1, flags 1, …
        guard message.count >= 1 + 36 else { return }
        let up = UInt32(message[25]) | UInt32(message[26]) << 8 | UInt32(message[27]) << 16 | UInt32(message[28]) << 24
        let full = message[34] & 1 != 0
        var resync = false
        let targets = lock.withLock { () -> [(ShareRelayViewer, UInt32)] in
            viewers.values.compactMap { v in
                if v.waitingForFull {
                    guard full else { return nil }
                    v.waitingForFull = false
                }
                return (v, v.mine(upTo: up))
            }
        }
        for (v, mine) in targets {
            var m = message
            withUnsafeBytes(of: mine.littleEndian) { for i in 0..<4 { m[25 + i] = $0[i] } }
            if !v.deliver(m, .frame) {
                lock.withLock { v.waitingForFull = true }
                resync = true
            }
        }
        if resync { requestKeyframe(force: false) }
    }

    private func broadcast(_ message: [UInt8], _ kind: ShareOutbox.Kind) {
        for v in lock.withLock({ Array(viewers.values) }) { _ = v.deliver(message, kind) }
    }

    private func sendUpstream(_ m: DisplayMessage) {
        guard let t = lock.withLock({ transport }) else { return }
        try? t.send(m.encoded())
    }

    func requestKeyframe(force: Bool) {
        let go = lock.withLock { () -> Bool in
            guard transport != nil, Date().timeIntervalSince(lastKeyframeRequest) >= (force ? 0.05 : 0.25) else { return false }
            lastKeyframeRequest = Date()
            return true
        }
        if go { sendUpstream(.keyframeRequest) }
    }

    /// The client hello the viewers need now (nil before the device's hello).
    func wantedSettings() -> DisplayClientHello? {
        lock.withLock {
            guard let h = hello else { return nil }
            let all = Array(viewers.values)
            let offered = Set(h.encodings)
            let encoding: String
            if !all.isEmpty, offered.contains("h264"), all.allSatisfy({ $0.decoders.contains("h264") }) {
                encoding = "h264"
            } else if offered.contains("jpeg"), all.allSatisfy({ $0.decoders.contains("jpeg") }) {
                encoding = "jpeg"
            } else {
                encoding = "zlib"
            }
            var c = DisplayClientHello(client: "ycode-share", maxFPS: 60, encoding: encoding, quality: 80,
                                       downscale: max(1, min(4, all.map(\.downscale).min() ?? 1)))
            c.encodings = [encoding]
            if encoding == "h264" { c.videoQP = videoQP }
            let listeners = all.filter(\.wantsAudio)
            if let offeredAudio = h.audio, !listeners.isEmpty {
                let codec = ["opus", "pcm"].first { a in offeredAudio.contains(a) && listeners.allSatisfy { $0.audioCodecs.contains(a) } }
                if let codec { c.audio = [codec] }
            }
            return c
        }
    }

    private func settingsChanged() {
        guard let want = wantedSettings() else { return }
        let changed = lock.withLock { () -> Bool in
            guard transport != nil, sentSettings != want else { return false }
            if sentSettings?.encoding != want.encoding || sentSettings?.downscale != want.downscale {
                for v in viewers.values { v.waitingForFull = true }
            }
            sentSettings = want
            return true
        }
        guard changed else { return }
        log("share: stream settings: \(want.encoding)\(want.audio.map { ", sound \($0.joined())" } ?? ""), downscale \(want.downscale)")
        sendUpstream(.clientHello(want))
        requestKeyframe(force: true)
    }

    // MARK: Input

    /// A message from a viewer's browser (already decoded).
    func input(from id: Int, _ m: DisplayMessage) {
        guard let v = lock.withLock({ viewers[id] }) else { return }
        switch m {
        case .keyframeRequest:
            requestKeyframe(force: false)
        case .screenshotRequest(let token):
            let up = lock.withLock { () -> UInt32 in
                screenshotToken &+= 1
                v.screenshots[screenshotToken] = token
                if v.screenshots.count > 8, let oldest = v.screenshots.keys.min() { v.screenshots.removeValue(forKey: oldest) }
                return screenshotToken
            }
            sendUpstream(.screenshotRequest(token: up))
        case .input(let event):
            guard v.mode == .control else {
                v.notify("{\"type\":\"notice\",\"message\":\"This link is view only.\"}")
                return
            }
            guard allowInput(v) else { return }
            if let out = translate(event, from: v) { sendUpstream(.input(out)) }
        default:
            break
        }
    }

    private func allowInput(_ v: ShareRelayViewer) -> Bool {
        lock.withLock {
            let now = Date()
            v.inputTimes.removeAll { now.timeIntervalSince($0) > 1 }
            guard v.inputTimes.count < Self.inputRateLimit else { return false }
            v.inputTimes.append(now)
            return true
        }
    }

    private func nextSequence(_ v: ShareRelayViewer, mine: UInt32) -> UInt32 {
        upSequence &+= 1
        v.sequenceMap.append((upSequence, mine))
        if v.sequenceMap.count > 64 { v.sequenceMap.removeFirst(v.sequenceMap.count - 64) }
        return upSequence
    }

    /// The device's event for a viewer's (nil: dropped).
    func translate(_ e: DisplayInput, from v: ShareRelayViewer) -> DisplayInput? {
        lock.withLock {
            let pw = Float(hello?.pointWidth ?? 10_000), ph = Float(hello?.pointHeight ?? 10_000)
            switch e {
            case .touch(let seq, let contacts):
                var out: [TouchContact] = []
                var involved = Set<UInt8>()
                for c in contacts.prefix(10) {
                    let x = min(max(c.x.isFinite ? c.x : 0, 0), pw), y = min(max(c.y.isFinite ? c.y : 0, 0), ph)
                    var phase = c.phase
                    let slot: UInt8
                    if let s = v.fingers[c.finger] {
                        slot = s
                    } else {
                        guard phase == .began || phase == .moved, let free = (0..<10).map(UInt8.init).first(where: { slots[$0] == nil }) else { continue }
                        slot = free
                        phase = .began
                    }
                    involved.insert(slot)
                    out.append(TouchContact(finger: slot, phase: phase, x: x, y: y))
                    if phase == .ended || phase == .cancelled {
                        slots[slot] = nil
                        v.fingers[c.finger] = nil
                    } else {
                        slots[slot] = (v.id, c.finger, x, y)
                        v.fingers[c.finger] = slot
                    }
                }
                guard !out.isEmpty else { return nil }
                for (slot, o) in slots where !involved.contains(slot) { out.append(TouchContact(finger: slot, phase: .moved, x: o.x, y: o.y)) }
                return .touch(sequence: nextSequence(v, mine: seq), contacts: out.sorted { $0.finger < $1.finger })
            case .key(let seq, let down, let page, let usage):
                guard page == 7, usage > 0, usage <= 0xE7 else { return nil }
                if down { v.keysDown.insert(usage) } else { guard v.keysDown.remove(usage) != nil else { return nil } }
                return .key(sequence: nextSequence(v, mine: seq), down: down, usagePage: page, usage: usage)
            case .button(let seq, let button, let down):
                guard (hello?.buttons ?? []).contains(button.name) else { return nil }
                if down { v.buttonsDown.insert(button.rawValue) } else { guard v.buttonsDown.remove(button.rawValue) != nil else { return nil } }
                return .button(sequence: nextSequence(v, mine: seq), button: button, down: down)
            default:
                return nil
            }
        }
    }

    /// Cancels a leaving viewer's fingers and releases its keys and buttons.
    private func release(_ v: ShareRelayViewer) {
        var messages: [DisplayInput] = []
        lock.withLock {
            let mine = slots.filter { $0.value.viewer == v.id }
            if !mine.isEmpty {
                var out = mine.map { TouchContact(finger: $0.key, phase: .cancelled, x: $0.value.x, y: $0.value.y) }
                for k in mine.keys { slots[k] = nil }
                out += slots.map { TouchContact(finger: $0.key, phase: .moved, x: $0.value.x, y: $0.value.y) }
                upSequence &+= 1
                messages.append(.touch(sequence: upSequence, contacts: out.sorted { $0.finger < $1.finger }))
            }
            for k in v.keysDown.sorted() {
                upSequence &+= 1
                messages.append(.key(sequence: upSequence, down: false, usagePage: 7, usage: k))
            }
            for b in v.buttonsDown.sorted() {
                guard let button = DisplayButton(rawValue: b) else { continue }
                upSequence &+= 1
                messages.append(.button(sequence: upSequence, button: button, down: false))
            }
            v.fingers = [:]
            v.keysDown = []
            v.buttonsDown = []
        }
        for m in messages { sendUpstream(.input(m)) }
    }
}
