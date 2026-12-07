import RunestoneEngine
import XCTest

final class UTF16TextRangeTests: XCTestCase {
    func testChangePreservesScalarBoundariesAtEitherEdge() throws {
        for (old, new) in [("a😀b", "a😃b"), ("a😀b", "a" + "\u{1F200}" + "b")] {
            let change = try XCTUnwrap(UTF16TextRange.change(from: old as NSString, to: new as NSString))
            XCTAssertEqual(change.range, NSRange(location: 1, length: 2))
            XCTAssertEqual((old as NSString).replacingCharacters(in: change.range, with: change.text), new)
        }
    }

    func testChangeComparesUTF16EvenForCanonicallyEquivalentStrings() throws {
        let old = "café" as NSString
        let new = "cafe\u{301}" as NSString
        let change = try XCTUnwrap(UTF16TextRange.change(from: old, to: new))
        XCTAssertEqual(change.range, NSRange(location: 3, length: 1))
        XCTAssertEqual(Array(change.text.utf16), Array("e\u{301}".utf16))
        XCTAssertNil(UTF16TextRange.change(from: old, to: old))
    }

    func testValidationSeparatesScalarAndGraphemeBoundaries() {
        let text = "e\u{301}😀" as NSString
        XCTAssertTrue(UTF16TextRange.isValid(NSRange(location: 1, length: 0), in: text))
        XCTAssertFalse(UTF16TextRange.isValid(NSRange(location: 3, length: 0), in: text))
        XCTAssertFalse(UTF16TextRange.isValid(NSRange(location: 2, length: 1), in: text))
        XCTAssertFalse(UTF16TextRange.isValid(NSRange(location: NSNotFound, length: 0), in: text))
    }
}
