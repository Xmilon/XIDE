import Foundation

/// A mouse wheel's notches as motion: a notch is one jump of 50 points or more, which on a fast screen looks like stutter.
/// What a notch asked for is given out over the next frames, most of it in the first ones, so the content follows the finger at
/// once and comes to rest softly.
package struct WheelGlide {
    /// Seconds for all but a third of the way.
    static let time = 0.035
    private var left: ScrollEvent?
    private var last: TimeInterval = 0

    package init() {}

    package var isMoving: Bool { left != nil }

    /// When `advance` has work next. `tick`, the screen's next one, lies in the past while nothing is drawn.
    package func deadline(tick: TimeInterval, frame: TimeInterval) -> TimeInterval? {
        left == nil ? nil : max(tick, last + frame)
    }

    /// Takes a wheel event; returns what to scroll now (`frame`: seconds between two frames).
    package mutating func feed(_ e: ScrollEvent, frame: TimeInterval) -> ScrollEvent? {
        guard var l = left, l.window == e.window, l.delta.width * e.delta.width >= 0, l.delta.height * e.delta.height >= 0 else {
            // Standing still, or the other way: at once.
            left = e
            last = e.timestamp - frame
            return advance(to: e.timestamp)
        }
        l.delta = CGSize(width: l.delta.width + e.delta.width, height: l.delta.height + e.delta.height)
        l.location = e.location
        l.modifiers = e.modifiers
        left = l
        return nil
    }

    /// What to scroll in the frame at `now`.
    package mutating func advance(to now: TimeInterval) -> ScrollEvent? {
        guard var l = left, now > last else { return nil }
        let k = 1 - exp((last - now) / Self.time)
        last = now
        var e = l
        e.timestamp = now
        e.delta = CGSize(width: Self.part(l.delta.width, k), height: Self.part(l.delta.height, k))
        l.delta = CGSize(width: l.delta.width - e.delta.width, height: l.delta.height - e.delta.height)
        if hypot(l.delta.width, l.delta.height) < 0.5 {
            e.delta = CGSize(width: e.delta.width + l.delta.width, height: e.delta.height + l.delta.height)
            left = nil
        } else {
            left = l
        }
        return e
    }

    /// Whole points, at least one: at a place between two pixels everything in view would have to be drawn anew.
    private static func part(_ d: CGFloat, _ k: Double) -> CGFloat {
        abs(d) <= 1 ? d : (d < 0 ? -1 : 1) * max(1, abs(d * k).rounded())
    }

    package mutating func stop() { left = nil }
}
