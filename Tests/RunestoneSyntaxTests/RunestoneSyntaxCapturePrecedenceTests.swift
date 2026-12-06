import RunestoneSyntax
import TestTreeSitterLanguages
import XCTest

final class RunestoneSyntaxCapturePrecedenceTests: XCTestCase {
    func testSpecificNamesOverrideGenericNamesRegardlessOfQueryOrder() throws {
        let source = "{\"title\": \"Workshop\"}"
        let highlighter = try RunestoneSyntaxHighlighter(language: RunestoneSyntaxLanguage(
            language: tree_sitter_json(), highlightsQuery: """
            (pair key: (string) @string.special.key)
            (string) @string
            """))
        let updated = expectation(description: "parsed")
        highlighter.update(source) { _ in updated.fulfill() }
        wait(for: [updated], timeout: 5)
        let captured = expectation(description: "captured")
        highlighter.captures(in: NSRange(location: 0, length: (source as NSString).length)) { result in
            let range = (source as NSString).range(of: "\"title\"")
            XCTAssertEqual(try? result.get().filter { $0.range == range }.map(\.name), ["string", "string.special.key"])
            captured.fulfill()
        }
        wait(for: [captured], timeout: 5)
    }

    func testContextualCapturesOverrideGenericCapturesAtIdenticalRanges() throws {
        let source = "const card = <section className=\"card\"></section>;"
        let highlighter = try RunestoneSyntaxHighlighter(language: RunestoneSyntaxLanguage(
            language: tree_sitter_javascript(), highlightsQuery: """
            (identifier) @variable
            (jsx_opening_element (identifier) @tag)
            (jsx_closing_element (identifier) @tag)
            (property_identifier) @property
            (jsx_attribute (property_identifier) @attribute)
            """))
        let updated = expectation(description: "parsed")
        highlighter.update(source) { result in
            if case .failure(let error) = result { XCTFail("Parse failed: \(error)") }
            updated.fulfill()
        }
        wait(for: [updated], timeout: 5)
        let captured = expectation(description: "captured")
        highlighter.captures(in: NSRange(location: 0, length: (source as NSString).length)) { result in
            let captures = (try? result.get()) ?? []
            for (token, names) in [("section", ["variable", "tag"]), ("className", ["property", "attribute"])] {
                let range = (source as NSString).range(of: token)
                XCTAssertEqual(captures.filter { $0.range == range }.map(\.name), names)
            }
            captured.fulfill()
        }
        wait(for: [captured], timeout: 5)
    }
}
