import Foundation
import OVRender

/// Drawings a `Canvas` keeps between frames (OpenViews; not SwiftUI API): a part drawn once is only moved in the frames after.
/// The key must say everything the part's drawing depends on but its place. Holds the parts of the last `limit` new ones and those
/// used since.
@MainActor
public final class KeptDrawings<Key: Hashable> {
    private let limit: Int
    private var recent: [Key: [DisplayItem]] = [:]
    private var older: [Key: [DisplayItem]] = [:]
    private var fonts: Int?

    public init(limit: Int = 1024) { self.limit = limit }

    public func removeAll() {
        recent = [:]
        older = [:]
    }

    public func remove(_ key: Key) {
        recent[key] = nil
        older[key] = nil
    }

    /// Draws the part named `key` with its origin at `point`; `drawing` runs only when it is not known.
    public func draw(_ key: Key, in ctx: GraphicsContext, at point: CGPoint, drawing: (inout GraphicsContext) -> Void) {
        // Another font family can be there now.
        let now = TypesetTextMeasurer.shared.fonts.fallbackCatalog?.generation
        if now != fonts {
            removeAll()
            fonts = now
        }
        ctx.append(items(key, ctx, drawing), at: point)
    }

    private func items(_ key: Key, _ ctx: GraphicsContext, _ drawing: (inout GraphicsContext) -> Void) -> [DisplayItem] {
        if let known = recent[key] { return known }
        let made: [DisplayItem]
        if let known = older[key] {
            made = known
        } else {
            let recording = GraphicsRecording(id: DisplayItemID.root.child("kept").child(UInt64(bitPattern: Int64(key.hashValue))))
            var part = GraphicsContext(recording: recording, environment: ctx.environment, size: ctx.size)
            drawing(&part)
            made = recording.items
        }
        if recent.count >= limit { (older, recent) = (recent, [:]) }
        recent[key] = made
        return made
    }
}
