import Foundation
import Testing
@testable import YcodeIDEShell

@MainActor
struct PhoneSetupTests {
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @Test func readsWhatTheIPhoneSays() {
        func phone(_ s: String) -> (PhoneSetup.Phone, Bool) { var f = PhoneSetup.Facts(); PhoneSetup.read(s, into: &f); return (f.phone, f.hasXLauncher) }
        #expect(phone("") == (.none, false))
        #expect(phone("A\tuntrusted\t-\n") == (.untrusted, false))
        #expect(phone("A\tdeveloper-off\t-\nB\tuntrusted\t-\n") == (.developerOff, false))
        #expect(phone("A\tuntrusted\t-\nB\tready\tXTL-1.com.example.XLauncher\n") == (.ready(udid: "B"), true))
        #expect(phone("B\tready\t-\n") == (.ready(udid: "B"), false))
    }

    @Test func versionsAndSystems() {
        #expect(PhoneSetup.isNewEnough("xtool 1.26.0") && PhoneSetup.isNewEnough("xtool 2.0.0-beta.5") && !PhoneSetup.isNewEnough("xtool 1.24.0") && !PhoneSetup.isNewEnough(nil))
        #expect(SetupTools.swiftPlatform(osRelease: "ID=ubuntu\nVERSION_ID=\"24.04\"\n") == "ubuntu24.04")
        #expect(SetupTools.swiftPlatform(osRelease: "NAME=\"Arch Linux\"\nID=arch\n") == "ubi9")
        #expect(SetupTools.swiftURL(platform: "ubuntu24.04")?.path.hasPrefix("/swift-6.4.3-release/ubuntu2404") == true)
        #expect(SetupTools.systemInstall { $0 == "dnf" }?.first == "dnf" && SetupTools.systemInstall { _ in false } == nil)
    }

    #if os(Windows)
    @Test func oneQuestionCoversAllPrograms() {
        let two = [SetupTools.Package(arguments: ["A.B", "--override", "--quiet --wait"], text: ""), SetupTools.llvm]
        let command = SetupTools.command(two, winget: "C:/Users/a b/winget.exe")
        #expect(command.hasPrefix(#"/d /s /c ""C:\Users\a b\winget.exe" install -e --id A.B --override "--quiet --wait" --silent "#) && command.hasSuffix("\""))
        #expect(command.components(separatedBy: " && ").count == 2)
    }
    #endif

    #if !os(Windows)   // the path of the Linux setup
    @Test func pathPutsItsOwnXtoolFirstAndSwiftLast() {
        let e = ["PATH": "/a:/b", "HOME": "/h"], once = SetupTools.path(e)
        #expect(once == "/h/.local/share/xide/tools/bin:/a:/b:/h/.local/share/xide/tools/swift/usr/bin")
        #expect(SetupTools.path(e.merging(["PATH": once]) { $1 }) == once)
    }
    #endif

    @Test func findsOnlyAWholeXcode() throws {
        let d = try folder()
        defer { try? FileManager.default.removeItem(at: d) }
        func file(_ n: String, age: Double, _ text: String = "x") throws {
            try text.write(to: d.appendingPathComponent(n), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: d.appendingPathComponent(n).path)
        }
        try file("Xcode_27.xip.crdownload", age: 60)
        try file("Xcode_new.xip", age: 1)          // still written
        try file("Xcode_ff.xip", age: 60, "")      // Firefox's placeholder
        try file("Xcode_ff.k3.xip.part", age: 60)
        #expect(SetupTools.xcode(in: d.path) == nil)
        try file("Xcode_27.2.xip", age: 60)
        #expect(SetupTools.xcode(in: d.path)?.hasSuffix("/Xcode_27.2.xip") == true)
        try file("Xcode_27.2.aea", age: 60)
        #expect(!SetupTools.hasOnlyAEA(in: d.path))
        for n in try FileManager.default.contentsOfDirectory(atPath: d.path) where n.contains(".xip") { try FileManager.default.removeItem(at: d.appendingPathComponent(n)) }
        #expect(SetupTools.hasOnlyAEA(in: d.path) && SetupTools.xcode(in: d.path) == nil)
    }

    /// Steps the runner cannot do itself are asked for once, then waited for.
    @Test func waitsForTheUserAndFinishes() async throws {
        let d = try folder()
        defer { try? FileManager.default.removeItem(at: d) }
        let r = PhoneSetupRunner(environment: ["HOME": d.path, "PATH": d.path + "/bin"])
        r.pause = 0.01
        let looks = Counter()
        r.check = { _ in
            let n = looks.next()
            var f = PhoneSetup.Facts()
            (f.hasSystem, f.hasSwift, f.hasXtool) = (true, true, true)
            (f.hasSDK, f.isSignedIn, f.hasXLauncher) = (n > 5, n > 10, n > 15)
            if n > 15 { f.phone = .ready(udid: "U") }
            return PhoneSetup(facts: f)
        }
        var opened: [URL] = [], finished = false
        r.openLink = { opened.append($0) }
        r.onFinish = { finished = true }
        r.start()
        for _ in 0..<300 where !finished { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(finished && !r.isRunning && !r.hasFailed)
        #expect(opened.count == 1 && opened.first?.host == "developer.apple.com")
        #expect(r.signIn.isShown)
    }

    /// Live: `XIDE_SETUP_DOWNLOAD=<empty folder>` really downloads xtool and Swift
    /// (5 GB on disk for a while) into it and runs them.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["XIDE_SETUP_DOWNLOAD"] != nil))
    func downloadsXtoolAndSwift() async throws {
        let d = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["XIDE_SETUP_DOWNLOAD"]))
        let r = PhoneSetupRunner(environment: ["HOME": d.path, "PATH": "/usr/bin:/bin"])
        let swift = SetupTools.folder(["HOME": d.path]) + "/swift/usr/bin/swift"
        r.check = { e in
            var f = PhoneSetup.Facts()
            (f.hasSystem, f.hasSDK, f.isSignedIn, f.hasXLauncher, f.phone) = (true, true, true, true, .ready(udid: "U"))
            f.hasSwift = PackageBuildEngine.run([swift, "--version"])?.contains("6.4.3") == true
            f.hasXtool = PhoneSetup.isNewEnough(ShellToolchain.locate("xtool", environment: e).flatMap { PackageBuildEngine.run([$0, "--version"]) })
            return PhoneSetup(facts: f)
        }
        r.start()
        var seen = 0.0
        while r.isRunning || r.setup == nil { seen = max(seen, r.progress ?? 0); try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(!r.hasFailed && r.note == "" && r.setup?.current == nil)
        #expect(seen > 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: SetupTools.folder(["HOME": d.path])) .sorted() == ["bin", "swift"])
    }
}

@MainActor
struct XIDEUpdateTests {
    @Test func onlyANewerReleaseCounts() {
        #expect(XIDEUpdate.isNewer("v0.10.0", than: "0.9.1") && !XIDEUpdate.isNewer("0.1.0", than: "0.1.0") && !XIDEUpdate.isNewer("0.1.0", than: "0.2"))
        #expect(XIDEUpdate.version(in: Data(#"{"tag_name":"v2.0.0"}"#.utf8), newerThan: "0.1.0") == "2.0.0")
        #expect(XIDEUpdate.version(in: Data(#"{"message":"Not Found"}"#.utf8), newerThan: "0.1.0") == nil)
    }

    @Test func onlyAnInstalledCopyUpdatesItself() {
        #if os(Windows)
        let e = ["LOCALAPPDATA": "C:\\Users\\x\\AppData\\Local"]
        #expect(XIDEUpdate.isInstalled(URL(fileURLWithPath: "C:/Users/x/AppData/Local/XIDE/app/bin"), environment: e))
        #else
        let e = ["XDG_DATA_HOME": "/h/data"]
        #expect(XIDEUpdate.isInstalled(URL(fileURLWithPath: "/h/data/xide/app/bin"), environment: e))
        #endif
        #expect(!XIDEUpdate.isInstalled(URL(fileURLWithPath: "/home/x/XIDE/ycode/.build/debug"), environment: e))
    }
}

struct PhoneGuideTests {
    @Test func opensAtWhatTheSetupWaitsFor() {
        #expect(PhoneGuide(for: .account, phone: .none) == .account && PhoneGuide(for: .sdk, phone: .none) == .xcode)
        #expect(PhoneGuide(for: .iphone, phone: .untrusted) == .connect && PhoneGuide(for: .iphone, phone: .developerOff) == .developerMode)
        #expect(PhoneGuide(for: nil, phone: .ready(udid: "U")) == .run)
    }

    @Test func everyStepSaysWhatToDo() {
        #expect(PhoneGuide.allCases.allSatisfy { !$0.steps.isEmpty })
        #expect(PhoneGuide.allCases.flatMap(\.links).allSatisfy { $0.url.scheme == "https" })
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}
