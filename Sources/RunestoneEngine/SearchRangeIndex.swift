import Foundation

/// An immutable index of nonempty UTF-16 ranges for viewport presentation queries.
/// Build once when results change, then query without scanning offscreen results.
public struct SearchRangeIndex {
    private struct Entry {
        let range: NSRange
        let originalIndex: Int
        let maximumEnd: Int
    }
    private let entries: [Entry]

    /// Accepts unsorted and overlapping ranges. Invalid and empty ranges are ignored.
    public init(ranges: [NSRange]) {
        var maximumEnd = 0
        entries = ranges.enumerated().filter { _, range in
            range.location >= 0 && range.location != NSNotFound && range.length > 0
                && range.length <= Int.max - range.location
        }.sorted { left, right in
            left.element.location == right.element.location
                ? left.offset < right.offset : left.element.location < right.element.location
        }.map { index, range in
            maximumEnd = max(maximumEnd, range.location + range.length)
            return Entry(range: range, originalIndex: index, maximumEnd: maximumEnd)
        }
    }

    /// Returns each intersecting result's original array index once, in original order.
    /// A result touching only a viewport endpoint does not intersect it.
    public func indices(intersecting visibleRanges: [NSRange]) -> [Int] {
        var result: Set<Int> = []
        for visible in visibleRanges where visible.location >= 0 && visible.location != NSNotFound
            && visible.length > 0 && visible.length <= Int.max - visible.location {
            var lower = 0
            var upper = entries.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if entries[middle].maximumEnd <= visible.location {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            var index = lower
            let end = visible.location + visible.length
            while index < entries.count && entries[index].range.location < end {
                let entry = entries[index]
                if entry.range.location + entry.range.length > visible.location {
                    result.insert(entry.originalIndex)
                }
                index += 1
            }
        }
        return result.sorted()
    }
}
