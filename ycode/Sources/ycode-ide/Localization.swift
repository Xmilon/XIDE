import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// `english` in the interface's language; never for names, code or build output (`L10n`).
func tr(_ english: String) -> String { L10n.text(english) }

/// For lists that mix interface words with the project's names: a scheme or
/// target called like an interface word keeps its name.
@MainActor
func trMixed(_ english: String) -> String {
    guard L10n.table != nil, !(ShellApp.model.workspace?.isProjectName(english) ?? false) else { return english }
    return L10n.word(english)
}

enum Localization {
    /// Picks the language before the first view is made. A change in
    /// Settings applies at the next start.
    @MainActor
    static func start() {
        // SwiftPM's resource folder, beside the binary in .build and in an
        // installed copy (Bundle.module would stop the app if it were missing).
        // Its extension depends on SwiftPM's build system.
        L10n.start(directories: ["resources", "bundle"].map {
            Bundle.main.bundleURL.appendingPathComponent("Ycode_ycode-ide.\($0)/Languages")
        })
        #if !os(macOS)
        InterfaceText.translate = { L10n.text($0) }   // also in English: the app's name (`L10n.named`)
        #endif
    }
}
