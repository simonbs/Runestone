@testable import Runestone
import XCTest

@available(iOS 16, *)
final class EditMenuDelegateTests: XCTestCase {
    func testEditMenuPreservesSuggestionsAndUsesUTF16Range() throws {
        let view = TextView()
        view.isEditable = false
        view.text = "🙂 abc"
        let input = try XCTUnwrap(view.subviews.compactMap { $0 as? TextInputView }.first)
        let range = IndexedRange(NSRange(location: 3, length: 3))
        let actions = [UIAction(title: "Original") { _ in }]
        XCTAssertEqual(input.editMenu(for: range, suggestedActions: actions)?.children.map(\.title), ["Original"])
        view.editorDelegate = self
        XCTAssertEqual(input.editMenu(for: range, suggestedActions: actions)?.children.map(\.title), ["Original", "abc"])
    }
}

@available(iOS 16, *)
extension EditMenuDelegateTests: TextViewDelegate {
    func textView(_ textView: TextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let title = textView.text(in: range) ?? ""
        return UIMenu(children: suggestedActions + [UIAction(title: title) { _ in }])
    }
}
