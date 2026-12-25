// What the activity view shows while an app runs on a device: a simulator's
// (ShellRemoteRunProgress.swift) or the iPhone (PhoneRun.swift).

import YcodeIDECore

/// The phases of a remote run, in order; `failed` and `ended` close it.
public enum RemoteRunPhase: Equatable, Sendable {
    case building
    case launching
    /// The device's display is up (`running` on the host).
    case running
    case failed(String)
    case ended
}

extension WorkspaceShellModel {
    /// A remote run's phase in the activity view (`WorkspaceSession.RunActivityText`):
    /// Build, Launching <product>, Running <product> on <device>, then Finished.
    func remoteRunPhase(_ p: RemoteRunPhase, product: String, device: String) {
        switch p {
        case .building: session.noteToolActivity(.building(WorkspaceSession.BuildActivityText.accepted))
        case .launching: session.noteToolActivity(.running(WorkspaceSession.RunActivityText.launching(product)))
        case .running: session.noteToolActivity(.running(WorkspaceSession.RunActivityText.running(product, on: device)))
        case .failed(let why):
            if !why.isEmpty { session.appendConsole(why + "\n", kind: .debugger) }
            if case .building = session.activity {
                session.noteToolActivity(.finished("Build Failed"))
            } else {
                session.noteToolActivity(.finished(WorkspaceSession.RunActivityText.finished(product, on: device)))
            }
        case .ended:
            guard session.isBusy else { return }
            if case .building = session.activity {
                session.noteToolActivity(.finished("Build Cancelled"))
            } else {
                session.noteToolActivity(.finished(WorkspaceSession.RunActivityText.finished(product, on: device)))
            }
        }
    }
}
