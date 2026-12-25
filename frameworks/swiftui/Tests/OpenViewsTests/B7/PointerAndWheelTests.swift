import Foundation
import Observation
import OVPlatform
import OVRender
import Testing
#if OPENVIEWS_RENAMED
@testable import OpenViewsCore
@testable import OpenViews
#else
@testable import SwiftUICore
@testable import SwiftUI
#endif

// XIDE: what makes the pointer and the wheel cheap on a real screen, checked on the headless one: moves joined per frame, the
// bounds hit testing keeps, the wheel's glide, a menu bar that comes to rest, and drawings a canvas keeps.

private let tick = 1.0 / 60

// MARK: - Moves

@MainActor
@Suite("XIDE: mouse moves joined per frame")
struct JoinedMovesTests {
    let log = EventLog()

    func hoverHarness() -> Harness {
        let log = log
        let h = Harness {
            Color.red.onContinuousHover { phase in
                if case .active(let p) = phase { log.add("\(Int(p.x))") } else { log.add("ended") }
            }
        }
        h.host.coalescesMoves = true
        return h
    }

    /// Two halves that say when the pointer comes, goes and drags.
    func halvesHarness() -> Harness {
        let log = log
        func half(_ name: String, _ color: Color) -> some View {
            color.onHover { log.add("\(name) \($0 ? "in" : "out")") }
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { log.add("\(name) drag \(Int($0.location.x))") }
                    .onEnded { log.add("\(name) end \(Int($0.location.x))") })
        }
        let h = Harness { HStack(spacing: 0) { half("A", .red); half("B", .blue) } }
        h.host.coalescesMoves = true
        return h
    }

    @Test func offWithoutARealScreen() {
        let h = hoverHarness()
        #expect(!AppHost(HarnessApp.self, backend: HeadlessBackend()).coalescesMoves)
        h.host.coalescesMoves = false
        for i in 0..<10 { h.hover(CGPoint(x: 100 + i, y: 50), at: 1 + Double(i) * 0.001) }
        h.run(until: 1.5)
        #expect(log.entries == (100..<110).map(String.init))
    }

    @Test func theFirstMoveComesAtOnceThenOnlyTheNewest() {
        let h = hoverHarness()
        for i in 0..<10 { h.hover(CGPoint(x: 100 + i, y: 50), at: 1 + Double(i) * 0.001) }
        h.run(until: 1.0095)
        #expect(log.entries == ["100"])
        // No further event comes: the last place arrives all the same, one frame after the first.
        h.run(until: 1 + tick + 0.001)
        #expect(log.entries == ["100", "109"])
        h.run(until: 2)
        #expect(log.entries == ["100", "109"])
        // After the pause a move is at once again.
        h.hover(CGPoint(x: 200, y: 50), at: 2)
        h.run(until: 2.001)
        #expect(log.entries.last == "200")
    }

    @Test func aLongMovementGivesOnePlaceAFrame() {
        let h = hoverHarness()
        // 0.1 s at 1000 moves a second.
        for i in 0..<100 { h.hover(CGPoint(x: 100 + i, y: 50), at: 1 + Double(i) * 0.001) }
        h.run(until: 1.5)
        #expect(log.entries.count >= 6 && log.entries.count <= 8, "\(log.entries)")
        #expect(log.entries.last == "199")
    }

    @Test func aPressSeesTheHoverOfTheNewestPlace() {
        let h = halvesHarness()
        h.hover(CGPoint(x: 50, y: 50), at: 1)
        h.hover(CGPoint(x: 150, y: 50), at: 1.001)
        h.hover(CGPoint(x: 300, y: 50), at: 1.002)
        h.pointer(.down, CGPoint(x: 300, y: 50), at: 1.003, kind: .mouse)
        h.run(until: 1.004)
        #expect(log.entries == ["A in", "A out", "B in", "B drag 300"])
    }

    @Test func aDragsLastPlaceIsNotLost() {
        let h = halvesHarness()
        h.pointer(.down, CGPoint(x: 50, y: 50), at: 1, kind: .mouse)
        for i in 1...10 { h.pointer(.moved, CGPoint(x: 50 + i, y: 50), at: 1 + Double(i) * 0.001, kind: .mouse) }
        h.pointer(.up, CGPoint(x: 60, y: 50), at: 1.011, kind: .mouse)
        h.run(until: 1.5)
        let drags = log.entries.filter { !$0.hasSuffix("in") && !$0.hasSuffix("out") }
        #expect(drags == ["A drag 50", "A drag 51", "A drag 60", "A end 60"])
    }

    @Test func aDragThatStopsArrivesWithoutTheRelease() {
        let h = halvesHarness()
        h.pointer(.down, CGPoint(x: 50, y: 50), at: 1, kind: .mouse)
        for i in 1...10 { h.pointer(.moved, CGPoint(x: 50 + i, y: 50), at: 1 + Double(i) * 0.001, kind: .mouse) }
        h.run(until: 1.5)
        #expect(log.entries.last == "A drag 60")
    }

    @Test func leavingAfterAWaitingMoveEndsTheHover() {
        let h = hoverHarness()
        h.hover(CGPoint(x: 100, y: 50), at: 1)
        h.hover(CGPoint(x: 110, y: 50), at: 1.002)
        h.backend.post(.window(h.windowID, .pointerLeft), at: 1.003)
        h.run(until: 2)
        #expect(log.entries.first == "100" && log.entries.last == "ended", "\(log.entries)")
        #expect(log.count("ended") == 1)
    }
}

// MARK: - Hit testing

@MainActor
private final class HitModel {
    var moved: Binding<Bool>?
}

private struct HitScene: View {
    let model: HitModel
    @State private var moved = false

    var body: some View {
        model.moved = $moved
        return ZStack(alignment: .topLeading) {
            // Overlapping, drawn outside their own layout frames.
            Color.red.frame(width: 100, height: 100).offset(x: 20, y: 20)
            Color.blue.frame(width: 100, height: 100).offset(x: 80, y: 60)
            Circle().stroke(Color.black, lineWidth: 4).frame(width: 60, height: 60).offset(x: 90, y: 30)
            // Wider than the frame that clips it.
            Color.green.frame(width: 120, height: 20).frame(width: 50, height: 50).clipped().offset(x: 230, y: 10)
            Color.orange.frame(width: 60, height: 30).rotationEffect(.degrees(40)).offset(x: 300, y: 60)
            Color.brown.frame(width: 20, height: 20).scaleEffect(2.5).offset(x: 350, y: 150)
            // Disabled over enabled.
            Color.purple.frame(width: 80, height: 50)
                .overlay { Color.pink.frame(width: 40, height: 80).allowsHitTesting(false) }
                .offset(x: 20, y: 190)
            Button("Off") {}.disabled(true).offset(x: 120, y: 200)
            // Empty in the middle, hit everywhere; and a background larger than its content.
            HStack { Text("a"); Spacer(); Text("b") }.contentShape(Rectangle()).frame(width: 130).offset(x: 20, y: 270)
            Text("back").background { Color.yellow.frame(width: 90, height: 50) }.offset(x: 60, y: 320)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<30, id: \.self) { i in
                        HStack(spacing: 0) {
                            Color.gray.frame(width: 60, height: 20)
                            Text("row \(i)")
                            // Out of the row and, for some, of the scroll view.
                            Color.indigo.frame(width: 10, height: 10).offset(x: 40, y: 8)
                        }
                    }
                }
            }
            .frame(width: 150, height: 110)
            .offset(x: 220, y: 220)
            if moved { Color.mint.frame(width: 30, height: 30).offset(x: 180, y: 340) }
            Color.teal.frame(width: 40, height: 40).offset(x: moved ? 340 : 0, y: 350)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor
@Suite("XIDE: hit testing with kept bounds")
struct KeptBoundsTests {
    /// The walk without bounds: every view is asked.
    func walk(_ node: ViewNode, _ p: CGPoint, _ mirror: CGFloat?) -> [ViewNode]? {
        guard node.isAlive, !node.isSuspended else { return nil }
        func isInside() -> Bool { HitTesting.frame(of: node, mirrorWidth: mirror)?.contains(p) ?? false }
        if node.view is any ClipsHitTesting, !isInside() { return nil }
        let shape = node.primitiveState as? HitShapeState
        if shape?.kind == .disabled { return nil }
        var order = Array(node.children.reversed())
        if node.children.count == 2, let m = (node.view as? any ModifierAccessing)?._anyModifier as? any LayerOrdering, m._secondaryIsBelow {
            order = node.children
        }
        if let o = node.view as? any ChildHitOrdering { order = o._hitOrder(node.children) }
        for c in order { if let path = walk(c, p, mirror) { return [node] + path } }
        let draws = node.kind == .primitive && node.children.isEmpty
            && !((node.view as? any StrokeOnlyDrawing)?._drawsOnlyStroke ?? false)
            && node.lastLowered.contains { !($0.behavior is EmptyLeaf) && !($0.behavior is SpacerLeaf) }
        return (shape?.kind == .contentShape || draws) && isInside() ? [node] : nil
    }

    /// Compares both on a grid and around every view's edges; returns how many points hit something.
    @discardableResult
    func compare(_ h: Harness, step: CGFloat = 32, _ what: String) -> Int {
        guard let root = h.window.graph.root else { Issue.record("no root"); return 0 }
        let mirror = h.window.graph.layoutResult?.mirrorWidth
        var points: [CGPoint] = []
        for x in stride(from: -8, through: 408, by: step) { for y in stride(from: -8, through: 408, by: step) { points.append(CGPoint(x: x, y: y)) } }
        var edges = Set<[CGFloat]>()
        root.forEachNode { n in
            guard let f = HitTesting.frame(of: n, mirrorWidth: mirror) else { return }
            for (x, y) in [(f.minX, f.midY), (f.maxX, f.midY), (f.midX, f.minY), (f.midX, f.maxY)] {
                for d in [0, step > 16 ? 0.25 : -0.25] as [CGFloat] { edges.insert([x + d, y + d]) }
            }
        }
        points += edges.map { CGPoint(x: $0[0], y: $0[1]) }
        var hits = 0
        for p in points {
            let expected = walk(root, p, mirror) ?? []
            if !expected.isEmpty { hits += 1 }
            let found = h.window.gestures.hitPath(at: p)
            if !found.elementsEqual(expected, by: ===) {
                Issue.record("\(what) at \(p): \(found.last.map { "\($0.view)" } ?? "nothing"), not \(expected.last.map { "\($0.view)" } ?? "nothing")")
                return hits
            }
        }
        return hits
    }

    private func harness() -> (Harness, HitModel) {
        let model = HitModel()
        return (Harness { HitScene(model: model) }, model)
    }

    func top(_ h: Harness, _ x: CGFloat, _ y: CGFloat) -> Color? { h.window.gestures.hitPath(at: CGPoint(x: x, y: y)).last?.view as? Color }

    @Test func theSameHitsAsAskingEveryView() {
        let (h, _) = harness()
        #expect(compare(h, step: 16, "at rest") > 100)
        #expect(top(h, 100, 100) == .blue && top(h, 30, 30) == .red)
        // Again, from the kept bounds.
        compare(h, "kept")
    }

    @Test func rightToLeft() {
        let (h, model) = harness()
        h.window.graph.updateEnvironment { $0.layoutDirection = .rightToLeft }
        h.run(until: 1)
        #expect(h.window.graph.layoutResult?.mirrorWidth == 400)
        #expect(compare(h, step: 16, "right to left") > 100)
        model.moved?.wrappedValue = true
        h.run(until: 1.5)
        compare(h, "right to left, moved")
    }

    @Test func scrolled() {
        let (h, _) = harness()
        for i in 1...3 {
            let t = 1 + Double(i) * 0.1
            h.backend.post(.scroll(ScrollEvent(window: h.windowID, location: CGPoint(x: 250, y: 260), delta: CGSize(width: 0, height: -33), timestamp: t)), at: t)
            h.backend.post(.scroll(ScrollEvent(window: h.windowID, location: CGPoint(x: 250, y: 260), delta: CGSize(width: 0, height: 33), timestamp: t)), at: t)
            h.run(until: t)
            compare(h, "just scrolled \(i)")
            h.run(until: t + 0.05)
            compare(h, "scrolled \(i)")
        }
    }

    @Test func boundsFollowAPass() {
        let (h, model) = harness()
        #expect(top(h, 20, 370) == .teal)
        let pass = h.window.graph.passCount
        model.moved?.wrappedValue = true
        compare(h, "changed, not laid out")
        #expect(top(h, 20, 370) == .teal)
        h.run(until: 1)
        #expect(h.window.graph.passCount > pass)
        #expect(top(h, 20, 370) == nil && top(h, 360, 370) == .teal && top(h, 190, 350) == .mint)
        compare(h, "moved")
        // Back: the view that came is gone again.
        model.moved?.wrappedValue = false
        h.run(until: 1.5)
        #expect(top(h, 20, 370) == .teal && top(h, 360, 370) == nil && top(h, 190, 350) == nil)
        compare(h, "moved back")
    }

    @Test func duringAnAnimation() {
        let (h, model) = harness()
        withAnimation(.linear(duration: 0.2)) { model.moved?.wrappedValue = true }
        for i in stride(from: 1, through: 16, by: 3) {
            h.run(until: 0.5 + Double(i) * tick)
            compare(h, step: 50, "animation frame \(i)")
        }
        #expect(top(h, 360, 370) == .teal)
    }

    @Test func aResizedWindow() {
        let (h, _) = harness()
        h.window.platform.setSize(CGSize(width: 300, height: 380))
        h.run(until: 1)
        compare(h, "resized")
    }
}

// MARK: - The wheel

@MainActor
@Suite("XIDE: the wheel's glide")
struct WheelGlideTests {
    func notch(_ height: CGFloat, at t: TimeInterval, window: PlatformWindowID = 1) -> ScrollEvent {
        ScrollEvent(window: window, location: CGPoint(x: 100, y: 100), delta: CGSize(width: 0, height: height), timestamp: t)
    }

    /// Runs the glide out from `t`; returns the parts.
    func rest(_ g: inout WheelGlide, from t: TimeInterval) -> [CGFloat] {
        var parts: [CGFloat] = [], now = t
        while g.isMoving, parts.count < 1000 {
            now += tick
            if let e = g.advance(to: now) { parts.append(e.delta.height) }
        }
        return parts
    }

    @Test func oneNotchComesInPartsThatAddUp() throws {
        var g = WheelGlide()
        let e = g.feed(notch(-50, at: 1), frame: tick)
        let first = try #require(e).delta.height
        #expect(first < -10 && first > -50, "at once, but not all: \(first)")
        let parts = [first] + rest(&g, from: 1)
        #expect(!g.isMoving)
        #expect(abs(parts.reduce(0, +) + 50) < 1e-9)
        #expect(parts.count > 3 && Double(parts.count) * tick < 0.3, "\(parts)")
        // Most of it first (the last part also takes what is left).
        #expect(zip(parts, parts.dropFirst()).dropLast().allSatisfy { $0 < $1 }, "\(parts)")
        #expect(g.advance(to: 5) == nil)
    }

    @Test func notchesWhileItMovesAddUp() throws {
        var g = WheelGlide()
        var e = g.feed(notch(-50, at: 1), frame: tick)
        var sum = try #require(e).delta.height
        #expect(g.feed(notch(-60, at: 1.005), frame: tick) == nil)
        e = g.advance(to: 1 + tick)
        sum += try #require(e).delta.height
        #expect(g.feed(notch(-70, at: 1.02), frame: tick) == nil)
        sum += rest(&g, from: 1 + tick).reduce(0, +)
        #expect(abs(sum + 180) < 1e-9)
    }

    @Test func turningBackAnswersAtOnce() throws {
        var g = WheelGlide()
        _ = g.feed(notch(-200, at: 1), frame: tick)
        let e = g.feed(notch(50, at: 1.005), frame: tick)
        let back = try #require(e).delta.height
        #expect(back > 0)
        // What was left of the first way is dropped.
        #expect(abs(back + rest(&g, from: 1.005).reduce(0, +) - 50) < 1e-9)
    }

    @Test func theDeadlineIsNeverInThePast() {
        var g = WheelGlide()
        #expect(g.deadline(tick: 0.5, frame: tick) == nil)
        _ = g.feed(notch(-50, at: 1), frame: tick)
        // Nothing is drawn: the screen's next tick stays where it was.
        var now = 1.0, wakes = 0
        while let d = g.deadline(tick: 0.5, frame: tick), wakes < 100 {
            #expect(d > now)
            now = d
            _ = g.advance(to: now)
            wakes += 1
        }
        #expect(wakes > 3 && wakes < 20, "\(wakes)")
        _ = g.feed(notch(-50, at: 2), frame: tick)
        #expect(g.deadline(tick: 2.5, frame: tick) == 2.5, "the screen's tick, when that is later")
        g.stop()
        #expect(g.deadline(tick: 2.5, frame: tick) == nil)
    }

    @Test(arguments: [true, false])
    func overAPlaceThatCannotScrollTheLoopSleeps(plain: Bool) {
        // Nothing to scroll at all, or a scroll view already at its end.
        let h = Harness {
            if plain { Color.red } else { ScrollView { Color.red.frame(height: 50) } }
        }
        h.host.wheelGlide = WheelGlide()
        h.run(until: 1)
        let iterations = h.host.runLoop.iterations
        for i in 0..<3 { h.backend.post(.scroll(notch(-50, at: 1 + Double(i) * 0.01, window: h.windowID)), at: 1 + Double(i) * 0.01) }
        // Step by step: a loop that spins at one time would never get to the end.
        while h.backend.now < 2, h.host.runLoop.iterations - iterations < 200 { h.host.runLoop.runOnce(h.host, cap: 2) }
        #expect(h.backend.now >= 2)
        #expect(h.host.runLoop.iterations - iterations < 40, "\(h.host.runLoop.iterations - iterations) wakes")
        #expect(h.host.wheelGlide?.isMoving == false && h.host.nextTimerDeadline == nil)
    }

    /// The scroll offset at every frame after `notches` (points, 10 ms apart, from t = 1).
    func offsets(glide: Bool, _ notches: [CGFloat]) -> [CGFloat] {
        let h = Harness {
            ScrollView {
                VStack(spacing: 0) {
                    Color.red.frame(height: 50)
                    Color.blue.frame(height: 1950)
                }
            }
        }
        #expect(h.host.wheelGlide == nil)
        if glide { h.host.wheelGlide = WheelGlide() }
        for (i, n) in notches.enumerated() {
            let t = 1 + Double(i) * 0.01
            h.backend.post(.scroll(notch(n, at: t, window: h.windowID)), at: t)
        }
        var out: [CGFloat] = []
        for i in 0..<60 {
            h.run(until: 1 + (Double(i) + 0.5) * tick)
            out.append(-(h.frame(of: .red)?.minY ?? .nan))
        }
        // At rest, once the scroll indicator has faded out: nothing left to do.
        h.run(until: 4)
        let frames = h.host.runLoop.framesRendered
        h.run(until: 6)
        #expect(h.host.runLoop.framesRendered == frames && h.host.wheelGlide?.isMoving != true)
        return out
    }

    @Test(arguments: [[-50], [-50, -75, -120], [-900, -900]] as [[CGFloat]])
    func aScrollViewComesToTheSamePlaceInSeveralFrames(notches: [CGFloat]) throws {
        let jump = offsets(glide: false, notches), glide = offsets(glide: true, notches)
        let end = try #require(jump.last), glided = try #require(glide.last)
        #expect(end == min(1600, -notches.reduce(0, +)))
        #expect(abs(glided - end) < 1e-6, "\(glided), not \(end)")
        #expect(glide[0] > 0, "moves in the first frame")
        #expect(Set(glide).count > 3, "\(glide)")
        #expect(zip(glide, glide.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "\(glide)")
    }
}

// MARK: - The menu bar

private struct BarApp: App {
    static var width: CGFloat = 1400
    var body: some Scene {
        WindowGroup("Main") { Text("Content").frame(maxWidth: .infinity, maxHeight: .infinity) }
            .defaultSize(width: Self.width, height: 400)
            .commands { ManyMenus() }
    }
}

@MainActor
@Suite("XIDE: the menu bar comes to rest")
struct MenuBarRestTests {
    /// Runs `host` for `seconds`; main-actor tasks get their turns between the frames.
    func run(_ host: AppHost, _ seconds: TimeInterval) async throws {
        for _ in 0..<Int(seconds / 0.05) {
            host.run(for: 0.05)
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func expectRest(_ host: AppHost, _ what: String) async throws {
        let w = try #require(host.windows.first)
        let frames = host.runLoop.framesRendered, passes = w.graph.passCount
        try await run(host, 1)
        #expect(host.runLoop.framesRendered == frames && w.graph.passCount == passes,
                "\(what): \(host.runLoop.framesRendered - frames) frames, \(w.graph.passCount - passes) passes at rest")
        #expect(!host.needsFrame)
    }

    @Test(arguments: [(1400, false), (480, true)] as [(CGFloat, Bool)])
    func noFramesAfterLaunch(width: CGFloat, overflows: Bool) async throws {
        BarApp.width = width
        let host = AppHost(BarApp.self, backend: HeadlessBackend(scale: 1))
        host.makePresenter = { _ in nil }
        host.showsMenuBar = true
        host.appName = "Demo"
        host.launch()
        try await run(host, 1)
        let w = try #require(host.windows.first), bar = try #require(w.services.menuBar)
        #expect(w.size.width == width && bar.menus.count == 12)
        #expect(bar.overflowShown == overflows && bar.hiddenMenus.isEmpty != overflows)
        try await expectRest(host, "\(width) wide")
        // The other way round after a resize.
        w.platform.setSize(CGSize(width: overflows ? 1400 : 480, height: 400))
        try await run(host, 1)
        #expect(bar.overflowShown != overflows)
        try await expectRest(host, "resized from \(width)")
    }

    @Test func onlyTheLastPlaceOfAPassCounts() {
        let bar = MenuBarController()
        nonisolated(unsafe) var changes = 0
        withObservationTracking { _ = bar.overflowShown } onChange: { changes += 1 }
        bar.placed(overflowing: true)
        bar.placed(overflowing: false)
        bar.settleOverflow()
        #expect(!bar.overflowShown && changes == 0, "a trial width tells nobody")
        bar.placed(overflowing: false)
        bar.placed(overflowing: true)
        #expect(changes == 0, "not inside the pass")
        bar.settleOverflow()
        #expect(bar.overflowShown && changes == 1)
        // A pass that did not place the bar says nothing about it.
        bar.settleOverflow()
        #expect(bar.overflowShown)
    }
}

// MARK: - Kept drawings

@MainActor
@Suite("XIDE: drawings a canvas keeps")
struct KeptDrawingsTests {
    static func part(_ c: inout GraphicsContext) {
        c.fill(Path(CGRect(x: 0, y: 0, width: 30, height: 14)), with: .color(.yellow))
        c.stroke(Path(ellipseIn: CGRect(x: 2, y: 2, width: 10, height: 10)), with: .color(.red), lineWidth: 1.5)
        c.draw(Text("kept").font(.system(size: 11)), at: CGPoint(x: 14, y: 0), anchor: .topLeading)
    }

    func picture(_ points: [CGPoint], kept: KeptDrawings<String>?, onDraw: @escaping () -> Void = {}) -> PixelImage {
        R5.render(Canvas { ctx, _ in
            for p in points {
                if let kept {
                    kept.draw("part", in: ctx, at: p) { onDraw(); Self.part(&$0) }
                } else {
                    var c = ctx
                    c.translateBy(x: p.x, y: p.y)
                    Self.part(&c)
                }
            }
        }, width: 120, height: 60)
    }

    @Test(arguments: [
        [CGPoint(x: 5, y: 5), CGPoint(x: 60, y: 30)],
        [CGPoint(x: 5, y: 5), CGPoint(x: 60.5, y: 30.5)],
        [CGPoint(x: 5.3, y: 4.8), CGPoint(x: 61.15, y: 30.7)],
    ])
    func aSecondPlaceShowsTheSamePicture(points: [CGPoint]) {
        let kept = KeptDrawings<String>()
        var runs = 0
        let direct = picture(points, kept: nil)
        #expect(R5.inkCount(direct, in: CGRect(x: 60, y: 30, width: 30, height: 14), background: (255, 255, 255, 255)) > 200)
        for pass in 1...2 {
            let image = picture(points, kept: kept) { runs += 1 }
            let different = zip(image.rgba, direct.rgba).filter { $0 != $1 }
            let worst = different.map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(different.isEmpty, "render \(pass) at \(points): \(different.count) values differ, by \(worst) at most")
        }
        #expect(runs == 1)
    }

    @Test func theLimitDropsOnlyOldParts() {
        let kept = KeptDrawings<Int>(limit: 4)
        var drawn: [Int] = []
        func draw(_ keys: [Int]) -> [Int] {
            drawn = []
            _ = R5.render(Canvas { ctx, _ in
                for k in keys { kept.draw(k, in: ctx, at: .zero) { drawn.append(k); $0.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)), with: .color(.red)) } }
            }, width: 10, height: 10)
            return drawn
        }
        #expect(draw([1, 2, 3, 4]) == [1, 2, 3, 4])
        // Over the limit nothing goes yet: the last four are still known.
        #expect(draw([5, 1, 2]) == [5])
        // The next change of generation drops 3 and 4, which nobody used since.
        #expect(draw([6, 7]) == [6, 7])
        #expect(draw([1, 2, 5, 6, 7]) == [])
        #expect(draw([3]) == [3])
        kept.removeAll()
        #expect(draw([7]) == [7])
    }
}
