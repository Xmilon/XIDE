#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeProfiler

/// Gauge, the profiler's window, on Linux (L-158; `specs/ide/profiler.md`
/// §6), one to one with the macOS `GaugeWindowController`: the toolbar
/// (Record/Stop, the target, the elapsed time, the sample rate); the track
/// timeline (a drag selects a time range, a click clears it); below it the
/// Call Tree / Flame Graph / Source picker with the options and thread
/// menus, the search field and the status, and the inspector at the right.
/// Sizes and texts come from `GaugeLayout` / `GaugeTexts` (YcodeIDECore).
struct GaugeWindowView: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    static var windowSize: CGSize { CGSize(width: GaugeLayout.windowWidth, height: GaugeLayout.windowHeight) }

    var body: some View {
        let c = ShellColors(scheme)
        let _ = model.revision
        VStack(spacing: 0) {
            GaugeToolbar(model: model)
            Hairline(color: c.separator)
            if let message = model.placeholder {
                Text(verbatim: tr(message)).font(.system(size: 15)).foregroundStyle(c.secondaryLabel)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shellTarget("gauge placeholder")
            } else {
                let height = min(GaugeLayout.timelineMaxHeight, GaugeLayout.timelineHeight(model.tracks))
                ScrollView(.vertical) { GaugeTracksView(model: model) }
                    .frame(height: CGFloat(height))
                    .shellTarget("gauge timeline")
                Hairline(color: c.separator)
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        GaugeContentBar(model: model)
                        Hairline(color: c.separator)
                        GaugeContentArea(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Hairline(color: c.separator, vertical: true)
                    GaugeInspector(model: model).frame(width: CGFloat(GaugeLayout.inspectorWidth))
                }
            }
        }
        .frame(minWidth: CGFloat(GaugeLayout.minWidth), minHeight: CGFloat(GaugeLayout.minHeight))
        .background(c.content)
        .shellTarget("gauge")
    }
}

// MARK: - Toolbar

/// Record/Stop, the target, then the elapsed time and the sample rate at
/// the right, as the macOS window's unified toolbar.
struct GaugeToolbar: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let recording = model.isRecording
        HStack(spacing: 12) {
            Button { model.recordOrStop() } label: {
                Group {
                    if recording {
                        BarIcon(GaugeTexts.stopSymbol, size: 15, isEnabled: model.isRecordEnabled)
                    } else {
                        BarIcon(GaugeTexts.recordSymbol, size: 15, isEnabled: model.isRecordEnabled)   // OpenViews' record.circle (round 3)
                    }
                }
                .frame(width: 28, height: 24)
            }
            .buttonStyle(.plain)
            .disabled(!model.isRecordEnabled)
            .help(tr(recording ? GaugeTexts.stop : GaugeTexts.record))
            .shellTarget("gauge record")
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: tr(model.title)).font(.system(size: 13, weight: .semibold)).foregroundStyle(c.label).lineLimit(1)
                Text(verbatim: model.targetText).font(.system(size: 12, weight: .medium)).foregroundStyle(c.secondaryLabel).lineLimit(1)
            }
            .shellTarget("gauge target")
            Spacer(minLength: 12)
            Text(verbatim: tr(model.timeText)).font(.system(size: 12, design: .monospaced)).foregroundStyle(c.label)
                .shellTarget("gauge time")
            Text(verbatim: tr(model.rateText)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                .shellTarget("gauge rate")
        }
        .padding(.horizontal, 14)
        .frame(height: CGFloat(GaugeLayout.toolbarHeight))
        .shellTarget("gauge toolbar")
    }
}

// MARK: - Timeline

/// The ruler and the CPU, Signposts, Hangs, Frames and GPU tracks, drawn
/// as `GaugeTimelineView` draws them on macOS.
struct GaugeTracksView: View {
    var model: ShellGaugeModel
    @State private var dragStart: CGFloat?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let tracks = model.tracks
        let height = CGFloat(GaugeLayout.timelineHeight(tracks))
        let core = model.core
        let _ = model.revision
        GeometryReader { geo in
            let plotX = CGFloat(GaugeLayout.headerWidth)
            let plotW = max(10, geo.size.width - plotX - CGFloat(GaugeLayout.plotTrailing))
            Canvas { ctx, size in
                Self.draw(&ctx, size: size, core: core, tracks: tracks, plotX: plotX, plotW: plotW, colors: c)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    if dragStart == nil { dragStart = v.startLocation.x >= plotX ? v.startLocation.x : -1 }
                    guard let s = dragStart, s >= 0, abs(v.location.x - s) >= 3 else { return }
                    model.selectRange(from: Double(s - plotX), to: Double(v.location.x - plotX), plotWidth: Double(plotW))
                }
                .onEnded { v in
                    if let s = dragStart, s >= 0, abs(v.location.x - s) < 3 { model.clearRange() }
                    dragStart = nil
                })
        }
        .frame(height: height)
    }

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, core: GaugeModel, tracks: [GaugeLayout.Track], plotX: CGFloat, plotW: CGFloat,
                     colors c: ShellColors) {
        guard let t = core.trace else { return }
        let duration = core.duration
        func x(_ time: UInt64) -> CGFloat { plotX + CGFloat(Double(time) / Double(duration)) * plotW }
        func text(_ s: String, _ rect: CGRect, size: CGFloat, color: Color) {
            let r = ctx.resolve(Text(verbatim: s).font(.system(size: size)).foregroundStyle(color))
            ctx.draw(r, in: rect)
        }
        // Track headers, alternate fills and the header's edge.
        for (i, tr) in tracks.enumerated() {
            if i % 2 == 1 {
                ctx.fill(Path(CGRect(x: 0, y: tr.y, width: Double(size.width), height: tr.height)),
                         with: .color(c.rowSelection.opacity(GaugeLayout.alternateRowOpacity)))
            }
            text(tr.title, CGRect(x: 10, y: tr.y + (tr.height - 14) / 2, width: GaugeLayout.headerWidth - 14, height: 14), size: 11, color: c.secondaryLabel)
        }
        ctx.fill(Path(CGRect(x: plotX - 1, y: 0, width: 1, height: size.height)), with: .color(c.separator))

        // The ruler.
        let durationMs = Double(duration) / 1e6
        let step = GaugeLayout.rulerStep(durationMs: durationMs, plotWidth: Double(plotW))
        var ms = 0.0
        while ms <= durationMs {
            let px = plotX + CGFloat(ms / durationMs) * plotW
            ctx.fill(Path(CGRect(x: px, y: GaugeLayout.rulerHeight - 6, width: 1, height: 6)), with: .color(c.separator))
            text(GaugeLayout.rulerLabel(ms: ms, step: step), CGRect(x: px + 3, y: 3, width: 60, height: 13), size: 10, color: c.tertiaryLabel)
            ms += step
        }

        // CPU: samples per column, user and kernel; the selection's on top.
        let cpu = tracks[0]
        let columns = max(1, Int(plotW / 2))
        let counts = cpuCounts(t, core: core, columns: columns)
        let peak = CGFloat(max(1, counts.all.map { $0.user + $0.kernel }.max() ?? 1))
        let colW = plotW / CGFloat(columns)
        let usable = CGFloat(cpu.height) - 6
        let base = CGFloat(cpu.y + cpu.height) - 3
        for (i, v) in counts.all.enumerated() {
            let total = CGFloat(v.user + v.kernel) / peak * usable
            let kernel = CGFloat(v.kernel) / peak * usable
            let px = plotX + CGFloat(i) * colW
            let w = max(1, colW - 0.5)
            ctx.fill(Path(CGRect(x: px, y: base - total, width: w, height: total - kernel)), with: .color(c.accent.opacity(GaugeLayout.cpuUserOpacity)))
            ctx.fill(Path(CGRect(x: px, y: base - kernel, width: w, height: kernel)), with: .color(Color.red.opacity(GaugeLayout.cpuKernelOpacity)))
            if counts.selected[i] > 0 {
                let h = CGFloat(counts.selected[i]) / peak * usable
                ctx.fill(Path(CGRect(x: px, y: base - h, width: w, height: h)), with: .color(c.accent))
            }
        }

        // Signposts: intervals as capsules, events as diamonds.
        let names = GaugeTimeline.signpostRows(t, limit: GaugeLayout.maxSignpostRows)
        let palette: [Color] = [.purple, .teal, .indigo, .pink, .green, .brown]
        for (i, name) in names.enumerated() {
            let row = tracks[1 + i]
            for s in t.signposts where s.name == name {
                let x0 = x(s.begin)
                let cy = CGFloat(row.y + row.height / 2)
                if s.kind == .event {
                    var p = Path()
                    p.move(to: CGPoint(x: x0, y: cy - 5))
                    p.addLine(to: CGPoint(x: x0 + 4, y: cy))
                    p.addLine(to: CGPoint(x: x0, y: cy + 5))
                    p.addLine(to: CGPoint(x: x0 - 4, y: cy))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(.purple))
                    continue
                }
                let x1 = max(x0 + 2, x(s.end ?? s.begin))
                let r = CGRect(x: x0, y: CGFloat(row.y) + 3, width: x1 - x0, height: CGFloat(row.height) - 6)
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(palette[i % palette.count].opacity(s.flags.contains("open") ? 0.4 : 0.75)))
                if r.width > 40 {
                    text(s.message.isEmpty ? s.name : "\(s.name): \(s.message)", r.insetBy(dx: 4, dy: 0), size: 10, color: .white)
                }
            }
        }
        let after = 1 + max(1, names.count)
        // Hangs.
        let hangRow = tracks[after]
        for h in core.hangs {
            let r = CGRect(x: x(h.begin), y: CGFloat(hangRow.y) + 3, width: max(2, x(h.end) - x(h.begin)), height: CGFloat(hangRow.height) - 6)
            let severe = h.duration >= GaugeLayout.severeHangFactor * t.recording.hangThresholdNs
            ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color((severe ? Color.red : Color.orange).opacity(0.8)))
            if r.width > 70 {
                text(String(format: "%@ %.0f ms", GaugeTimeline.severity(h, threshold: t.recording.hangThresholdNs), Double(h.duration) / 1e6),
                     r.insetBy(dx: 4, dy: 0), size: 10, color: .white)
            }
        }
        // Frames: a tick per present, long frames red.
        let frameRow = tracks[after + 1]
        let long = Set(GaugeTimeline.longFrames(t.presents).map(\.time))
        for p in t.presents {
            ctx.fill(Path(CGRect(x: x(p), y: CGFloat(frameRow.y) + 4, width: 1, height: CGFloat(frameRow.height) - 8)),
                     with: .color((long.contains(p) ? Color.red : Color.green).opacity(0.8)))
        }
        // GPU: a bar per command buffer, height by GPU time.
        let gpuRow = tracks[after + 2]
        let gpuPeak = Double(max(1, t.gpu.map(\.gpuNs).max() ?? 1))
        for g in t.gpu {
            let h = max(2, CGFloat(Double(g.gpuNs) / gpuPeak) * (CGFloat(gpuRow.height) - 6))
            ctx.fill(Path(CGRect(x: x(g.submit), y: CGFloat(gpuRow.y + gpuRow.height) - 3 - h, width: max(1, x(g.end) - x(g.submit)), height: h)),
                     with: .color(Color.blue.opacity(0.6)))
        }
        // The selected range.
        if let r = core.range {
            let x0 = x(r.lowerBound), x1 = x(r.upperBound)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: size.height)), with: .color(c.accent.opacity(GaugeLayout.rangeFillOpacity)))
            ctx.fill(Path(CGRect(x: x0, y: 0, width: 1, height: size.height)), with: .color(c.accent.opacity(GaugeLayout.rangeEdgeOpacity)))
            ctx.fill(Path(CGRect(x: x1, y: 0, width: 1, height: size.height)), with: .color(c.accent.opacity(GaugeLayout.rangeEdgeOpacity)))
            text(String(format: "%.1f ms", Double(r.upperBound - r.lowerBound) / 1e6),
                 CGRect(x: x0 + 3, y: GaugeLayout.rulerHeight - 2, width: 80, height: 13), size: 10, color: c.accent)
        }
        ctx.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(c.separator))
    }
}

/// CPU samples per column (all, and the selected function's).
@MainActor
private func cpuCounts(_ t: GaugeTrace, core: GaugeModel, columns: Int) -> (all: [(user: Int, kernel: Int)], selected: [Int]) {
    let all = GaugeTimeline.cpuColumns(t, range: 0..<core.duration, columns: columns, threads: core.threads)
    var selected = [Int](repeating: 0, count: columns)
    if !core.selectedStacks.isEmpty {
        for i in 0..<t.samples.count where t.samples.state[i].isCPU && core.selectedStacks.contains(t.samples.stack[i]) {
            if let th = core.threads, !th.contains(t.samples.thread[i]) { continue }
            selected[min(columns - 1, Int(Double(t.samples.time[i]) / Double(core.duration) * Double(columns)))] += 1
        }
    }
    return (all.isEmpty ? Array(repeating: (0, 0), count: columns) : all, selected)
}

// MARK: - The bar over the content

/// [Call Tree | Flame Graph | Source] [Call Tree ▾] [thread ▾] [search] status.
struct GaugeContentBar: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { model.content }, set: { model.content = $0 })) {
                ForEach(GaugeModel.Content.allCases, id: \.self) { Text(verbatim: tr($0.title)).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .shellTarget("gauge content")
            Menu {
                ForEach(GaugeTexts.options, id: \.tag) { o in
                    Toggle(tr(o.title), isOn: Binding(get: { model.isOn(option: o.tag) }, set: { _ in model.choose(option: o.tag) }))
                }
                Divider()
                ForEach(GaugeTexts.charges, id: \.tag) { o in
                    Button(tr(o.title)) { model.choose(option: o.tag) }
                }
            } label: {
                PopUpLook(title: GaugeTexts.optionsTitle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .shellTarget("gauge options")
            Menu {
                Button(tr(GaugeTexts.allThreads)) { model.chooseThread(nil) }
                ForEach(model.threadChoices, id: \.id) { t in
                    Button(t.title) { model.chooseThread(t.id) }
                }
            } label: {
                PopUpLook(title: model.threadTitle)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: CGFloat(GaugeLayout.threadMenuMaxWidth))
            .fixedSize()
            .shellTarget("gauge threads")
            GaugeSearchField(text: Binding(get: { model.searchText }, set: { model.searchText = $0 }), colors: c)
                .frame(width: CGFloat(GaugeLayout.searchWidth))
                .shellTarget("gauge search")
            Text(verbatim: tr(model.statusText)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1)
                .shellTarget("gauge status")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: CGFloat(GaugeLayout.barHeight))
    }
}

/// The search field ("Find Symbol"), drawn as the debug area's filter field.
struct GaugeSearchField: View {
    @Binding var text: String
    var colors: ShellColors

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(colors.barIcon)
            TextField(tr(GaugeTexts.searchPlaceholder), text: $text).textFieldStyle(.plain).font(ShellFonts.small)
        }
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background {
            Capsule(style: .continuous).fill(colors.searchFieldFill)
                .overlay { Capsule(style: .continuous).stroke(colors.searchFieldRim, lineWidth: 1) }
        }
    }
}

// MARK: - Call tree, flame graph, source

struct GaugeContentArea: View {
    var model: ShellGaugeModel

    var body: some View {
        switch model.content {
        case .callTree: GaugeCallTree(model: model)
        case .flameGraph: GaugeFlameGraph(model: model)
        case .source: GaugeSourceView(model: model)
        }
    }
}

/// Weight, Self Weight and Symbol Name (with the image in secondary text);
/// the heaviest path open; a double-click opens Source.
struct GaugeCallTree: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let cols = GaugeLayout.columns
        let h = CGFloat(GaugeLayout.outlineRowHeight)
        let selected = model.selectedPath
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(cols.enumerated()), id: \.offset) { pair in
                    Text(verbatim: tr(pair.element.title)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
                        .frame(width: pair.offset < 2 ? CGFloat(pair.element.width) : nil, alignment: pair.offset < 2 ? .trailing : .leading)
                        .padding(.horizontal, 6)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            Hairline(color: c.separator)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.treeRows.enumerated()), id: \.offset) { pair in
                        let r = pair.element
                        let isSelected = r.id == selected
                        HStack(spacing: 0) {
                            Text(verbatim: r.weight).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(isSelected ? Color.white : c.label)
                                .frame(width: CGFloat(cols[0].width), alignment: .trailing).padding(.horizontal, 6)
                            Text(verbatim: r.selfWeight).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(isSelected ? Color.white : c.label)
                                .frame(width: CGFloat(cols[1].width), alignment: .trailing).padding(.horizontal, 6)
                            Group {
                                if r.isExpandable {
                                    Image(systemName: r.isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(isSelected ? Color.white : c.chevron)
                                        .frame(width: 13, height: h)
                                        .contentShape(Rectangle())
                                        .onTapGesture { model.setExpanded(r.id, !r.isExpanded) }
                                } else {
                                    Color.clear.frame(width: 13, height: h)
                                }
                            }
                            .padding(.leading, 6 + CGFloat(GaugeLayout.indentPerLevel) * CGFloat(r.level))
                            Text(verbatim: r.name).font(.system(size: 12, weight: r.isApp ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.white : (r.isApp || r.imageName.isEmpty ? c.label : c.secondaryLabel))
                                .background { if r.matchesSearch { Rectangle().fill(Color.yellow.opacity(0.5)) } }
                                .lineLimit(1).padding(.leading, 3)
                            if !r.imageName.isEmpty {
                                Text(verbatim: "   " + r.imageName).font(.system(size: 11)).foregroundStyle(isSelected ? Color.white : c.tertiaryLabel).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                        }
                        .frame(height: h)
                        .background((isSelected ? c.accent : (pair.offset % 2 == 1 ? c.rowSelection.opacity(0.35) : Color.clear)))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { model.openSource(r.id) }
                        .onTapGesture { model.select(r.id) }
                        .shellTarget("gauge row \(pair.offset)")
                    }
                }
            }
        }
        .shellTarget("gauge call tree")
    }
}

/// The flame graph: the outermost frames at the bottom; a click selects
/// the box's node; the selection is outlined.
struct GaugeFlameGraph: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        let _ = model.revision
        let core = model.core
        let row = CGFloat(GaugeLayout.flameRow)
        if let fg = core.flame, fg.total > 0 {
            GeometryReader { geo in
                let height = max(geo.size.height, CGFloat(fg.maxDepth + 1) * row + 12)
                ScrollView(.vertical) {
                    Canvas { ctx, size in
                        let selected = core.selectedPath
                        for b in fg.boxes {
                            let r = Self.rect(b, total: fg.total, size: size)
                            guard r.width >= 0.5 else { continue }
                            ctx.fill(Path(roundedRect: r.insetBy(dx: 0.25, dy: 0), cornerRadius: 2), with: .color(Self.color(b)))
                            if let selected, b.path == selected {
                                ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 2), with: .color(c.label), lineWidth: 1.5)
                            }
                            if r.width > 30 {
                                let label = ctx.resolve(Text(verbatim: b.name).font(.system(size: 11)).foregroundStyle(Color.black.opacity(0.85)))
                                ctx.draw(label, in: CGRect(x: r.minX + 3, y: r.minY + 2, width: r.width - 6, height: r.height - 2))
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onEnded { v in
                        let size = CGSize(width: geo.size.width, height: height)
                        if let b = fg.boxes.first(where: { Self.rect($0, total: fg.total, size: size).contains(v.location) }) { model.select(b.path) }
                    })
                }
            }
            .background(c.content)
            .shellTarget("gauge flame graph")
        } else {
            Text(tr(GaugeTexts.noSamples)).font(.system(size: 13)).foregroundStyle(c.secondaryLabel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .shellTarget("gauge flame graph")
        }
    }

    static func rect(_ b: FlameGraph.Box, total: Int, size: CGSize) -> CGRect {
        let scale = size.width / CGFloat(max(1, total))
        let row = CGFloat(GaugeLayout.flameRow)
        return CGRect(x: CGFloat(b.start) * scale, y: size.height - 6 - CGFloat(b.depth + 1) * row, width: CGFloat(b.width) * scale, height: row - 1)
    }

    static func color(_ b: FlameGraph.Box) -> Color {
        let f = GaugeLayout.flameFill(name: b.name, image: b.image, kind: b.kind)
        if let w = f.white { return Color(white: w) }
        return Color(hue: f.hue, saturation: f.saturation, brightness: f.brightness)
    }
}

/// The selected function's file with self and total samples per line,
/// hot lines tinted.
struct GaugeSourceView: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        switch model.sourceContent {
        case .message(let m):
            Text(verbatim: tr(m)).font(.system(size: 13)).foregroundStyle(c.secondaryLabel)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
                .shellTarget("gauge source")
        case .lines(let header, let rows):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: header).font(.system(size: 12, weight: .semibold)).foregroundStyle(c.label).padding(.bottom, 8)
                    ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                        Text(verbatim: pair.element.counts + pair.element.text).font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(c.label).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(pair.element.heat.map { Color.orange.opacity(0.12 + 0.5 * $0) } ?? Color.clear)
                    }
                }
                .padding(8)
            }
            .shellTarget("gauge source")
        }
    }
}

// MARK: - Inspector

/// The heaviest stack, the selection, signposts, hangs and the recording.
struct GaugeInspector: View {
    var model: ShellGaugeModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = ShellColors(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.inspector.enumerated()), id: \.offset) { pair in
                    Text(verbatim: tr(pair.element.header)).font(.system(size: 11, weight: .semibold)).foregroundStyle(c.secondaryLabel)
                        .padding(.top, pair.offset == 0 ? 0 : 10)
                    ForEach(Array(pair.element.lines.enumerated()), id: \.offset) { line in
                        Self.line(line.element, c)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .shellTarget("gauge inspector")
    }

    @ViewBuilder static func line(_ l: ShellGaugeModel.InspectorLine, _ c: ShellColors) -> some View {
        switch l.style {
        case .body:
            Text(verbatim: l.text).font(.system(size: 11.5)).foregroundStyle(c.label)
        case .secondary:
            Text(verbatim: l.text).font(.system(size: 10.5)).foregroundStyle(c.secondaryLabel)
        case .stack(let percent, let isApp, let image):
            HStack(spacing: 4) {
                Text(verbatim: percent).font(.system(size: 11, design: .monospaced)).foregroundStyle(c.secondaryLabel)
                Text(verbatim: l.text).font(.system(size: 11.5, weight: isApp ? .semibold : .regular)).foregroundStyle(c.label).lineLimit(1)
                if !image.isEmpty { Text(verbatim: image).font(.system(size: 10.5)).foregroundStyle(c.tertiaryLabel).lineLimit(1) }
            }
        }
    }
}
#endif
