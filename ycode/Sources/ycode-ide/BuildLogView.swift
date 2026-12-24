import Foundation
import SwiftUI
import YcodeBuild
import YcodeIDECore
import YcodeIDEShell

/// The build log on the Log page (P-122, L-160; `workflows-observed.md` §7),
/// one to one with the macOS `BuildLogView`: the 27-point scope bar ("All" |
/// "Recent" and "All Messages" | "All Issues" | "Errors Only" as toggles with
/// pills, "Export…" and the 177 × 24 filter at the right) over the log on
/// #262626 (light #FFFFFF): the target row with its glyph and red badge,
/// 18-point step, task and message rows with their counters and transcript
/// buttons, a transcript in a bordered box, and the 42-point summary row.
/// Rows are `BuildLogPage`'s.
struct BuildLogView: View {
    @State private var log: BuildLogShellModel
    var colors: ShellColors
    @Environment(\.colorScheme) private var scheme

    init(report: BuildReport, colors: ShellColors) {
        _log = State(initialValue: BuildLogShellModel(report: report))
        self.colors = colors
    }

    var dark: Bool { scheme == .dark }

    var body: some View {
        let c = colors
        VStack(spacing: 0) {
            scopeBar(c)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(log.rows) { r in
                        row(r, c)
                    }
                }
            }
            .background(IssueSymbol.color(BuildLogChrome.logBackground(dark: dark)))
            .shellTarget("build log rows")
        }
        .shellTarget("build log")
    }

    // MARK: Scope bar

    func scopeBar(_ c: ShellColors) -> some View {
        HStack(spacing: 0) {
            toggles(BuildLogChrome.scopeToggles, selected: log.scope.rawValue, name: "scope") {
                log.scope = BuildLogPage.Scope(rawValue: $0) ?? BuildLogPage.defaultScope
            }
            Rectangle().fill(IssueSymbol.color(BuildLogChrome.barSeparator(dark: dark)))
                .frame(width: 1, height: CGFloat(BuildLogChrome.groupSeparatorHeight))
                .padding(.horizontal, CGFloat(BuildLogChrome.groupSeparatorGap))
            toggles(BuildLogChrome.messageToggles, selected: log.messages.rawValue, name: "messages") {
                log.messages = BuildLogModel.Messages(rawValue: $0) ?? BuildLogPage.defaultMessages
            }
            Spacer(minLength: CGFloat(BuildLogChrome.barInset))
            exportButton(c)
                .padding(.trailing, CGFloat(BuildLogChrome.barInset))
            filterField(c)
                .frame(width: CGFloat(BuildLogChrome.filterSize.width), height: CGFloat(BuildLogChrome.filterSize.height))
                .shellTarget("build log filter")
        }
        .padding(.horizontal, CGFloat(BuildLogChrome.barInset))
        .frame(height: CGFloat(BuildLogChrome.barHeight))
        .background(IssueSymbol.color(BuildLogChrome.barBackground(dark: dark)))
        .overlay(alignment: .bottom) {
            Rectangle().fill(IssueSymbol.color(BuildLogChrome.barSeparator(dark: dark))).frame(height: 1)
        }
        .shellTarget("build log scope bar")
    }

    /// Exclusive toggles; the selected one a pill (#335273, light #D1E7FF
    /// with blue text).
    func toggles(_ items: [BuildLogChrome.Toggle], selected: Int, name: String, pick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: CGFloat(BuildLogChrome.toggleSpacing)) {
            ForEach(Array(items.enumerated()), id: \.offset) { pair in
                let on = pair.offset == selected
                Text(verbatim: tr(pair.element.title))
                    .font(Font.system(size: CGFloat(BuildLogChrome.toggleFontSize)))
                    .foregroundStyle(on ? IssueSymbol.color(BuildLogChrome.selectedText(dark: dark)) : colors.label)
                    .padding(.horizontal, CGFloat(BuildLogChrome.togglePadding))
                    .frame(height: CGFloat(BuildLogChrome.toggleHeight))
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: CGFloat(BuildLogChrome.pillRadius), style: .continuous)
                                .fill(IssueSymbol.color(BuildLogChrome.selectedPill(dark: dark)))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { pick(pair.offset) }
                    .help(tr(pair.element.help))
                    .accessibilityLabel(tr(pair.element.title))
                    .accessibilityValue(tr(on ? "on" : "off"))
                    .shellTarget("build log \(name) \(pair.element.title)")
            }
        }
    }

    /// "Export…" (66 × 22). The page has no save panel on Linux yet: the
    /// button copies the report, as the macOS button does with Option.
    func exportButton(_ c: ShellColors) -> some View {
        Text(verbatim: tr(BuildLogChrome.exportTitle))
            .font(Font.system(size: CGFloat(BuildLogChrome.toggleFontSize)))
            .foregroundStyle(c.label)
            .frame(width: CGFloat(BuildLogChrome.exportSize.width), height: CGFloat(BuildLogChrome.exportSize.height) - 2)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.popUpFill)
            }
            .frame(height: CGFloat(BuildLogChrome.exportSize.height))
            .contentShape(Rectangle())
            .onTapGesture { log.copyReport() }
            .help(tr(BuildLogChrome.exportHelp))
            .shellTarget("build log export")
    }

    /// The filter field: a magnifier and "Filter" in a filled capsule.
    func filterField(_ c: ShellColors) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(c.barIcon)
            TextField(tr(BuildLogChrome.filterPlaceholder), text: Binding(get: { log.filterText }, set: { log.filterText = $0 }))
                .textFieldStyle(.plain).font(ShellFonts.small)
        }
        .padding(.horizontal, 7)
        .frame(maxHeight: .infinity)
        .background {
            Capsule(style: .continuous).fill(c.searchFieldFill)
                .overlay { Capsule(style: .continuous).stroke(c.searchFieldRim, lineWidth: 1) }
        }
    }

    // MARK: Rows

    @ViewBuilder
    func row(_ r: BuildLogPage.Row, _ c: ShellColors) -> some View {
        switch r.kind {
        case .transcript: transcript(r, c)
        case .summary: summary(r, c)
        case .section, .step, .issue: line(r, c)
        }
    }

    func line(_ r: BuildLogPage.Row, _ c: ShellColors) -> some View {
        let target = r.kind == .section && r.isTarget
        return HStack(alignment: .center, spacing: 0) {
            Group {
                if let open = r.isOpen {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(c.chevron)
                        .frame(width: 13, height: 16)
                        .contentShape(Rectangle())
                        .onTapGesture { log.toggleRow(r.id) }
                        .shellTarget("build log disclosure \(r.title)")
                } else {
                    Color.clear.frame(width: 13, height: 16)
                }
            }
            .padding(.trailing, 3)
            if target {
                BuildLogTargetGlyph(badge: r.badge, colors: c)
                    .frame(width: CGFloat(BuildLogChrome.targetGlyphSize), height: CGFloat(BuildLogChrome.targetGlyphSize))
                    .padding(.trailing, 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: r.title).font(Font.system(size: 12, weight: .bold)).foregroundStyle(c.label).lineLimit(1)
                        .frame(height: 16)
                    if let d = r.detail {
                        Text(verbatim: tr(d)).font(Font.system(size: 11)).foregroundStyle(c.secondaryLabel).lineLimit(1).frame(height: 15)
                    }
                }
            } else if r.kind == .section {
                Text(verbatim: r.title).font(Font.system(size: 12, weight: .bold)).foregroundStyle(c.label).lineLimit(1)
            } else {
                if r.kind == .issue {
                    BuildLogMessageIcon(isError: r.severity == .error, colors: c)
                        .padding(.trailing, 5)
                } else if let s = r.status {
                    BuildLogGlyphShape(status: s).frame(width: CGFloat(BuildLogGlyph.size), height: CGFloat(BuildLogGlyph.size))
                        .padding(.trailing, 5)
                        .accessibilityLabel(BuildLogGlyph.label(s))
                }
                Text(verbatim: r.title).font(Font.system(size: 11)).foregroundStyle(c.label).lineLimit(1)
                if let d = r.detail {
                    Text(verbatim: tr(d)).font(Font.system(size: 11)).foregroundStyle(c.secondaryLabel).lineLimit(1).padding(.leading, 6)
                }
            }
            Spacer(minLength: 6)
            if r.kind == .step, r.errors + r.warnings > 0 {
                BuildLogCounters(errors: r.errors, warnings: r.warnings, colors: c)
                    .padding(.trailing, 8)
                    .shellTarget("build log counters \(r.title)")
            }
            if r.hasTranscript {
                BuildLogTranscriptButton(shown: r.transcriptShown, colors: c)
                    .onTapGesture { log.toggleTranscript(r.id) }
                    .help(tr(r.transcriptShown ? "Hide the transcript" : "Show the transcript"))
                    .accessibilityLabel(tr(r.transcriptShown ? "Hide the transcript" : "Show the transcript"))
                    .shellTarget("build log transcript \(r.title)")
            }
        }
        .padding(.leading, CGFloat(8 + Double(r.depth) * BuildLogMetrics.indent))
        .padding(.trailing, 10)
        .frame(height: CGFloat(BuildLogMetrics.rowHeight(r)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .shellTarget("build log row \(r.title)")
    }

    /// The summary row (42 points): the green check circle (23 × 23) or the
    /// red octagon with a white × (24 × 24), the bold line over the grey one.
    func summary(_ r: BuildLogPage.Row, _ c: ShellColors) -> some View {
        let ok = r.status == .succeeded
        let side = CGFloat(ok ? BuildLogChrome.successIconSize : BuildLogChrome.failureIconSize)
        return HStack(spacing: 6) {
            Color.clear.frame(width: 13, height: 16).padding(.trailing, 3)
            Group {
                if ok {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: side))
                        .foregroundStyle(IssueSymbol.color(BuildLogChrome.successColor))
                } else {
                    BuildLogOctagon(fill: c.error)
                }
            }
            .frame(width: side, height: side)
            .accessibilityLabel(tr(ok ? "Succeeded" : "Failed"))
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: r.title).font(Font.system(size: 12, weight: .bold)).foregroundStyle(c.label).lineLimit(1).frame(height: 16)
                Text(verbatim: tr(r.detail ?? "")).font(Font.system(size: 11)).foregroundStyle(c.secondaryLabel).lineLimit(1).frame(height: 15)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .frame(height: CGFloat(BuildLogMetrics.summaryRowHeight))
        .frame(maxWidth: .infinity, alignment: .leading)
        .shellTarget("build log summary")
    }

    /// The transcript box: the raw lines, monospaced, in a bordered box
    /// under the step's title (the same pass as the rows).
    func transcript(_ r: BuildLogPage.Row, _ c: ShellColors) -> some View {
        let p = CGFloat(BuildLogMetrics.transcriptPadding)
        let radius = CGFloat(BuildLogMetrics.transcriptCornerRadius)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(r.lines.enumerated()), id: \.offset) { pair in
                Text(verbatim: pair.element.isEmpty ? " " : pair.element)
                    .font(Font.system(size: CGFloat(BuildLogMetrics.transcriptFontSize), design: .monospaced))
                    .foregroundStyle(c.label)
                    .lineLimit(1)
                    .frame(height: CGFloat(BuildLogMetrics.transcriptLineHeight), alignment: .leading)
            }
        }
        .padding(p)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(c.fieldFill)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(c.fieldStroke, lineWidth: CGFloat(BuildLogMetrics.transcriptBorderWidth))
                }
        }
        .padding(.leading, CGFloat(8 + Double(r.depth) * BuildLogMetrics.indent + 16))
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .frame(height: CGFloat(BuildLogMetrics.rowHeight(r)))
        .shellTarget("build log transcript box")
    }
}

/// Ycode's own status glyph (`BuildLogGlyph`): a disc with a knocked-out
/// mark, as the macOS `BuildLogGlyphView` draws it.
struct BuildLogGlyphShape: View {
    var status: BuildLogStatus

    var body: some View {
        Canvas { ctx, size in
            let k = size.width / CGFloat(BuildLogGlyph.size)
            let rgb = BuildLogGlyph.color(status)
            ctx.fill(Path(ellipseIn: CGRect(origin: .zero, size: size)),
                     with: .color(Color(.sRGB, red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255)))
            var mark = Path()
            for line in BuildLogGlyph.mark(status) {
                for (i, pt) in line.enumerated() {
                    let q = CGPoint(x: CGFloat(pt.0) * k, y: CGFloat(pt.1) * k)
                    if i == 0 { mark.move(to: q) } else { mark.addLine(to: q) }
                }
            }
            ctx.stroke(mark, with: .color(.white),
                       style: StrokeStyle(lineWidth: CGFloat(BuildLogGlyph.markWidth) * k, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A red octagon with a white × (the summary of a failed build; a failed
/// build's error image in the Report navigator): OpenViews'
/// `xmark.octagon.fill` (round 3, its × knocked out) over a `cross`-coloured
/// square, so the × is white whatever is behind it, as the macOS IDE's
/// symbol draws it.
struct BuildLogOctagon: View {
    var fill: Color
    var cross: Color = .white

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack {
                Rectangle().fill(cross).frame(width: s * 0.5, height: s * 0.5)
                Image(systemName: ReportNavigatorModel.errorImageSymbol).resizable().foregroundStyle(fill)
            }
            .frame(width: s, height: s)
        }
    }
}

/// A 10 × 10 message icon: a yellow triangle with "!" or a red octagon with ×.
struct BuildLogMessageIcon: View {
    var isError: Bool
    var colors: ShellColors

    var body: some View {
        let side = CGFloat(BuildLogChrome.messageIconSize)
        Group {
            if isError {
                BuildLogOctagon(fill: colors.error)
            } else {
                ZStack {
                    IssueTriangle().fill(colors.warning)
                    VStack(spacing: 0.8) {
                        Capsule(style: .continuous).fill(Color.white).frame(width: 1.3, height: 3.6)
                        Circle().fill(Color.white).frame(width: 1.4, height: 1.4)
                    }
                    .offset(y: 1)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel(tr(isError ? "Error" : "Warning"))
    }
}

/// A step's right-end counters: "⚠ 1  ✖ 1" (warnings, then errors).
struct BuildLogCounters: View {
    var errors: Int
    var warnings: Int
    var colors: ShellColors

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(BuildLogChrome.counters(errors: errors, warnings: warnings).enumerated()), id: \.offset) { pair in
                HStack(spacing: 2) {
                    BuildLogMessageIcon(isError: pair.element.isError, colors: colors)
                    Text(verbatim: "\(pair.element.count)").font(Font.system(size: 11).monospacedDigit()).foregroundStyle(colors.secondaryLabel)
                }
            }
        }
        .accessibilityLabel("\(warnings) warnings, \(errors) errors")
    }
}

/// The transcript button: 33 × 13, a "≡" on a rounded #323232 fill.
struct BuildLogTranscriptButton: View {
    var shown: Bool
    var colors: ShellColors
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let s = BuildLogChrome.transcriptButtonSize
        Text(verbatim: tr(BuildLogChrome.transcriptButtonGlyph))
            .font(Font.system(size: CGFloat(BuildLogChrome.transcriptButtonGlyphSize), weight: .semibold))
            .foregroundStyle(shown ? colors.accent : colors.secondaryLabel)
            .frame(width: CGFloat(s.width), height: CGFloat(s.height))
            .background {
                RoundedRectangle(cornerRadius: CGFloat(BuildLogChrome.transcriptButtonRadius), style: .continuous)
                    .fill(IssueSymbol.color(BuildLogChrome.transcriptButtonFill(dark: scheme == .dark)))
            }
            .contentShape(Rectangle())
    }
}

/// A target's glyph: a rounded square in the accent colour with an inner
/// outline (the macOS `InspectorStyle.targetIcon`), and a red badge at its
/// lower right when the target has errors.
struct BuildLogTargetGlyph: View {
    var badge: BuildLogPage.Badge?
    var colors: ShellColors

    var body: some View {
        GeometryReader { g in
            let side = g.size.width
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: side * 0.225, style: .continuous).fill(colors.accent)
                    .overlay {
                        RoundedRectangle(cornerRadius: side * 0.08, style: .continuous)
                            .stroke(Color.white.opacity(0.9), lineWidth: max(1, side / 14))
                            .padding(side * 0.28)
                    }
                if badge != nil {
                    let b = CGFloat(BuildLogChrome.targetBadgeSize)
                    Circle().fill(colors.error).frame(width: b, height: b).offset(x: 1, y: 1)
                }
            }
        }
        .accessibilityLabel("Target")
    }
}

/// The build log's jump bar: "<project>" › "Build" › "No Selection" (P-122),
/// as the macOS `BuildLogView.jumpPath`.
struct BuildLogJumpBar: View {
    var report: BuildReport
    var colors: ShellColors

    var body: some View {
        let parts = BuildLogChrome.jumpBar(report)
        HStack(spacing: 4) {
            Image(systemName: report.context.containerKind == "Package" ? "shippingbox" : "folder.badge.gearshape")
                .font(.system(size: 11)).foregroundStyle(colors.accent)
            Text(verbatim: parts[0]).font(ShellFonts.small.weight(.medium)).foregroundStyle(colors.label)
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .semibold)).foregroundStyle(colors.tertiaryLabel)
            Image(systemName: "hammer").font(.system(size: 11)).foregroundStyle(colors.secondaryLabel)
            Text(verbatim: parts[1]).font(ShellFonts.small.weight(.medium)).foregroundStyle(colors.label)
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .semibold)).foregroundStyle(colors.tertiaryLabel)
            Text(verbatim: parts[2]).font(ShellFonts.small.weight(.medium)).foregroundStyle(colors.label)
        }
        .shellTarget("build log jump bar")
    }
}
