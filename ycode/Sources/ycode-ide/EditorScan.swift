import Foundation
import YcodeEditorKit

/// Something read from an editor's whole text, on another thread: a scan of a long file takes longer than a frame, and typing asks
/// for one with every key. Until the new one is there the last one stands.
@MainActor
final class EditorScan<Value: Equatable & Sendable> {
    private(set) var value: Value
    private var revision = -1
    private var isRunning = false
    private let scan: @Sendable (String) -> Value

    init(_ empty: Value, scan: @escaping @Sendable (String) -> Value) {
        value = empty
        self.scan = scan
    }

    func current(_ c: SourceEditorController) -> Value {
        let now = c.buffer.textRevision
        guard now != revision, !isRunning else { return value }
        isRunning = true
        let units = c.buffer.document.units
        Task.detached(priority: .userInitiated) { [scan, weak c] in
            let found = scan(String(decoding: units, as: UTF16.self))
            await MainActor.run {
                self.revision = now
                guard let c, found != self.value else { return }
                self.value = found
                c.invalidate()
            }
            try? await Task.sleep(nanoseconds: 200_000_000)   // typing would keep a whole core busy
            await MainActor.run {
                self.isRunning = false
                if let c { _ = self.current(c) }   // typed on meanwhile
            }
        }
        return value
    }
}
