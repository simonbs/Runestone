#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import XCTest

final class SearchScrollPerformanceTests: XCTestCase {
    func testScrollingSearchResultsDoesNotCopyDocumentSnapshots() throws {
        let count = 20_000
        let text = NSMutableAttributedString(string: String(repeating: "match other text\n", count: count), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)
        ])
        let ranges = (0 ..< count).map { NSRange(location: $0 * 17, length: 5) }
        for range in ranges { text.addAttribute(.foregroundColor, value: NSColor.systemRed, range: range) }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        let view = SnapshotCountingView(snapshot: text, fallbackHeight: 16)
        window.contentView!.addSubview(scroll)
        scroll.documentView = view
        scroll.tile()
        window.orderFront(nil)
        view.updateViewport()
        view.setTextFinderMatches(ranges)
        let overlay = try XCTUnwrap(view.textFinderPresentationView)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 700, pixelsHigh: 480,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        let start = ProcessInfo.processInfo.systemUptime
        var layoutSeconds = 0.0
        var drawSeconds = 0.0
        for index in 0 ..< 30 {
            let layoutStart = ProcessInfo.processInfo.systemUptime
            scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(index * 24)))
            view.updateViewport()
            let drawStart = ProcessInfo.processInfo.systemUptime
            layoutSeconds += drawStart - layoutStart
            overlay.draw(overlay.bounds)
            drawSeconds += ProcessInfo.processInfo.systemUptime - drawStart
        }
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000 / 30
        print("SEARCH_SCROLL mean frame work: \(elapsed) ms, document copies: \(view.snapshotReadCount)")
        print("SEARCH_SCROLL layout: \(layoutSeconds * 1_000 / 30) ms, draw: \(drawSeconds * 1_000 / 30) ms")
        XCTAssertEqual(view.snapshotReadCount, 0, "Search redraws must only read viewport state")
    }
}

private final class SnapshotCountingView: ReadOnlyDocumentView {
    private(set) var snapshotReadCount = 0
    override var content: NSAttributedString {
        snapshotReadCount += 1
        return super.content
    }
}
#endif
