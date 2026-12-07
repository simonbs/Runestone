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

    func testPredictionAcceptanceAndDismissalPreserveTheViewportAndSyntax() throws {
        for accept in [true, false] {
            let paragraph = String(repeating: "wrapped text ", count: 16) + "\n"
            let host = ResponderTestHost(String(repeating: paragraph, count: 50) + "let value = d\n" +
                                         String(repeating: paragraph, count: 10))
            let queue = ResponderTestQueue()
            let attachment = try XCTUnwrap(PreparedInputDocumentAttachment.attachResponder(
                host: host, lifetime: host.lifetime, bridge: host.bridge,
                makeDriver: { ResponderTestDriver($0) }, schedule: queue.enqueue))
            defer { _ = attachment.disconnect(); queue.runAll() }
            let view = attachment.view
            let connection = attachment.connection
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 100))
            scroll.documentView = view
            view.updateViewport()
            for row in 0...50 {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: view.manager.line(atRow: row).yPosition))
            }
            let line = view.manager.line(atRow: 50)
            let firstLine = view.manager.firstLine
            let origin = scroll.contentView.bounds.origin
            let keyword = NSRange(location: line.location, length: 3)
            let caret = line.location + line.data.length
            let highlighter = DeferredCaptureHighlighter()
            view.applySyntaxConfiguration(.init(highlighter: highlighter, styles: [
                "keyword": .init(foregroundColor: .systemPurple)
            ]))
            flushMainQueue()
            let request = try XCTUnwrap(highlighter.requests.last)
            request.completion(.success([.init(range: keyword, name: "keyword")]))
            flushMainQueue()
            XCTAssertTrue(connection.resumeForFocus())
            XCTAssertTrue(connection.setSelectionForTextFinder(NSRange(location: caret, length: 0)))
            connection.inlinePredictionPresenter = { _, client in
                self.resolvePrediction(with: client, at: caret, accept: accept)
                XCTAssertEqual(view.presentationAttributedSubstring(from: keyword)
                    .attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .systemPurple)
                XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 1)
                XCTAssertTrue(view.manager.line(atRow: 50) === line)
                XCTAssertTrue(view.manager.firstLine === firstLine)
                if !accept {
                    client.insertText("o", replacementRange: NSRange(location: NSNotFound, length: 0))
                    XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 1)
                }
            }
            connection.presentInlinePrediction([])
            XCTAssertEqual(host.undoCount, 1)
            XCTAssertTrue(host.text.contains(accept ? "let value = doing\n" : "let value = do\n"))
        }
    }

    private func resolvePrediction(with client: NSTextInputClient, at caret: Int, accept: Bool) {
        let implicitRange = NSRange(location: NSNotFound, length: 0)
        client.setMarkedText("doing", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: caret - 1, length: 1))
        if accept {
            client.insertText("doing", replacementRange: implicitRange)
        } else {
            client.setMarkedText("d", selectedRange: NSRange(location: 1, length: 0), replacementRange: implicitRange)
            client.unmarkText()
        }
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
