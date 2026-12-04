@testable import Runestone
import UIKit
import XCTest

final class FindResultViewportTests: XCTestCase {
    func testScrollAndResizeQueryOnlyVisibleMatchesAndBoundTheDimmingLayer() throws {
        let source = makeSource()
        XCTAssertFalse(source.findResultVisibleTextRanges.isEmpty)
        let overlay = FindResultPresentationView(sourceView: source)
        source.addSubview(overlay)
        overlay.isActive = true
        let ranges = (0 ..< 5_000).map { index in
            HighlightedRange(range: NSRange(location: index * 17, length: 5), color: .yellow,
                             presentationRole: index == 0 ? .selectedSearchResult : .foundSearchResult)
        }
        var queriedLocations: [Int] = []
        let rects: (UITextRange) -> [UITextSelectionRect] = { range in
            let location = source.offset(from: source.beginningOfDocument, to: range.start)
            queriedLocations.append(location)
            return [TextSelectionRect(rect: CGRect(x: 10, y: CGFloat(location), width: 40, height: 18),
                                      writingDirection: .natural, containsStart: true, containsEnd: true)]
        }
        overlay.update(highlightedRanges: ranges, selectionRects: rects)
        XCTAssertFalse(queriedLocations.isEmpty)
        XCTAssertLessThan(queriedLocations.count, 100)
        XCTAssertFalse(overlay.selectedResultPlateView.isHidden)
        let initialLocations = queriedLocations
        let layer = try XCTUnwrap(overlay.layer.sublayers?.first as? CAShapeLayer)
        XCTAssertEqual(layer.frame, source.viewport)
        XCTAssertTrue(layer.masksToBounds)

        queriedLocations = []
        source.viewport.origin.y = 4_000
        source.layoutIfNeeded()
        overlay.updateLayoutIfNeeded(selectionRects: rects)
        XCTAssertFalse(queriedLocations.isEmpty)
        XCTAssertLessThan(queriedLocations.count, 100)
        XCTAssertGreaterThan(try XCTUnwrap(queriedLocations.min()), try XCTUnwrap(initialLocations.max()))
        XCTAssertTrue(overlay.selectedResultPlateView.isHidden)
        XCTAssertEqual(layer.frame, source.viewport)

        queriedLocations = []
        source.frame.size.width = 200
        source.scrollViewWidth = 200
        source.viewport.size.width = 200
        source.layoutIfNeeded()
        overlay.updateLayoutIfNeeded(selectionRects: rects)
        XCTAssertFalse(queriedLocations.isEmpty)
        XCTAssertLessThan(queriedLocations.count, 100)
        XCTAssertEqual(layer.frame, source.viewport)

        source.viewport.origin.y = 0
        source.layoutIfNeeded()
        overlay.updateLayoutIfNeeded(selectionRects: rects)
        XCTAssertFalse(overlay.selectedResultPlateView.isHidden)
        overlay.isActive = false
        queriedLocations = []
        overlay.updateLayoutIfNeeded(selectionRects: rects)
        XCTAssertTrue(queriedLocations.isEmpty)
    }

    private func makeSource() -> TextInputView {
        let source = TextInputView(theme: DefaultTheme())
        source.string = String(repeating: "match other text\n", count: 5_000) as NSString
        source.frame = CGRect(x: 0, y: 0, width: 320, height: 100_000)
        source.scrollViewWidth = 320
        source.viewport = CGRect(x: 0, y: 0, width: 320, height: 480)
        source.layoutIfNeeded()
        return source
    }
}
