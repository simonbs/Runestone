#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import XCTest

final class PreparedInputTextCheckingAnnotationsTests: XCTestCase {
    func testAnnotationsAreAppliedWithoutChangingCanonicalText() {
        let annotations = PreparedInputTextCheckingAnnotations()
        let key = NSAttributedString.Key.spellingState
        annotations.set([key: "1"], range: NSRange(location: 1, length: 3), textLength: 5)

        let canonical = NSAttributedString(string: "hello")
        let presentation = NSMutableAttributedString(attributedString: canonical)
        annotations.apply(to: presentation, documentRange: NSRange(location: 0, length: 5))

        XCTAssertEqual(canonical.string, "hello")
        XCTAssertNil(canonical.attribute(key, at: 2, effectiveRange: nil))
        XCTAssertEqual(presentation.attribute(key, at: 2, effectiveRange: nil) as? String, "1")
    }

    func testOutOfBoundsAnnotationIsClampedToDocument() {
        let annotations = PreparedInputTextCheckingAnnotations()
        let key = NSAttributedString.Key.spellingState
        annotations.add([key: "1"], range: NSRange(location: 3, length: 99), textLength: 5)
        let presentation = NSMutableAttributedString(string: "hello")

        annotations.apply(to: presentation, documentRange: NSRange(location: 0, length: 5))

        XCTAssertNil(presentation.attribute(key, at: 2, effectiveRange: nil))
        XCTAssertEqual(presentation.attribute(key, at: 4, effectiveRange: nil) as? String, "1")
    }

    func testSpellingRangesExcludeOtherNativeAnnotations() {
        let annotations = PreparedInputTextCheckingAnnotations()
        let spelling = NSRange(location: 0, length: 3)
        annotations.add([.spellingState: String(NSAttributedString.SpellingState.spelling.rawValue)],
                        range: spelling, textLength: 7)
        annotations.add([.spellingState: String(NSAttributedString.SpellingState.grammar.rawValue)],
                        range: NSRange(location: 4, length: 3), textLength: 7)
        XCTAssertEqual(annotations.spellingRanges, [spelling])
    }

    func testReplacementDropsEditedAnnotationAndRebasesFollowingAnnotationInUTF16() {
        let annotations = PreparedInputTextCheckingAnnotations()
        let spelling = [NSAttributedString.Key.spellingState: String(NSAttributedString.SpellingState.spelling.rawValue)]
        let before = NSRange(location: 0, length: 4)
        let edited = NSRange(location: 5, length: 4)
        let after = NSRange(location: 10, length: 4)
        for range in [before, edited, after] {
            annotations.set(spelling, range: range, textLength: 14)
        }

        annotations.rebase(afterReplacing: edited, withLength: 2, in: "wrng 🐈 wrng" as NSString)

        XCTAssertEqual(annotations.spellingRanges, [before, NSRange(location: 8, length: 4)])
    }

    func testEditingWhitespaceKeepsSeparateWordsAndInvalidatesJoinedWords() {
        let annotations = PreparedInputTextCheckingAnnotations()
        let spelling = [NSAttributedString.Key.spellingState: String(NSAttributedString.SpellingState.spelling.rawValue)]
        let first = NSRange(location: 0, length: 4)
        let second = NSRange(location: 5, length: 4)
        for range in [first, second] {
            annotations.set(spelling, range: range, textLength: 9)
        }
        let separator = NSRange(location: 4, length: 1)

        annotations.rebase(afterReplacing: separator, withLength: 1, in: "wrng\nwrng" as NSString)
        XCTAssertEqual(annotations.spellingRanges, [first, second])

        annotations.rebase(afterReplacing: separator, withLength: 0, in: "wrngwrng" as NSString)
        XCTAssertTrue(annotations.spellingRanges.isEmpty)
    }

    func testTypingPreservesOtherSpellingUnderlines() throws {
        _ = NSApplication.shared
        let source = "mispelled is here\nAnother paragraph"
        let host = ResponderTestHost(source)
        let queue = ResponderTestQueue()
        let attachment = try XCTUnwrap(PreparedInputDocumentAttachment.attachResponder(
            host: host, lifetime: host.lifetime, bridge: host.bridge,
            makeDriver: { ResponderTestDriver($0) }, schedule: queue.enqueue))
        defer {
            _ = attachment.disconnect()
            queue.runAll()
        }
        attachment.view.displayConfiguration.checksSpellingWhileTyping = true
        attachment.view.displayConfiguration.correctsSpellingAutomatically = false
        attachment.view.displayConfiguration.allowsInlinePredictions = false

        let connection = attachment.connection
        let client = try XCTUnwrap(connection.nativeTextCheckingController?.client)
        let misspelling = NSRange(location: 0, length: 9)
        let spellingState = String(NSAttributedString.SpellingState.spelling.rawValue)
        XCTAssertTrue(connection.resumeForFocus())
        client.setAnnotations([.spellingState: spellingState], range: misspelling)
        XCTAssertEqual(client.annotatedSubstring(forProposedRange: misspelling, actualRange: nil)?
            .attribute(.spellingState, at: 0, effectiveRange: nil) as? String, spellingState)

        for position in [source.utf16.count, (source as NSString).range(of: "here").upperBound] {
            XCTAssertTrue(connection.setSelectionForTextFinder(NSRange(location: position, length: 0)))
            connection.insertTextFromKeyBinding("s", replacementRange: NSRange(location: NSNotFound, length: 0))
            let typed = expectation(description: "Deferred text checking ran after typing")
            DispatchQueue.main.async { typed.fulfill() }
            wait(for: [typed], timeout: 3)

            XCTAssertEqual(client.annotatedSubstring(forProposedRange: misspelling, actualRange: nil)?
                .attribute(.spellingState, at: 0, effectiveRange: nil) as? String, spellingState)
        }
        XCTAssertEqual(host.text, "mispelled is heres\nAnother paragraphs")
    }

    func testNotFoundRangeMeansWholeDocument() {
        XCTAssertEqual(PreparedInputTextCheckingAnnotations.clamp(
            NSRange(location: NSNotFound, length: 0), textLength: 7
        ), NSRange(location: 0, length: 7))
    }
}
#endif
