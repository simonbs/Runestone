import Foundation
import TreeSitter

/// Owns the native parser. Its caller serializes access and supplies either
/// contiguous bytes or a synchronous reader over the editor's text storage.
@_spi(RunestoneInternals)
public final class TreeSitterParserCore {
    private let pointer: OpaquePointer

    public init?() {
        guard let pointer = ts_parser_new() else {
            return nil
        }
        self.pointer = pointer
    }

    deinit { ts_parser_delete(pointer) }

    @discardableResult
    public func setLanguage(_ language: OpaquePointer?) -> Bool {
        ts_parser_set_language(pointer, language)
    }

    @discardableResult
    public func setIncludedRanges(_ ranges: [TSRange]) -> Bool {
        ranges.withUnsafeBufferPointer { buffer in
            ts_parser_set_included_ranges(pointer, buffer.baseAddress, UInt32(buffer.count))
        }
    }

    public func parse(bytes: UnsafePointer<Int8>?, count: Int, encoding: TSInputEncoding,
                      reusing tree: TreeSitterParsedTree?) -> TreeSitterParsedTree? {
        guard let byteCount = UInt32(exactly: count),
              let parsed = ts_parser_parse_string_encoding(pointer, tree?.pointer, bytes, byteCount, encoding) else {
            return nil
        }
        return TreeSitterParsedTree(parsed)
    }

    public func parse(input: TSInput, reusing tree: TreeSitterParsedTree?) -> TreeSitterParsedTree? {
        ts_parser_parse(pointer, tree?.pointer, input).map(TreeSitterParsedTree.init)
    }

    func parse(snapshot: NSString, reusing tree: TreeSitterParsedTree? = nil) -> TreeSitterParsedTree? {
        guard let data = (snapshot as String).data(using: .utf16LittleEndian) else {
            return nil
        }
        return data.withUnsafeBytes { bytes in
            parse(bytes: bytes.bindMemory(to: Int8.self).baseAddress, count: bytes.count,
                  encoding: TSInputEncodingUTF16LE, reusing: tree)
        }
    }
}

/// A tree may be edited only by its owner. Copy it before handing it to a
/// background query or editing a published snapshot.
@_spi(RunestoneInternals)
public final class TreeSitterParsedTree {
    public let pointer: OpaquePointer

    fileprivate init(_ pointer: OpaquePointer) { self.pointer = pointer }

    deinit { ts_tree_delete(pointer) }

    public func copy() -> TreeSitterParsedTree? {
        ts_tree_copy(pointer).map(Self.init)
    }

    public func apply(_ edit: TSInputEdit) {
        var edit = edit
        ts_tree_edit(pointer, &edit)
    }
}
