@_spi(RunestoneInternals) import RunestoneSyntax

final class TreeSitterQuery {
    let compiled: RunestoneSyntax.TreeSitterQuery

    init(source: String, language: OpaquePointer) throws {
        compiled = try RunestoneSyntax.TreeSitterQuery(source: source, language: language)
    }
}
