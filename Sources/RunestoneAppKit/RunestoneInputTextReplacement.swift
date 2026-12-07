#if canImport(AppKit)
import Foundation

/// A document text replacement using UTF-16 offsets.
public struct RunestoneInputTextReplacement {
    public let range: NSRange
    public let length: Int

    public init(range: NSRange, length: Int) {
        self.range = range
        self.length = length
    }

    public var inverse: Self {
        Self(range: NSRange(location: range.location, length: length), length: range.length)
    }

    /// Describes a snapshot change when its original edit ranges are unavailable.
    public static func between(_ original: String, and updated: String) -> Self {
        CanonicalInputReplacement.difference(from: original as NSString, to: updated as NSString)
    }

    /// Preserves a selection outside the edited text and collapses an
    /// intersecting selection at the end of the replacement, like NSTextView.
    public func rebasingSelection(_ selection: NSRange) -> NSRange {
        if selection.location >= range.upperBound {
            return NSRange(location: selection.location - range.length + length, length: selection.length)
        }
        if selection.upperBound <= range.location || (range.length == 0 && length == 0) {
            return selection
        }
        return NSRange(location: range.location + length, length: 0)
    }
}
#endif
