#if canImport(AppKit)
import AppKit

extension ReadOnlyDocumentView {
    /// Draw existing shaped glyphs, optionally recoloring them with a mask.
    /// Preserve ligatures, bidi placement and fonts without repainting token
    /// backgrounds or reshaping text with different attributes.
    func drawTextFinderCharacters(in range: NSRange, foregroundColor: NSColor? = nil) {
        drawTextFinderCharacters(in: textFinderRects(for: range), foregroundColor: foregroundColor)
    }

    func drawTextFinderCharacters(in rects: [NSRect], foregroundColor: NSColor?) {
        guard !rects.isEmpty, let layout = visibleLayout, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rects)
        if foregroundColor != nil { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        for line in layout.lines {
            for placement in line.placements where rects.contains(where: { $0.intersects(placement.frame) }) {
                context.saveGState()
                context.translateBy(x: placement.frame.minX, y: placement.frame.minY)
                LineFragmentRenderer.drawGlyphs(placement.fragment, in: context)
                context.restoreGState()
            }
        }
        if let foregroundColor {
            context.setBlendMode(.sourceIn)
            context.setFillColor(foregroundColor.cgColor)
            for rect in rects { context.fill(rect) }
            context.endTransparencyLayer()
        }
    }
}
#endif
