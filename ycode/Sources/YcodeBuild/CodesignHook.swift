import Foundation

/// Which signer swift-build's signing tasks run (specs/ide/signing.md
/// §10.2): Apple's `codesign` (`/usr/bin/codesign`, macOS) or Ycode's own
/// (`ycode codesign` in its codesign-compatible mode; macOS and Linux).
///
/// The setting is `YCODE_CODE_SIGNER` = `codesign` | `ycode`, on the
/// command line (`ycode build … YCODE_CODE_SIGNER=ycode`) or in the
/// environment. The default is `codesign` on macOS and `ycode` elsewhere.
/// With `ycode`, the hook writes a `codesign` wrapper that runs
/// `ycode codesign "$@"` and sets `CODESIGN` to it, so swift-build plans
/// the signing tasks as usual (nested code when copied, the product last,
/// `.xcent` files, the profile, the simulator's `__TEXT,__entitlements`)
/// and Ycode signs. `YCODE_SIGNING_STORE` and `YCODE_SIGNING_STORE_KEY`
/// are written into the wrapper when set, because swift-build runs tasks
/// with an environment of its own. A command line or project that sets
/// `CODESIGN` itself, and builds with `CODE_SIGNING_ALLOWED=NO`, are left
/// alone. The `ycode` binary is found like the asset compiler's
/// (`AssetCompilerHook.ycodeExecutable`).
public enum CodesignHook {
    public enum Choice: String, Sendable { case codesign, ycode }

    public static let settingName = "YCODE_CODE_SIGNER"
    public static let wrapperName = "codesign"
    /// Environment the wrapper carries into the signing task.
    public static let carriedEnvironment = ["YCODE_SIGNING_STORE", "YCODE_SIGNING_STORE_KEY", "DBUS_SESSION_BUS_ADDRESS", "XDG_DATA_HOME"]

    static func last(_ name: String, _ settings: [(String, String)]) -> String? { settings.last { $0.0 == name }?.1 }

    public static func choice(settings: [(String, String)], environment: [String: String] = ProcessInfo.processInfo.environment) -> Choice {
        if let v = last(settingName, settings) ?? environment[settingName], let c = Choice(rawValue: v.lowercased()) { return c }
        #if os(macOS)
        return .codesign
        #else
        return .ycode
        #endif
    }

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// `#!/bin/sh` that runs `ycode codesign` with every argument.
    public static func wrapperScript(ycode: String, environment: [String: String] = [:]) -> String {
        var s = "#!/bin/sh\n# Written by XIDE: the code signer swift-build runs (YCODE_CODE_SIGNER=ycode).\n"
        for k in carriedEnvironment {
            if let v = environment[k], !v.isEmpty { s += "\(k)=\(quoted(v)); export \(k)\n" }
        }
        return s + "exec \(quoted(ycode)) codesign \"$@\"\n"
    }

    /// `[("CODESIGN", <wrapper>)]`, or empty when the choice is `codesign`,
    /// `CODESIGN` is already set, signing is not allowed, or no `ycode` is found.
    public static func overrides(settings: [(String, String)], directory: URL,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> [(String, String)] {
        guard choice(settings: settings, environment: environment) == .ycode, last("CODESIGN", settings) == nil,
              last("CODE_SIGNING_ALLOWED", settings) != "NO",
              let ycode = AssetCompilerHook.ycodeExecutable(settings: settings, environment: environment) else { return [] }
        let wrapper = directory.appendingPathComponent(wrapperName)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(wrapperScript(ycode: ycode, environment: environment).utf8).write(to: wrapper, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        } catch {
            return []
        }
        return [("CODESIGN", wrapper.path)]
    }
}
