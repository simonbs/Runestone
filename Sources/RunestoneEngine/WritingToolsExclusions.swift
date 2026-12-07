import Foundation

public enum WritingToolsExclusions {
    /// Finds the smallest contiguous update containing an edit and changed exclusion attributes.
    /// Inputs must describe a valid edit and normalized exclusions in the old and new documents.
    /// Comparing intervals keeps the cost proportional to exclusions, not document length.
    public static func updateRanges(
        replacing range: NSRange, withLength replacementLength: Int, oldLength: Int,
        oldExcludedRanges: [NSRange], newExcludedRanges: [NSRange]
    ) -> (old: NSRange, new: NSRange) {
        let delta = replacementLength - range.length
        let newEnd = range.location + replacementLength
        var boundaries = [0, oldLength, range.location, NSMaxRange(range)]
        boundaries += oldExcludedRanges.flatMap { [$0.location, NSMaxRange($0)] }
        for boundary in newExcludedRanges.flatMap({ [$0.location, NSMaxRange($0)] }) {
            if boundary <= range.location {
                boundaries.append(boundary)
            } else if boundary >= newEnd {
                boundaries.append(boundary - delta)
            }
        }
        boundaries = Array(Set(boundaries)).sorted()
        var start = range.location
        var end = NSMaxRange(range)
        var oldIndex = 0
        var newIndex = 0
        for (lower, upper) in zip(boundaries, boundaries.dropFirst()) {
            // Attributes inside the replacement are already included in the text update.
            if lower < NSMaxRange(range) && upper > range.location { continue }
            let mapped = lower < range.location ? lower : lower + delta
            while oldIndex < oldExcludedRanges.count && NSMaxRange(oldExcludedRanges[oldIndex]) <= lower {
                oldIndex += 1
            }
            while newIndex < newExcludedRanges.count && NSMaxRange(newExcludedRanges[newIndex]) <= mapped {
                newIndex += 1
            }
            let wasExcluded = oldIndex < oldExcludedRanges.count && oldExcludedRanges[oldIndex].location <= lower
            let isExcluded = newIndex < newExcludedRanges.count && newExcludedRanges[newIndex].location <= mapped
            if wasExcluded != isExcluded {
                start = min(start, lower)
                end = max(end, upper)
            }
        }
        return (NSRange(location: start, length: end - start),
                NSRange(location: start, length: end - start + delta))
    }

    public static func normalizedRanges(_ ranges: [NSRange], in text: NSString) -> [NSRange] {
        let sorted = ranges.filter { $0.length > 0 && UTF16TextRange.isValid($0, in: text) }
            .sorted { $0.location < $1.location }
        var result: [NSRange] = []
        for range in sorted {
            if let previous = result.last, NSMaxRange(previous) >= range.location {
                result[result.count - 1].length = max(NSMaxRange(previous), NSMaxRange(range)) - previous.location
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// Ignore unchanged prefixes/suffixes in a replacement that includes protected text.
    /// A protected island inside a larger changed span cannot be mapped unambiguously;
    /// reject that replacement instead of risking a change to its contents.
    public static func allowsReplacement(
        in range: NSRange, with replacement: String, in text: NSString, excluding excludedRanges: [NSRange]
    ) -> Bool {
        guard UTF16TextRange.isValid(range, in: text) else {
            return false
        }
        guard !excludedRanges.isEmpty else {
            return true
        }
        let original = text.substring(with: range) as NSString
        guard let ranges = UTF16TextRange.changedRanges(from: original, to: replacement as NSString) else {
            return true
        }
        let changed = NSRange(location: range.location + ranges.old.location, length: ranges.old.length)
        return !excludedRanges.contains { excluded in
            if changed.length == 0 {
                return changed.location > excluded.location && changed.location < NSMaxRange(excluded)
            }
            return NSIntersectionRange(changed, excluded).length > 0
        }
    }
}
