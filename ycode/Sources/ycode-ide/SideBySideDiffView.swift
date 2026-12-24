import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// A commit card's diff side by side (B7-F14, `SideBySideDiff`): the old
/// text on the left, the new on the right, each with its line numbers, the
/// changed lines tinted, and a band joining each change's lines across the
/// middle column; no "@@" headers. The macOS IDE draws the same model
/// (`YcodeUI/SourceControl/SideBySideDiffViews.swift`).
struct SideBySideDiffView: View {
    var lines: [UnifiedDiffLines.Line]
    var colors: ShellColors
    var fileName = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = colors
        let shown = Array(lines.prefix(SourceControlEditorText.cardLineLimit))
        let diff = SideBySideDiff(shown)
        let runs = DiffSyntaxSides(shown).runs(fileName: fileName)
        let palette = SourcePalette.forAppearance(dark: scheme == .dark, theme: Preferences.shared.theme)
        let h = CGFloat(SideBySideDiff.rowHeight)
        VStack(alignment: .leading, spacing: 0) {
            if lines.isEmpty {
                Text("No differences to show (a binary or empty file).").font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    column(diff.left, removed: true, runs: runs, palette: palette)
                        .shellTarget("scm card old side")
                    SideBySideBands(bands: diff.bands, rows: diff.rowCount)
                        .frame(width: CGFloat(SideBySideDiff.bandWidth), height: CGFloat(diff.rowCount) * h)
                        .shellTarget("scm card bands")
                    column(diff.right, removed: false, runs: runs, palette: palette)
                        .shellTarget("scm card new side")
                }
            }
            if lines.count > shown.count {
                Text(verbatim: tr("\(lines.count - shown.count) more lines")).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                    .padding(.horizontal, 12).padding(.vertical, 4)
            }
        }
    }

    func column(_ side: [SideBySideDiff.Line], removed: Bool, runs: [[(text: String, role: SyntaxTokenKind.Role?)]], palette: SourcePalette) -> some View {
        let c = colors
        let mono = Font.system(size: CGFloat(CommitMode.cardFontSize), design: .monospaced)
        let tint = DiffLinesView.hex(removed ? CommitMode.deletedRow(dark: c.dark) : CommitMode.insertedRow(dark: c.dark))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(side.enumerated()), id: \.offset) { pair in
                let l = pair.element
                let r = l.source.flatMap { runs.indices.contains($0) ? runs[$0] : nil } ?? []
                HStack(spacing: 0) {
                    Text(verbatim: l.number.map(String.init) ?? "").font(mono).foregroundStyle(c.tertiaryLabel)
                        .frame(width: CGFloat(SideBySideDiff.numberWidth), alignment: .trailing)
                        .padding(.trailing, 8)
                    if r.isEmpty {
                        Text(verbatim: l.text.replacingOccurrences(of: "\t", with: "    ")).font(mono).foregroundStyle(c.label).lineLimit(1)
                    } else {
                        r.reduce(Text(verbatim: "")) { t, run in
                            t + Text(verbatim: run.text.replacingOccurrences(of: "\t", with: "    "))
                                .foregroundStyle(run.role == nil ? c.label : palette.color(run.role).color)
                        }
                        .font(mono).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: CGFloat(SideBySideDiff.rowHeight))
                .background(l.isChanged ? tint : (l.isGap ? c.separator.opacity(0.35) : Color.clear))
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }
}

/// The bands between the sides: each change's left rows joined to its
/// right rows by a curved ribbon in the change bar's colour.
struct SideBySideBands: View {
    var bands: [SideBySideDiff.Band]
    var rows: Int

    var body: some View {
        let colour = DiffLinesView.hex(CommitMode.barFill)
        Canvas { ctx, size in
            for b in bands {
                let path = Self.ribbon(b, width: size.width)
                ctx.fill(path, with: .color(colour.opacity(SideBySideDiff.bandFillOpacity)))
                ctx.stroke(path, with: .color(colour.opacity(SideBySideDiff.bandEdgeOpacity)), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }

    static func ribbon(_ b: SideBySideDiff.Band, width w: CGFloat) -> Path {
        let e = SideBySideDiff.bandEdges(b)
        let lt = CGFloat(e.leftTop), lb = CGFloat(e.leftBottom), rt = CGFloat(e.rightTop), rb = CGFloat(e.rightBottom)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: lt))
        p.addCurve(to: CGPoint(x: w, y: rt), control1: CGPoint(x: w / 2, y: lt), control2: CGPoint(x: w / 2, y: rt))
        p.addLine(to: CGPoint(x: w, y: rb))
        p.addCurve(to: CGPoint(x: 0, y: lb), control1: CGPoint(x: w / 2, y: rb), control2: CGPoint(x: w / 2, y: lb))
        p.closeSubpath()
        return p
    }
}
