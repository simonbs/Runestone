import Foundation
@_spi(RunestoneInternals) import RunestoneSyntax

final class TreeSitterCapture {
    let node: TreeSitterNode
    let name: String
    let byteRange: ByteRange
    let nameComponentCount: Int

    init?(node: TreeSitterNode, name: String) {
        let byteRange = node.byteRange
        guard !byteRange.isEmpty else {
            return nil
        }
        self.node = node
        self.name = name
        self.byteRange = byteRange
        self.nameComponentCount = TreeSitterCaptureOrder.specificity(of: name)
    }

    static func captureLayerSorting(_ lhs: TreeSitterCapture, _ rhs: TreeSitterCapture) -> Bool {
        TreeSitterCaptureOrder.precedes(
            NSRange(location: lhs.byteRange.location.value, length: lhs.byteRange.length.value),
            NSRange(location: rhs.byteRange.location.value, length: rhs.byteRange.length.value),
            bySpecificity: lhs.nameComponentCount < rhs.nameComponentCount)
    }
}

extension TreeSitterCapture: CustomDebugStringConvertible {
    var debugDescription: String {
        "[TreeSitterCapture byteRange=\(byteRange) name=\(name)]"
    }
}
