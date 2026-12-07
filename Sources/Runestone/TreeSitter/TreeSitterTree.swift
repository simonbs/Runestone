import Foundation
@_spi(RunestoneInternals) import RunestoneSyntax
import TreeSitter
import TreeSitterSupport

final class TreeSitterTree {
    let storage: TreeSitterParsedTree
    var pointer: OpaquePointer { storage.pointer }
    var rootNode: TreeSitterNode {
        TreeSitterNode(node: ts_tree_root_node(pointer))
    }

    init(_ storage: TreeSitterParsedTree) {
        self.storage = storage
    }

    func copy() -> TreeSitterTree? {
        storage.copy().map(Self.init)
    }

    func apply(_ inputEdit: TreeSitterInputEdit) {
        storage.apply(TSInputEdit(inputEdit))
    }

    func rangesChanged(comparingTo otherTree: TreeSitterTree) -> [TreeSitterTextRange] {
        // A bounded proof can avoid expanding shared repetition subtrees after
        // syntax-preserving edits. Every uncertain case uses the stock diff.
        if runestone_trees_have_same_structure(pointer, otherTree.pointer) {
            return []
        }
        var count = CUnsignedInt(0)
        let ptr = ts_tree_get_changed_ranges(pointer, otherTree.pointer, &count)
        defer { free(ptr) }
        return UnsafeBufferPointer(start: ptr, count: Int(count)).map { range in
            let startPoint = TreeSitterTextPoint(range.start_point)
            let endPoint = TreeSitterTextPoint(range.end_point)
            let startByte = ByteCount(range.start_byte)
            let endByte = ByteCount(range.end_byte)
            return TreeSitterTextRange(startPoint: startPoint, endPoint: endPoint, startByte: startByte, endByte: endByte)
        }
    }
}

extension TreeSitterTree: CustomDebugStringConvertible {
    var debugDescription: String {
        "[TreeSitterTree rootNode=\(rootNode)]"
    }
}
