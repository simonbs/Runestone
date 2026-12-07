import Foundation
import RunestoneEngine
import TreeSitter

/// A raw Tree-sitter language and its semantic queries.
///
/// The pointer must remain valid for the lifetime of this value. Generated
/// Tree-sitter language modules expose process-lifetime pointers.
public struct RunestoneSyntaxLanguage: @unchecked Sendable {
    public let language: OpaquePointer
    public let highlightsQuery: String?
    public let injectionsQuery: String?
    public let foldsQuery: String?

    public init(language: OpaquePointer, highlightsQuery: String? = nil,
                injectionsQuery: String? = nil, foldsQuery: String? = nil) {
        self.language = language
        self.highlightsQuery = highlightsQuery
        self.injectionsQuery = injectionsQuery
        self.foldsQuery = foldsQuery
    }
}

/// Resolves a language named by a Tree-sitter injection query.
///
/// Hosts should normalize aliases such as `js` and `javascript`. Returning nil
/// leaves that injected range styled by its containing language.
public typealias RunestoneSyntaxLanguageProvider = @Sendable (String) -> RunestoneSyntaxLanguage?

/// One semantic capture in absolute UTF-16 document coordinates.
public struct RunestoneSyntaxCapture: Equatable, Sendable {
    public let range: NSRange
    public let name: String

    public init(range: NSRange, name: String) {
        self.range = range
        self.name = name
    }
}

/// One foldable source range in absolute UTF-16 document coordinates.
public struct RunestoneSyntaxFold: Equatable, Sendable {
    public let range: NSRange

    public init(range: NSRange) {
        self.range = range
    }
}

public enum RunestoneSyntaxError: Error, Equatable {
    case invalidLanguage
    case invalidHighlightsQuery(offset: UInt32)
    case invalidInjectionsQuery(offset: UInt32)
    case invalidFoldsQuery(offset: UInt32)
    case parseFailed
    case cancelled
}

/// The platform-neutral parsing surface consumed by editor presentations.
///
/// Implementations must copy update input before returning and may invoke
/// completions on any queue. A new update or `cancel()` invalidates all older
/// update, capture, and fold requests.
public protocol RunestoneSyntaxHighlighting: AnyObject, Sendable {
    func update(_ text: String, completion: (@Sendable (Result<Void, RunestoneSyntaxError>) -> Void)?)
    func captures(in range: NSRange,
                  completion: @escaping @Sendable (Result<[RunestoneSyntaxCapture], RunestoneSyntaxError>) -> Void)
    func folds(completion: @escaping @Sendable (Result<[RunestoneSyntaxFold], RunestoneSyntaxError>) -> Void)
    func cancel()
}

public extension RunestoneSyntaxHighlighting {
    func update(_ text: String) { update(text, completion: nil) }
}

/// Incremental, serial Tree-sitter parsing with cancellable semantic snapshots.
///
/// Updates copy their input before leaving the caller. Superseded generations
/// never publish captures or folds. SyntaxQuery work checks cancellation between
/// matches, bounding obsolete work even though Tree-sitter's parse call itself
/// is synchronous in the pinned C runtime.
public final class RunestoneSyntaxHighlighter: RunestoneSyntaxHighlighting, @unchecked Sendable {
    public typealias Completion = @Sendable (Result<[RunestoneSyntaxCapture], RunestoneSyntaxError>) -> Void
    public typealias FoldCompletion = @Sendable (Result<[RunestoneSyntaxFold], RunestoneSyntaxError>) -> Void

    private let queue: OperationQueue
    private let stateLock = NSLock()
    private var generation: UInt64 = 0
    private var state: State?
    private var updateRequest: UpdateRequest?
    private let language: RunestoneSyntaxLanguage
    private let highlightsQuery: SyntaxQuery?
    private let foldsQuery: SyntaxQuery?
    private let injectionsQuery: SyntaxQuery?
    private let languageProvider: RunestoneSyntaxLanguageProvider?

    public init(language: RunestoneSyntaxLanguage,
                languageProvider: RunestoneSyntaxLanguageProvider? = nil) throws {
        self.language = language
        self.languageProvider = languageProvider
        let abi = ts_language_abi_version(language.language)
        guard abi >= TREE_SITTER_MIN_COMPATIBLE_LANGUAGE_VERSION,
              abi <= TREE_SITTER_LANGUAGE_VERSION else {
            throw RunestoneSyntaxError.invalidLanguage
        }
        if let source = language.highlightsQuery {
            highlightsQuery = try SyntaxQuery(source: source, language: language.language, error: RunestoneSyntaxError.invalidHighlightsQuery)
        } else {
            highlightsQuery = nil
        }
        if let source = language.foldsQuery {
            foldsQuery = try SyntaxQuery(source: source, language: language.language, error: RunestoneSyntaxError.invalidFoldsQuery)
        } else {
            foldsQuery = nil
        }
        if let source = language.injectionsQuery {
            injectionsQuery = try SyntaxQuery(source: source, language: language.language,
                                        error: RunestoneSyntaxError.invalidInjectionsQuery)
        } else {
            injectionsQuery = nil
        }
        queue = OperationQueue()
        queue.name = "RunestoneSyntaxHighlighter"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
    }

    deinit { queue.cancelAllOperations() }

    /// Replaces the source snapshot. The previous syntax tree is edited and
    /// reused when possible; publication is atomic per generation.
    public func update(_ text: String, completion: (@Sendable (Result<Void, RunestoneSyntaxError>) -> Void)? = nil) {
        let stableText = NSString(string: text)
        let request = UpdateRequest(completion)
        let requestedGeneration = beginUpdate(request)
        queue.cancelAllOperations()
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled,
                  self.isCurrent(requestedGeneration) else {
                request.complete(.failure(.cancelled))
                return
            }
            let previous = self.readState()
            let parsed = self.parse(stableText, reusing: previous)
            guard !operation.isCancelled, self.isCurrent(requestedGeneration) else {
                request.complete(.failure(.cancelled))
                return
            }
            guard let parsed else {
                request.complete(.failure(.parseFailed))
                return
            }
            self.publish(parsed, generation: requestedGeneration)
            request.complete(.success(()))
        }
        queue.addOperation(operation)
    }

    /// Returns captures intersecting a UTF-16 document range.
    public func captures(in range: NSRange, completion: @escaping Completion) {
        let requestedGeneration = currentGeneration()
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled,
                  self.isCurrent(requestedGeneration), let state = self.readState() else {
                completion(.failure(.cancelled))
                return
            }
            var result = self.highlightsQuery?.captures(in: range, root: ts_tree_root_node(state.tree.pointer), text: state.text) {
                operation.isCancelled || !self.isCurrent(requestedGeneration)
            } ?? []
            result += self.injectedCaptures(
                in: state.children, intersecting: range, parentOffset: 0, query: \.highlightsQuery,
                cancelled: { operation.isCancelled || !self.isCurrent(requestedGeneration) })
            guard !operation.isCancelled, self.isCurrent(requestedGeneration) else {
                completion(.failure(.cancelled))
                return
            }
            completion(.success(result.sorted { lhs, rhs in
                if lhs.range.location != rhs.range.location {
                    return lhs.range.location < rhs.range.location
                }
                if lhs.range.length != rhs.range.length {
                    return lhs.range.length > rhs.range.length
                }
                // Match UIKit: dotted specializations overlay generic styles even
                // when a grammar authors its broad string rule after its key rule.
                return lhs.name.split(separator: ".").count < rhs.name.split(separator: ".").count
            }))
        }
        queue.addOperation(operation)
    }

    public func folds(completion: @escaping FoldCompletion) {
        let requestedGeneration = currentGeneration()
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled,
                  self.isCurrent(requestedGeneration), let state = self.readState() else {
                completion(.failure(.cancelled))
                return
            }
            let wholeDocument = NSRange(location: 0, length: state.text.length)
            var captures = self.foldsQuery?.foldCaptures(root: ts_tree_root_node(state.tree.pointer), text: state.text) {
                operation.isCancelled || !self.isCurrent(requestedGeneration)
            } ?? []
            captures += self.injectedCaptures(
                in: state.children, intersecting: wholeDocument, parentOffset: 0, query: \.foldsQuery,
                cancelled: { operation.isCancelled || !self.isCurrent(requestedGeneration) })
            guard !operation.isCancelled, self.isCurrent(requestedGeneration) else {
                completion(.failure(.cancelled))
                return
            }
            completion(.success(captures.map { RunestoneSyntaxFold(range: $0.range) }))
        }
        queue.addOperation(operation)
    }

    public func cancel() {
        let request = stateLock.withLock { () -> UpdateRequest? in
            generation &+= 1
            defer { updateRequest = nil }
            return updateRequest
        }
        queue.cancelAllOperations()
        request?.complete(.failure(.cancelled))
    }
}

private extension RunestoneSyntaxHighlighter {
    func injectedCaptures(in children: [ChildState], intersecting documentRange: NSRange,
                          parentOffset: Int, query: KeyPath<ChildState, SyntaxQuery?>,
                          cancelled: () -> Bool) -> [RunestoneSyntaxCapture] {
        var captures: [RunestoneSyntaxCapture] = []
        for child in children where !cancelled() {
            let absoluteOffset = parentOffset + child.offset
            let childDocumentRange = NSRange(location: absoluteOffset, length: child.state.text.length)
            let intersection = NSIntersectionRange(documentRange, childDocumentRange)
            guard intersection.length > 0 else { continue }
            if let childQuery = child[keyPath: query] {
                let local = NSRange(location: intersection.location - absoluteOffset, length: intersection.length)
                let root = ts_tree_root_node(child.state.tree.pointer)
                let localCaptures = query == \ChildState.foldsQuery
                    ? childQuery.foldCaptures(root: root, text: child.state.text, isCancelled: cancelled)
                    : childQuery.captures(in: local, root: root, text: child.state.text, isCancelled: cancelled)
                captures += localCaptures.map {
                    RunestoneSyntaxCapture(
                        range: NSRange(location: $0.range.location + absoluteOffset, length: $0.range.length),
                        name: $0.name)
                }
            }
            captures += injectedCaptures(
                in: child.state.children, intersecting: documentRange, parentOffset: absoluteOffset,
                query: query, cancelled: cancelled)
        }
        return captures
    }

    final class Tree: @unchecked Sendable {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { ts_tree_delete(pointer) }
    }

    struct State: @unchecked Sendable {
        let text: NSString
        let tree: Tree
        let children: [ChildState]
    }

    struct ChildState: @unchecked Sendable {
        let offset: Int
        let state: State
        let highlightsQuery: SyntaxQuery?
        let foldsQuery: SyntaxQuery?
    }

    final class UpdateRequest: @unchecked Sendable {
        private let lock = NSLock()
        private var completion: (@Sendable (Result<Void, RunestoneSyntaxError>) -> Void)?

        init(_ completion: (@Sendable (Result<Void, RunestoneSyntaxError>) -> Void)?) {
            self.completion = completion
        }

        func complete(_ result: Result<Void, RunestoneSyntaxError>) {
            let callback = lock.withLock { () -> (@Sendable (Result<Void, RunestoneSyntaxError>) -> Void)? in
                defer { completion = nil }
                return completion
            }
            callback?(result)
        }
    }

    func beginUpdate(_ request: UpdateRequest) -> UInt64 {
        var previous: UpdateRequest?
        let value = stateLock.withLock { () -> UInt64 in
            generation &+= 1
            previous = updateRequest
            updateRequest = request
            return generation
        }
        previous?.complete(.failure(.cancelled))
        return value
    }

    func currentGeneration() -> UInt64 { stateLock.withLock { generation } }
    func isCurrent(_ value: UInt64) -> Bool { stateLock.withLock { generation == value } }
    func readState() -> State? { stateLock.withLock { state } }

    func publish(_ value: State, generation valueGeneration: UInt64) {
        stateLock.withLock {
            if generation == valueGeneration {
                state = value
                updateRequest = nil
            }
        }
    }

    func parse(_ text: NSString, reusing previous: State?) -> State? {
        // SyntaxQuery compilation is expensive, especially for Markdown's inline
        // injection on every paragraph. Share immutable runtimes throughout
        // this parse, including nested injections, then release the lookup.
        // A fresh cache on each update allows providers to change definitions.
        var runtimes: [String: ChildRuntime] = [:]
        var unavailableLanguages: Set<String> = []
        guard let parser = ts_parser_new() else { return nil }
        defer { ts_parser_delete(parser) }
        guard ts_parser_set_language(parser, language.language) else { return nil }
        let oldTree: OpaquePointer?
        if let previous {
            let copied = ts_tree_copy(previous.tree.pointer)
            if let copied {
                let edit = incrementalEdit(from: previous.text, to: text)
                var rawEdit = edit
                ts_tree_edit(copied, &rawEdit)
            }
            oldTree = copied
        } else {
            oldTree = nil
        }
        defer { if let oldTree { ts_tree_delete(oldTree) } }
        guard let data = (text as String).data(using: .utf16LittleEndian) else { return nil }
        let parsed = data.withUnsafeBytes { bytes in
            ts_parser_parse_string_encoding(parser, oldTree, bytes.bindMemory(to: Int8.self).baseAddress,
                                            UInt32(bytes.count), TSInputEncodingUTF16LE)
        }
        guard let parsed else { return nil }
        let base = State(text: text, tree: Tree(parsed), children: [])
        let children = injectedChildren(in: base, depth: 0, runtimes: &runtimes, unavailable: &unavailableLanguages)
        return State(text: text, tree: base.tree, children: children)
    }

    func injectedChildren(in parent: State, depth: Int, runtimes: inout [String: ChildRuntime],
                          unavailable: inout Set<String>) -> [ChildState] {
        guard depth < 4, let injectionsQuery else { return [] }
        return injectionsQuery.injections(root: ts_tree_root_node(parent.tree.pointer), text: parent.text).compactMap { injection in
            let childText = parent.text.substring(with: injection.range) as NSString
            guard injection.range.length > 0,
                  let runtime = childRuntime(named: injection.language, runtimes: &runtimes, unavailable: &unavailable),
                  let childState = parseChild(childText, runtime: runtime, depth: depth + 1,
                                              runtimes: &runtimes, unavailable: &unavailable) else { return nil }
            return ChildState(offset: injection.range.location, state: childState,
                              highlightsQuery: runtime.highlights, foldsQuery: runtime.folds)
        }
    }

    struct ChildRuntime {
        let language: RunestoneSyntaxLanguage
        let highlights: SyntaxQuery?
        let injections: SyntaxQuery?
        let folds: SyntaxQuery?
    }

    func childRuntime(named name: String, runtimes: inout [String: ChildRuntime],
                      unavailable: inout Set<String>) -> ChildRuntime? {
        if let runtime = runtimes[name] { return runtime }
        guard !unavailable.contains(name) else { return nil }
        guard let language = languageProvider?(name), let runtime = try? childRuntime(language) else {
            unavailable.insert(name)
            return nil
        }
        runtimes[name] = runtime
        return runtime
    }

    func childRuntime(_ language: RunestoneSyntaxLanguage) throws -> ChildRuntime {
        let highlights = try language.highlightsQuery.map {
            try SyntaxQuery(source: $0, language: language.language, error: RunestoneSyntaxError.invalidHighlightsQuery)
        }
        let injections = try language.injectionsQuery.map {
            try SyntaxQuery(source: $0, language: language.language, error: RunestoneSyntaxError.invalidInjectionsQuery)
        }
        let folds = try language.foldsQuery.map {
            try SyntaxQuery(source: $0, language: language.language, error: RunestoneSyntaxError.invalidFoldsQuery)
        }
        return ChildRuntime(language: language, highlights: highlights, injections: injections, folds: folds)
    }

    func parseChild(_ text: NSString, runtime: ChildRuntime, depth: Int,
                    runtimes: inout [String: ChildRuntime], unavailable: inout Set<String>) -> State? {
        guard let parser = ts_parser_new() else { return nil }
        defer { ts_parser_delete(parser) }
        guard ts_parser_set_language(parser, runtime.language.language),
              let data = (text as String).data(using: .utf16LittleEndian) else { return nil }
        let parsed = data.withUnsafeBytes { bytes in
            ts_parser_parse_string_encoding(parser, nil, bytes.bindMemory(to: Int8.self).baseAddress,
                                            UInt32(bytes.count), TSInputEncodingUTF16LE)
        }
        guard let parsed else { return nil }
        let base = State(text: text, tree: Tree(parsed), children: [])
        guard depth < 4, let query = runtime.injections else { return base }
        let children = query.injections(root: ts_tree_root_node(base.tree.pointer), text: base.text).compactMap { injection -> ChildState? in
            let childText = text.substring(with: injection.range) as NSString
            guard let nestedRuntime = childRuntime(named: injection.language, runtimes: &runtimes, unavailable: &unavailable),
                  let state = parseChild(childText, runtime: nestedRuntime, depth: depth + 1,
                                         runtimes: &runtimes, unavailable: &unavailable) else { return nil }
            return ChildState(offset: injection.range.location, state: state,
                              highlightsQuery: nestedRuntime.highlights, foldsQuery: nestedRuntime.folds)
        }
        return State(text: text, tree: base.tree, children: children)
    }

    func incrementalEdit(from old: NSString, to new: NSString) -> TSInputEdit {
        let prefix = commonPrefix(old, new)
        let suffix = commonSuffix(old, new, after: prefix)
        let oldEnd = old.length - suffix
        let newEnd = new.length - suffix
        return TSInputEdit(
            start_byte: UInt32(prefix * 2), old_end_byte: UInt32(oldEnd * 2), new_end_byte: UInt32(newEnd * 2),
            start_point: point(in: old, at: prefix), old_end_point: point(in: old, at: oldEnd),
            new_end_point: point(in: new, at: newEnd))
    }

    func commonPrefix(_ lhs: NSString, _ rhs: NSString) -> Int {
        let limit = min(lhs.length, rhs.length)
        var index = 0
        while index < limit, lhs.character(at: index) == rhs.character(at: index) { index += 1 }
        if index > 0, index < lhs.length, index < rhs.length,
           isLowSurrogate(lhs.character(at: index)), isHighSurrogate(lhs.character(at: index - 1)) { index -= 1 }
        return index
    }

    func commonSuffix(_ lhs: NSString, _ rhs: NSString, after prefix: Int) -> Int {
        let limit = min(lhs.length, rhs.length) - prefix
        var count = 0
        while count < limit,
              lhs.character(at: lhs.length - 1 - count) == rhs.character(at: rhs.length - 1 - count) { count += 1 }
        if count > 0, lhs.length - count > prefix, rhs.length - count > prefix,
           isLowSurrogate(lhs.character(at: lhs.length - count)),
           isHighSurrogate(lhs.character(at: lhs.length - count - 1)) { count -= 1 }
        return count
    }

    func point(in string: NSString, at offset: Int) -> TSPoint {
        var row: UInt32 = 0
        var column: UInt32 = 0
        var index = 0
        while index < offset {
            let value = string.character(at: index)
            if value == 10 {
                row &+= 1
                column = 0
            } else {
                column &+= 2
            }
            index += 1
        }
        return TSPoint(row: row, column: column)
    }

    func isHighSurrogate(_ value: unichar) -> Bool { (0xD800...0xDBFF).contains(value) }
    func isLowSurrogate(_ value: unichar) -> Bool { (0xDC00...0xDFFF).contains(value) }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock(); defer { unlock() }
        return body()
    }
}

// Immutable UTF-16 line coordinates for folding range directives.
