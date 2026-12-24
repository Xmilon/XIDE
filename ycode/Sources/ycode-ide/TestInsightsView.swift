import Foundation
import SwiftUI
import YcodeBuild
import YcodeIDECore

/// A test run's Insights page, one to one with the macOS page
/// (`TestReportView` summary, B7-F14): the plan and "Built with …" on the
/// left, "Ran for …" on the right; the results in one card (the Tests
/// ring, `TestReportModel.Card.ringDiameter` points across, with its
/// legend, then Devices & Configurations with each run destination once);
/// then the failures.
struct TestInsightsView: View {
    var report: BuildReport
    var colors: ShellColors

    var body: some View {
        let c = colors
        let m = TestReportModel.summary(report)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: tr(m.title)).font(Font.system(size: 16, weight: .bold)).foregroundStyle(c.label)
                        Text(verbatim: tr(m.builtWith)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: tr(m.ranFor)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                        .shellTarget("test insights ran for")
                }
                card(m, c)
                Text(verbatim: tr(m.failuresHeader)).font(ShellFonts.row.weight(.semibold)).foregroundStyle(c.label)
                ForEach(Array(m.failures.enumerated()), id: \.offset) { f in
                    Text(verbatim: f.element).font(ShellFonts.row).foregroundStyle(c.label)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .shellTarget("test insights")
    }

    func card(_ m: TestReportModel.Summary, _ c: ShellColors) -> some View {
        let K = TestReportModel.Card.self
        return VStack(alignment: .leading, spacing: CGFloat(K.spacing)) {
            Text("Tests").font(ShellFonts.row.weight(.semibold)).foregroundStyle(c.label)
            HStack(spacing: 16) {
                TestRing(passed: m.passed, failed: m.failed, colors: c)
                    .frame(width: CGFloat(K.ringDiameter), height: CGFloat(K.ringDiameter))
                    .shellTarget("test insights ring")
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tr("Passed  \(m.passed)")).font(ShellFonts.row).foregroundStyle(c.label)
                    Text(verbatim: tr("Failure  \(m.failed)")).font(ShellFonts.row).foregroundStyle(c.label)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 24) {
                    Text("Devices & Configurations").frame(width: 220, alignment: .leading)
                    Text("Passed").frame(width: 120, alignment: .leading)
                    Text("Failure").frame(width: 120, alignment: .leading)
                }
                .font(ShellFonts.row.weight(.semibold)).foregroundStyle(c.label)
                ForEach(Array(m.configurations.enumerated()), id: \.offset) { r in
                    HStack(spacing: 24) {
                        Text(verbatim: (r.element.isDevice ? "" : "    ") + r.element.name).font(ShellFonts.row).foregroundStyle(c.label)
                            .lineLimit(1).frame(width: 220, alignment: .leading)
                            .shellTarget("test insights destination \(r.element.name)")
                        bar(r.element.passedShare, "\(r.element.passed)", c.success, c)
                        bar(r.element.failedShare, "\(r.element.failed)", c.error, c)
                    }
                }
            }
        }
        .padding(CGFloat(K.padding))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: CGFloat(K.cornerRadius), style: .continuous).fill(c.capsuleFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: CGFloat(K.cornerRadius), style: .continuous).stroke(c.separator, lineWidth: 0.5)
        }
        .shellTarget("test insights card")
    }

    func bar(_ share: Double, _ text: String, _ tint: Color, _ c: ShellColors) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3).fill(c.popUpFill)
            RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.6)).frame(width: 120 * CGFloat(max(0, min(1, share))))
            Text(verbatim: tr(text)).font(Font.system(size: 10, weight: .medium)).foregroundStyle(c.label).padding(.leading, 4)
        }
        .frame(width: 120, height: 16)
    }
}

/// The Tests card's ring: passed and failed shares, the total inside.
struct TestRing: View {
    var passed: Int
    var failed: Int
    var colors: ShellColors

    var body: some View {
        let total = max(1, passed + failed)
        let w = CGFloat(TestReportModel.Card.ringLineWidth)
        let p = CGFloat(passed) / CGFloat(total)
        ZStack {
            if passed > 0 {
                Circle().trim(from: 0, to: p).stroke(colors.success, lineWidth: w).rotationEffect(.degrees(-90)).padding(w / 2)
            }
            if failed > 0 {
                Circle().trim(from: p, to: 1).stroke(colors.error, lineWidth: w).rotationEffect(.degrees(-90)).padding(w / 2)
            }
            Text(verbatim: tr("\(passed + failed) Tests")).font(Font.system(size: 10)).foregroundStyle(colors.label)
        }
    }
}
