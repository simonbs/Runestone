#if canImport(AppKit)
import AppKit
@testable import RunestoneAppKit
import XCTest

final class CanonicalInputReplacementTests: XCTestCase {
    private let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14)]

    func testCanonicalReconstructionKeepsLinesAroundLocalAttributeAndTextChanges() throws {
        for replaceText in [false, true] {
            let original = NSAttributedString(string: "above\nkeep\n😀do\nbelow\nkeep", attributes: attributes)
            let view = ReadOnlyDocumentView(content: original)
            let before = view.manager.line(atRow: 1)
            let after = view.manager.line(atRow: 3)
            let permit = try XCTUnwrap(view.claimInputMutation())
            let revision = UUID()
            let currentRevision = { revision }
            let session = DocumentInputSession(
                view: view, mutationPermit: permit, prepareChange: { _ in nil },
                initialDocumentRevision: revision, documentRevision: currentRevision)
            let canonical = NSMutableAttributedString(attributedString: original)
            let word = canonical.mutableString.range(of: "do")
            canonical.addAttribute(.underlineStyle, value: 1, range: NSRange(location: word.location, length: 1))
            if replaceText {
                canonical.replaceCharacters(in: NSRange(location: NSMaxRange(word), length: 0), with: "ing")
            }

            XCTAssertTrue(session.adoptCanonicalSnapshot(canonical, revision: revision))
            XCTAssertTrue(view.manager.line(atRow: 1) === before)
            XCTAssertTrue(view.manager.line(atRow: 3) === after)
            XCTAssertEqual(view.content, canonical)
        }
    }
}
#endif
