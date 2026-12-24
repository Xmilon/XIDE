import Testing
#if OPENVIEWS_RENAMED
@testable import OpenViewsCore
@testable import OpenViews
#else
@testable import SwiftUICore
@testable import SwiftUI
#endif

/// Values that hold closures (button styles, focus bindings, window actions)
/// must not make every modifier below them count as a changed environment.
@Suite @MainActor
struct InheritedEnvironmentTests {
    private struct Plain: ButtonStyle {
        var size = 1
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    @Test func inheritedClosureStaysTheSame() {
        var base = EnvironmentValues()
        base._submitActions = [{}]
        var a = base, b = base
        a.displayScale = 2
        b.displayScale = 2
        #expect(a.hasSameValues(as: b))
        b._submitActions = [{}]
        #expect(!a.hasSameValues(as: b))
    }

    @Test func buttonStylesCompareByTheirValue() {
        func style(_ s: Plain) -> AnyPrimitiveButtonStyle { AnyPrimitiveButtonStyle(style: s) { _ in AnyView(EmptyView()) } }
        #expect(GraphComparison.valuesEqual(style(Plain()), style(Plain())))
        #expect(!GraphComparison.valuesEqual(style(Plain()), style(Plain(size: 2))))
    }

    @Test func focusBindingsCompareByStateAndValue() {
        let one = StateLocation(false), two = StateLocation(false)
        func ref(_ l: StateLocation<Bool>?, _ v: Int = 1) -> FocusBindingRef {
            FocusBindingRef(location: l, value: v, matches: { false }, assign: {}, clear: {})
        }
        #expect(GraphComparison.valuesEqual(ref(one), ref(one)))
        #expect(!GraphComparison.valuesEqual(ref(one), ref(two)))
        #expect(!GraphComparison.valuesEqual(ref(one), ref(one, 2)))
        #expect(!GraphComparison.valuesEqual(ref(nil), ref(nil)))
    }
}
