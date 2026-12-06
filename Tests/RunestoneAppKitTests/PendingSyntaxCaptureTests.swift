#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import RunestoneSyntax
import XCTest

@MainActor
final class PendingSyntaxCaptureTests: XCTestCase {
    func testViewportUpdatesReuseAnInFlightCaptureRequest() throws {
        let fixture = makeFixture()
        flushMainQueue()
        XCTAssertEqual(fixture.highlighter.requests.count, 1)
        for _ in 0..<10 { fixture.view.updateViewport() }
        XCTAssertEqual(fixture.highlighter.requests.count, 1)

        fixture.highlighter.requests[0].completion(.success([]))
        flushMainQueue()
        fixture.view.updateViewport()
        XCTAssertEqual(fixture.highlighter.requests.count, 1)
    }

    func testObsoleteCompletionDoesNotClearDestinationRequest() throws {
        let fixture = makeFixture()
        flushMainQueue()
        let destination = fixture.view.manager.line(atRow: 100)
        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: destination.yPosition))
        XCTAssertEqual(fixture.highlighter.requests.count, 2)
        fixture.highlighter.requests[0].completion(.success([]))
        flushMainQueue()
        fixture.view.updateViewport()
        XCTAssertEqual(fixture.highlighter.requests.count, 2)

        fixture.highlighter.requests[1].completion(.success([]))
        flushMainQueue()
        fixture.view.updateViewport()
        XCTAssertEqual(fixture.highlighter.requests.count, 2)
    }

    func testEditCanRequestTheSameRangeInANewRevision() throws {
        let fixture = makeFixture()
        flushMainQueue()
        XCTAssertEqual(fixture.highlighter.requests.count, 1)
        XCTAssertTrue(fixture.view.replaceContent(in: NSRange(location: 0, length: 1),
                                                  with: NSAttributedString(string: "x")))
        flushMainQueue()
        XCTAssertEqual(fixture.highlighter.requests.count, 2)
        XCTAssertEqual(fixture.highlighter.requests[0].range, fixture.highlighter.requests[1].range)
        fixture.highlighter.requests[0].completion(.success([]))
        flushMainQueue()
        fixture.view.updateViewport()
        XCTAssertEqual(fixture.highlighter.requests.count, 2)
    }

    private struct Fixture {
        let scroll: NSScrollView
        let view: ReadOnlyDocumentView
        let highlighter: DeferredCaptureHighlighter
    }

    private func makeFixture() -> Fixture {
        let content = NSAttributedString(string: String(repeating: "let value = 123\n", count: 200), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        ])
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
        let view = ReadOnlyDocumentView(content: content)
        scroll.documentView = view
        view.updateViewport()
        let highlighter = DeferredCaptureHighlighter()
        view.applySyntaxConfiguration(RunestoneAppKitSyntaxConfiguration(highlighter: highlighter, styles: [:]))
        return Fixture(scroll: scroll, view: view, highlighter: highlighter)
    }

    private func flushMainQueue() {
        let flushed = expectation(description: "syntax callbacks delivered")
        DispatchQueue.main.async {
            DispatchQueue.main.async { flushed.fulfill() }
        }
        XCTAssertEqual(XCTWaiter().wait(for: [flushed], timeout: 3), .completed)
    }
}

// Requests and completions are controlled serially by these main-thread tests.
private final class DeferredCaptureHighlighter: RunestoneSyntaxHighlighting, @unchecked Sendable {
    struct Request {
        let range: NSRange
        let completion: @Sendable (Result<[RunestoneSyntaxCapture], RunestoneSyntaxError>) -> Void
    }
    var requests: [Request] = []

    func update(_ text: String, completion: (@Sendable (Result<Void, RunestoneSyntaxError>) -> Void)?) {
        completion?(.success(()))
    }

    func captures(in range: NSRange,
                  completion: @escaping @Sendable (Result<[RunestoneSyntaxCapture], RunestoneSyntaxError>) -> Void) {
        requests.append(Request(range: range, completion: completion))
    }

    func folds(completion: @escaping @Sendable (Result<[RunestoneSyntaxFold], RunestoneSyntaxError>) -> Void) {
        completion(.success([]))
    }

    func cancel() {}
}
#endif
