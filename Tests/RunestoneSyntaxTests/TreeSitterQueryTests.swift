import Foundation
@_spi(RunestoneInternals) @testable import RunestoneSyntax
import TestTreeSitterLanguages
import TreeSitter
import XCTest

final class TreeSitterQueryTests: XCTestCase {
    func testCaptureComparisonsUseBothOperandsAndEveryPredicate() throws {
        let source = "let match = match; let mismatch = other; let ignored = ignored;" as NSString
        let query = try TreeSitterQuery(source: """
        ((variable_declarator name: (identifier) @lhs value: (identifier) @rhs)
         (#eq? @lhs @rhs)
         (#not-eq? @rhs "ignored"))
        ((variable_declarator name: (identifier) @lhs value: (identifier) @rhs)
         (#not-eq? @lhs @rhs)
         (#eq? @rhs "other"))
        """, language: tree_sitter_javascript())
        let tree = try parse(source)
        defer { ts_tree_delete(tree) }
        let cursor = try XCTUnwrap(ts_query_cursor_new())
        defer { ts_query_cursor_delete(cursor) }
        ts_query_cursor_exec(cursor, query.pointer, ts_tree_root_node(tree))
        var match = TSQueryMatch()
        var accepted: [String] = []
        while ts_query_cursor_next_match(cursor, &match) {
            let captures = UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count))
            if query.pattern(at: match.pattern_index).matches(captures, text: source),
               let lhs = captures.first,
               let text = TreeSitterQueryPattern.captureText(lhs.index, in: captures, text: source) {
                accepted.append(text)
            }
        }
        XCTAssertEqual(accepted, ["match", "mismatch"])
    }

    func testFoldCombinesParentAndTextPredicatesWithOffsetAndTrim() throws {
        let source = "let a = ({\r\n x: 1\r\n});\r\nlet b = {\r\n x: '😀'\r\n};\r\n" as NSString
        let query = try TreeSitterQuery(source: """
        ((object) @fold
         (#not-has-parent? @fold parenthesized_expression)
         (#not-match? @fold "absent")
         (#offset! @fold 0 0 0 -1)
         (#trim! @fold))
        """, language: tree_sitter_javascript())
        let tree = try parse(source)
        defer { ts_tree_delete(tree) }
        let lines = TreeSitterFoldingText(string: source) { false }
        let range = source.range(of: "{\r\n x: '😀'\r")
        let folds = query.foldRanges(root: ts_tree_root_node(tree), lines: lines) { false }
        XCTAssertEqual(folds, [range.location..<NSMaxRange(range)])
    }

    func testMarkdownHeadingsEndOnlyAtPeersInTheirOwnContainer() {
        let quote = UnsafeRawPointer(bitPattern: 1)
        let headings = [
            FoldHeading(start: 0, level: 1, containerID: nil, containerEnd: 32),
            FoldHeading(start: 6, level: 2, containerID: nil, containerEnd: 32),
            FoldHeading(start: 14, level: 3, containerID: nil, containerEnd: 32),
            FoldHeading(start: 18, level: 1, containerID: quote, containerEnd: 22),
            FoldHeading(start: 24, level: 1, containerID: nil, containerEnd: 32),
            FoldHeading(start: 30, level: 2, containerID: nil, containerEnd: 32)
        ]
        let ranges = FoldHeading.sections(headings) { $0 }.sorted { $0.lowerBound < $1.lowerBound }
        XCTAssertEqual(ranges, [0..<24, 6..<24, 14..<24, 18..<22, 24..<32, 30..<32])
    }

    func testInjectionLanguageAppliesToEveryContentCaptureInItsMatch() throws {
        let source = "[a, javascript, x, y]; [b, css, u, v]" as NSString
        let query = try TreeSitterQuery(source: """
        ((array
          . (identifier) @_helper
          . (identifier) @injection.language
          . (identifier) @injection.content
          . (identifier) @injection.content .)
         (#set! injection.language "fallback"))
        """, language: tree_sitter_javascript())
        let tree = try parse(source)
        defer { ts_tree_delete(tree) }
        let injections = query.injections(root: ts_tree_root_node(tree), text: source)
        XCTAssertEqual(injections.map(\.language), ["javascript", "javascript", "css", "css"])
        let contents = injections.map { injection in
            let start = Int(ts_node_start_byte(injection.node)) / 2
            let end = Int(ts_node_end_byte(injection.node)) / 2
            return source.substring(with: NSRange(location: start, length: end - start))
        }
        XCTAssertEqual(contents, ["x", "y", "u", "v"])
    }

    private func parse(_ source: NSString) throws -> OpaquePointer {
        let parser = try XCTUnwrap(ts_parser_new())
        defer { ts_parser_delete(parser) }
        XCTAssertTrue(ts_parser_set_language(parser, tree_sitter_javascript()))
        let units = Array((source as String).utf16)
        let tree = units.withUnsafeBytes { bytes in
            ts_parser_parse_string_encoding(parser, nil, bytes.bindMemory(to: Int8.self).baseAddress,
                                            UInt32(bytes.count), TSInputEncodingUTF16LE)
        }
        return try XCTUnwrap(tree)
    }
}
