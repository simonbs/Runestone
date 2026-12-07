import Foundation
import TreeSitter

enum SyntaxSnapshotEdit {
    static func between(_ old: NSString, and new: NSString) -> TSInputEdit {
        let prefix = commonPrefix(old, new)
        let suffix = commonSuffix(old, new, after: prefix)
        let oldEnd = old.length - suffix
        let newEnd = new.length - suffix
        return TSInputEdit(
            start_byte: UInt32(prefix * 2), old_end_byte: UInt32(oldEnd * 2), new_end_byte: UInt32(newEnd * 2),
            start_point: point(in: old, at: prefix), old_end_point: point(in: old, at: oldEnd),
            new_end_point: point(in: new, at: newEnd))
    }

    private static func commonPrefix(_ lhs: NSString, _ rhs: NSString) -> Int {
        let limit = min(lhs.length, rhs.length)
        var index = 0
        while index < limit, lhs.character(at: index) == rhs.character(at: index) {
            index += 1
        }
        if index > 0, index < lhs.length, index < rhs.length,
           isLowSurrogate(lhs.character(at: index)), isHighSurrogate(lhs.character(at: index - 1)) {
            index -= 1
        }
        return index
    }

    private static func commonSuffix(_ lhs: NSString, _ rhs: NSString, after prefix: Int) -> Int {
        let limit = min(lhs.length, rhs.length) - prefix
        var count = 0
        while count < limit,
              lhs.character(at: lhs.length - 1 - count) == rhs.character(at: rhs.length - 1 - count) {
            count += 1
        }
        if count > 0, lhs.length - count > prefix, rhs.length - count > prefix,
           isLowSurrogate(lhs.character(at: lhs.length - count)),
           isHighSurrogate(lhs.character(at: lhs.length - count - 1)) {
            count -= 1
        }
        return count
    }

    private static func point(in string: NSString, at offset: Int) -> TSPoint {
        var row: UInt32 = 0
        var column: UInt32 = 0
        var index = 0
        while index < offset {
            let value = string.character(at: index)
            if value == 10 {
                row &+= 1
                column = 0
            } else {
                column &+= 2
            }
            index += 1
        }
        return TSPoint(row: row, column: column)
    }

    private static func isHighSurrogate(_ value: unichar) -> Bool { (0xD800...0xDBFF).contains(value) }
    private static func isLowSurrogate(_ value: unichar) -> Bool { (0xDC00...0xDFFF).contains(value) }
}
