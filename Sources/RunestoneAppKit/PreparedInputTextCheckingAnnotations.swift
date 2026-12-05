#if canImport(AppKit)
import AppKit

final class PreparedInputTextCheckingAnnotations {
    private struct Entry { var range: NSRange; var values: [NSAttributedString.Key: String] }
    private var entries: [Entry] = []

    func apply(to text: NSMutableAttributedString, documentRange: NSRange) {
        for entry in entries {
            let overlap = NSIntersectionRange(entry.range, documentRange)
            guard overlap.length > 0 else { continue }
            text.addAttributes(entry.values, range: NSRange(location: overlap.location - documentRange.location,
                                                             length: overlap.length))
        }
    }

    func set(_ values: [NSAttributedString.Key: String], range: NSRange, textLength: Int) {
        guard let range = Self.clamp(range, textLength: textLength), range.length > 0 else { return }
        entries.removeAll { NSIntersectionRange($0.range, range).length > 0 }
        if !values.isEmpty { entries.append(Entry(range: range, values: values)) }
    }

    func add(_ values: [NSAttributedString.Key: String], range: NSRange, textLength: Int) {
        guard let range = Self.clamp(range, textLength: textLength), range.length > 0, !values.isEmpty else { return }
        entries.append(Entry(range: range, values: values))
    }

    func remove(_ key: NSAttributedString.Key, range: NSRange, textLength: Int) {
        guard let range = Self.clamp(range, textLength: textLength) else { return }
        for index in entries.indices where NSIntersectionRange(entries[index].range, range).length > 0 {
            entries[index].values.removeValue(forKey: key)
        }
        entries.removeAll { $0.values.isEmpty }
    }

    func rebase(afterReplacing range: NSRange, withLength length: Int, in text: NSString) {
        let oldEnd = NSMaxRange(range)
        let delta = length - range.length
        entries = entries.compactMap { entry in
            let end = NSMaxRange(entry.range)
            if end <= range.location {
                // An edit at the boundary can join the annotated word with its neighbor.
                guard end < range.location || Self.isWhitespaceOrDocumentEdge(at: end, in: text) else {
                    return nil
                }
                return entry
            }
            if entry.range.location >= oldEnd {
                var shifted = entry
                shifted.range.location += delta
                guard entry.range.location > oldEnd ||
                    Self.isWhitespaceOrDocumentEdge(at: shifted.range.location - 1, in: text) else {
                    return nil
                }
                return shifted
            }
            return nil
        }
    }

    private static func isWhitespaceOrDocumentEdge(at index: Int, in text: NSString) -> Bool {
        guard index >= 0, index < text.length else {
            return true
        }
        guard let scalar = UnicodeScalar(text.character(at: index)) else {
            return false
        }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    var spellingRanges: [NSRange] {
        entries.compactMap { entry in
            guard let state = entry.values[.spellingState].flatMap(Int.init),
                  state & Int(NSAttributedString.SpellingState.spelling.rawValue) != 0 else { return nil }
            return entry.range
        }
    }

    func removeAll() { entries.removeAll() }

    static func clamp(_ range: NSRange, textLength: Int) -> NSRange? {
        if range.location == NSNotFound { return NSRange(location: 0, length: textLength) }
        guard range.location >= 0, range.length >= 0, range.location <= textLength else { return nil }
        return NSRange(location: range.location, length: min(range.length, textLength - range.location))
    }
}
#endif
