@testable import Runestone
import UIKit
import XCTest

@MainActor
final class LineHeightTests: XCTestCase {
    private func makeTextView() -> TextView {
        let view = TextView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        view.contentInsetAdjustmentBehavior = .never
        view.isAutomaticScrollEnabled = false
        view.textContainerInset = UIEdgeInsets(top: 11, left: 8, bottom: 13, right: 8)
        return view
    }

    private func settleLayout(_ view: TextView, input: TextInputView) {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        input.setNeedsLayout()
        input.layoutIfNeeded()
        view.layoutIfNeeded()
    }

    func testMeasuredPlainHeightsMatchRenderedFragments() throws {
        let view = makeTextView()
        let input = try XCTUnwrap(view.subviews.compactMap { $0 as? TextInputView }.first)
        let state = TextViewState(text: "hello\t🌊\r\n\n" + String(repeating: "abc ", count: 15) + "\n")
        view.isEditable = false
        view.showLineNumbers = false
        view.lineBreakMode = .byCharWrapping
        view.lineHeightMultiplier = 1.25
        let width = view.bounds.width - view.textContainerInset.left - view.textContainerInset.right
        let measured = state.measureLineHeights(constrainedTo: width, lineBreakMode: .byCharWrapping, lineHeightMultiplier: 1.25)
        XCTAssertEqual(measured.count, 4)
        XCTAssertGreaterThan(measured[2], measured[1])
        view.setState(state)
        settleLayout(view, input: input)
        for (index, height) in measured.enumerated() {
            XCTAssertEqual(try XCTUnwrap(view.visibleLineFrames[index]).height, height, accuracy: 0.1)
        }
    }

    func testFixedHeightsKeepVisibleLinesAfterLongBlankSpace() throws {
        let view = makeTextView()
        let input = try XCTUnwrap(view.subviews.compactMap { $0 as? TextInputView }.first)
        view.isEditable = false
        view.text = "one\ntwo\nthree\nlast"
        view.fixedLineHeights = [600, 50, 60, 300]
        settleLayout(view, input: input)
        XCTAssertEqual(view.visibleLineFrames[0]?.height, 600)
        view.contentOffset.y = 510
        settleLayout(view, input: input)
        XCTAssertEqual(view.contentOffset.y, 510, accuracy: 0.1)
        XCTAssertEqual(view.visibleLineFrames[1]?.minY, 611)
        XCTAssertEqual(view.visibleLineFrames[2]?.minY, 661)
        XCTAssertEqual(view.visibleLineFrames[3]?.minY, 721)
        view.fixedLineHeights = [10, 0, 40, 40]
        view.fixedLineHeights = [10]
        XCTAssertEqual(view.fixedLineHeights, [600, 50, 60, 300])
        view.isEditable = true
        XCTAssertTrue(view.fixedLineHeights.isEmpty)
        view.isEditable = false
        view.fixedLineHeights = [60, 60, 60, 60]
        view.setState(TextViewState(text: "reset"))
        XCTAssertTrue(view.fixedLineHeights.isEmpty)
    }
}
