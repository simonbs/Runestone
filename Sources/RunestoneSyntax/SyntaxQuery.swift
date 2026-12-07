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
        query.injections(root: root, text: text).map { injection in
            let start = Int(ts_node_start_byte(injection.node)) / 2
            let end = Int(ts_node_end_byte(injection.node)) / 2
            return Injection(range: NSRange(location: start, length: end - start), language: injection.language)
        }
    }

    func captures(in utf16Range: NSRange, root: TSNode, text: NSString,
                  isCancelled: () -> Bool) -> [RunestoneSyntaxCapture] {
        guard utf16Range.location >= 0, utf16Range.length >= 0,
              utf16Range.location <= text.length,
              utf16Range.length <= text.length - utf16Range.location else {
            return []
        }
        let end = NSMaxRange(utf16Range)
        guard let startByte = UInt32(exactly: utf16Range.location * 2), let endByte = UInt32(exactly: end * 2) else {
            return []
        }
        return query.captures(root: root, text: text, byteRange: startByte..<endByte, isCancelled: isCancelled) { node, name in
            let start = max(Int(ts_node_start_byte(node)) / 2, utf16Range.location)
            let finish = min(Int(ts_node_end_byte(node)) / 2, end)
            guard finish > start else {
                return nil
            }
            return RunestoneSyntaxCapture(range: NSRange(location: start, length: finish - start), name: name)
        }
    }

    func foldCaptures(root: TSNode, text: NSString,
                      isCancelled: () -> Bool) -> [RunestoneSyntaxCapture] {
        let lines = TreeSitterFoldingText(string: text, isCancelled: isCancelled)
        return query.foldRanges(root: root, lines: lines, isCancelled: isCancelled).map { extent in
            .init(range: NSRange(location: extent.lowerBound, length: extent.count), name: "fold")
        }
    }
}
