import Foundation
import TreeSitter

@_spi(RunestoneInternals)
public struct TreeSitterInjection {
    /// Borrows the caller's tree, so the node must be consumed while the tree is alive.
    public let node: TSNode
    public let language: String
}

@_spi(RunestoneInternals)
public extension TreeSitterQuery {
    /// Resolves each match independently. A captured language takes precedence
    /// over a query property. Legacy content captures may name a language directly.
    func injections(root: TSNode, text: NSString, isCancelled: () -> Bool = { false }) -> [TreeSitterInjection] {
        guard let cursor = makeCursor(root: root) else {
            return []
        }
        defer { ts_query_cursor_delete(cursor) }
        var match = TSQueryMatch()
        var result: [(pattern: UInt16, injection: TreeSitterInjection)] = []
        while !isCancelled(), ts_query_cursor_next_match(cursor, &match) {
            guard let (pattern, captures) = matchingCaptures(match, text: text) else { continue }
            let explicitLanguage = capturedLanguage(in: captures, text: text) ?? pattern.properties["injection.language"]
            for capture in captures where !isCancelled() {
                let name = captureName(forId: capture.index)
                if let injection = injection(capture, named: name, explicitLanguage: explicitLanguage, textLength: text.length) {
                    result.append((match.pattern_index, injection))
                }
            }
        }
        guard !isCancelled() else {
            return []
        }
        result.sort { $0.pattern < $1.pattern }
        return result.map(\.injection)
    }
}

private extension TreeSitterQuery {
    func capturedLanguage(in captures: UnsafeBufferPointer<TSQueryCapture>, text: NSString) -> String? {
        for capture in captures where isLanguageCapture(captureName(forId: capture.index)) {
            if let value = TreeSitterQueryPattern.captureText(capture.index, in: captures, text: text) {
                let language = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !language.isEmpty {
                    return language
                }
            }
        }
        return nil
    }

    func injection(_ capture: TSQueryCapture, named name: String, explicitLanguage: String?,
                   textLength: Int) -> TreeSitterInjection? {
        guard !name.hasPrefix("_"), !isLanguageCapture(name) else {
            return nil
        }
        let start = ts_node_start_byte(capture.node)
        let end = ts_node_end_byte(capture.node)
        guard start < end, Int(end) / 2 <= textLength else {
            return nil
        }
        let language = (explicitLanguage ?? (name == "injection.content" ? "" : name))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !language.isEmpty else {
            return nil
        }
        return TreeSitterInjection(node: capture.node, language: language)
    }

    func isLanguageCapture(_ name: String) -> Bool { name == "injection.language" || name == "language" }
}
