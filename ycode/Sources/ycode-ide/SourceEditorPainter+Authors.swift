import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// Editor ▸ Authors on the Linux editor (P-073, `AuthorsColumn`), as the
/// AppKit `AuthorsColumnView`: a 250-point column at the right of the text
/// (the text is not re-wrapped), #313131 with a 1-point #505050 left
/// border; 1-point block boundaries across the whole editor; per block
/// the author (#DFDFDF) with the date at the right, then the message
/// (#A2A2A2); "• Not Committed" for local changes. The block under the
/// pointer fills #393939, every block of the clicked commit #27405A.
extension SourceEditorPainter {
    func drawAuthorsColumn(_ ctx: inout GraphicsContext, size: CGSize) {
        guard let authors else { return }
        let c = controller
        let lh = c.lineHeight
        let dark = colors.dark
        let w = CGFloat(AuthorsColumn.width)
        let x0 = max(0, size.width - w)
        func pick(_ v: UInt32, _ light: Color) -> Color { dark ? hex(v) : light }
        ctx.fill(Path(CGRect(x: x0, y: 0, width: w, height: size.height)), with: .color(pick(AuthorsColumn.background, palette.background.color)))
        if !dark { ctx.fill(Path(CGRect(x: x0, y: 0, width: w, height: size.height)), with: .color(colors.label.opacity(0.03))) }
        let pad: CGFloat = 8
        let titleFont = Font.system(size: CGFloat(AuthorsColumn.titleFontSize), weight: .semibold)
        let dimFont = Font.system(size: CGFloat(AuthorsColumn.messageFontSize))
        let titleColor = pick(AuthorsColumn.titleColor, colors.label)
        let dimColor = pick(AuthorsColumn.messageColor, colors.secondaryLabel)
        for e in authors {
            let y = c.lineTop(e.firstLine - 1) - c.top
            let h = CGFloat(e.lineCount) * lh
            guard y + h >= 0, y <= size.height else { continue }
            let block = CGRect(x: x0, y: y, width: w, height: h)
            if authorsSelected.contains(e.firstLine) {
                ctx.fill(Path(block), with: .color(pick(AuthorsColumn.selectedFill, colors.accent.opacity(0.3))))
            } else if authorsHovered == e.firstLine {
                ctx.fill(Path(block), with: .color(pick(AuthorsColumn.hoverFill, colors.label.opacity(0.06))))
            }
            if e.firstLine > 1 {
                // The boundary: across the text, then in the column.
                ctx.fill(Path(CGRect(x: 0, y: y, width: x0, height: 1)), with: .color(pick(AuthorsColumn.boundaryOverText, colors.separator)))
                ctx.fill(Path(CGRect(x: x0, y: y, width: w, height: 1)), with: .color(pick(AuthorsColumn.boundaryInColumn, colors.separator)))
            }
            var dateWidth: CGFloat = 0
            if !e.date.isEmpty {
                let d = ctx.resolve(Text(verbatim: e.date).font(dimFont).foregroundStyle(dimColor))
                dateWidth = d.measure(in: CGSize(width: w, height: lh)).width
                ctx.draw(d, at: CGPoint(x: size.width - pad, y: y + lh / 2), anchor: .trailing)
            }
            let t = ctx.resolve(Text(verbatim: e.isUncommitted ? tr(e.title) : e.title).font(e.isUncommitted ? dimFont : titleFont)
                .foregroundStyle(e.isUncommitted ? dimColor : titleColor))
            ctx.drawLayer { layer in
                layer.clip(to: Path(CGRect(x: x0 + pad, y: y, width: w - 2 * pad - (dateWidth > 0 ? dateWidth + 6 : 0), height: lh)))
                layer.draw(t, at: CGPoint(x: x0 + pad, y: y + lh / 2), anchor: .leading)
            }
            if let m = e.message {
                // B7-F14: the message wraps over the block's rows.
                let lines = AuthorsColumn.messageLineLimit(blockLines: e.lineCount)
                let box = CGRect(x: x0 + pad, y: y + lh, width: w - 2 * pad, height: lh * CGFloat(lines))
                let mt = ctx.resolve(Text(verbatim: m).font(dimFont).foregroundStyle(dimColor))
                ctx.drawLayer { layer in
                    layer.clip(to: Path(box))
                    layer.draw(mt, in: box)
                }
            }
        }
        // The column's left border.
        ctx.fill(Path(CGRect(x: x0, y: 0, width: 1, height: size.height)), with: .color(pick(AuthorsColumn.border, colors.separator)))
    }
}
