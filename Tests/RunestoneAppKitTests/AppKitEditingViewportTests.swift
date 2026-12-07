#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import XCTest

final class AppKitEditingViewportTests: XCTestCase {
    private let font = NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)

    func testWideningLineNumberGutterKeepsVisibleTextAnchored() throws {
        let line = String(repeating: "wrapped text ", count: 8)
        let text = (0..<99).map { "\($0) " + line }.joined(separator: "\n")
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let (scroll, view) = makeView(NSAttributedString(string: text, attributes: attributes), width: 215, height: 110)
        view.displayConfiguration.showsLineNumbers = true
        for row in 0...85 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: view.manager.line(atRow: row).yPosition))
        }
        let anchor = try XCTUnwrap(view.visibleLayout?.lines.first?.placements.first)
        let top = anchor.frame.minY - scroll.contentView.bounds.minY
        let edit = NSRange(location: view.manager.line(atRow: 86).location, length: 0)
        XCTAssertTrue(view.replaceContent(in: edit, with: NSAttributedString(string: "\n", attributes: attributes)))
        XCTAssertEqual(view.manager.lineCount, 100)
        let rebased = try XCTUnwrap(view.visibleLayout?.lines.flatMap(\.placements).first { placement in
            NSLocationInRange(anchor.documentRange.location, placement.documentRange)
        })
        XCTAssertEqual(rebased.frame.minY - scroll.contentView.bounds.minY, top, accuracy: 1)
    }

    func testUpdatingAttributesAcrossNewlinesKeepsTheOriginalLineNodes() throws {
        let original = NSAttributedString(string: "one\ntwo\nthree", attributes: [.font: font])
        let (_, view) = makeView(original, width: 200, height: 100)
        let middle = view.manager.line(atRow: 1)
        let last = view.manager.line(atRow: 2)
        let replacement = NSAttributedString(string: original.string, attributes: [.font: font, .foregroundColor: NSColor.red])
        XCTAssertTrue(view.replaceContent(in: NSRange(location: 0, length: original.length), with: replacement))
        XCTAssertTrue(view.manager.line(atRow: 1) === middle)
        XCTAssertTrue(view.manager.line(atRow: 2) === last)
        XCTAssertEqual(view.content, replacement)
    }

    private func makeView(_ text: NSAttributedString, width: CGFloat, height: CGFloat) -> (NSScrollView, ReadOnlyDocumentView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let view = ReadOnlyDocumentView(content: text)
        scroll.documentView = view
        view.updateViewport()
        return (scroll, view)
    }
}
#endif
