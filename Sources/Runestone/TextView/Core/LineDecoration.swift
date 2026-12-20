import UIKit

/// A display-only customization for a logical line, including its wrapped fragments.
public struct LineDecoration {
    /// Replaces the line number. An empty string hides it, and nil keeps the default.
    public let gutterText: String?
    /// Fills the visible width, including the gutter, behind text and selections.
    public let backgroundColor: UIColor?

    /// Creates a decoration without changing the text, positions or search results.
    public init(gutterText: String? = nil, backgroundColor: UIColor? = nil) {
        self.gutterText = gutterText
        self.backgroundColor = backgroundColor
    }
}

// One reusable pair per visible decorated line. The gutter has its own pinned parent.
final class LineBackgroundView: UIView, ReusableView {
    let gutter = UIView()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        gutter.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func prepareForReuse() {
        gutter.removeFromSuperview()
    }
}
