@testable import Runestone
import TestTreeSitterLanguages
import XCTest

final class TreeSitterCapturePrecedenceTests: XCTestCase {
    func testSnapshotAndLiveLayerPreserveContextualCapturePrecedence() throws {
        let source = "const card = <section className=\"card\"></section>;"
        let language = TreeSitterLanguage(tree_sitter_javascript(), highlightsQuery: .init(string: """
        (identifier) @variable
        (jsx_opening_element (identifier) @tag)
        (jsx_closing_element (identifier) @tag)
        (property_identifier) @property
        (jsx_attribute (property_identifier) @attribute)
        """))
        let stringView = StringView(string: source)
        let lines = LineManager(stringView: stringView)
        lines.rebuild()
        let parser = TreeSitterParser(encoding: .preferredUTF16)
        let layer = TreeSitterLanguageLayer(
            language: language.internalLanguage, languageProvider: nil,
            parser: parser, stringView: stringView, lineManager: lines)
        layer.parse(stringView.string, predicateStringView: stringView)
        let range = ByteRange(utf16Range: NSRange(location: 0, length: stringView.string.length))
        let snapshot = TreeSitterHighlightSnapshot(layers: layer.highlightSnapshotLayers(), stringView: stringView)
        for captures in [layer.captures(in: range), snapshot.captures(in: range)] {
            for (token, names) in [("section", ["variable", "tag"]), ("className", ["property", "attribute"])] {
                let tokenRange = ByteRange(utf16Range: stringView.string.range(of: token))
                XCTAssertEqual(captures.filter { $0.byteRange == tokenRange }.map(\.name), names)
            }
        }
    }
}
