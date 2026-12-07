#if canImport(AppKit)
import Foundation

/// Finds a single replacement that leaves matching text and attributes on
/// both sides in place during canonical reconstruction.
enum CanonicalInputReplacement {
    static func difference(from current: NSAttributedString, to canonical: NSAttributedString)
        -> (range: NSRange, content: NSAttributedString) {
        let old = current.string as NSString
        let new = canonical.string as NSString
        let edit = difference(from: old, to: new) { limit, backwards in
            let starts = backwards ? (old.length - 1, new.length - 1) : (0, 0)
            return matchingAttributes(current, canonical, starts: starts, limit: limit, backwards: backwards)
        }
        return (edit.range, canonical.attributedSubstring(from: NSRange(location: edit.range.location, length: edit.length)))
    }

    static func difference(from old: NSString, to new: NSString, matchingAttributes: (Int, Bool) -> Int = { limit, _ in limit })
        -> RunestoneInputTextReplacement {
        let sharedLength = min(old.length, new.length)
        var prefix = 0
        while prefix < sharedLength, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        prefix = matchingAttributes(prefix, false)
        while prefix > 0 && (!isScalarBoundary(prefix, in: old) || !isScalarBoundary(prefix, in: new)) { prefix -= 1 }

        var suffix = 0
        while suffix < sharedLength - prefix,
              old.character(at: old.length - suffix - 1) == new.character(at: new.length - suffix - 1) { suffix += 1 }
        suffix = matchingAttributes(suffix, true)
        while suffix > 0 && (!isScalarBoundary(old.length - suffix, in: old) ||
                             !isScalarBoundary(new.length - suffix, in: new)) { suffix -= 1 }

        let oldRange = NSRange(location: prefix, length: old.length - prefix - suffix)
        return RunestoneInputTextReplacement(range: oldRange, length: new.length - prefix - suffix)
    }

    private static func isScalarBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset > 0 && offset < text.length else {
            return true
        }
        return !(0xD800...0xDBFF).contains(text.character(at: offset - 1)) ||
            !(0xDC00...0xDFFF).contains(text.character(at: offset))
    }

    private static func matchingAttributes(_ lhs: NSAttributedString, _ rhs: NSAttributedString,
                                           starts: (lhs: Int, rhs: Int), limit: Int, backwards: Bool) -> Int {
        let direction = backwards ? -1 : 1
        var matched = 0
        while matched < limit {
            let lhsIndex = starts.lhs + direction * matched
            let rhsIndex = starts.rhs + direction * matched
            var lhsRange = NSRange()
            var rhsRange = NSRange()
            let lhsAttributes = lhs.attributes(at: lhsIndex, effectiveRange: &lhsRange)
            let rhsAttributes = rhs.attributes(at: rhsIndex, effectiveRange: &rhsRange)
            guard NSDictionary(dictionary: lhsAttributes).isEqual(to: rhsAttributes) else {
                return matched
            }
            let lhsRemaining = backwards ? lhsIndex - lhsRange.location + 1 : NSMaxRange(lhsRange) - lhsIndex
            let rhsRemaining = backwards ? rhsIndex - rhsRange.location + 1 : NSMaxRange(rhsRange) - rhsIndex
            matched += min(limit - matched, lhsRemaining, rhsRemaining)
        }
        return matched
    }
}
#endif
