import Foundation
@_spi(RunestoneInternals) import RunestoneSyntax

final class TreeSitterQuery {
    let compiled: RunestoneSyntax.TreeSitterQuery

    init(source: String, language: OpaquePointer) throws {
        compiled = try RunestoneSyntax.TreeSitterQuery(source: source, language: language)
    }

    func captures(root: TreeSitterNode, text: NSString, range: ByteRange? = nil,
                  isCancelled: () -> Bool = { false }) -> [TreeSitterCapture] {
        let byteRange = range.map { UInt32($0.location.value)..<UInt32($0.upperBound.value) }
        return compiled.captures(root: root.rawValue, text: text, byteRange: byteRange, isCancelled: isCancelled) { node, name in
            TreeSitterCapture(node: TreeSitterNode(node: node), name: name)
        }
    }

    func injections(root: TreeSitterNode, text: NSString) -> [TreeSitterInjectedLanguage] {
        compiled.injections(root: root.rawValue, text: text).compactMap { injection in
            guard let id = injection.node.id else {
                return nil
            }
            return TreeSitterInjectedLanguage(id: id, languageName: injection.language,
                                              textRange: TreeSitterNode(node: injection.node).textRange)
        }
    }
}
