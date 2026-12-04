#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import XCTest

final class TextFinderGlyphDrawingTests: XCTestCase {
    func testNativeFindDrawsOnlyRequestedGlyphsAndPreservesOrOverridesTheirColor() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let scroll = NSScrollView(frame: try XCTUnwrap(window.contentView).bounds)
        let view = ReadOnlyDocumentView(snapshot: NSAttributedString(string: "outside match outside", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 20, weight: .regular),
            .foregroundColor: NSColor.red, .backgroundColor: NSColor.green
        ]), fallbackHeight: 20)
        window.contentView?.addSubview(scroll)
        scroll.documentView = view
        scroll.tile()
        window.orderFront(nil)
        view.updateViewport()
        let range = NSRange(location: 8, length: 5)
        let match = try XCTUnwrap(view.textFinderRects(for: range).first)
        for override in [nil, NSColor.blue] {
            let bitmap = try render(view, range: range, foregroundColor: override)
            var inkPixels = 0
            for y in 0 ..< bitmap.pixelsHigh {
                for x in 0 ..< bitmap.pixelsWide {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    let isInk = override == nil
                        ? color.redComponent > 0.8 && color.greenComponent < 0.5 && color.blueComponent < 0.5
                        : color.blueComponent > 0.8 && color.redComponent < 0.5 && color.greenComponent < 0.5
                    if isInk {
                        inkPixels += 1
                        XCTAssertTrue(match.contains(NSPoint(x: x, y: y)))
                    }
                    XCTAssertFalse(color.greenComponent > 0.8 && color.redComponent < 0.5 && color.blueComponent < 0.5,
                                   "The callback must not paint token backgrounds into AppKit's find indicator")
                }
            }
            XCTAssertGreaterThan(inkPixels, 0)
        }
    }

    private func render(_ view: ReadOnlyDocumentView, range: NSRange, foregroundColor: NSColor?) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 80,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        graphics.cgContext.setFillColor(NSColor.white.cgColor)
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: 400, height: 80))
        graphics.cgContext.translateBy(x: 0, y: 80)
        graphics.cgContext.scaleBy(x: 1, y: -1)
        view.drawTextFinderCharacters(in: range, foregroundColor: foregroundColor)
        return bitmap
    }
}
#endif
