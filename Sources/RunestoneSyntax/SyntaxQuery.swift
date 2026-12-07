import Foundation
import TreeSitter

final class SyntaxQuery: @unchecked Sendable {
    typealias ErrorFactory = (UInt32) -> RunestoneSyntaxError
    private let query: TreeSitterQuery

    init(source: String, language: OpaquePointer, error: ErrorFactory) throws {
        do {
            query = try TreeSitterQuery(source: source, language: language)
        } catch let failure as TreeSitterQuery.CompilationError {
            throw error(failure.offset)
        }
    }

    struct Injection {
        let range: NSRange
        let language: String
    }

    func injections(root: TSNode, text: NSString) -> [Injection] {
        let cursor = ts_query_cursor_new()
        defer { ts_query_cursor_delete(cursor) }
        ts_query_cursor_exec(cursor, query.pointer, root)
        var rawMatch = TSQueryMatch(id: 0, pattern_index: 0, capture_count: 0, captures: nil)
        var result: [Injection] = []
        while ts_query_cursor_next_match(cursor, &rawMatch) {
            let captures = UnsafeBufferPointer(start: rawMatch.captures, count: Int(rawMatch.capture_count))
            let pattern = query.pattern(at: rawMatch.pattern_index)
            guard pattern.matches(captures, text: text) else { continue }
            let properties = pattern.properties
            let capturedLanguage = captures.first { capture in
                let name = query.captureName(forId: capture.index)
                return name == "injection.language" || name == "language"
            }.flatMap { TreeSitterQueryPattern.captureText($0.index, in: captures, text: text) }
            let explicitLanguage = capturedLanguage ?? properties["injection.language"]
            for capture in captures {
                let name = query.captureName(forId: capture.index)
                // HTML and other bundled queries can name the language directly on the content capture.
                guard !name.hasPrefix("_"), name != "injection.language", name != "language" else { continue }
                let languageName = explicitLanguage ?? (name == "injection.content" ? "" : name)
                let language = languageName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !language.isEmpty else { continue }
                let start = Int(ts_node_start_byte(capture.node)) / 2
                let end = Int(ts_node_end_byte(capture.node)) / 2
                guard start >= 0, end > start, end <= text.length else { continue }
                result.append(Injection(range: NSRange(location: start, length: end - start), language: language))
            }
        }
        return result
    }

    func captures(in utf16Range: NSRange, root: TSNode, text: NSString,
                  isCancelled: () -> Bool) -> [RunestoneSyntaxCapture] {
        guard utf16Range.location >= 0, utf16Range.length >= 0,
              utf16Range.location <= text.length,
              utf16Range.length <= text.length - utf16Range.location else {
            return []
        }
        let cursor = ts_query_cursor_new()
        defer { ts_query_cursor_delete(cursor) }
        ts_query_cursor_set_byte_range(cursor, UInt32(utf16Range.location * 2), UInt32(NSMaxRange(utf16Range) * 2))
        ts_query_cursor_exec(cursor, query.pointer, root)
        var rawMatch = TSQueryMatch(id: 0, pattern_index: 0, capture_count: 0, captures: nil)
        var result: [(pattern: UInt16, capture: RunestoneSyntaxCapture)] = []
        while !isCancelled(), ts_query_cursor_next_match(cursor, &rawMatch) {
            let rawCaptures = UnsafeBufferPointer(start: rawMatch.captures, count: Int(rawMatch.capture_count))
            guard query.pattern(at: rawMatch.pattern_index).matches(rawCaptures, text: text) else { continue }
            for capture in rawCaptures where !isCancelled() {
                let start = Int(ts_node_start_byte(capture.node)) / 2
                let end = Int(ts_node_end_byte(capture.node)) / 2
                let clippedStart = max(start, utf16Range.location)
                let clippedEnd = min(end, NSMaxRange(utf16Range))
                guard clippedEnd > clippedStart else { continue }
                result.append((rawMatch.pattern_index, RunestoneSyntaxCapture(
                    range: NSRange(location: clippedStart, length: clippedEnd - clippedStart),
                    name: query.captureName(forId: capture.index))))
            }
        }
        // Match completion follows tree traversal, not query order. Apply later
        // patterns last so contextual captures override generic captures of the same node.
        return isCancelled() ? [] : result.sorted { $0.pattern < $1.pattern }.map(\.capture)
    }

    func foldCaptures(root: TSNode, text: NSString,
                      isCancelled: () -> Bool) -> [RunestoneSyntaxCapture] {
        let lines = TreeSitterFoldingText(string: text, isCancelled: isCancelled)
        return query.foldRanges(root: root, lines: lines, isCancelled: isCancelled).map { extent in
            .init(range: NSRange(location: extent.lowerBound, length: extent.count), name: "fold")
        }
    }
}
