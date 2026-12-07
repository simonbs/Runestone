import RunestoneEngine
import UIKit

/// Kept independent of the SDK so existing clients can build with older Xcode releases.
protocol WritingToolsControlling: AnyObject {
    var hasContext: Bool { get }
    func stop()
    func layoutDidChange()
    func textDidChange(in range: NSRange, replacementText: String, previousText: NSString,
                       previousVersion: UInt, isUndoOrRedo: Bool)
}

// Xcode 16.2 includes Swift 6.0.3 and the iOS 18.2 coordinator APIs.
// Earlier toolchains retain UIKit's existing panel-based UITextInput experience.
#if compiler(>=6.0.3) && (!os(visionOS) || compiler(>=6.1))
@available(iOS 18.2, visionOS 2.4, *)
final class WritingToolsInteraction: NSObject, WritingToolsControlling, UIWritingToolsCoordinator.Delegate {
    private weak var textInputView: TextInputView?
    private var contextIdentifier: UUID?
    private var expectedText: NSString?
    private var expectedMutationVersion: UInt?
    private var expectedExcludedRanges: [NSRange] = []
    var hasContext: Bool { contextIdentifier != nil }
    private var hiddenText: [HiddenText] = []
    private var isUpdatingLayout = false
    private var isStopping = false
    private var previousLayout: [CGRect] = []

    lazy var coordinator: UIWritingToolsCoordinator = {
        let coordinator = UIWritingToolsCoordinator(delegate: self)
        coordinator.preferredBehavior = .complete
        coordinator.preferredResultOptions = .plainText
        return coordinator
    }()

    private struct HiddenText {
        let animation: UIWritingToolsCoordinator.TextAnimation
        let originalRange: NSRange
        var range: NSRange
    }

    init(textInputView: TextInputView) {
        self.textInputView = textInputView
        super.init()
    }

    func stop() {
        guard !isStopping else {
            return
        }
        isStopping = true
        clearContext()
        if coordinator.state != .inactive { coordinator.stopWritingTools() }
        textInputView?.setWritingToolsActive(false)
        isStopping = false
    }

    func textDidChange(in range: NSRange, replacementText: String, previousText: NSString,
                       previousVersion: UInt, isUndoOrRedo: Bool) {
        guard let identifier = contextIdentifier, let view = textInputView else {
            return
        }
        guard expectedMutationVersion == previousVersion, expectedText == previousText,
              UTF16TextRange.isValid(range, in: previousText) else {
            stop()
            return
        }
        expectedText = view.string.copy() as? NSString
        expectedMutationVersion = view.textMutationVersion
        // Old animation previews must not obscure newly typed characters.
        hiddenText.removeAll()
        updateHiddenText()
        let exclusions = view.writingToolsExcludedRanges()
        let update = WritingToolsExclusions.updateRanges(replacing: range, withLength: (replacementText as NSString).length,
                                                         oldLength: previousText.length,
                                                         oldExcludedRanges: expectedExcludedRanges, newExcludedRanges: exclusions)
        expectedExcludedRanges = exclusions
        let replacement = attributedText(in: view, excluding: exclusions).attributedSubstring(from: update.new)
        coordinator.updateRange(update.old, with: replacement, reason: isUndoOrRedo ? .undoRedo : .typing,
                                forContextWithIdentifier: identifier)
        if contextIdentifier == identifier { layoutDidChange() }
    }

    func layoutDidChange() {
        guard !isUpdatingLayout, let contextIdentifier, let view = textInputView, !view.isApplyingSystemTextReplacement,
              view.textMutationVersion == expectedMutationVersion else {
            return
        }
        isUpdatingLayout = true
        defer { isUpdatingLayout = false }
        let rects = view.writingToolsTextRects(in: NSRange(location: 0, length: view.string.length))
        if rects != previousLayout {
            previousLayout = rects
            coordinator.updateForReflowedTextInContextWithIdentifier(contextIdentifier)
        }
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 requestsContextsFor scope: UIWritingToolsCoordinator.ContextScope,
                                 completion: @escaping ([UIWritingToolsCoordinator.Context]) -> Void) {
        guard let view = textInputView, view.markedTextRange == nil,
              view.isUserInteractionEnabled else {
                  completion([])
                  return
              }
        clearContext()
        let text = view.string
        let wholeDocument = NSRange(location: 0, length: text.length)
        var range = wholeDocument
        if scope == .userSelection, let selection = view.selectedRange, UTF16TextRange.isValid(selection, in: text) {
            range = selection.length > 0 ? selection : text.paragraphRange(for: selection)
        } else if scope == .visibleArea,
                  let start = view.closestPosition(to: view.viewport.origin) as? IndexedPosition,
                  let end = view.closestPosition(to: CGPoint(x: view.viewport.maxX, y: view.viewport.maxY)) as? IndexedPosition {
            let visibleRange = NSRange(location: min(start.index, end.index), length: abs(end.index - start.index))
            if UTF16TextRange.isValid(visibleRange, in: text) { range = text.paragraphRange(for: visibleRange) }
        }
        // A single full-document context keeps subsequent UTF-16 replacements unambiguous,
        // including edits that insert paragraphs before another proofreading suggestion.
        expectedExcludedRanges = view.writingToolsExcludedRanges()
        let context = UIWritingToolsCoordinator.Context(attributedString: attributedText(in: view, excluding: expectedExcludedRanges), range: range)
        contextIdentifier = context.identifier
        expectedText = text.copy() as? NSString
        expectedMutationVersion = view.textMutationVersion
        completion([context])
    }

    // swiftlint:disable:next function_parameter_count
    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 replace range: NSRange,
                                 in context: UIWritingToolsCoordinator.Context,
                                 proposedText replacementText: NSAttributedString,
                                 reason: UIWritingToolsCoordinator.TextReplacementReason,
                                 animationParameters: UIWritingToolsCoordinator.AnimationParameters?,
                                 completion: @escaping (NSAttributedString?) -> Void) {
        guard let view = validView(for: range, in: context), view.isEditableForSystemTextReplacement,
              let insertedText = view.replaceTextForWritingTools(in: range, with: replacementText.string),
              contextIdentifier == context.identifier else {
                  completion(nil)
                  return
              }
        let exclusions = view.writingToolsExcludedRanges()
        let policyUpdate = WritingToolsExclusions.updateRanges(replacing: range, withLength: (insertedText as NSString).length,
                                                               oldLength: expectedText?.length ?? 0,
                                                               oldExcludedRanges: expectedExcludedRanges, newExcludedRanges: exclusions)
        expectedText = view.string.copy() as? NSString
        expectedMutationVersion = view.textMutationVersion
        expectedExcludedRanges = exclusions
        adjustHiddenRanges(replacing: range, withLength: (insertedText as NSString).length)
        view.layoutIfNeeded()
        layoutDidChange()
        let insertedRange = NSRange(location: range.location, length: (insertedText as NSString).length)
        completion(attributedText(in: view, excluding: expectedExcludedRanges).attributedSubstring(from: insertedRange))
        // The replacement reply only updates its own span. A generated syntax change can
        // alter protection elsewhere; retire that context instead of leaving UIKit's policy stale.
        if policyUpdate.old != range, contextIdentifier == context.identifier { stop() }
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 select ranges: [NSValue],
                                 in context: UIWritingToolsCoordinator.Context,
                                 completion: @escaping () -> Void) {
        defer { completion() }
        // Runestone has one contiguous selection. Keep the first system-requested selection.
        guard let range = ranges.first?.rangeValue, let view = validView(for: range, in: context) else {
            return
        }
        view.inputDelegate?.selectionWillChange(view)
        view.selectedRange = range
        view.inputDelegate?.selectionDidChange(view)
        view.delegate?.textInputViewDidChangeSelection(view)
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 requestsBoundingBezierPathsFor range: NSRange,
                                 in context: UIWritingToolsCoordinator.Context,
                                 completion: @escaping ([UIBezierPath]) -> Void) {
        let rects = validView(for: range, in: context)?.writingToolsTextRects(in: range) ?? []
        completion(rects.map { UIBezierPath(rect: $0) })
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 requestsUnderlinePathsFor range: NSRange,
                                 in context: UIWritingToolsCoordinator.Context,
                                 completion: @escaping ([UIBezierPath]) -> Void) {
        guard let view = validView(for: range, in: context) else {
            completion([])
            return
        }
        completion(view.writingToolsTextRects(in: range).map { rect in
            // Supply a filled shape, as in Apple's Writing Tools sample. An open
            // horizontal path has no area for the coordinator to render.
            // UIKit owns the underline's color, animation, and interaction.
            let height = min(CGFloat(2), rect.height)
            return UIBezierPath(rect: CGRect(x: rect.minX, y: rect.maxY - height,
                                             width: rect.width, height: height))
        })
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 prepareFor textAnimation: UIWritingToolsCoordinator.TextAnimation,
                                 for range: NSRange,
                                 in context: UIWritingToolsCoordinator.Context,
                                 completion: @escaping () -> Void) {
        if validView(for: range, in: context) != nil {
            hiddenText.append(HiddenText(animation: textAnimation, originalRange: range, range: range))
            updateHiddenText()
        }
        completion()
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 requestsPreviewFor textAnimation: UIWritingToolsCoordinator.TextAnimation,
                                 of range: NSRange,
                                 in context: UIWritingToolsCoordinator.Context,
                                 completion: @escaping (UITargetedPreview?) -> Void) {
        guard let view = validView(for: range, in: context), view.window != nil else {
            completion(nil)
            return
        }
        let rects = view.writingToolsTextRects(in: range).map { $0.intersection(view.viewport) }.filter { !$0.isEmpty && !$0.isNull }
        guard !rects.isEmpty else {
            completion(nil)
            return
        }
        let frame = rects.reduce(CGRect.null) { $0.union($1) }
        // Draw only the glyphs, with the same Core Text line renderer as the editor.
        // Limit the image to the viewport so large documents cannot allocate huge bitmaps.
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: frame.size, format: format).image { renderer in
            let cg = renderer.cgContext
            cg.translateBy(x: -frame.minX, y: -frame.minY)
            cg.clip(to: rects)
            view.drawWritingToolsText(in: cg)
        }
        let imageView = UIImageView(image: image)
        imageView.frame = frame
        let localRects = rects.map { NSValue(cgRect: $0.offsetBy(dx: -frame.minX, dy: -frame.minY)) }
        let parameters = UIPreviewParameters(textLineRects: localRects)
        parameters.backgroundColor = .clear
        let target = UIPreviewTarget(container: view, center: CGPoint(x: frame.midX, y: frame.midY))
        completion(UITargetedPreview(view: imageView, parameters: parameters, target: target))
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 finish textAnimation: UIWritingToolsCoordinator.TextAnimation,
                                 for range: NSRange,
                                 in context: UIWritingToolsCoordinator.Context,
                                 completion: @escaping () -> Void) {
        if contextIdentifier == context.identifier,
           let index = hiddenText.firstIndex(where: { $0.animation == textAnimation && $0.originalRange == range }) {
            hiddenText.remove(at: index)
            updateHiddenText()
        }
        completion()
    }

    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 willChangeTo newState: UIWritingToolsCoordinator.State,
                                 completion: @escaping () -> Void) {
        if newState == .inactive { clearContext() }
        textInputView?.setWritingToolsActive(newState != .inactive)
        completion()
    }

    #if !os(visionOS)
    // iOS 18.2 and 18.3 ask the delegate to map proofreading taps back into its context.
    func writingToolsCoordinator(_ writingToolsCoordinator: UIWritingToolsCoordinator,
                                 requestsRangeInContextWithIdentifierFor point: CGPoint,
                                 completion: @escaping (NSRange, UUID) -> Void) {
        guard let identifier = contextIdentifier, let view = textInputView,
              let range = view.characterRange(at: point) as? IndexedRange else {
            completion(NSRange(location: NSNotFound, length: 0), contextIdentifier ?? UUID())
            return
        }
        completion(range.range, identifier)
    }
    #endif

}

@available(iOS 18.2, visionOS 2.4, *)
private extension WritingToolsInteraction {
    func attributedText(in view: TextInputView, excluding ranges: [NSRange]) -> NSAttributedString {
        let text = NSMutableAttributedString(string: view.string as String, attributes: [.font: view.theme.font])
        for range in ranges {
            text.addAttribute(.writingToolsExclusionAttributeName, value: true, range: range)
        }
        return text
    }

    func validView(for range: NSRange, in context: UIWritingToolsCoordinator.Context) -> TextInputView? {
        guard contextIdentifier == context.identifier, let view = textInputView,
              view.textMutationVersion == expectedMutationVersion, view.string == expectedText,
              UTF16TextRange.isValid(range, in: view.string) else {
                  return nil
              }
        return view
    }

    func clearContext() {
        textInputView?.invalidateWritingToolsContext()
        contextIdentifier = nil
        expectedText = nil
        expectedMutationVersion = nil
        expectedExcludedRanges.removeAll()
        hiddenText.removeAll()
        previousLayout.removeAll()
        textInputView?.setWritingToolsHiddenRanges([])
    }

    func adjustHiddenRanges(replacing range: NSRange, withLength length: Int) {
        let delta = length - range.length
        for index in hiddenText.indices {
            let hidden = hiddenText[index].range
            if hidden.location >= NSMaxRange(range) {
                hiddenText[index].range.location += delta
            } else if NSMaxRange(hidden) > range.location {
                let start = min(hidden.location, range.location)
                let end = max(range.location + length, NSMaxRange(hidden) + delta)
                hiddenText[index].range = NSRange(location: start, length: end - start)
            }
        }
        updateHiddenText()
    }

    func updateHiddenText() {
        var merged: [NSRange] = []
        for range in hiddenText.map(\.range).filter({ $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
            if let previous = merged.last, NSMaxRange(previous) >= range.location {
                merged[merged.count - 1] = NSUnionRange(previous, range)
            } else {
                merged.append(range)
            }
        }
        textInputView?.setWritingToolsHiddenRanges(merged)
    }
}
#endif
