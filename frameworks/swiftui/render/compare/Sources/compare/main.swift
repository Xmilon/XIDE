// The pictures keep their shape: SoftwareRasterizer does not stretch images.
//
// Draws the same display lists with SoftwareRasterizer and GPUCompositor and
// prints how far the pixels differ (premultiplied, 0-255), then times a
// realistic list. Run it with XIDE_RENDER_LIBRARY set to libxide_render.so;
// with COMPARE_OUT set to a folder it writes both pictures of every case.

import Foundation
import OVRender
import OVText

final class FaceSource: GlyphOutlineSource, @unchecked Sendable {
    let face: any FontFace
    let unitsPerEm: Double
    init(_ face: any FontFace) { (self.face, unitsPerEm) = (face, face.designUnitsPerEm) }
    func outline(of glyph: UInt32) -> RenderPath? {
        guard let els = face.outline(of: glyph), !els.isEmpty else { return nil }
        return RenderPath(els.map { e in
            switch e {
            case let .move(x, y): return .move(CGPoint(x: x, y: y))
            case let .line(x, y): return .line(CGPoint(x: x, y: y))
            case let .quad(x, y, cx, cy): return .quad(CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
            case .close: return .close
            }
        })
    }
}

let catalog = FontCatalog()
catalog.addBundledFonts()
let sans = FaceSource(catalog.face(for: FontRequest())!)
let mono = FaceSource(catalog.face(for: FontRequest(design: .monospaced))!)

var nextID: UInt64 = 0
func item(_ c: DisplayItem.Content) -> DisplayItem {
    nextID += 1
    return DisplayItem(id: DisplayItemID(nextID), c)
}
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> RenderPaint { .color(RenderColor(red: r, green: g, blue: b, alpha: a)) }
func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
func fill(_ p: RenderPath, _ paint: RenderPaint, _ rule: RenderFillRule = .nonZero) -> DisplayItem { item(.fill(p, paint, rule)) }
func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ paint: RenderPaint) -> DisplayItem { fill(RenderPath(rect: rect(x, y, w, h)), paint) }
func stroke(_ p: RenderPath, _ paint: RenderPaint, _ s: RenderStroke) -> DisplayItem { item(.stroke(p, paint, s)) }
func group(_ children: [DisplayItem], transform: RenderTransform = .identity, opacity: Double = 1, blend: RenderBlendMode = .normal,
           clips: [RenderClip] = [], mask: DisplayList? = nil, effects: [RenderEffect] = []) -> DisplayItem {
    item(.group(DisplayGroup(transform: transform, opacity: opacity, blendMode: blend, clips: clips, mask: mask, effects: effects, children: children)))
}
func text(_ s: String, _ x: Double, _ y: Double, _ size: Double, _ paint: RenderPaint, _ source: FaceSource = sans, shear: Double = 0) -> DisplayItem {
    var glyphs: [UInt32] = [], positions: [CGPoint] = [], at = x
    for u in s.unicodeScalars {
        guard let g = source.face.glyph(for: u) else { continue }
        glyphs.append(g)
        positions.append(CGPoint(x: at, y: y))
        at += source.face.advance(of: g, size: size)
    }
    return item(.glyphs(RenderGlyphRun(source: GlyphSourceRef(source), size: size, glyphs: glyphs, positions: positions, paint: paint, shear: shear)))
}

/// A rounded rectangle as SwiftUICore's Path draws it.
func rounded(_ r: CGRect, _ radius: Double, continuous: Bool = false) -> RenderPath {
    let e = min(radius * (continuous ? 1.28 : 1), min(r.width, r.height) / 2), k = e * (continuous ? 0.33 : 0.44771525)
    let (x0, y0, x1, y1) = (r.minX, r.minY, r.maxX, r.maxY)
    var p = RenderPath()
    p.move(to: CGPoint(x: x0 + e, y: y0))
    p.line(to: CGPoint(x: x1 - e, y: y0))
    p.cubic(to: CGPoint(x: x1, y: y0 + e), control1: CGPoint(x: x1 - k, y: y0), control2: CGPoint(x: x1, y: y0 + k))
    p.line(to: CGPoint(x: x1, y: y1 - e))
    p.cubic(to: CGPoint(x: x1 - e, y: y1), control1: CGPoint(x: x1, y: y1 - k), control2: CGPoint(x: x1 - k, y: y1))
    p.line(to: CGPoint(x: x0 + e, y: y1))
    p.cubic(to: CGPoint(x: x0, y: y1 - e), control1: CGPoint(x: x0 + k, y: y1), control2: CGPoint(x: x0, y: y1 - k))
    p.line(to: CGPoint(x: x0, y: y0 + e))
    p.cubic(to: CGPoint(x: x0 + e, y: y0), control1: CGPoint(x: x0, y: y0 + k), control2: CGPoint(x: x0 + k, y: y0))
    p.close()
    return p
}
func ellipse(_ r: CGRect) -> RenderPath {
    let (cx, cy, rx, ry) = (r.midX, r.midY, r.width / 2, r.height / 2), k = 0.5522847498
    var p = RenderPath()
    p.move(to: CGPoint(x: cx + rx, y: cy))
    p.cubic(to: CGPoint(x: cx, y: cy + ry), control1: CGPoint(x: cx + rx, y: cy + k * ry), control2: CGPoint(x: cx + k * rx, y: cy + ry))
    p.cubic(to: CGPoint(x: cx - rx, y: cy), control1: CGPoint(x: cx - k * rx, y: cy + ry), control2: CGPoint(x: cx - rx, y: cy + k * ry))
    p.cubic(to: CGPoint(x: cx, y: cy - ry), control1: CGPoint(x: cx - rx, y: cy - k * ry), control2: CGPoint(x: cx - k * rx, y: cy - ry))
    p.cubic(to: CGPoint(x: cx + rx, y: cy), control1: CGPoint(x: cx + k * rx, y: cy - ry), control2: CGPoint(x: cx + rx, y: cy - k * ry))
    p.close()
    return p
}
func star(_ cx: Double, _ cy: Double, _ r: Double) -> RenderPath {
    var p = RenderPath()
    for i in 0..<5 {
        let a = Double(i) * 4 * .pi / 5 - .pi / 2
        let q = CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
        if i == 0 { p.move(to: q) } else { p.line(to: q) }
    }
    p.close()
    return p
}
func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> RenderPath {
    RenderPath([.move(CGPoint(x: x0, y: y0)), .line(CGPoint(x: x1, y: y1))])
}
func picture(_ w: Int, _ h: Int) -> RenderImage {
    var p = PixelImage(size: PixelSize(width: w, height: h))
    for y in 0..<h {
        for x in 0..<w {
            let a = x > w * 3 / 4 ? 128 : 255, i = (y * w + x) * 4
            let c = [x * 255 / w, y * 255 / h, (x / 8 + y / 8) % 2 * 200]
            for j in 0..<3 { p.rgba[i + j] = UInt8(c[j] * a / 255) }
            p.rgba[i + 3] = UInt8(a)
        }
    }
    return RenderImage(source: .pixels(p), pixelSize: p.size)
}

let red = rgb(0.9, 0.2, 0.15), blue = rgb(0.1, 0.35, 0.9), ink = rgb(0.1, 0.1, 0.12), half = rgb(0.1, 0.6, 0.3, 0.5)
let stops = [RenderGradientStop(color: RenderColor(red: 1, green: 0.2, blue: 0.1), location: 0),
             RenderGradientStop(color: RenderColor(red: 0.9, green: 0.9, blue: 0.2, alpha: 0.6), location: 0.4),
             RenderGradientStop(color: RenderColor(red: 0.1, green: 0.3, blue: 0.9), location: 1)]
let photo = picture(120, 90), big = picture(640, 480)
let sample = "The quick brown fox jumps over 0123456789 {lazy} dogs; WAVE @#&"
let shapes = [box(20, 20, 80, 60, red), fill(ellipse(rect(70, 40, 70, 70)), blue), text("Overlay", 40, 100, 22, ink)]
func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
func imageItem(_ i: RenderImage, _ r: CGRect, _ q: RenderInterpolation, _ o: Double = 1) -> DisplayItem { item(.image(i, rect: r, interpolation: q, opacity: o)) }

let blends: [(String, RenderBlendMode)] = [
    ("multiply", .multiply), ("screen", .screen), ("overlay", .overlay), ("darken", .darken), ("lighten", .lighten), ("colorDodge", .colorDodge),
    ("colorBurn", .colorBurn), ("softLight", .softLight), ("hardLight", .hardLight), ("difference", .difference), ("exclusion", .exclusion),
    ("hue", .hue), ("saturation", .saturation), ("color", .color), ("luminosity", .luminosity), ("plusLighter", .plusLighter)]

var cases: [(String, [DisplayItem])] = [
    ("rects", [box(10, 10, 50, 30, red), box(70.3, 10.6, 41.7, 20.2, blue), box(20, 30, 80, 60, half), box(130, 12.25, 0.5, 70, ink)]),
    ("rounded rects", [fill(rounded(rect(10, 10, 90, 50), 12), red), fill(rounded(rect(110.3, 10.7, 60.2, 24.5), 6), blue),
                       fill(rounded(rect(20, 70, 100, 30), 15), half), fill(rounded(rect(130, 60, 40, 40), 3), ink)]),
    ("continuous corners", [fill(rounded(rect(10, 10, 90, 50), 12, continuous: true), red), fill(rounded(rect(110.3, 10.7, 60.2, 60.5), 20, continuous: true), blue)]),
    ("ellipses", [fill(ellipse(rect(10, 10, 60, 60)), red), fill(ellipse(rect(80, 20, 90, 33)), blue), fill(ellipse(rect(20.3, 80.2, 7, 7)), ink)]),
    ("rect strokes", [stroke(RenderPath(rect: rect(10, 10, 60, 40)), red, RenderStroke(lineWidth: 1)), stroke(RenderPath(rect: rect(80.5, 10.5, 60, 40)), blue, RenderStroke(lineWidth: 3)),
                      stroke(rounded(rect(10.5, 60.5, 80, 30), 8), ink, RenderStroke(lineWidth: 1)), stroke(rounded(rect(100, 60, 70, 40), 10, continuous: true), half, RenderStroke(lineWidth: 2)),
                      stroke(ellipse(rect(150, 10, 30, 30)), red, RenderStroke(lineWidth: 1.5))]),
    ("lines", [stroke(line(10, 10.5, 180, 10.5), ink, RenderStroke(lineWidth: 1)), stroke(line(10, 20, 180, 70), red, RenderStroke(lineWidth: 2)),
               stroke(line(20, 90, 90, 60), blue, RenderStroke(lineWidth: 8, lineCap: .round)), stroke(line(110, 100, 180, 80), half, RenderStroke(lineWidth: 6, lineCap: .square))]),
    ("masked paths", [fill(star(50, 50, 40), red), fill(star(140, 50, 40), blue, .evenOdd), stroke(star(50, 110, 20), ink, RenderStroke(lineWidth: 2, lineJoin: .round)),
                      stroke(line(80, 110.5, 190, 110.5), ink, RenderStroke(lineWidth: 1, dash: [4, 3])), stroke(rounded(rect(90, 85, 90, 18), 5), blue, RenderStroke(lineWidth: 1.5, dash: [5, 3], dashPhase: 2))]),
    ("large path", [fill(star(200, 150, 400), half)]),
    ("linear gradients", [box(10, 10, 80, 50, .linearGradient(stops: stops, start: at(10, 10), end: at(90, 60), spread: .pad)),
                          box(100, 10, 80, 50, .linearGradient(stops: stops, start: at(120, 10), end: at(140, 20), spread: .repeat)),
                          fill(rounded(rect(10, 70, 80, 40), 10), .linearGradient(stops: stops, start: at(30, 70), end: at(50, 70), spread: .reflect)),
                          text("Gradient", 100, 100, 24, .linearGradient(stops: stops, start: at(100, 80), end: at(180, 100), spread: .pad))]),
    ("radial gradients", [box(10, 10, 80, 80, .radialGradient(stops: stops, center: at(50, 50), startRadius: 0, endRadius: 40, spread: .pad)),
                          fill(ellipse(rect(100, 10, 80, 80)), .radialGradient(stops: stops, center: at(130, 40), startRadius: 10, endRadius: 30, spread: .pad))]),
    ("conic gradients", [box(10, 10, 80, 80, .conicGradient(stops: stops, center: at(50, 50), startAngle: 0, endAngle: 2 * .pi)),
                         fill(ellipse(rect(100, 10, 80, 80)), .conicGradient(stops: stops, center: at(140, 50), startAngle: 0.7, endAngle: 4))]),
    ("image 1:1", [imageItem(photo, rect(10, 10, 60, 45), .medium), imageItem(photo, rect(80.3, 20.4, 60, 45), .medium, 0.5)]),
    ("image larger", [imageItem(photo, rect(10, 10, 140, 105), .medium)]),
    ("image nearest", [imageItem(photo, rect(10, 10, 140, 105), .none)]),
    ("image smaller", [imageItem(photo, rect(10, 10, 40, 30), .medium), imageItem(big, rect(70, 10, 100, 75), .high), imageItem(big, rect(10, 60, 32, 24), .low)]),
    ("image rotated", [group([imageItem(photo, rect(-52, -39, 104, 78), .medium)], transform: RenderTransform.translation(100, 65).concatenating(.rotation(0.4)))]),
    ("text 13", [text(sample, 6, 20, 13, ink), text(sample, 6.3, 40.4, 13, blue, mono), text(sample, 6, 60, 13, red, shear: 0.2)]),
    ("text sizes", [text(sample, 6, 14, 9, ink), text(sample, 6, 32, 11, ink), text("Heading 28", 6, 64, 28, ink), text("Ag&", 6, 124, 60, half)]),
    ("text rotated", [group([text(sample, 0, 0, 14, ink)], transform: RenderTransform.translation(10, 20).concatenating(.rotation(0.25)))]),
    ("shadow", [group([fill(rounded(rect(30, 30, 80, 50), 10), rgb(1, 1, 1))], effects: [.shadow(color: RenderColor(red: 0, green: 0, blue: 0, alpha: 0.4), radius: 8, x: 0, y: 4)]),
                group([text("Glow", 125, 70, 24, red)], effects: [.shadow(color: RenderColor(red: 0, green: 0, blue: 1), radius: 2, x: 0, y: 1.5)])]),
    ("blur", [group(shapes, effects: [.blur(radius: 6)]), group([box(150, 20, 30, 60, blue)], effects: [.blur(radius: 1.5)])]),
    ("blur + shadow", [group(shapes, opacity: 0.8, effects: [.blur(radius: 2), .shadow(color: .black, radius: 6, x: 5, y: 5)])]),
    ("opacity", [group(shapes, opacity: 0.5), group([box(150, 20, 30, 60, blue)], opacity: 0.3)]),
    ("rect clip", [group(shapes, clips: [RenderClip(path: RenderPath(rect: rect(30.3, 30.2, 70.6, 50.4)))])]),
    ("rounded clip", [group(shapes, clips: [RenderClip(path: rounded(rect(25, 25, 90, 70), 20))]),
                      group([imageItem(photo, rect(125, 20, 60, 45), .medium)], clips: [RenderClip(path: ellipse(rect(135, 22, 40, 40)))])]),
    ("path clip", [group(shapes, clips: [RenderClip(path: star(75, 65, 55))]), group([box(130, 20, 50, 80, blue)], clips: [RenderClip(path: ellipse(rect(140, 30, 30, 30)), inverse: true)]),]),
    ("stroke clip", [group(shapes, clips: [RenderClip(path: rounded(rect(25, 25, 90, 70), 20), stroke: RenderStroke(lineWidth: 8))])]),
    ("large clip", [group([box(0, 0, 200, 130, blue)], clips: [RenderClip(path: star(100, 65, 300), fillRule: .evenOdd)])]),
    ("nested clips", [group([group(shapes, clips: [RenderClip(path: rounded(rect(25, 25, 90, 70), 20))])], clips: [RenderClip(path: rounded(rect(40, 10, 60, 110), 14))])]),
    ("mask", [group(shapes, mask: DisplayList([box(20, 20, 120, 90, .linearGradient(stops: [RenderGradientStop(color: .black, location: 0), RenderGradientStop(color: .clear, location: 1)], start: at(20, 0), end: at(140, 0), spread: .pad))]))]),
    ("nested groups", [group([group(shapes, transform: .translation(10, 5), opacity: 0.7), group([box(100, 60, 60, 40, red)], effects: [.shadow(color: .black, radius: 4, x: 0, y: 2)])], opacity: 0.6)]),
]
for (name, mode) in blends {
    cases.append(("blend " + name, [box(0, 0, 100, 130, rgb(0.8, 0.5, 0.2)), box(100, 0, 100, 130, .linearGradient(stops: stops, start: at(100, 0), end: at(200, 130), spread: .pad)),
                                    group([box(30, 20, 140, 40, rgb(0.3, 0.6, 0.7)), fill(ellipse(rect(60, 50, 80, 60)), rgb(0.9, 0.3, 0.6, 0.6))], opacity: 0.8, blend: mode)]))
}

/// An editor window: sidebar rows, a toolbar and highlighted code, about 2500 items.
func editor(_ width: Double, _ height: Double, scroll: Double) -> DisplayList {
    nextID = 0
    var items = [box(0, 0, width, height, rgb(0.98, 0.98, 0.99)), box(0, 0, 260, height, rgb(0.93, 0.93, 0.95)), box(0, 0, width, 52, .linearGradient(stops: [
        RenderGradientStop(color: RenderColor(red: 0.97, green: 0.97, blue: 0.98), location: 0), RenderGradientStop(color: RenderColor(red: 0.91, green: 0.91, blue: 0.93), location: 1)],
        start: at(0, 0), end: at(0, 52), spread: .pad))]
    for i in 0..<14 {
        let x = 280 + Double(i) * 58
        items.append(group([fill(rounded(rect(x, 12, 50, 28), 7, continuous: true), rgb(1, 1, 1))], effects: i % 5 == 0 ? [.shadow(color: RenderColor(red: 0, green: 0, blue: 0, alpha: 0.25), radius: 3, x: 0, y: 1)] : []))
        items.append(stroke(rounded(rect(x + 0.5, 12.5, 49, 27), 6.5, continuous: true), rgb(0, 0, 0, 0.15), RenderStroke(lineWidth: 1)))
        items.append(fill(star(x + 14, 26, 6), blue))
        items.append(text("Run", x + 24, 30, 11, ink))
    }
    var rows: [DisplayItem] = []
    for i in 0..<60 {
        let y = Double(i) * 24 - scroll.truncatingRemainder(dividingBy: 24)
        if i % 7 == 3 { rows.append(fill(rounded(rect(8, y, 244, 22), 5), rgb(0.1, 0.4, 0.9, 0.9))) }
        rows.append(imageItem(photo, rect(20 + Double(i % 3) * 12, y + 5, 16, 12), .medium))
        rows.append(fill(star(12, y + 11, 4), ink))
        rows.append(text("SourceFile\(i % 23).swift", 42 + Double(i % 3) * 12, y + 15, 13, ink))
    }
    items.append(group(rows, transform: .translation(0, 60), clips: [RenderClip(path: RenderPath(rect: rect(0, 0, 260, height - 60)))]))
    let words = ["func ", "render", "(_ frame: ", "RenderFrame", ") throws ", "-> ", "FrameReport ", "{ ", "let ", "size = ", "surface", ".pixelSize ", "// 42", "\"text\"", ", nil"]
    var code: [DisplayItem] = []
    for row in 0..<Int((height - 60) / 17 + 2) {
        let y = Double(row) * 17 - scroll.truncatingRemainder(dividingBy: 17)
        code.append(text("\(row + 1)", 12, y + 13, 11, rgb(0.6, 0.6, 0.65), mono))
        var x = 50.0 + Double(row % 4) * 20
        for k in 0..<max(1, 2200 / Int((height - 60) / 17 + 2)) {
            let w = words[(row * 7 + k * 3) % words.count]
            code.append(text(w, x, y + 13, 12, [ink, blue, red, rgb(0.4, 0.2, 0.7)][(row + k) % 4], mono))
            x += Double(w.count) * 7.2
        }
        if row % 9 == 4 { code.append(box(45, y, width - 330, 17, rgb(1, 0.9, 0.3, 0.2))) }
    }
    items.append(group(code, transform: .translation(262, 56), clips: [RenderClip(path: RenderPath(rect: rect(0, 0, width - 262, height - 56)))]))
    return DisplayList(items)
}

func count(_ items: [DisplayItem]) -> Int { items.reduce(0) { n, i in if case .group(let g) = i.content { return n + 1 + count(g.children) } else { return n + 1 } } }
let out = ProcessInfo.processInfo.environment["COMPARE_OUT"]
func save(_ p: PixelImage, _ name: String) {
    guard let out else { return }
    let head = "P7\nWIDTH \(p.size.width)\nHEIGHT \(p.size.height)\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
    try? (Data(head.utf8) + Data(p.rgba)).write(to: URL(fileURLWithPath: out).appendingPathComponent(name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ":", with: "") + ".pam"))
}

var worst = 0
func compare(_ name: String, _ list: DisplayList, _ size: PixelSize, _ scale: Double, _ c: GPUCompositor, _ background: RenderColor) throws {
    let software = SoftwareRasterizer()
    software.cachesGlyphRuns = false
    let frame = RenderFrame(displayList: list, scale: scale, background: background)
    let a = software.render(frame, size: size)
    try c.render(frame)
    let b = try c.readback()
    var most = 0, sum = 0, off = 0, ink = 0
    for i in stride(from: 0, to: a.rgba.count, by: 4) {
        var d = 0
        for j in i..<i + 4 {
            let e = abs(Int(a.rgba[j]) - Int(b.rgba[j]))
            d = max(d, e)
            sum += e
        }
        most = max(most, d)
        if d > 8 { off += 1 }
        if a.rgba[i..<i + 4] != a.rgba[0..<4] { ink += 1 }
    }
    worst = max(worst, most)
    let mean = Double(sum) / Double(a.rgba.count), inInk = Double(sum) / Double(max(1, ink) * 4)
    print(name.padding(toLength: 24, withPad: " ", startingAt: 0), String(format: "max %3d  mean %.4f  mean over drawn pixels %.3f  pixels off by more than 8: %d of %d", most, mean, inInk, off, ink))
    save(a, name + "-cpu")
    save(b, name + "-gpu")
}

let size = PixelSize(width: 400, height: 260)
let surface = OffscreenSurface(pixelSize: size, contentScale: 2)
GPUCompositor.warmUp() // as an app does at launch
let gpu = try GPUCompositor(surface: surface)
print(gpu.backendDescription)
for (name, items) in cases {
    if CommandLine.arguments.count > 1, !CommandLine.arguments[1...].contains(where: { name.contains($0) }) { continue }
    try compare(name, DisplayList(items), size, 2, gpu, .white)
}
guard CommandLine.arguments.count == 1 else { exit(0) }

surface.pixelSize = PixelSize(width: 900, height: 700)
gpu.surfaceDidResize()
try compare("resized, scale 1.5", DisplayList(cases.flatMap(\.1)), surface.pixelSize, 1.5, gpu, .clear)

let (w, h) = (1600.0, 1000.0)
surface.pixelSize = PixelSize(width: Int(w * 2), height: Int(h * 2))
try compare("editor", editor(w, h, scroll: 0), surface.pixelSize, 2, gpu, .white)

func milliseconds(_ body: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}
func summary(_ t: [Double]) -> String { let s = t.sorted(); return String(format: "median %.2f  95%% %.2f  max %.2f ms", s[s.count / 2], s[s.count * 95 / 100], s.last!) }
let fresh = try GPUCompositor(surface: surface)
let lists = (0..<200).map { editor(w, h, scroll: Double($0) * 1.5) }
print("editor: \(count(lists[0].items)) items at \(surface.pixelSize.width) x \(surface.pixelSize.height)")
print(String(format: "first frame %.2f ms", try milliseconds { try fresh.render(RenderFrame(displayList: lists[0], scale: 2, background: .white)) }))
func scroll(_ name: String, _ lists: [DisplayList]) throws {
    var times: [Double] = [], raster: [Double] = []
    for l in lists {
        // As in a window: the GPU is done with the frame before.
        usleep(4000)
        times.append(try milliseconds { raster.append(try fresh.render(RenderFrame(displayList: l, scale: 2, background: .white)).rasterSeconds * 1000) })
    }
    print("\(name), CPU:", summary(times), " of it new masks:", summary(raster))
}
try scroll("scrolling by whole pixels", Array(lists.dropFirst()))
try scroll("scrolling by 0.37 points", (0..<200).map { editor(w, h, scroll: Double($0) * 0.37) })
let rush = try milliseconds { for l in lists { try fresh.render(RenderFrame(displayList: l, scale: 2, background: .white)) } }
print(String(format: "frames without a pause (CPU or GPU, whichever is slower): %.2f ms each", rush / Double(lists.count)))
let same = RenderFrame(displayList: lists[199], scale: 2, background: .white)
print("unchanged frame, CPU:  ", summary(try (0..<50).map { _ in try milliseconds { try fresh.render(same) } }))
let cpu = SoftwareCompositor(surface: surface)
try cpu.render(RenderFrame(displayList: lists[0], scale: 2, background: .white))
print("SoftwareCompositor, scrolling frame:", summary(try lists[1..<12].map { l in try milliseconds { try cpu.render(RenderFrame(displayList: l, scale: 2, background: .white)) } }))
