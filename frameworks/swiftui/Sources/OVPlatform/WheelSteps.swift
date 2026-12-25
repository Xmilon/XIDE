import Foundation

/// Points for SDL's scroll steps, which say neither what device they are from
/// nor how far they go.
///
/// A wheel counts in 120ths of a notch (a high-resolution one sends parts of a
/// notch); a touchpad sends any fraction, a tenth of the points moved. A notch
/// scrolls 50 points, and up to four times that while the wheel turns fast.
package struct WheelSteps {
    package init() {}

    package static let notch = 50.0
    static let mostGain = 4.0
    private var recent: [(time: TimeInterval, notches: Double)] = []
    private var lastTouchpad = -1.0

    package mutating func step(dx: Double, dy: Double, at t: TimeInterval) -> (delta: CGSize, isPrecise: Bool) {
        func isWheel(_ v: Double) -> Bool { abs(v * 120 - (v * 120).rounded()) < 0.001 }
        // Some of a touchpad's fractions look like a wheel's: its swipe goes on.
        if !isWheel(dx) || !isWheel(dy) || (lastTouchpad >= 0 && t - lastTouchpad < 0.15) {
            lastTouchpad = t
            recent = []
            return (CGSize(width: dx * 10, height: dy * 10), true)
        }
        let n = abs(dy) >= abs(dx) ? dy : dx
        // The notches of the last tenth of a second in this direction.
        recent.removeAll { t - $0.time > 0.1 || $0.notches * n < 0 }
        recent.append((t, n))
        let turned = recent.reduce(0) { $0 + abs($1.notches) }
        let k = (Self.notch * min(Self.mostGain, max(1, turned / 1.5))).rounded()
        return (CGSize(width: dx * k, height: dy * k), false)
    }
}
