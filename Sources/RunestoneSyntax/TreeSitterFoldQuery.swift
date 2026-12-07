import Foundation
import TreeSitter

@_spi(RunestoneInternals)
public extension TreeSitterQuery {
    /// Evaluates a fold query against one tree and its UTF-16 source.
    func foldRanges(root: TSNode, lines: TreeSitterFoldingText, headingBoundary: (Int) -> Int = { $0 },
                    isCancelled: () -> Bool) -> [Range<Int>] {
        guard !isCancelled(), let cursor = ts_query_cursor_new() else {
            return []
        }
        defer { ts_query_cursor_delete(cursor) }
        ts_query_cursor_exec(cursor, pointer, root)
        var match = TSQueryMatch(id: 0, pattern_index: 0, capture_count: 0, captures: nil)
        var ranges: [Range<Int>] = []
        var headings: [FoldHeading] = []
        while !isCancelled(), ts_query_cursor_next_match(cursor, &match) {
            let pattern = pattern(at: match.pattern_index)
            let captures = UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count))
            guard pattern.conditionsMatch(captures, text: lines.string), pattern.parentsMatch(captures) else { continue }
            let extents = foldExtents(captures, root: root, headings: &headings)
            for (id, extent) in extents {
                if let range = pattern.foldExtent(extent, capture: id, lines: lines), !range.isEmpty {
                    ranges.append(range)
                }
            }
        }
        guard !isCancelled() else {
            return []
        }
        ranges += FoldHeading.sections(headings, boundary: headingBoundary)
        return isCancelled() ? [] : ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}

private extension TreeSitterQuery {
    func foldExtents(_ captures: UnsafeBufferPointer<TSQueryCapture>, root: TSNode,
                     headings: inout [FoldHeading]) -> [UInt32: Range<Int>] {
        var extents: [UInt32: Range<Int>] = [:]
        for capture in captures {
            switch captureName(forId: capture.index) {
            case "fold":
                let extent = utf16Range(capture.node)
                let existing = extents[capture.index] ?? extent
                extents[capture.index] = min(existing.lowerBound, extent.lowerBound)..<max(existing.upperBound, extent.upperBound)
            case "fold.heading":
                if let heading = FoldHeading(node: capture.node, root: root) {
                    headings.append(heading)
                }
            default:
                break
            }
        }
        return extents
    }
}

private func utf16Range(_ node: TSNode) -> Range<Int> {
    (Int(ts_node_start_byte(node)) / 2)..<(Int(ts_node_end_byte(node)) / 2)
}

private extension TreeSitterQueryPattern {
    func parentsMatch(_ captures: UnsafeBufferPointer<TSQueryCapture>) -> Bool {
        for predicate in foldPredicates where predicate.name == "not-has-parent?" || predicate.name == "has-parent?" {
            guard let first = predicate.steps.first, case .capture(let id) = first else {
                return false
            }
            let types = predicate.steps.dropFirst().compactMap { step -> String? in
                guard case .string(let type) = step else {
                    return nil
                }
                return type
            }
            let matching = captures.filter { $0.index == id }
            guard !types.isEmpty, !matching.isEmpty else {
                return false
            }
            for capture in matching {
                let parent = ts_node_parent(capture.node)
                let matches = !ts_node_is_null(parent) && types.contains(String(cString: ts_node_type(parent)))
                if matches != (predicate.name == "has-parent?") {
                    return false
                }
            }
        }
        return true
    }

    func foldExtent(_ range: Range<Int>, capture: UInt32, lines: TreeSitterFoldingText) -> Range<Int>? {
        var extent = range
        for predicate in foldPredicates where predicate.name == "trim!" || predicate.name == "offset!" {
            guard let first = predicate.steps.first, case .capture(let id) = first, id == capture else { continue }
            guard let adjusted = applying(predicate, to: extent, lines: lines) else {
                return nil
            }
            extent = adjusted
        }
        return extent
    }

    func applying(_ predicate: TreeSitterQueryPredicate, to extent: Range<Int>, lines: TreeSitterFoldingText) -> Range<Int>? {
        let values = predicate.steps.dropFirst().compactMap { step -> Int? in
            guard case .string(let value) = step else {
                return nil
            }
            return Int(value)
        }
        if predicate.name == "offset!" {
            return values.count == 4 && predicate.steps.count == 5 ? lines.offset(extent, values: values) : nil
        }
        let flags = predicate.steps.count == 1 ? [0, 0, 1, 0] : values
        let valid = (predicate.steps.count == 1 || predicate.steps.count == 5)
            && flags.count == 4 && flags.allSatisfy { $0 == 0 || $0 == 1 }
        return valid ? lines.trim(extent, flags: flags) : nil
    }
}

struct FoldHeading {
    let start: Int
    let level: Int
    let containerID: UnsafeRawPointer?
    let containerEnd: Int
}

private extension FoldHeading {
    init?(node: TSNode, root: TSNode) {
        guard let level = Self.level(of: node) else {
            return nil
        }
        let container = Self.container(of: node, root: root)
        start = utf16Range(node).lowerBound
        self.level = level
        containerID = container.id
        containerEnd = utf16Range(container).upperBound
    }

    private static func level(of node: TSNode) -> Int? {
        for index in 0..<ts_node_child_count(node) {
            let type = String(cString: ts_node_type(ts_node_child(node, index)))
            for level in 1...6 where type == "atx_h\(level)_marker" || type == "setext_h\(level)_underline" {
                return level
            }
        }
        return nil
    }

    private static func container(of node: TSNode, root: TSNode) -> TSNode {
        var parent = ts_node_parent(node)
        while !ts_node_is_null(parent) {
            if ["document", "block_quote", "list_item"].contains(String(cString: ts_node_type(parent))) {
                return parent
            }
            parent = ts_node_parent(parent)
        }
        return root
    }
}

extension FoldHeading {
    /// The next equal or higher heading ends a section only within its own container.
    static func sections(_ headings: [FoldHeading], boundary: (Int) -> Int) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for group in Dictionary(grouping: headings, by: \.containerID).values {
            let ordered = group.sorted { $0.start < $1.start }
            var stack: [FoldHeading] = []
            for heading in ordered {
                while let previous = stack.last, previous.level >= heading.level {
                    stack.removeLast()
                    let end = min(previous.containerEnd, boundary(heading.start))
                    if previous.start < end { ranges.append(previous.start..<end) }
                }
                stack.append(heading)
            }
            for heading in stack where heading.start < heading.containerEnd {
                ranges.append(heading.start..<heading.containerEnd)
            }
        }
        return ranges
    }
}
