// xide-ios: iPhone apps without xtool, for XIDE on Windows. It takes the same
// words as xtool and prints its stages the same way ("[Signing]"), so the IDE
// reads both alike.

import Foundation
import YcodeIOSKit
import YcodeSubprocess

#if os(Windows)
WindowsEnvironment.adopt()
#endif

@Sendable func say(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let usage = """
    xide-ios dev build [--configuration debug|release]   build the package in this folder to xtool/<name>.app
    xide-ios install --udid UDID APP                     sign an .app folder or .ipa and put it on the iPhone
    xide-ios devices                                     the iPhones on the cable
    xide-ios sdk install XCODE.xip                       take the iPhone SDK out of a downloaded Xcode
    xide-ios sdk status                                  the version of the iPhone SDK
    """

var arguments = Array(CommandLine.arguments.dropFirst())

func phone() -> String {
    guard let tool = AppInstaller.phoneTool() else { fail("XIDE's phone helper, xide-phone, is missing. Install XIDE again.") }
    return tool
}

/// Takes "--name value" out of the arguments.
@MainActor func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    defer { arguments.removeSubrange(i...i + 1) }
    return arguments[i + 1]
}

do {
    arguments.removeAll { $0 == "--no-wait" }   // xtool's; this never waits
    let configuration = option("--configuration"), udid = option("--udid")
    let sdk = IPhoneSDK.standard()
    switch arguments {
    case ["dev", "build"]:
        guard [nil, "debug", "release"].contains(configuration) else { fail(usage) }
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let app = try AppBuilder(folder: folder, release: configuration == "release", sdk: sdk, tools: IOSTools.find()).build(say: say)
        say("Built \(app.path)")
    case let a where a.count == 2 && a[0] == "install":
        guard let udid else { fail(usage) }
        try await AppInstaller(signer: .user(), phone: phone()).install(URL(fileURLWithPath: a[1]), udid: udid, say: say)
        say("Installed")
    case ["devices"]:
        for line in try Subprocess.run(phone(), ["devices"], timeout: 30).stdoutText.split(whereSeparator: \.isNewline) {
            let part = line.split(separator: "\t")
            if part.count == 2 { say("\(part[0]) [usb]: \(part[1])") }
        }
    case let a where a.count == 3 && a.starts(with: ["sdk", "install"]):
        guard let swift = SearchPath.find("swift", environment: IOSTools.searchEnvironment()) else { fail("Swift was not found. Install it first.") }
        try sdk.install(from: URL(fileURLWithPath: a[2]), swift: swift, say: say)
        say("Installed the iPhone SDK \(sdk.version ?? "")")
    case ["sdk", "status"]:
        guard sdk.isInstalled, let v = sdk.version else { fail("The iPhone SDK is not installed.") }
        say(v)
    default: fail(usage)
    }
} catch { fail("\(error)") }
