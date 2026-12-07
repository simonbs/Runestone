import Foundation

final class TreeSitterCapture {
    let node: TreeSitterNode
    let name: String
    let byteRange: ByteRange
    let properties: [String: String]
    let nameComponentCount: Int

    init(node: TreeSitterNode, name: String, properties: [String: String]) {
        self.node = node
        self.name = name
        self.byteRange = node.byteRange
        self.properties = properties
        self.nameComponentCount = name.split(separator: ".").count
    }
}

extension TreeSitterCapture: CustomDebugStringConvertible {
    var debugDescription: String {
        "[TreeSitterCapture byteRange=\(byteRange) name=\(name)]"
    }
}
