// XIDE: new versions from this repository's GitHub releases. XIDE looks once at
// every start and says so once for each version; Help ▸ Check for Updates…
// installs it with the same script that installed XIDE.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import YcodeIDECore
import YcodeSubprocess

public enum XIDEUpdate {
    static let latest = URL(string: "https://api.github.com/repos/Xmilon/XIDE/releases/latest")!
    static let script = "set -e; f=$(mktemp); trap 'rm -f \"$f\"' EXIT; curl -fsSL https://raw.githubusercontent.com/Xmilon/XIDE/main/install.sh -o \"$f\"; sh \"$f\""
    static let windowsInstall = "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \"irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1 | iex; Read-Host 'Press Enter'\""
    static let announced = "XIDE.announcedUpdate"

    /// "0.10.0" is newer than "0.9.1"; a leading "v" does not count.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func numbers(_ s: String) -> [Int] { s.drop { $0 == "v" }.split(separator: ".").map { Int($0) ?? 0 } }
        return numbers(b).lexicographicallyPrecedes(numbers(a))
    }

    /// The version in GitHub's answer; nil when it is no newer than `current`.
    static func version(in answer: Data, newerThan current: String) -> String? {
        struct Release: Decodable { var tag_name: String }
        guard let tag = (try? JSONDecoder().decode(Release.self, from: answer))?.tag_name, isNewer(tag, than: current) else { return nil }
        return String(tag.drop { $0 == "v" })
    }

    enum Answer: Equatable, Sendable { case newer(String), upToDate, unreachable }

    /// (404: no release yet, or the repository is private.)
    static func look() async -> Answer {
        guard let (data, response) = try? await URLSession.shared.data(from: latest), (response as? HTTPURLResponse)?.statusCode == 200 else { return .unreachable }
        return version(in: data, newerThan: ProductIdentity.version).map(Answer.newer) ?? .upToDate
    }

    /// Whether the install script put this copy here: only that one can be replaced by it.
    static func isInstalled(_ app: URL = Bundle.main.bundleURL, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        #if os(Windows)
        let place = (environment["LOCALAPPDATA"] ?? NSHomeDirectory() + "/AppData/Local") + "/XIDE/app"
        return (app.path + "/").lowercased().hasPrefix(URL(fileURLWithPath: place).path.lowercased() + "/")
        #else
        let data = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? (environment["HOME"] ?? NSHomeDirectory()) + "/.local/share"
        return app.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: data + "/xide/app").resolvingSymlinksInPath().path + "/")
        #endif
    }
}

extension ShellAppModel {
    /// At launch: silent unless there is a version it has not named yet.
    public func announceUpdate() {
        guard XIDEUpdate.isInstalled() else { return }
        let defaults = recentProjects.defaults
        Task { [weak self] in
            guard case .newer(let v) = await XIDEUpdate.look(), defaults.string(forKey: XIDEUpdate.announced) != v, let self, notice == nil else { return }
            defaults.set(v, forKey: XIDEUpdate.announced)
            notice = ShellNotice("XIDE \(v) is out", "To install it, choose Help, Check for Updates.")
        }
    }

    /// Help ▸ Check for Updates…
    func checkForUpdates() {
        Task { [weak self] in
            switch await XIDEUpdate.look() {
            case .unreachable: self?.notice = ShellNotice("No update was found", "GitHub gave no released version of XIDE. Check the internet connection, or try again later.")
            case .upToDate: self?.notice = ShellNotice("XIDE is up to date", "You have version \(ProductIdentity.version).")
            case .newer(let v):
                guard XIDEUpdate.isInstalled() else {
                    self?.notice = ShellNotice("XIDE \(v) is out", "This copy was not installed with the install line, so it cannot update itself.")
                    return
                }
                #if os(Windows)
                // In a window of its own: a program that runs cannot be replaced, so the script waits until XIDE is closed.
                self?.notice = WindowsEnvironment.openConsole(XIDEUpdate.windowsInstall)
                    ? ShellNotice("XIDE \(v) is being installed", "Close XIDE when the other window asks for it.")
                    : ShellNotice("The update did not work", "Your version is still there. Try again later.")
                #else
                let done = await Task.detached { PackageBuildEngine.run(["/bin/sh", "-c", XIDEUpdate.script]) != nil }.value
                self?.notice = done
                    ? ShellNotice("XIDE \(v) is installed", "Close XIDE and open it again to use it.")
                    : ShellNotice("The update did not work", "Your version is still there. Try again later.")
                #endif
            }
        }
    }
}
