#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import XCTest

final class TextFinderColdRevealTests: XCTestCase {
    func testFirstCycleRevealsUnmeasuredWrappedMatches() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for cycle in 0..<2 {
            for range in fixture.ranges {
                fixture.view.scrollTextFinderRangeToVisible(range)
                waitForReveal(range, fixture: fixture)
                let geometry = try XCTUnwrap(InputSelectionGeometry.geometry(selection: range, marked: nil, in: fixture.view))
                let visible = fixture.view.unobscuredContentViewport(fixture.scroll.contentView.bounds)
                XCTAssertFalse(geometry.selectionRects.isEmpty)
                XCTAssertTrue(geometry.selectionRects.allSatisfy { visible.contains($0) },
                              "cycle=\(cycle), range=\(range), rects=\(geometry.selectionRects), visible=\(visible)")
            }
        }
    }

    func testNewerRevealSupersedesPendingColdCorrection() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.view.scrollTextFinderRangeToVisible(fixture.ranges[0])
        let last = try XCTUnwrap(fixture.ranges.last)
        fixture.view.scrollTextFinderRangeToVisible(last)
        waitForReveal(last, fixture: fixture)
        let bounds = fixture.scroll.contentView.bounds
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(fixture.scroll.contentView.bounds, bounds)
        XCTAssertFalse(fixture.view.textFinderRects(for: last).isEmpty)
    }

    func testManualScrollCancelsPendingColdCorrection() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.view.scrollTextFinderRangeToVisible(fixture.ranges[0])
        XCTAssertTrue(fixture.view.textFinderRects(for: fixture.ranges[0]).isEmpty,
                      "The cold reveal must still need its queued correction")
        fixture.scroll.contentView.scroll(to: .zero)
        fixture.scroll.reflectScrolledClipView(fixture.scroll.contentView)
        fixture.view.updateViewport()
        let bounds = fixture.scroll.contentView.bounds
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(fixture.scroll.contentView.bounds, bounds)
    }

    private func waitForReveal(_ range: NSRange, fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !fixture.view.textFinderRects(for: range).isEmpty
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [ready], timeout: 3), .completed, file: file, line: line)
    }
}

private struct Fixture {
    let window: NSWindow
    let scroll: NSScrollView
    let view: ReadOnlyDocumentView
    let ranges: [NSRange]

    init() throws {
        let lines = (0..<180).map { row in
            let prefix = "setting_\(row) = \""
            let path = String(repeating: "/Applications/Resources/long-directory", count: row % 5 + 1)
            return prefix + path + ([89, 112, 135].contains(row) ? "/needle" : "") + "\""
        }
        let text = lines.joined(separator: "\n")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 320),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll = NSScrollView(frame: try XCTUnwrap(window.contentView).bounds)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 32, left: 0, bottom: 25, right: 0)
        view = ReadOnlyDocumentView(snapshot: NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)
        ]), fallbackHeight: 16)
        window.contentView?.addSubview(scroll)
        scroll.documentView = view
        scroll.findBarView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 32))
        scroll.isFindBarVisible = true
        scroll.tile()
        window.orderFront(nil)
        view.updateViewport()
        ranges = try NSRegularExpression(pattern: "needle")
            .matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}
#endif
