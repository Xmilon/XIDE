import Dispatch
import Foundation
import Synchronization

/// Whether the caller runs on the main actor, without trapping.
///
/// The graph runs on the main actor; state written from elsewhere is applied
/// there later. `Thread.isMainThread` is not enough: on Linux, main-actor jobs
/// are run from the main dispatch queue, which is not always drained by the
/// main thread (e.g. under Swift Testing). So the main queue is tagged and
/// the tag looked up; the main thread itself (top-level code) also counts.
package enum MainActorCheck {
    private static let key = DispatchSpecificKey<UInt8>()
    private static let installed: Bool = {
        DispatchQueue.main.setSpecific(key: key, value: 1)
        return true
    }()

    #if canImport(Glibc)
    /// The main thread once it has asked: `Thread.isMainThread` is a system
    /// call here, and every read of an environment value asks.
    private static let mainThread = Atomic<UInt>(0)
    #endif

    package static var isCurrent: Bool {
        #if canImport(Glibc)
        let current = UInt(pthread_self())
        if mainThread.load(ordering: .relaxed) == current { return true }
        #endif
        _ = installed
        if Thread.isMainThread {
            #if canImport(Glibc)
            mainThread.store(current, ordering: .relaxed)
            #endif
            return true
        }
        return DispatchQueue.getSpecific(key: key) == 1
    }
}
