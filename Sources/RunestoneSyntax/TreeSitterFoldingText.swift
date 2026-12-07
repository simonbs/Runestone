import Foundation

/// Maps immutable UTF-16 source positions to Tree-sitter's LF-delimited rows.
@_spi(RunestoneInternals)
public final class TreeSitterFoldingText {
    let string: NSString
    private var starts = [0]

    public init(string: NSString, isCancelled: () -> Bool) {
        self.string = string
        for index in 0..<string.length {
            if index % 4_096 == 0, isCancelled() {
                return
            }
            if string.character(at: index) == 10 { starts.append(index + 1) }
        }
    }

    public func row(at offset: Int) -> Int {
        var lower = 0
        var upper = starts.count
        while lower + 1 < upper {
            let middle = (lower + upper) / 2
            if starts[middle] <= offset { lower = middle } else { upper = middle }
        }
        return lower
    }

    public func startOfRow(at offset: Int) -> Int { starts[row(at: offset)] }

    private func end(of row: Int) -> Int { row + 1 < starts.count ? starts[row + 1] : string.length }

    private func contentEnd(of row: Int) -> Int {
        row + 1 < starts.count ? starts[row + 1] - 1 : string.length
    }

    func offset(_ range: Range<Int>, values: [Int]) -> Range<Int>? {
        guard values.allSatisfy({ (-string.length...string.length).contains($0) }) else {
            return nil
        }
        let startRow = row(at: range.lowerBound)
        let endRow = row(at: range.upperBound)
        let newStartRow = startRow + values[0]
        let newEndRow = endRow + values[2]
        guard starts.indices.contains(newStartRow), starts.indices.contains(newEndRow) else {
            return nil
        }
        // Columns use the editor's UTF-16 coordinates; row offsets preserve the
        // existing column just as Tree-sitter query offset directives do.
        let startColumn = range.lowerBound - starts[startRow] + values[1]
        let endColumn = range.upperBound - starts[endRow] + values[3]
        guard startColumn >= 0, endColumn >= 0 else {
            return nil
        }
        let start = starts[newStartRow] + startColumn
        let finish = starts[newEndRow] + endColumn
        guard start <= end(of: newStartRow), finish <= end(of: newEndRow), start < finish else {
            return nil
        }
        return start..<finish
    }

    func trim(_ range: Range<Int>, flags: [Int]) -> Range<Int>? {
        guard range.lowerBound >= 0, range.upperBound <= string.length else {
            return nil
        }
        var start = range.lowerBound
        var finish = range.upperBound
        if flags[2] == 1 {
            finish = trimmingEndLines(range)
        }
        if flags[3] == 1 {
            let lineStart = starts[row(at: finish)]
            while finish > max(start, lineStart) && isHorizontalWhitespace(at: finish - 1) { finish -= 1 }
        }
        if flags[0] == 1 {
            while start < finish {
                let startRow = row(at: start)
                let lineEnd = min(contentEnd(of: startRow), finish)
                guard isBlank(start..<max(start, lineEnd)) else { break }
                start = min(end(of: startRow), finish)
            }
        }
        if flags[1] == 1 {
            let lineEnd = contentEnd(of: row(at: start))
            while start < min(finish, lineEnd) && isHorizontalWhitespace(at: start) { start += 1 }
        }
        return start < finish ? start..<finish : nil
    }

    private func trimmingEndLines(_ range: Range<Int>) -> Int {
        let start = range.lowerBound
        var finish = range.upperBound
        var endRow = row(at: finish)
        while start < finish {
            let previous = max(starts[endRow], start)
            let lineEnd = min(contentEnd(of: endRow), finish)
            guard isBlank(previous..<max(previous, lineEnd)) else { break }
            endRow -= 1
            finish = endRow >= row(at: start) ? max(start, contentEnd(of: endRow)) : start
        }
        return finish
    }

    private func isBlank(_ range: Range<Int>) -> Bool {
        string.substring(with: NSRange(location: range.lowerBound, length: range.count))
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func isHorizontalWhitespace(at index: Int) -> Bool {
        guard let scalar = UnicodeScalar(string.character(at: index)) else {
            return false
        }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
