import Foundation
@_spi(RunestoneInternals) import RunestoneSyntax

/// Document rows, independent of the lifetime of any syntax tree.
struct TreeSitterFoldingRange: Equatable, Hashable {
    let startRow: Int
    let hiddenStartRow: Int
    let endRow: Int

    init(startRow: Int, hiddenStartRow: Int? = nil, endRow: Int) {
        self.startRow = startRow
        self.hiddenStartRow = hiddenStartRow ?? startRow + 1
        self.endRow = endRow
    }
}

/// Owns copies of all fold-enabled trees, including injected languages. It does
/// not depend on highlights queries or retain nodes after returning its result.
final class TreeSitterFoldingSnapshot {
    struct Layer {
        let tree: TreeSitterTree
        let query: TreeSitterQuery
    }

    private let layers: [Layer]
    private let stringView: StringView

    init(layers: [Layer], stringView: StringView) {
        self.layers = layers
        self.stringView = stringView
    }

    func ranges(isCancelled: () -> Bool = { false }) -> [TreeSitterFoldingRange] {
        guard !layers.isEmpty, !isCancelled() else {
            return []
        }
        let lines = TreeSitterFoldingText(string: stringView.string, isCancelled: isCancelled)
        var ranges: Set<TreeSitterFoldingRange> = []
        for layer in layers {
            guard !isCancelled() else {
                return []
            }
            let extents = layer.query.compiled.foldRanges(
                root: layer.tree.rootNode.rawValue, lines: lines, headingBoundary: lines.startOfRow(at:), isCancelled: isCancelled)
            for extent in extents {
                let startRow = lines.row(at: extent.lowerBound)
                let endRow = lines.row(at: extent.upperBound - 1)
                if endRow > startRow {
                    ranges.insert(.init(startRow: startRow, endRow: endRow))
                }
            }
        }
        guard !isCancelled() else {
            return []
        }
        return ranges.sorted { lhs, rhs in
            lhs.startRow == rhs.startRow ? lhs.endRow > rhs.endRow : lhs.startRow < rhs.startRow
        }
    }
}
