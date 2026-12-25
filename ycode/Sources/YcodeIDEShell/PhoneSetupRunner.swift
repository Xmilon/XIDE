// XIDE: the one-time setup. One button downloads and installs everything, on
// the PC and on the iPhone, and waits by itself where only the user can go on:
// Apple's download and sign-in, and the iPhone's own questions.

import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
#if os(Windows)
import YcodeIOSKit
#endif
import YcodeSubprocess

/// Where the setup keeps its tools, for this user only.
public enum SetupTools {
    static let xtoolVersion = "1.26.0", swiftVersion = "6.4.3"
    static let xtoolSHA256 = ["x86_64": "1db531d39dcc96e18d7365b990f4803b896b20bbb5c2b4c9aac4da860460f26d",
                              "aarch64": "81075219339d1dc766dee6f1317bfd2713db6c2ea1642bf6e26943491a0f7616"]
    #if arch(arm64)
    static let arch = "aarch64"
    #else
    static let arch = "x86_64"
    #endif

    public static func folder(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        (environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? (environment["HOME"] ?? NSHomeDirectory()) + "/.local/share") + "/xide/tools"
    }

    /// PATH with the setup's tools: its xtool comes first, because it is
    /// there only when the user's was missing or too old; its Swift last.
    static func path(_ environment: [String: String]) -> String {
        #if os(Windows)
        return SearchPath.folders(environment).joined(separator: ";")   // winget puts what it installs on the path
        #else
        let tools = folder(environment), old = environment["PATH"] ?? "/usr/bin:/bin"
        let parts = old.split(separator: ":").map(String.init).filter { !$0.hasPrefix(tools) }
        return ([tools + "/bin"] + parts + [tools + "/swift/usr/bin"]).joined(separator: ":")
        #endif
    }

    /// Makes the tools known to XIDE and to everything it starts.
    public static func adopt() {
        #if !os(Windows)
        let environment = ProcessInfo.processInfo.environment
        setenv("PATH", path(environment), 1)
        // xtool is an AppImage; without FUSE it has to unpack itself.
        if !FileManager.default.fileExists(atPath: "/dev/fuse") { setenv("APPIMAGE_EXTRACT_AND_RUN", "1", 1) }
        #endif
    }

    /// swift.org's download for a system (`/etc/os-release`). Red Hat's is the
    /// one for systems swift.org does not name: it needs the oldest libraries.
    static func swiftPlatform(osRelease: String) -> String {
        var v: [String: String] = [:]
        for line in osRelease.split(separator: "\n") {
            let p = line.split(separator: "=", maxSplits: 1)
            if p.count == 2 { v[String(p[0])] = p[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        }
        let name = (v["ID"] ?? "") + (v["VERSION_ID"] ?? "")
        return ["ubuntu22.04", "ubuntu24.04", "ubuntu26.04", "debian12", "debian13", "fedora41"].contains(name) ? name : "ubi9"
    }

    static func swiftURL(platform: String) -> URL? {
        let suffix = arch == "aarch64" ? "-aarch64" : ""
        let folder = platform.replacingOccurrences(of: ".", with: "") + suffix
        let version = "swift-\(swiftVersion)-RELEASE"
        return URL(string: "https://download.swift.org/swift-\(swiftVersion)-release/\(folder)/\(version)/\(version)-\(platform)\(suffix).tar.gz")
    }

    /// The command that installs usbmuxd, tesseract (reads the iPhone's screen
    /// for the agent) and what Swift needs, as the
    /// administrator, by the package manager there is. Tried on bare Arch,
    /// Fedora 43 and Ubuntu 24.04; zypper's list is not tried.
    static func systemInstall(_ has: (String) -> Bool) -> [String]? {
        if has("pacman") { return ["pacman", "-S", "--needed", "--noconfirm", "usbmuxd", "gcc", "git", "ncurses", "libxml2-legacy", "sqlite", "curl", "tesseract", "tesseract-data-eng"] }
        if has("apt-get") { return ["apt-get", "install", "-y", "usbmuxd", "g++", "git", "libncurses-dev", "libxml2-dev", "libsqlite3-dev", "libcurl4-openssl-dev", "tesseract-ocr"] }
        if has("dnf") { return ["dnf", "install", "-y", "usbmuxd", "gcc-c++", "git-core", "ncurses-libs", "libxml2", "sqlite-libs", "libcurl", "tesseract"] }
        if has("zypper") { return ["zypper", "--non-interactive", "install", "usbmuxd", "gcc-c++", "git-core", "libncurses6", "libxml2-2", "libsqlite3-0", "libcurl4", "tesseract-ocr", "tesseract-ocr-traineddata-english"] }
        return nil
    }

    static let libraryFolders = ["/usr/lib64", "/usr/lib", "/usr/lib/\(arch)-linux-gnu", "/lib64", "/lib/\(arch)-linux-gnu"]
    static func library(_ name: String) -> String? {
        libraryFolders.lazy.map { $0 + "/" + name }.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// usbmuxd, and for a Swift that is still to come the compiler and libraries it needs.
    static func hasSystemPackages(hasSwift: Bool, environment: [String: String]) -> Bool {
        // (Distributions put daemons in sbin, which is not always in PATH.)
        guard ["/usr/bin", "/usr/sbin", "/usr/local/sbin", "/sbin"].contains(where: { FileManager.default.isExecutableFile(atPath: $0 + "/usbmuxd") }) else { return false }
        guard ShellToolchain.locate("tesseract", environment: environment) != nil else { return false }
        return hasSwift || (["gcc", "git"].allSatisfy { ShellToolchain.locate($0, environment: environment) != nil }
            && ["libncursesw.so.6", "libsqlite3.so.0"].allSatisfy { library($0) != nil }
            && ["libxml2.so.2", "libxml2.so.16"].contains { library($0) != nil })
    }

    /// The Xcode the user downloaded: the newest whole `Xcode*.xip`. A browser
    /// that still writes it keeps a part file beside it, or it still grows.
    static func xcode(in folder: String, now: Date = Date()) -> String? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { n in
            n.hasPrefix("Xcode") && n.hasSuffix(".xip") && !names.contains { $0 != n && $0.hasPrefix(n.dropLast(4)) && $0.hasSuffix(".part") }
        }.compactMap { n -> (String, Date)? in
            guard let a = try? fm.attributesOfItem(atPath: folder + "/" + n), let date = a[.modificationDate] as? Date,
                  (a[.size] as? Int ?? 0) > 0, now.timeIntervalSince(date) > 5 else { return nil }
            return (folder + "/" + n, date)
        }.max { $0.1 < $1.1 }?.0
    }

    /// Xcode as the archive that only a Mac opens, and not as a `.xip`.
    static func hasOnlyAEA(in folder: String) -> Bool {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("Xcode") }
        return names.contains { $0.hasSuffix(".aea") } && !names.contains { $0.contains(".xip") }
    }

    static func downloads(_ environment: [String: String]) -> String {
        #if os(Windows)
        if let folder = WindowsTools.downloads { return folder }
        #endif
        let home = environment["HOME"] ?? NSHomeDirectory()
        let config = (environment["XDG_CONFIG_HOME"] ?? home + "/.config") + "/user-dirs.dirs"
        let line = (try? String(contentsOfFile: config, encoding: .utf8))?.split(separator: "\n").first { $0.hasPrefix("XDG_DOWNLOAD_DIR=") }
        return line?.split(separator: "\"").last.map { $0.replacingOccurrences(of: "$HOME", with: home) } ?? home + "/Downloads"
    }
}

@MainActor
@Observable
public final class PhoneSetupRunner {
    public private(set) var setup: PhoneSetup?
    public private(set) var isRunning = false
    /// What it does now, or what went wrong.
    public private(set) var note = ""
    public private(set) var hasFailed = false
    /// 0 to 1 during a download.
    public private(set) var progress: Double?

    /// The sign-in card, over the whole window.
    public let signIn: XtoolSignIn

    /// Opens Apple's page. The app sets it.
    @ObservationIgnored public var openLink: (URL) -> Void = { _ in }
    /// Everything is there.
    @ObservationIgnored public var onFinish: () -> Void = {}

    nonisolated static let xcodePage = URL(string: "https://developer.apple.com/download/all/?q=Xcode%2027.2")
    static let launcher = URL(string: "https://github.com/Xmilon/XLauncher/releases/latest/download/XLauncher.ipa")

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored let commands: PhoneRun
    @ObservationIgnored let environment: [String: String]
    @ObservationIgnored var check: @Sendable ([String: String]) -> PhoneSetup = { PhoneSetup.check(environment: $0) }
    /// Seconds between looks at what the user does.
    @ObservationIgnored var pause = 3.0

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment.merging(["PATH": SetupTools.path(environment)]) { $1 }
        commands = PhoneRun(environment: self.environment)
        commands.patience = .infinity
        signIn = XtoolSignIn(environment: self.environment)
        signIn.onSignedIn = { [weak self] in Task { _ = await self?.look() } }
    }

    public func show(_ s: PhoneSetup) { if !isRunning { setup = s } }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        hasFailed = false
        note = ""
        work = Task { [weak self] in await self?.run() }
    }

    public func stop() {
        work?.cancel()
        commands.stop()
        end("")
    }

    private func end(_ text: String, failed: Bool = false) {
        isRunning = false
        progress = nil
        note = text
        hasFailed = failed
    }

    private func look() async -> PhoneSetup {
        let environment = environment, check = check
        let s = await Task.detached { check(environment) }.value
        setup = s
        return s
    }

    private func run() async {
        // What the user was already asked, once each.
        var asked: Set<PhoneSetup.Step> = []
        while !Task.isCancelled {
            let s = await look()
            guard !Task.isCancelled else { return }
            guard let step = s.current else {
                end("")
                onFinish()
                return
            }
            do {
                switch step {
                case .system: try await installSystemPackages()
                case .swift: try await installSwift()
                case .xtool: try await installXtool()
                case .sdk:
                    if let xip = SetupTools.xcode(in: SetupTools.downloads(environment)) {
                        try await tool(["xtool", "sdk", "install", xip], "Preparing the iOS SDK. This takes a while.")
                    } else {
                        if asked.insert(.sdk).inserted, let page = Self.xcodePage { openLink(page) }
                        try await wait(SetupTools.hasOnlyAEA(in: SetupTools.downloads(environment))
                            ? "The Xcode file in your Downloads folder is an .aea file. XIDE needs the .xip file."
                            : "Waiting for Xcode in your Downloads folder")
                        continue
                    }
                case .account:
                    if asked.insert(.account).inserted { signIn.open() }
                    try await wait("Waiting for your sign-in")
                    continue
                case .iphone:
                    #if os(Windows)
                    if asked.insert(.iphone).inserted { await openAppleDevices() }
                    #endif
                    try await wait("Waiting for the iPhone")
                    continue
                case .xlauncher:
                    if case .ready(let udid) = s.facts.phone { try await installLauncher(udid) }
                }
            } catch is CancellationError {
                return
            } catch PhoneRun.Failure.stopped {
                return
            } catch PhoneRun.Failure.message(let why) {
                if !Task.isCancelled { end(why, failed: true) }
                return
            } catch {
                if !Task.isCancelled { end(error.localizedDescription, failed: true) }
                return
            }
            guard !Task.isCancelled else { return }
            // A step that ran and still is not done would run for ever.
            let after = await look()
            guard after.isDone(step) else {
                if !Task.isCancelled { end("\(PhoneSetup.title(step)) was installed, but does not work here.", failed: true) }
                return
            }
        }
    }

    func say(_ text: String) { note = text }

    private func wait(_ text: String) async throws {
        note = text
        try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
    }

    func tool(_ args: [String], _ text: String) async throws {
        note = text
        guard let path = args[0].isAbsolutePath ? args[0] : args[0] == "xtool" ? XtoolBuild.tool(environment) : ShellToolchain.locate(args[0], environment: environment) else {
            throw PhoneRun.Failure.message("\(args[0]) was not found in PATH.")
        }
        try await commands.once([path] + args.dropFirst(), failure: "This step did not work:") { [weak self] in self?.note = $0 }
    }

    // MARK: Steps

    #if !os(Windows)
    private func installSystemPackages() async throws {
        let environment = environment
        guard let command = SetupTools.systemInstall({ ShellToolchain.locate($0, environment: environment) != nil }) else {
            throw PhoneRun.Failure.message("XIDE does not know this system's package manager. Install usbmuxd, a C++ compiler and git with it, then try again.")
        }
        try await tool(["pkexec"] + command, "Installing system packages")
    }

    private func installXtool() async throws {
        let bin = SetupTools.folder(environment) + "/bin"
        guard let url = URL(string: "https://github.com/xtool-org/xtool/releases/download/\(SetupTools.xtoolVersion)/xtool-\(SetupTools.arch).AppImage") else { return }
        let file = try await download(url, "Downloading xtool")
        defer { try? FileManager.default.removeItem(at: file) }
        guard try Self.sha256(file) == SetupTools.xtoolSHA256[SetupTools.arch] else {
            throw PhoneRun.Failure.message("The download of xtool is damaged or was changed. Nothing was installed. Try again.")
        }
        try Self.place(file, at: bin + "/xtool")
    }

    private func installSwift() async throws {
        let platform = SetupTools.swiftPlatform(osRelease: (try? String(contentsOfFile: "/etc/os-release", encoding: .utf8)) ?? "")
        guard let url = SetupTools.swiftURL(platform: platform) else { return }
        // shortcut: trusted by HTTPS from swift.org alone, as swift.org publishes no checksum; check its PGP signature once gpg can be counted on.
        let file = try await download(url, "Downloading Swift")
        defer { try? FileManager.default.removeItem(at: file) }
        let folder = SetupTools.folder(environment), new = folder + "/swift.new"
        try? FileManager.default.removeItem(atPath: new)
        try FileManager.default.createDirectory(atPath: new, withIntermediateDirectories: true)
        try await tool(["tar", "-xzf", file.path, "-C", new, "--strip-components=1"], "Unpacking Swift")
        // Arch has ncurses only under its wide-character name; the two are compatible for what Swift uses.
        if SetupTools.library("libncurses.so.6") == nil, let wide = SetupTools.library("libncursesw.so.6") {
            try FileManager.default.createSymbolicLink(atPath: new + "/usr/lib/swift/linux/libncurses.so.6", withDestinationPath: wide)
        }
        try? FileManager.default.removeItem(atPath: folder + "/swift")
        try FileManager.default.moveItem(atPath: new, toPath: folder + "/swift")
    }
    #endif

    private func installLauncher(_ udid: String) async throws {
        guard let url = Self.launcher else { return }
        let file = try await download(url, "Downloading XLauncher")
        // xtool goes by the file's ending.
        let ipa = file.deletingLastPathComponent().appendingPathComponent("XLauncher-\(UUID().uuidString).ipa")
        try FileManager.default.moveItem(at: file, to: ipa)
        defer { try? FileManager.default.removeItem(at: ipa) }
        try await tool(["xtool", "install", "--udid", udid, ipa.path], "Installing XLauncher on the iPhone")
    }

    // MARK: Files

    /// Downloads to a file in the tools' folder, with progress.
    func download(_ url: URL, _ text: String) async throws -> URL {
        note = text
        progress = 0
        defer { progress = nil }
        let folder = URL(fileURLWithPath: SetupTools.folder(environment))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("download-\(UUID().uuidString)")
        let transfer = Transfer(to: target) { [weak self] f in Task { @MainActor in if self?.progress != nil { self?.progress = f } } }
        try await transfer.run(url)
        return target
    }

    nonisolated static func sha256(_ file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hash = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hash.update(data: d) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Puts a program in place in one step, so a half-written one never runs.
    static func place(_ file: URL, at path: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        guard rename(file.path, path) == 0 else { throw PhoneRun.Failure.message("\(path) cannot be written.") }
    }
}

/// One download, written to its file as it arrives. (Foundation's own download
/// task keeps the file in /tmp, which is memory on many systems.)
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let target: URL, report: @Sendable (Double) -> Void
    // The session's queue calls the delegate, one call at a time.
    private var file: FileHandle?
    private var problem: (any Error)?
    private var received: Int64 = 0, expected: Int64 = 0, said = 0.0
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, any Error>?

    init(to target: URL, report: @escaping @Sendable (Double) -> Void) { self.target = target; self.report = report }

    func run(_ url: URL) async throws {
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw PhoneRun.Failure.message("\(target.path) cannot be written.") }
        file = try FileHandle(forWritingTo: target)
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: url)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { c in
                    lock.withLock { waiter = c }
                    task.resume()
                }
            } onCancel: { task.cancel() }
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        expected = response.expectedContentLength
        if status != 200 { problem = PhoneRun.Failure.message("The download failed (\(response.url?.host ?? ""), \(status)). Try again later.") }
        completionHandler(status == 200 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil else { return }
        do { try file?.write(contentsOf: data) } catch {
            problem = error
            dataTask.cancel()
            return
        }
        received += Int64(data.count)
        let f = expected > 0 ? Double(received) / Double(expected) : 0
        if f - said >= 0.005 { said = f; report(f) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file?.close()
        let c = lock.withLock { defer { waiter = nil }; return waiter }
        if let e = problem ?? error { c?.resume(throwing: e) } else { c?.resume() }
    }
}
