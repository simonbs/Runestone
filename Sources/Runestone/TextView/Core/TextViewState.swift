import RunestoneEngine
import UIKit

/// Encapsulates the bare informations needed to do syntax highlighting in a text view.
///
/// It is recommended to create an instance of `TextViewState` on a background queue and pass it to a ``TextView`` instead of setting the text, theme and language on the text view separately.
public final class TextViewState {
    let stringView: StringView
    let theme: Theme
    let lineManager: LineManager
    let languageMode: InternalLanguageMode

    /// Indent strategy detected in the text.
    ///
    /// The information provided by the detected strategy can be used to update the ``TextView/indentStrategy`` on the text view to align with the existing strategy in a text.
    public private(set) var detectedIndentStrategy: DetectedIndentStrategy = .unknown

    /// Line endings detected in the text.
    ///
    /// The information pvoided by the detected line endings can be used to update the ``TextView/lineEndings`` on the text view to align with the existing line endings in a text.
    ///
    /// The value is `nil` if the line ending cannot be detected.
    public private(set) var detectedLineEndings: LineEnding?

    /// The length of the longest line.
    public private(set) var lengthOfLongestLine: Int?

    /// Creates state that can be passed to an instance of ``TextView``.
    /// - Parameters:
    ///   - text: The text to display in the text view.
    ///   - theme: The theme to use when syntax highlighting the text.
    ///   - language: The language to use when parsing the text.
    ///   - languageProvider: Object that can provide embedded languages on demand. A strong reference will be stored to the language provider.
    public init(text: String, theme: Theme = DefaultTheme.shared, language: TreeSitterLanguage, languageProvider: TreeSitterLanguageProvider? = nil) {
        self.theme = theme
        self.stringView = StringView(string: NSMutableString(string: text))
        self.lineManager = LineManager(stringView: stringView)
        self.languageMode = TreeSitterInternalLanguageMode(
            language: language.internalLanguage,
            languageProvider: languageProvider,
            stringView: stringView,
            lineManager: lineManager)
        prepare(with: text)
    }

    /// Creates state that can be passed to an instance of ``TextView``.
    ///
    /// The created theme will use an instance of ``PlainTextLanguageMode``.
    /// - Parameters:
    ///   - text: The text to display in the text view.
    ///   - theme: The theme to use when syntax highlighting the text.
    public init(text: String, theme: Theme = DefaultTheme.shared) {
        self.theme = theme
        self.stringView = StringView(string: NSMutableString(string: text))
        self.lineManager = LineManager(stringView: stringView)
        self.languageMode = PlainTextInternalLanguageMode()
        prepare(with: text)
    }
}

private extension TextViewState {
    private func prepare(with text: String) {
        let nsString = text as NSString
        lineManager.estimatedLineHeight = theme.font.totalLineHeight
        lineManager.rebuild()
        languageMode.parse(nsString)
        lengthOfLongestLine = lineManager.initialLongestLine?.data.totalLength
        detectedIndentStrategy = languageMode.detectIndentStrategy()
        let lineEndingDetector = LineEndingDetector(lineManager: lineManager, stringView: stringView)
        detectedLineEndings = lineEndingDetector.detect()
    }
}

extension TextViewState {
    /// Measures every logical line with the plain text typesetter, including the final empty line.
    /// Pass the available text width after subtracting the gutter and insets, or nil to disable wrapping.
    /// Use on a background queue before installing this state. Syntax-dependent fonts are not applied.
    public func measureLineHeights(constrainedTo width: CGFloat?,
                                   lineBreakMode: LineBreakMode = .byWordWrapping,
                                   lineHeightMultiplier: CGFloat = 1,
                                   indentStrategy: IndentStrategy = .tab(length: 2),
                                   kern: CGFloat = 0) -> [CGFloat] {
        let tabWidth = TabWidthMeasurer.tabWidth(tabLength: indentStrategy.tabLength, font: theme.font)
        let attributes = DefaultStringAttributes(textColor: theme.textColor, font: theme.font, kern: kern, tabWidth: tabWidth)
        let typesetter = LineTypesetter(lineID: "measurement")
        typesetter.constrainingWidth = max(1, width ?? LayoutManager.unwrappedLineWidth)
        typesetter.lineBreakMode = lineBreakMode
        typesetter.lineFragmentHeightMultiplier = lineHeightMultiplier
        var heights: [CGFloat] = []
        heights.reserveCapacity(lineManager.lineCount)
        let iterator = lineManager.createLineIterator()
        while let line = iterator.next() {
            let range = NSRange(location: line.location, length: line.data.totalLength)
            let text = NSMutableAttributedString(string: stringView.string.substring(with: range))
            attributes.apply(to: text)
            typesetter.reset()
            typesetter.prepareToTypeset(text)
            typesetter.typeset(.toLocation(text.length))
            heights.append(typesetter.estimatedLineHeight(fragmentHeight: theme.font.totalLineHeight))
        }
        return heights
    }
}
