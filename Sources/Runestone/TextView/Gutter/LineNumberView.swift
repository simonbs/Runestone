import UIKit

final class LineNumberView: UIView, ReusableView {
    var textColor: UIColor {
        get {
            titleLabel.textColor
        }
        set {
            titleLabel.textColor = newValue
        }
    }
    var font: UIFont {
        get {
            titleLabel.font
        }
        set {
            if titleLabel.font != newValue {
                titleLabel.font = newValue
                setNeedsLayout()
            }
        }
    }
    var text: String? {
        get {
            titleLabel.text
        }
        set {
            if titleLabel.text != newValue {
                titleLabel.text = newValue
                setNeedsLayout()
            }
        }
    }

    private let titleLabel: UILabel = {
        let this = UILabel()
        this.textAlignment = .right
        return this
    }()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = titleLabel.intrinsicContentSize
        // UILabel ignores trailing spaces for right alignment. Preserve their
        // advance so custom labels can leave a column blank.
        var width = bounds.width
        if let text, text.hasSuffix(" ") {
            let spaces = String(text.reversed().prefix { $0 == " " }) as NSString
            width = max(0, width - spaces.size(withAttributes: [.font: font]).width)
        }
        titleLabel.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
    }
}
