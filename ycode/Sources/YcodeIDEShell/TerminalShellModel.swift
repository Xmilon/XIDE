// XIDE: the window's terminal (YcodeTerminal). It lives here and not in its
// view, so programs go on while the debug area is hidden.
import Foundation
import Observation
import YcodeTerminal

@MainActor
@Observable
public final class TerminalShellModel {
    /// The terminal takes the console's place in the debug area.
    public var isShown = false
    @ObservationIgnored fileprivate var hidVariables = false
    @ObservationIgnored public private(set) var session: TerminalSession?

    public func session(in folder: URL) -> TerminalSession {
        if let session { return session }
        let s = TerminalSession(directory: folder.path)
        session = s
        return s
    }
}

extension WorkspaceShellModel {
    /// An open file's text with unsaved changes (agent mode).
    public func unsavedText(of path: String) -> String? { openDocuments[URL(fileURLWithPath: path).standardizedFileURL.path]?.buffer.text }

    public var showsTerminal: Bool { terminal.isShown && debug.showsConsole }

    /// Without a debug session the variables view is empty, so the terminal takes its room.
    public func showTerminal(_ shown: Bool) {
        guard terminal.isShown != shown else { return }
        terminal.isShown = shown
        if shown {
            terminal.hidVariables = debug.showsVariables && !debug.isDebugging
            if terminal.hidVariables { debug.showsVariables = false }
        } else if terminal.hidVariables {
            terminal.hidVariables = false
            debug.showsVariables = true
        }
    }
}
