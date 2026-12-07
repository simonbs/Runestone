import Foundation
import TreeSitter

/// Immutable compiled query and its decoded patterns, shared by both editor products.
@_spi(RunestoneInternals)
public final class TreeSitterQuery: @unchecked Sendable {
    public struct CompilationError: Error {
        public let offset: UInt32
    }

    public let pointer: OpaquePointer
    private let captureNames: [String]
    private let patterns: [TreeSitterQueryPattern]

    public init(source: String, language: OpaquePointer) throws {
        var offset: UInt32 = 0
        var type = TSQueryErrorNone
        let query = source.withCString { sourceBytes in
            ts_query_new(language, sourceBytes, UInt32(source.utf8.count), &offset, &type)
        }
        guard let query else { throw CompilationError(offset: offset) }
        pointer = query
        captureNames = (0..<ts_query_capture_count(query)).map { id in
            var length: UInt32 = 0
            let name = ts_query_capture_name_for_id(query, id, &length)
            return Self.decode(name, length: length)
        }
        patterns = (0..<ts_query_pattern_count(query)).map { index in
            TreeSitterQueryPattern(predicates: Self.predicates(in: query, pattern: index))
        }
    }

    deinit { ts_query_delete(pointer) }

    public func captureName(forId id: UInt32) -> String { captureNames[Int(id)] }

    public func pattern(at index: UInt16) -> TreeSitterQueryPattern { patterns[Int(index)] }

    private static func predicates(in query: OpaquePointer, pattern: UInt32) -> [TreeSitterQueryPredicate] {
        var count: UInt32 = 0
        guard let raw = ts_query_predicates_for_pattern(query, pattern, &count), count > 0 else {
            return []
        }
        var result: [TreeSitterQueryPredicate] = []
        var index = 0
        while index < Int(count) {
            let name = string(in: query, id: raw[index].value_id)
            index += 1
            var steps: [TreeSitterQueryPredicate.Step] = []
            while index < Int(count), raw[index].type != TSQueryPredicateStepTypeDone {
                let step = raw[index]
                if step.type == TSQueryPredicateStepTypeCapture {
                    steps.append(.capture(step.value_id))
                } else if step.type == TSQueryPredicateStepTypeString {
                    steps.append(.string(string(in: query, id: step.value_id)))
                }
                index += 1
            }
            index += 1
            result.append(.init(name: name, steps: steps))
        }
        return result
    }

    private static func string(in query: OpaquePointer, id: UInt32) -> String {
        var length: UInt32 = 0
        let value = ts_query_string_value_for_id(query, id, &length)
        return decode(value, length: length)
    }

    private static func decode(_ value: UnsafePointer<CChar>?, length: UInt32) -> String {
        guard let value else {
            return ""
        }
        let bytes = UnsafeRawPointer(value).assumingMemoryBound(to: UInt8.self)
        return String(bytes: UnsafeBufferPointer(start: bytes, count: Int(length)), encoding: .utf8) ?? ""
    }
}
