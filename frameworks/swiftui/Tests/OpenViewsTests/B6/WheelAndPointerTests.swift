import Foundation
import OVPlatform
import Testing
#if OPENVIEWS_RENAMED
@testable import OpenViewsCore
@testable import OpenViews
#else
@testable import SwiftUICore
@testable import SwiftUI
#endif

@Suite("Wheel steps")
struct WheelStepsTests {
    @Test func aNotchAndPartsOfOneGoAsFar() {
        var w = WheelSteps()
        #expect(w.step(dx: 0, dy: -1, at: 1).delta.height == -50)
        var smooth = WheelSteps()
        let parts = (0..<8).map { smooth.step(dx: 0, dy: 0.125, at: 1 + Double($0) * 0.005) }
        #expect(parts.allSatisfy { !$0.isPrecise })
        #expect(abs(parts.reduce(0) { $0 + $1.delta.height } - 50) < 0.001)
    }

    @Test func fastTurnsGoFurther() {
        var w = WheelSteps()
        let steps = (0..<10).map { w.step(dx: 0, dy: 1, at: 1 + Double($0) * 0.012).delta.height }
        #expect(steps.first == 50 && steps.last == 200)
        // The other way starts slowly again.
        #expect(w.step(dx: 0, dy: -1, at: 1.13).delta.height == -50)
    }

    @Test func aTouchpadStaysOneToOne() {
        var w = WheelSteps()
        let part = w.step(dx: 0, dy: 0.33, at: 1)
        #expect(part.isPrecise && abs(part.delta.height - 3.3) < 0.001)
        let whole = w.step(dx: 0, dy: 1, at: 1.01)   // a whole number in a swipe
        #expect(whole.isPrecise && whole.delta.height == 10)
    }
}
