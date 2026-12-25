import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// Settings ▸ Locations ▸ iOS Apps (Linux only; docs/E2E-LINUX.md): the
/// user's own iOS Simulator SDK copy and the linker iOS builds use. Ycode
/// ships no SDK; without one an iOS build fails with an issue that points
/// here. A Linux-only element (the reference always has its SDK), so it
/// follows the HIG in the Settings window's own row style.
struct IOSSDKSettingsSection: View {
    @State private var developer = UserDefaults.standard.string(forKey: ShellIOSSDK.developerKey) ?? ""
    @State private var linker = UserDefaults.standard.string(forKey: ShellIOSSDK.linkerKey) ?? ""
    @State private var status = ""

    var body: some View {
        #if os(Linux)
        SettingsSection("iOS Apps", content: {
            SettingsRow("iOS Simulator SDK", help: "Your own copy: a folder with Platforms/iPhoneSimulator.platform and Toolchains/XcodeDefault.xctoolchain") {
                SettingsTextField(placeholder: ProcessInfo.processInfo.environment["YCODE_USER_SDK"] ?? "Not set", text: $developer,
                                  target: "settings ios sdk") { commit(ShellIOSSDK.developerKey, developer) }
            }
            SettingsRow("Linker", help: "An upstream ld64.lld (empty: /usr/lib/llvm-*/bin/ld64.lld)") {
                SettingsTextField(placeholder: ProcessInfo.processInfo.environment["YCODE_LD64"] ?? "Automatic", text: $linker,
                                  target: "settings ios linker") { commit(ShellIOSSDK.linkerKey, linker) }
            }
            ValueRow(title: "Status", value: status)
        }, footer: {
            FootNote(text: "XIDE does not include Apple's SDK. Copy the iOS Simulator platform and the toolchain's Swift and clang resources "
                + "from your own Xcode; Run on the simulator builds with them.")
        })
        .task { refresh() }
        #else
        EmptyView()
        #endif
    }

    private func commit(_ key: String, _ value: String) {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(v, forKey: key) }
        refresh()
    }

    private func refresh() {
        switch ShellIOSSDK.locate() {
        case .success(let t): status = "Ready" + (t.sdkVersion.map { " (iOS \($0) Simulator SDK)" } ?? "")
        case .failure(let p):
            switch p {
            case .notSet: status = "Not set"
            case .noPlatform: status = "No iPhoneSimulator.platform in that folder"
            case .noToolchain: status = "No toolchain resources in that folder"
            case .noLinker: status = "No ld64.lld found"
            case .noBuildScript: status = "XIDE's build script is missing"
            }
        }
    }
}
