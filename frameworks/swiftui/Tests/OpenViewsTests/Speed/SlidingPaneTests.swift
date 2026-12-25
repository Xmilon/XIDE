import Foundation
import Testing
#if OPENVIEWS_RENAMED
@testable import OpenViewsCore
@testable import OpenViews
#else
@testable import SwiftUICore
@testable import SwiftUI
#endif

/// A pane that slides or is dragged moves in whole pixels, so what depends
/// on where in a pixel it lands (icons, text) stays as it is.
@MainActor
struct SlidingPaneTests {
    final class Log { var xs: [CGFloat] = [] }

    struct Pane<Content: View>: View, Animatable {
        var progress: Double
        @ViewBuilder var content: () -> Content
        nonisolated var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }
        var body: some View {
            let shown = max(0, (290 * CGFloat(progress)).rounded())
            content().frame(width: 290)
                .frame(minWidth: shown, idealWidth: shown, maxWidth: shown, alignment: .trailing)
                .clipped()
        }
    }

    struct Window: View {
        let control: Controls<Bool>
        let log: Log
        @State var shown = true
        var body: some View {
            let _ = { control.binding = $shown }()
            HSplitView {
                Pane(progress: shown ? 1 : 0) {
                    ScrollView {
                        ForEach(0..<3, id: \.self) { _ in
                            HStack(spacing: 4) {
                                Color.red.frame(width: 14, height: 14)
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { log.xs.append($0) }
                                Text("File")
                                Spacer(minLength: 0)
                            }
                            .padding(.leading, 41)
                        }
                    }
                }
                Color.blue.frame(minWidth: 300, maxWidth: .infinity)
            }
        }
    }

    @Test func slide() {
        let c = Controls<Bool>(), log = Log()
        let g = ViewGraph(rootView: Window(control: c, log: log), layout: HostLayout(.window(CGSize(width: 1920, height: 1080), safeAreaInsets: EdgeInsets())))
        g.update()
        withAnimation(.timingCurve(0.42, 0, 0.58, 1, duration: 0.24)) { c.value = false }
        g.update()
        g.settle()
        #expect(log.xs.count > 5)
        #expect(log.xs.allSatisfy { $0 == $0.rounded() })
    }

    @Test func dividerDragsLandOnPixels() {
        let s = SplitPanesState()
        s.lengths = [290, 1000]
        s.limits = [(135, 500, 290), (300, .infinity, 1000)]
        s.drag(divider: 0, by: -20.3, ended: false)
        #expect(s.chosen[0] == 270)
        s.drag(divider: 0, by: -20.3, scale: 2, ended: true)
        #expect(s.chosen[0] == 269.5)
    }

    @Test func drawnTextsKeepWhatIsUsed() {
        func key(_ i: Int) -> DrawnTexts.Key {
            DrawnTexts.Key(text: ResolvedText("\(i)"), width: 10, height: 10, color: .white)
        }
        var d = DrawnTexts()
        for i in 0..<(3 * DrawnTexts.limit) {
            d[key(i)] = []
            #expect(d[key(0)] != nil)
        }
        #expect(d[key(1)] == nil)
    }
}
