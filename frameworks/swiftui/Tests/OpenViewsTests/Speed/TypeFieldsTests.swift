import Foundation
import Testing
#if OPENVIEWS_RENAMED
@testable import OpenViewsCore
@testable import OpenViews
#else
@testable import SwiftUICore
@testable import SwiftUI
#endif

/// Inputs are compared, and dynamic properties found, by field offset: the
/// answers must be those of the rules in Graph/Comparison.swift.
@MainActor
struct TypeFieldsTests {
    final class Model { var n = 0 }
    enum Payload { case none, text(String), action(() -> Void) }
    struct Plain { var a = 1, b = "x", c: Double? = 2, d: [Int] = [1], e = (1, "t") }
    struct Holder {
        var value: Any = 1
        var model: Model
        var held: WeakHolder
        var payload: Payload = .none
        var list: [Payload] = []
    }
    struct WeakHolder { weak var model: Model? }
    struct Action { var n = 1; var run: () -> Void }
    struct Maybe { var run: (() -> Void)?, model: Model? }

    @Test func fieldsCompareByValueIdentityAndNeverForClosures() {
        #expect(GraphComparison.fieldsEqual(Plain(), Plain()))
        #expect(!GraphComparison.fieldsEqual(Plain(), Plain(b: "y")))
        #expect(!GraphComparison.fieldsEqual(Plain(), Plain(c: nil)))
        #expect(!GraphComparison.fieldsEqual(Plain(), Plain(e: (1, "u"))))
        #expect(!GraphComparison.fieldsEqual(Plain(), 1))

        let m = Model(), other = Model()
        let h = Holder(model: m, held: WeakHolder(model: m))
        #expect(GraphComparison.fieldsEqual(h, h))
        #expect(!GraphComparison.fieldsEqual(h, Holder(model: other, held: h.held)))
        #expect(!GraphComparison.fieldsEqual(h, Holder(model: m, held: WeakHolder(model: other))))
        #expect(!GraphComparison.fieldsEqual(h, Holder(value: "1", model: m, held: h.held)))
        #expect(GraphComparison.fieldsEqual(Holder(value: "1", model: m, held: h.held), Holder(value: "1", model: m, held: h.held)))
        #expect(!GraphComparison.fieldsEqual(h, Holder(model: m, held: h.held, payload: .text("a"))))
        #expect(GraphComparison.fieldsEqual(Holder(model: m, held: h.held, list: [.text("a")]), Holder(model: m, held: h.held, list: [.text("a")])))
        #expect(!GraphComparison.fieldsEqual(Holder(model: m, held: h.held, payload: .action {}), Holder(model: m, held: h.held, payload: .action {})))

        let a = Action {}
        #expect(!GraphComparison.fieldsEqual(a, a))
        #expect(GraphComparison.fieldsEqual(Maybe(model: m), Maybe(model: m)))
        #expect(!GraphComparison.fieldsEqual(Maybe(model: m), Maybe(model: nil)))
        #expect(!GraphComparison.fieldsEqual(Maybe(run: {}, model: m), Maybe(run: {}, model: m)))
    }

    struct Boxed { var view: any View; var object: any AnyObject; var error: any Error }
    struct Failure: Error { var n: Int }

    @Test func valuesOfProtocolTypesCompareAsWhatTheyHold() {
        let m = Model(), e = Failure(n: 1)
        func box(_ v: any View, _ o: AnyObject) -> Boxed { Boxed(view: v, object: o, error: e) }
        #expect(!GraphComparison.fieldsEqual(box(Text("a"), m), box(Text("b"), m)))
        #expect(!GraphComparison.fieldsEqual(box(Text("a"), m), box(Color.red, m)))
        #expect(!GraphComparison.fieldsEqual(box(Color.red, m), box(Color.red, Model())))
        // Generic code boxes a variable of protocol type as itself.
        func generic<T>(_ a: T, _ b: T) -> Bool { GraphComparison.valuesEqual(a, b) }
        #expect(generic(Color.red as any View, Color.red as any View))
        #expect(!generic(Color.red as any View, Color.blue as any View))
        #expect(!generic(Color.red as any View, Text("a") as any View))
        #expect(generic(m as AnyObject, m as AnyObject))
        #expect(generic(1 as Any, 1 as Any))
    }

    struct Pair: DynamicProperty { @State var x = 1; @State var y = 2 }
    struct Counter: View {
        let title: String
        var pair = Pair()
        var optional: State<Int>? = State(initialValue: 3)
        var hidden: any DynamicProperty = State(initialValue: 4)
        @State private var last = 5
        var body: some View {
            Text("\(pair.x) \(pair.y) \(optional?.wrappedValue ?? 0) \((hidden as? State<Int>)?.wrappedValue ?? 0) \(last)")
        }
    }

    @Test func everyDynamicPropertyIsInstalledInFieldOrder() throws {
        let g = ViewGraph(rootView: Counter(title: "a"))
        g.update()
        let root = try #require(g.root)
        #expect(root.slots.keys.sorted() == [0, 1, 2, 3, 4])
        #expect((root.slots[0] as? StateLocation<Int>)?.value == 1)
        #expect((root.slots[4] as? StateLocation<Int>)?.value == 5)
        (root.slots[1] as? StateLocation<Int>)?.write(20, transaction: nil)
        g.update()
        #expect((root.children.first?.view as? Text)?.plainString == "1 20 3 4 5")
    }

    @Test func aReaderThatOnlyMovedIsBuiltAgainOnlyIfItReadItsPlace() {
        var sizes = 0, places = 0
        struct Moving: View {
            let x: CGFloat
            let size: () -> Void, place: () -> Void
            var body: some View {
                HStack(spacing: 0) {
                    Color.red.frame(width: x)
                    EquatableReader(id: 0) { g in size(); return Double(g.size.width) }.equatable()
                    EquatableReader(id: 1) { g in place(); return Double(g.frame(in: .global).minX) }.equatable()
                }
            }
        }
        let g = ViewGraph(rootView: Moving(x: 10, size: { sizes += 1 }, place: { places += 1 }))
        g.layout = HostLayout(.proposal(ProposedViewSize(width: 400, height: 100)))
        g.update()
        (sizes, places) = (0, 0)
        g.setRootView(Moving(x: 20, size: { sizes += 1 }, place: { places += 1 }))
        g.update()
        #expect(sizes == 0)
        #expect(places > 0)
    }

    struct EquatableReader: View, Equatable {
        let id: Int
        let read: (GeometryProxy) -> Double
        nonisolated static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        var body: some View {
            GeometryReader { g in Text("\(read(g))") }.frame(width: 50)
        }
    }
}
