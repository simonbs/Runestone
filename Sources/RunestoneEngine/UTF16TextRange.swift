import Foundation

/// Range and contiguous-change operations in UTF-16 code units.
public enum UTF16TextRange {
    /// Returns the smallest contiguous replacement at Unicode scalar boundaries.
    public static func change(from old: NSString, to new: NSString) -> (range: NSRange, text: String)? {
        guard let ranges = changedRanges(from: old, to: new) else {
            return nil
        }
        return (ranges.old, new.substring(with: ranges.new))
    }

    /// Scalars fit wholly inside the range. Grapheme boundaries are a separate policy.
    public static func isValid(_ range: NSRange, in text: NSString) -> Bool {
        guard range.location >= 0, range.length >= 0, range.location <= text.length,
              range.length <= text.length - range.location else {
            return false
        }
        return isScalarBoundary(range.location, in: text) && isScalarBoundary(NSMaxRange(range), in: text)
    }

    private static func isScalarBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset > 0, offset < text.length else {
            return true
        }
        let previous = text.character(at: offset - 1)
        let next = text.character(at: offset)
        return !(0xD800...0xDBFF).contains(previous) || !(0xDC00...0xDFFF).contains(next)
    }

    static func changedRanges(from old: NSString, to new: NSString) -> (old: NSRange, new: NSRange)? {
        var start = 0
        while start < min(old.length, new.length), old.character(at: start) == new.character(at: start) {
            start += 1
        }
        guard start != old.length || start != new.length else {
            return nil
        }
        while start > 0 && (!isScalarBoundary(start, in: old) || !isScalarBoundary(start, in: new)) {
            start -= 1
        }
        var oldEnd = old.length
        var newEnd = new.length
        while oldEnd > start, newEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        while !isScalarBoundary(oldEnd, in: old) || !isScalarBoundary(newEnd, in: new) {
            oldEnd += 1
            newEnd += 1
        }
        return (NSRange(location: start, length: oldEnd - start),
                NSRange(location: start, length: newEnd - start))
    }
}
