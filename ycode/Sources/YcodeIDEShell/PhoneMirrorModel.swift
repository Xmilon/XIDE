// XIDE: the live iPhone beside the editor, where Xcode shows previews. It is
// the user's real iPhone, through xide-phone; not a simulator.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import YcodeAppleID
import YcodeDeviceModel
import YcodeRemoteViewer
import YcodeSubprocess

@MainActor
@Observable
public final class PhoneMirrorModel {
    public enum State: Equatable, Sendable {
        case off, checking, connecting, live
        case needsSetup
        case failed(String)
    }

    public private(set) var isShown = false
    public private(set) var state: State = .off
    public private(set) var picture: DeviceScreenPicture?
    public private(set) var info: PhoneInfo?
    public private(set) var layout = PhoneMirrorModel.layout(width: 300, height: 600, density: 1)
    /// Pictures shown, for the driver's measurements.
    @ObservationIgnored public private(set) var frames = 0

    @ObservationIgnored let environment: [String: String]
    @ObservationIgnored private var server: Process?
    @ObservationIgnored private let serverInput = Pipe()
    @ObservationIgnored private var stream: PhoneStream?
    @ObservationIgnored private var touches: AsyncStream<String>.Continuation?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var resize: Task<Void, Never>?
    /// Decoders that ended before they gave a picture, in a row.
    @ObservationIgnored private var failedDecoders = 0

    /// The one-time setup, shown in the panel until it is done.
    public let setup: PhoneSetupRunner

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
        setup = PhoneSetupRunner(environment: environment)
        setup.onFinish = { [weak self] in if self?.isShown == true { self?.connect() } }
    }

    /// `XIDE_PHONE_URL` names a server that already runs (tests); else xide-phone's on its own port.
    var address: URL { environment["XIDE_PHONE_URL"].flatMap(URL.init(string:)) ?? URL(string: "http://127.0.0.1:7310")! }
    var usesGivenServer: Bool { environment["XIDE_PHONE_URL"]?.isEmpty == false }

    static func layout(width: Double, height: Double, density: Double) -> ViewerLayout {
        // The nearest phone Ycode draws; the picture is the real one.
        ViewerLayout(geometry: DeviceFrameGeometry(spec: .iPhone18Pro, bezels: true), mode: .fit, windowWidth: width, windowHeight: height,
                     pixelDensity: density, controls: false)
    }

    /// The open step of the iPhone guide; nil while the guide is closed.
    public var guide: PhoneGuide?

    /// Opens the guide at what the setup waits for (Help ▸ iPhone Guide).
    public func showGuide() {
        if !isShown { show() }
        guide = PhoneGuide(for: setup.setup?.current ?? (setup.setup == nil ? .system : nil), phone: setup.setup?.facts.phone ?? .none)
    }

    public func toggle() { if isShown { hide() } else { show() } }

    public func show() {
        isShown = true
        connect()
    }

    public func hide() {
        isShown = false
        guide = nil
        disconnect()
        state = .off
        if let s = server, s.isRunning { ChildSignals.send(SIGTERM, to: s.processIdentifier) }
        server = nil
    }

    /// Checks the setup, starts the server when none answers, and connects.
    public func connect() {
        disconnect()
        state = .checking
        failedDecoders = 0
        work = Task { [weak self] in await self?.run() }
    }

    /// The first project ever opened shows the setup, unless nothing is missing.
    public func offerSetup(defaults: UserDefaults) {
        let key = "XIDE.offeredPhoneSetup"
        guard !defaults.bool(forKey: key), environment["OV_PLATFORM"] != "headless" else { return }
        defaults.set(true, forKey: key)
        let environment = environment
        Task { [weak self] in
            let s = await Task.detached { PhoneSetup.check(environment: environment) }.value
            if s.current != nil { self?.show() }
        }
    }

    private func disconnect() {
        work?.cancel()
        resize?.cancel()
        stream?.stop()
        stream = nil
        touches?.finish()
        touches = nil
        picture = nil
    }

    private func run() async {
        let env = environment
        var udid = ""
        if !usesGivenServer {
            let setup = await Task.detached { PhoneSetup.check(environment: env) }.value
            guard !Task.isCancelled else { return }
            if setup.current != nil {
                self.setup.show(setup)
                state = .needsSetup
                return
            }
            if case .ready(let id) = setup.facts.phone { udid = id }
        }
        state = .connecting
        if await fetchInfo() == nil, !usesGivenServer, server?.isRunning != true { startServer(udid) }
        for _ in 0..<60 {   // after a restart of the iPhone it first downloads and loads Apple's developer image
            guard !Task.isCancelled else { return }
            if let i = await fetchInfo(), i.device != nil {
                guard !Task.isCancelled else { return }
                info = i
                openInput()
                openStream()
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        if !Task.isCancelled { state = .failed("The iPhone did not answer. Unlock it, check the cable, then try again.") }
    }

    private func fetchInfo() async -> PhoneInfo? {
        var r = URLRequest(url: address)
        r.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: r) else { return nil }
        return try? JSONDecoder().decode(PhoneInfo.self, from: data)
    }

    private func startServer(_ udid: String) {
        guard let tool = PhoneRun.phoneTool(environment) else { return }   // the setup check needs it too
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["serve", udid, "\(address.port ?? 7310)"]
        p.standardInput = serverInput   // it closes when XIDE ends, however that happens, and the server ends with it
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.runWithSignalsUnblocked(); server = p } catch { state = .failed("XIDE's phone helper did not start: \(error.localizedDescription)") }
    }

    // MARK: Picture

    public func setCanvas(width: Double, height: Double, density: Double) {
        let l = Self.layout(width: width, height: height, density: density)
        guard l != layout else { return }
        layout = l
        guard stream != nil else { return }
        resize?.cancel()
        resize = Task { [weak self] in   // the decoder scales: a new size is a new decoder, once the drag rests
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { self?.openStream() }
        }
    }

    private func openStream() {
        guard let info, let tool = PhoneRun.phoneTool(environment) else { state = .failed("XIDE's phone helper, xide-phone, is missing."); return }
        stream?.stop()
        let s = PhoneStream()
        stream = s
        let w = max(2, Int((layout.screen.width * layout.pixelDensity).rounded())), h = max(2, Int((layout.screen.height * layout.pixelDensity).rounded()))
        do {
            try s.start(server: address, tool: tool, info: info, width: w, height: h,
                        onPicture: { [weak self] in Task { @MainActor in self?.pictureArrived(s) } },
                        onEnd: { [weak self] end in Task { @MainActor in self?.ended(s, end) } })
        } catch { state = .failed("XIDE's phone helper did not start: \(error.localizedDescription)") }
    }

    /// Pictures that came while XIDE was busy are gone: only the newest shows.
    private func pictureArrived(_ s: PhoneStream) {
        guard s === stream, let p = s.take() else { return }
        failedDecoders = 0
        picture = p
        frames += 1
        if state != .live { state = .live }
    }

    private func ended(_ s: PhoneStream, _ end: PhoneStream.End) {
        guard s === stream else { return }
        // A new connection makes the server ask the iPhone for a key frame, which a new decoder needs.
        if end == .decoder, failedDecoders < 3 {
            failedDecoders += 1
            openStream()
            return
        }
        disconnect()
        state = .failed("The connection to the iPhone ended.")
    }

    // MARK: Touches

    private func openInput() {
        var parts = URLComponents(url: address, resolvingAgainstBaseURL: false)!
        parts.scheme = "ws"
        parts.path = "/input"
        let url = parts.url!
        touches?.finish()
        let (messages, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(64))
        touches = continuation
        sendSound()
        Task.detached {
            guard let s = try? await AnisetteWebSocket.open(url) else { return }
            for await m in messages { do { try await s.send(text: m) } catch { break } }
            s.close()   // the server lifts a finger that is still down
        }
    }

    public enum Touch: String, Sendable { case down, move, up }

    /// A canvas point as the server's 0…1 position; nil outside the screen for a new touch.
    static func position(x: Double, y: Double, in s: ViewerRect, clamped: Bool) -> (x: Double, y: Double)? {
        guard s.width > 0, s.height > 0, clamped || s.contains(x, y) else { return nil }
        return (min(1, max(0, (x - s.x) / s.width)), min(1, max(0, (y - s.y) / s.height)))
    }

    @discardableResult
    public func touch(_ t: Touch, x: Double, y: Double) -> Bool {
        if t == .down { onUserTouch?(false) }
        guard state == .live, let p = Self.position(x: x, y: y, in: layout.screen, clamped: t != .down) else { return false }
        touches?.yield(String(format: "{\"t\":\"%@\",\"x\":%.4f,\"y\":%.4f}", t.rawValue, p.x, p.y))
        return true
    }

    /// Called when the user touches the panel (true: a key button), before
    /// anything is sent: agent mode pauses here, also when the server would
    /// drop the touch.
    @ObservationIgnored public var onUserTouch: ((_ isKey: Bool) -> Void)?

    /// The iPhone's sound on this computer; the helper plays it while the panel is open.
    public var isMuted = false { didSet { sendSound() } }
    private func sendSound() { touches?.yield("{\"t\":\"sound\",\"on\":\(!isMuted)}") }

    /// "home", "lock", "volup" or "voldown".
    public func press(_ key: String) { onUserTouch?(true); if state == .live { touches?.yield("{\"t\":\"key\",\"k\":\"\(key)\"}") } }
}
