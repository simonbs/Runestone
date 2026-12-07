import Foundation
import TreeSitter

@_spi(RunestoneInternals)
public extension TreeSitterQuery {
    /// Returns captures in authored pattern order. Later patterns can overlay
    /// earlier patterns even when Tree-sitter finishes their matches first.
    @inlinable
    func captures<Result>(root: TSNode, text: NSString, byteRange: Range<UInt32>?,
                          isCancelled: () -> Bool, transform: (TSNode, String) -> Result?) -> [Result] {
        guard let cursor = makeCursor(root: root, byteRange: byteRange) else {
            return []
        }
        defer { ts_query_cursor_delete(cursor) }
        var match = TSQueryMatch()
        var result: [(pattern: UInt16, capture: Result)] = []
        while !isCancelled(), ts_query_cursor_next_match(cursor, &match) {
            guard let (_, captures) = matchingCaptures(match, text: text) else { continue }
            for capture in captures where !isCancelled() {
                if let value = transform(capture.node, captureName(forId: capture.index)) {
                    result.append((match.pattern_index, value))
                }
            }
        }
        guard !isCancelled() else {
            return []
        }
        result.sort { $0.pattern < $1.pattern }
        return result.map(\.capture)
    }
}

extension TreeSitterQuery {
    @inlinable
    func makeCursor(root: TSNode, byteRange: Range<UInt32>? = nil) -> OpaquePointer? {
        guard let cursor = ts_query_cursor_new() else {
            return nil
        }
        if let byteRange {
            ts_query_cursor_set_byte_range(cursor, byteRange.lowerBound, byteRange.upperBound)
        }
        ts_query_cursor_exec(cursor, pointer, root)
        return cursor
    }

    @inlinable
    func matchingCaptures(_ match: TSQueryMatch, text: NSString)
        -> (TreeSitterQueryPattern, UnsafeBufferPointer<TSQueryCapture>)? {
        let captures = UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count))
        let pattern = pattern(at: match.pattern_index)
        return pattern.matches(captures, text: text) ? (pattern, captures) : nil
    }
}

/// Styles apply in this order, so narrower and more specific captures overlay
/// broader ones. Stable sorting preserves query precedence for exact ties.
@_spi(RunestoneInternals)
public enum TreeSitterCaptureOrder {
    @inlinable
    public static func precedes(_ lhs: NSRange, _ rhs: NSRange, bySpecificity specificity: @autoclosure () -> Bool) -> Bool {
        if lhs.location != rhs.location {
            return lhs.location < rhs.location
        }
        if lhs.length != rhs.length {
            return lhs.length > rhs.length
        }
        return specificity()
    }

    @inlinable
    public static func specificity(of name: String) -> Int { name.split(separator: ".").count }
}
