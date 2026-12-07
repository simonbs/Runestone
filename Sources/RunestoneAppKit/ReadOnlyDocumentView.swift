#if canImport(AppKit)
import AppKit
import CoreText
import RunestoneEngine
import RunestoneSyntax

/// A read-only, wrapping Core Text view of an attributed document snapshot.
///
/// Install this view as an `NSScrollView`'s document view. Supply text with
/// appropriate AppKit font and foreground color attributes. Input, selection,
/// interactive editing are not provided by this view. Accessibility exposes
/// read-only text and geometry when a current layout is available.
public class ReadOnlyDocumentView: NSView, NSViewContentSelectionInfo {
    final class InputMutationPermit {
        fileprivate var hasSession = false
        fileprivate init() {}
    }

    final class InputMutationAuthority {
        fileprivate init() {}
    }
    final class InputMutationTransaction {
        fileprivate init() {}
    }

    private let retirementLock = NSLock()
    private var retired = false
    private var retirementFinished = false
    private var accessibilityValueNotificationPending = false
    private var accessibilitySelectionNotificationPending = false
    private var accessibilityValueDirty = false
    private var accessibilitySelectionDirty = false
    var accessibilityNotificationPoster: (ReadOnlyDocumentView, NSAccessibility.Notification) -> Void = {
        NSAccessibility.post(element: $0, notification: $1)
    }
    var isRetired: Bool {
        retirementLock.lock()
        defer { retirementLock.unlock() }
        return retired
    }
    private var inputMutationPermit: InputMutationPermit?
    private var inputMutationAuthority: InputMutationAuthority?
    private var activeInputTransaction: InputMutationTransaction?
    private var inputMutationDepth = 0
    private var pendingInputPermitRelease: InputMutationPermit?
    var inputMutationInFlight: Bool { inputMutationDepth != 0 }
    private var snapshot: NSMutableAttributedString
    private var syntaxConfiguration: RunestoneAppKitSyntaxConfiguration?
    private var initialSyntaxPaintToken: UUID?
    var isWaitingForInitialSyntaxPaint: Bool { initialSyntaxPaintToken != nil }

    private func finishInitialSyntaxPaint() {
        guard initialSyntaxPaintToken != nil else { return }
        initialSyntaxPaintToken = nil
        gutterView?.needsDisplay = true
        needsDisplay = true
    }

    private var syntaxCaptures: [RunestoneSyntaxCapture] = []
    private var syntaxParsedRevision: UUID?
    private var syntaxCaptureRevision: UUID?
    private var syntaxCaptureRange: NSRange?
    private var pendingSyntaxCaptureRange: NSRange?
    private var syntaxRequestToken = UUID()
    private var syntaxFoldRequestToken = UUID()
    private var availableSyntaxFolds: [Int: ClosedRange<Int>] = [:]
    private var collapsedSyntaxFoldHeaders: Set<Int> = []
    private(set) var foldingTransition: SyntaxFoldingTransitionView?
    private var foldingMinimumFrameHeight: CGFloat?

    func cancelFoldingAnimation() {
        foldingTransition?.cancel()
        foldingTransition = nil
        foldingMinimumFrameHeight = nil
        needsLayout = true
    }
    private(set) var contentRevision = UUID()
    /// Identity of the installed text snapshot, including reconstruction.
    public var writingToolsContentRevision: UUID { contentRevision }
    /// Coalesced, asynchronous notification after content or viewport changes.
    /// Called outside input reservations so a host can safely query its attachment.
    public var writingToolsPresentationDidChange: (() -> Void)?
    private var writingToolsNotificationPending = false
    public internal(set) var writingToolsHiddenRanges: [NSRange] = []
    public internal(set) var writingToolsDimmedRanges: [NSRange] = []
    var writingToolsEditProtection = WritingToolsEditProtection()
    public var writingToolsProtectedRangeProvider: (() -> NSRange?)? {
        didSet { resetWritingToolsEditProtection() }
    }
    public var isWritingToolsActive = false {
        didSet {
            guard oldValue != isWritingToolsActive else { return }
            resetWritingToolsEditProtection()
            (self as? PreparedInputResponderView)?.writingToolsActivityDidChange()
            needsDisplay = true
        }
    }
    var writingToolsReflowAnimation: RunestoneWritingToolsReflowAnimation?
    var writingToolsReflowHiddenRange: NSRange?
    var writingToolsTemporaryPresentation: WritingToolsTemporaryPresentation?
    /// The host supplies grammar results and presentation through Writing Tools.
    /// Native spelling, corrections, and predictions retain their own roles.
    public var usesWritingToolsGrammarChecking = false {
        didSet {
            guard oldValue != usesWritingToolsGrammarChecking else { return }
            (self as? PreparedInputResponderView)?.writingToolsGrammarPolicyDidChange()
        }
    }
    public var writingToolsGrammarCheckingDidChange: ((Bool) -> Void)?
    public var isGrammarCheckingEnabled = true {
        didSet {
            guard oldValue != isGrammarCheckingEnabled else { return }
            (self as? PreparedInputResponderView)?.writingToolsGrammarPolicyDidChange()
            writingToolsGrammarCheckingDidChange?(isGrammarCheckingEnabled)
        }
    }
    public var writingToolsGrammarRanges: [NSRange] = [] {
        didSet { needsDisplay = true }
    }
    public var writingToolsGrammarClick: ((NSRange) -> Bool)?

    private func scheduleWritingToolsNotification() {
        guard !writingToolsNotificationPending else { return }
        writingToolsNotificationPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.writingToolsNotificationPending = false
            self.writingToolsPresentationDidChange?()
        }
    }
    private let fallbackHeight: CGFloat
    private var emptyLineFontMetrics: (height: CGFloat, descent: CGFloat)?
    private let cacheLimit = 128
    private(set) var manager: LineManager
    private var controllers: [DocumentLineNodeID: LogicalLineLayoutController] = [:]
    private var controllerOrder: [DocumentLineNodeID] = []
    private var rangeRevealGeneration = UUID()
    private var coordinator: ViewportLayoutCoordinator!
    private var layoutWidth: CGFloat = 0
    private var measuredUnwrappedContentWidth: CGFloat = 0
    private var unwrappedWidthMeasurementGeneration = UUID()
    private var pendingReflowAnchor: (location: Int, screenY: CGFloat)?
    private var viewportObservers: [NSObjectProtocol] = []
    private var isLiveScrolling = false
    private var isRubberBanding = false
    private var windowObservers: [NSObjectProtocol] = []
    let inputInvalidation: InputInvalidationDelivery
    private(set) var inputGeometryRevision = UUID()
    /// Changes only when content or layout can change visual caret identity.
    /// Window movement and scrolling deliberately leave this revision intact.
    private(set) var inputLayoutRevision = UUID()
    /// Tracks selection/composition changes independently of viewport layout.
    private(set) var inputSelectionRevision = UUID()
    private(set) var updatingViewport = false
    private var pendingViewportUpdate = false
    private var boundedViewportBudget: PreparedInputViewportWorkBudget?
    private weak var boundedAbortClip: NSClipView?
    private var boundedAbortBounds: CGRect?
    private var boundedAbortContentRevision: UUID?
    private var boundedAbortGeneration = UUID()
    private var viewportUpdateScheduled = false
    private var viewportRetryCount = 0
    private var viewportRetryExhausted = false
    private var viewportRecoveryScheduled = false
    private var viewportRecoveryToken = UUID()
    private var viewportRecoveryDelay: TimeInterval = 0.05
    private let viewportRecoveryScheduler: (TimeInterval, @escaping () -> Void) -> Void
    private let viewportRecoveryClock: () -> TimeInterval
    private weak var exhaustedClip: NSClipView?
    private var exhaustedBounds: CGRect?
    private var exhaustedContentRevision: UUID?
    private var updatingContentRevision: UUID?
    private weak var updatingClip: NSClipView?
    private var updatingBounds: CGRect?
    private(set) var visibleLayout: ViewportLayoutCoordinator.Result?
    private var displaySelection = InputSelectionState.rangeOnly(NSRange(location: NSNotFound, length: 0))
    public var displayConfiguration = RunestoneEditorDisplayConfiguration() {
        didSet {
            guard !isRetired else { return }
            if oldValue.textFont != displayConfiguration.textFont {
                emptyLineFontMetrics = displayConfiguration.textFont.map { font in
                    let sample = CTLineCreateWithAttributedString(NSAttributedString(string: "M", attributes: [.font: font]))
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    CTLineGetTypographicBounds(sample, &ascent, &descent, &leading)
                    return (ascent + descent + leading, descent)
                }
            }
            if oldValue.isLineWrappingEnabled != displayConfiguration.isLineWrappingEnabled ||
                oldValue.horizontalTextPadding != displayConfiguration.horizontalTextPadding ||
                oldValue.showsLineNumbers != displayConfiguration.showsLineNumbers ||
                oldValue.minimumGutterCharacterCount != displayConfiguration.minimumGutterCharacterCount ||
                oldValue.lineNumberFont != displayConfiguration.lineNumberFont ||
                oldValue.isCodeFoldingEnabled != displayConfiguration.isCodeFoldingEnabled ||
                oldValue.maximumContentWidthColumn != displayConfiguration.maximumContentWidthColumn ||
                oldValue.characterWidth != displayConfiguration.characterWidth ||
                oldValue.textFont != displayConfiguration.textFont ||
                oldValue.lineHeightMultiplier != displayConfiguration.lineHeightMultiplier ||
                oldValue.kern != displayConfiguration.kern {
                invalidateLayoutForReflow(preserving: pendingReflowAnchor ?? resizeAnchor())
            }
            if !displayConfiguration.isCodeFoldingEnabled {
                availableSyntaxFolds.removeAll()
                collapsedSyntaxFoldHeaders.removeAll()
            } else if oldValue.isCodeFoldingEnabled != displayConfiguration.isCodeFoldingEnabled {
                applyCollapsedSyntaxFolds()
                requestSyntaxFoldsIfNeeded()
            }
            scheduleUnwrappedWidthMeasurementIfNeeded()
            noteInputCoordinatesChanged()
            needsDisplay = true
            updateViewport()
        }
    }

    public override var isFlipped: Bool { true }

    public override var isHidden: Bool {
        get { isRetired || super.isHidden }
        set { super.isHidden = isRetired || newValue }
    }

    struct AccessibilityTextState {
        let text: String
        let selection: NSRange?
        let revision: UUID
    }

    /// Owned input views must provide their own revision-checked snapshot.
    func accessibilityTextState() -> AccessibilityTextState? {
        guard !isRetired, inputMutationPermit == nil else { return nil }
        let revision = contentRevision
        let text = snapshot.string
        guard !isRetired, inputMutationPermit == nil, contentRevision == revision else { return nil }
        return AccessibilityTextState(text: text, selection: nil, revision: revision)
    }

    public override func isAccessibilityElement() -> Bool {
        !isRetired && !isHiddenOrHasHiddenAncestor && accessibilityTextState() != nil
    }

    public override func accessibilityChildren() -> [Any]? {
        isRetired ? [] : super.accessibilityChildren()
    }

    public override func accessibilityRole() -> NSAccessibility.Role? {
        isRetired ? nil : .staticText
    }

    public override func accessibilityValue() -> Any? {
        accessibilityTextState()?.text
    }

    public override func accessibilityNumberOfCharacters() -> Int {
        accessibilityTextState().map { ($0.text as NSString).length } ?? 0
    }

    public override func accessibilitySelectedTextRange() -> NSRange {
        accessibilityTextState()?.selection ?? NSRange(location: NSNotFound, length: 0)
    }

    public override func accessibilitySelectedText() -> String? {
        guard let state = accessibilityTextState(), let range = state.selection,
              validAccessibilityRange(range, in: state.text as NSString) else { return nil }
        return (state.text as NSString).substring(with: range)
    }

    public override func accessibilityString(for range: NSRange) -> String? {
        guard let state = accessibilityTextState(), validAccessibilityRange(range, in: state.text as NSString) else { return nil }
        return (state.text as NSString).substring(with: range)
    }

    public override func accessibilityRange(for index: Int) -> NSRange {
        let unavailable = NSRange(location: NSNotFound, length: 0)
        guard let state = accessibilityTextState() else { return unavailable }
        let text = state.text as NSString
        guard index >= 0, index < text.length else { return unavailable }
        return text.rangeOfComposedCharacterSequence(at: index)
    }

    public override func accessibilityLine(for index: Int) -> Int {
        guard let state = accessibilityTextState(), index >= 0, index <= (state.text as NSString).length,
              contentRevision == state.revision, let line = manager.line(containingCharacterAt: index),
              !isRetired, contentRevision == state.revision else { return NSNotFound }
        return line.index
    }

    public override func accessibilityRange(forLine line: Int) -> NSRange {
        let unavailable = NSRange(location: NSNotFound, length: 0)
        guard let state = accessibilityTextState(), line >= 0, line < manager.lineCount,
              contentRevision == state.revision else { return unavailable }
        let node = manager.line(atRow: line)
        guard !isRetired, contentRevision == state.revision else { return unavailable }
        return NSRange(location: node.location, length: node.data.totalLength)
    }

    public override func accessibilityVisibleCharacterRange() -> NSRange {
        let unavailable = NSRange(location: NSNotFound, length: 0)
        guard let state = accessibilityTextState(), let range = AccessibilityTextGeometry.visibleRange(in: self),
              !isRetired, contentRevision == state.revision,
              accessibilityTextState()?.revision == state.revision else { return unavailable }
        return range
    }

    public override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let state = accessibilityTextState(), validAccessibilityRange(range, in: state.text as NSString),
              let frame = AccessibilityTextGeometry.frame(for: range, in: self),
              !isRetired, contentRevision == state.revision,
              accessibilityTextState()?.revision == state.revision else { return .zero }
        return frame
    }

    public override func accessibilityRange(for point: NSPoint) -> NSRange {
        let unavailable = NSRange(location: NSNotFound, length: 0)
        guard let state = accessibilityTextState(), let range = AccessibilityTextGeometry.range(at: point, in: self),
              !isRetired, contentRevision == state.revision,
              accessibilityTextState()?.revision == state.revision else { return unavailable }
        return range
    }

    public override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == NSSelectorFromString("setAccessibilityValue:") ||
            selector == NSSelectorFromString("setAccessibilitySelectedTextRange:") ||
            selector == NSSelectorFromString("setAccessibilitySelectedText:") ||
            selector == NSSelectorFromString("setAccessibilitySelectedTextRanges:") { return false }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    func scrollTextFinderRangeToVisible(_ range: NSRange) {
        precondition(Thread.isMainThread)
        let text = manager.stringView.string
        guard !isRetired else { return }
        guard range.location >= 0, range.length >= 0,
              range.location <= text.length, range.length <= text.length - range.location,
              let clip = enclosingScrollView?.contentView else { return }
        let location = min(range.location, max(0, text.length - 1))
        let line = manager.visibleLine(containingCharacterAt: location) ?? manager.lastVisibleLine
        let generation = UUID()
        rangeRevealGeneration = generation
        guard location >= line.location, location <= line.location + line.data.length,
              let controller = controller(for: line) else {
            scrollRangeRevealFrameToVisible(CGRect(x: 0, y: line.yPosition, width: clip.bounds.width,
                                                  height: line.data.lineHeight), clip: clip)
            return
        }
        continueRangeReveal(location: location, line: line, controller: controller, clip: clip,
                            revealWindow: window, contentRevision: contentRevision,
                            layoutWidth: layoutWidth, generation: generation)
    }

    /// Distant locations in one wrapped logical line are prepared over bounded
    /// run-loop turns. This is host navigation work, not input movement: it may
    /// typeset offscreen layout, but never invents or publishes geometry before
    /// the authoritative target fragment becomes visible.
    private func continueRangeReveal(location: Int, line: DocumentLineNode,
                                     controller: LogicalLineLayoutController, clip: NSClipView,
                                     revealWindow: NSWindow?,
                                     contentRevision: UUID, layoutWidth: CGFloat, generation: UUID) {
        guard !isRetired, rangeRevealGeneration == generation, self.contentRevision == contentRevision,
              self.layoutWidth == layoutWidth, enclosingScrollView?.contentView === clip,
              window === revealWindow, manager.line(atRow: line.index) === line,
              controllers[line.id] === controller else { return }
        switch controller.prepareTargetPlacement(at: location, maximumNewFragmentCount: 64,
                                                 horizontalInset: horizontalTextInset) {
        case .found(let placement):
            let size = documentFrameSize(for: clip)
            if frame.size != size { setFrameSize(size) }
            guard rangeRevealGeneration == generation, self.contentRevision == contentRevision,
                  self.layoutWidth == layoutWidth, enclosingScrollView?.contentView === clip,
                  window === revealWindow, manager.line(atRow: line.index) === line,
                  controllers[line.id] === controller else { return }
            scrollRangeRevealFrameToVisible(placement.frame, clip: clip)
            // Measuring rows in the destination viewport can move the target
            // after the initial reveal, including completely outside the new
            // viewport. Rebase the prepared fragment on its current indexed
            // line position rather than requiring it to remain visible.
            for _ in 0..<2 {
                guard !isRetired, rangeRevealGeneration == generation, self.contentRevision == contentRevision,
                      self.layoutWidth == layoutWidth, enclosingScrollView?.contentView === clip,
                      controllers[line.id] === controller,
                      case .found(let current) = controller.prepareTargetPlacement(
                          at: location, maximumNewFragmentCount: 64, horizontalInset: horizontalTextInset) else { return }
                let visible = unobscuredContentViewport(clip.bounds)
                guard current.frame.height <= visible.height,
                      current.frame.minY < visible.minY || current.frame.maxY > visible.maxY else { return }
                let previous = clip.bounds
                scrollRangeRevealFrameToVisible(current.frame, clip: clip)
                if clip.bounds == previous {
                    return
                }
            }
        case .pending:
            break
        case .unavailable:
            return
        }
        let size = documentFrameSize(for: clip)
        if frame.size != size { setFrameSize(size) }
        let expectedBounds = clip.bounds
        DispatchQueue.main.async { [weak self, weak clip] in
            guard let self, let clip, clip.bounds == expectedBounds else {
                return
            }
            self.continueRangeReveal(location: location, line: line, controller: controller, clip: clip,
                                     revealWindow: revealWindow, contentRevision: contentRevision,
                                     layoutWidth: layoutWidth, generation: generation)
        }
    }

    private func scrollRangeRevealFrameToVisible(_ frame: CGRect, clip: NSClipView) {
        guard frame.minY.isFinite, frame.maxY.isFinite else { return }
        var proposed = clip.bounds
        let visible = unobscuredContentViewport(proposed)
        if frame.minY < visible.minY { proposed.origin.y += frame.minY - visible.minY }
        else if frame.maxY > visible.maxY { proposed.origin.y += frame.maxY - visible.maxY }
        let constrained = clip.constrainBoundsRect(proposed)
        if constrained.origin != clip.bounds.origin {
            clip.scroll(to: constrained.origin)
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        updateViewport()
    }

    func blockCaretGeometry(at location: Int, bar: NSRect) -> (NSRect, LogicalLineLayoutController.Placement?) {
        let text = manager.stringView.string
        var rect = bar
        rect.size.width = max(1, displayConfiguration.characterWidth)
        guard location < text.length else { return (rect, nil) }
        let range = text.rangeOfComposedCharacterSequence(at: location)
        let character = text.substring(with: range)
        guard character.rangeOfCharacter(from: .newlines) == nil else { return (rect, nil) }
        guard let line = manager.line(containingCharacterAt: location),
              let layout = visibleLayout?.lines.first(where: { $0.line === line }),
              let placement = layout.placements.first(where: {
                  NSLocationInRange(location, $0.documentRange) &&
                      bar.midY >= $0.frame.minY && bar.midY < $0.frame.maxY
              }) else { return (rect, nil) }
        if let next = InputCaretGeometry.rect(for: placement, lineStart: line.location,
                                             documentOffset: range.upperBound, caretWidth: bar.width),
           abs(next.minX - bar.minX) > 0.5 {
            rect.size.width = abs(next.minX - bar.minX)
            rect.origin.x = min(next.minX, bar.minX)
        }
        return (rect, placement)
    }

    func offscreenMovementLine(for target: InputCaretTarget) -> DocumentLineNode? {
        guard !isRetired, !updatingViewport, window != nil,
              let clip = enclosingScrollView?.contentView, let layout = visibleLayout,
              layout.isComplete, layout.viewport == clip.bounds, PreparedInputViewportStep.validViewport(clip.bounds),
              target.affinity.map({ $0.layoutRevision == inputLayoutRevision }) ?? true,
              movementCaretRect(for: target) == nil,
              let line = manager.line(containingCharacterAt: target.location), !manager.isLineHidden(line.index),
              line.data.totalLength <= PreparedInputViewportWorkBudget.maximumLineUnits ||
                horizontallyClippedMovementRect(for: target, viewport: clip.bounds) != nil else { return nil }
        return line
    }

    /// Prepare only the source line and the destination viewport under the
    /// same input budget. The caller may recompute its command once after this
    /// returns current, visible geometry.
    func revealOffscreenMovementCaret(_ target: InputCaretTarget, clock: @escaping () -> TimeInterval,
                                      revealFullCaret: Bool = false, verticalReference: NSRect? = nil,
                                      isCurrent: () -> Bool) -> PreparedInputViewportStep.Outcome? {
        guard let scroll = enclosingScrollView, let window,
              let budget = PreparedInputViewportWorkBudget(clock: clock, timeLimit: 0.016) else { return nil }
        let clip = scroll.contentView
        let initial = clip.bounds
        let horizontalRect = horizontallyClippedMovementRect(for: target, viewport: initial,
                                                              revealFullCaret: revealFullCaret)
        let verticalReveal = verticalMovementReveal(for: target, from: verticalReference ?? initial)
        let verticalRect = verticalReveal?.rect
        let knownRect = horizontalRect ?? verticalRect
        guard let line = knownRect == nil ? offscreenMovementLine(for: target)
                  : manager.line(containingCharacterAt: target.location) else { return nil }
        let geometry = inputGeometryRevision
        let layoutRevision = inputLayoutRevision

        func current() -> Bool {
            isCurrent() && !isRetired && self.window === window && enclosingScrollView === scroll &&
                scroll.contentView === clip && scroll.documentView === self && clip.bounds.size == initial.size &&
                inputLayoutRevision == layoutRevision
        }

        let result = withBoundedViewportWork(budget) { () -> PreparedInputViewportStep.Outcome in
            guard current(), clip.bounds == initial, inputGeometryRevision == geometry,
                  knownRect != nil || budget.consume(line) else { return .refusedBeforeScroll }
            let previousHeight = line.data.lineHeight
            let rect = knownRect ?? prepareMovementCaretRect(target, line: line)
            // A newly measured line above the viewport can invalidate its row
            // positions even if the caret cannot be reached within this budget.
            defer {
                if line.data.lineHeight != previousHeight, clip.bounds == initial {
                    visibleLayout = nil
                }
            }
            guard let rect, knownRect != nil || !rect.intersects(initial), budget.check(), current(), clip.bounds == initial
            else { return .refusedBeforeScroll }

            let size = documentFrameSize(for: clip)
            if frame.size != size { setFrameSize(size) }
            guard current(), clip.bounds == initial, budget.check() else { return .unavailable }
            var proposed = initial
            if horizontalRect != nil {
                let leftEdge = initial.minX + horizontalTextInset
                proposed.origin.x = rect.minX < leftEdge ? floor(rect.minX - horizontalTextInset)
                    : ceil(rect.maxX - initial.width + horizontalTextPadding)
            } else if knownRect == nil && (rect.minX < initial.minX || rect.maxX > initial.maxX) {
                proposed.origin.x = rect.midX - initial.width / 2
            }
            if let verticalReveal {
                proposed.origin.y = verticalReveal.origin
            } else if rect.minY < initial.minY || rect.maxY > initial.maxY {
                proposed.origin.y = rect.midY - initial.height / 2
            }
            let constrained = clip.constrainBoundsRect(proposed)
            guard current(), clip.bounds == initial, constrained.size == initial.size,
                  PreparedInputViewportStep.validViewport(constrained), constrained.intersects(rect),
                  constrained.origin != initial.origin, budget.check() else { return .unavailable }

            rangeRevealGeneration = UUID()
            clip.scroll(to: constrained.origin)
            guard current(), budget.check() else { return .unavailable }
            scroll.reflectScrolledClipView(clip)
            guard current(), budget.check() else { return .unavailable }
            if visibleLayout?.viewport != clip.bounds || visibleLayout?.isComplete != true { updateViewport() }
            guard current(), budget.check(), movementCaretRect(for: target) != nil else { return .unavailable }
            return .progressed
        }
        if result == .progressed, current(), movementCaretRect(for: target) != nil { return .progressed }
        if clip.bounds != initial || inputGeometryRevision != geometry { return .viewportChanged }
        return result == .unavailable ? .unavailable : .refusedBeforeScroll
    }

    func horizontallyClippedMovementRect(for target: InputCaretTarget, viewport: NSRect,
                                         revealFullCaret: Bool = false) -> NSRect? {
        guard !displayConfiguration.isLineWrappingEnabled, !isRetired, !updatingViewport,
              let layout = visibleLayout, layout.isComplete, layout.viewport == viewport,
              let bar = InputCaretAffinityGeometry.documentRect(for: target, in: self),
              bar.minY < viewport.maxY, bar.maxY > viewport.minY else { return nil }
        if revealFullCaret {
            let rect = displayConfiguration.usesBlockCaret ? blockCaretGeometry(at: target.location, bar: bar).0 : bar
            return rect.minX < viewport.minX + horizontalTextInset || rect.maxX > viewport.maxX - horizontalTextPadding ? rect : nil
        }
        return bar.maxX <= viewport.minX || bar.minX >= viewport.maxX ? bar : nil
    }

    func verticalMovementReveal(for target: InputCaretTarget, from reference: NSRect) -> (rect: NSRect, origin: CGFloat)? {
        guard !isRetired, !updatingViewport, let viewport = enclosingScrollView?.contentView.bounds,
              visibleLayout?.isComplete == true, visibleLayout?.viewport == viewport,
              let rect = InputCaretAffinityGeometry.documentRect(for: target, in: self),
              rect.height <= viewport.height else { return nil }
        let visibleReference = unobscuredContentViewport(reference)
        let origin: CGFloat
        if rect.minY < visibleReference.minY {
            origin = reference.minY + rect.minY - visibleReference.minY
        } else if rect.maxY > visibleReference.maxY {
            origin = reference.minY + rect.maxY - visibleReference.maxY
        } else {
            return nil
        }
        return abs(origin - viewport.minY) > 0.01 ? (rect, origin) : nil
    }

    private func movementCaretRect(for target: InputCaretTarget) -> NSRect? {
        target.affinity == nil ? InputScreenCaretGeometry.rect(at: target.location, in: self)
                               : InputScreenCaretGeometry.rect(for: target, in: self)
    }

    private func prepareMovementCaretRect(_ target: InputCaretTarget, line: DocumentLineNode) -> NSRect? {
        if line.data.length == 0 {
            guard target.affinity == nil else { return nil }
            return emptyLineCaretRect(y: line.yPosition, rowHeight: line.data.lineHeight, width: 1)
        }
        guard let controller = controller(for: line) else { return nil }
        let lookup = target.affinity?.wrapSide == .upstream ? target.location - 1 : target.location
        guard case .found(let placement) = controller.prepareTargetPlacement(
            at: lookup, maximumNewFragmentCount: 64, horizontalInset: horizontalTextInset
        ) else { return nil }
        let side = InputCaretAffinityGeometry.wrapSide(at: target.location - line.location,
                                                       range: placement.fragment.range, lineLength: line.data.length)
        guard target.affinity == nil || target.affinity?.wrapSide == side else { return nil }
        return InputCaretAffinityGeometry.documentRect(for: target, placement: placement, lineStart: line.location)
    }

    func scheduleAccessibilityValueChanged() {
        guard !isRetired else { return }
        accessibilityValueDirty = true
        flushAccessibilityNotificationsIfNeeded()
    }

    func invalidateInputSelectionTracking() {
        guard !isRetired else { return }
        inputSelectionRevision = UUID()
    }

    func scheduleAccessibilitySelectionChanged() {
        guard !isRetired else { return }
        invalidateInputSelectionTracking()
        accessibilitySelectionDirty = true
        flushAccessibilityNotificationsIfNeeded()
    }

    func updateDisplaySelection(_ range: NSRange) { updateDisplaySelection(.rangeOnly(range)) }

    func updateDisplaySelection(_ selection: InputSelectionState) {
        guard !isRetired, displaySelection != selection else { return }
        displaySelection = selection
        searchOccurrencePresentationView?.needsDisplay = true
        gutterView?.needsDisplay = true
        needsDisplay = true
    }

    var presentedSelectionRange: NSRange? {
        guard displaySelection.range.location != NSNotFound else { return nil }
        return displaySelection.range
    }

    var presentedSelectionState: InputSelectionState? {
        displaySelection.range.location == NSNotFound ? nil : displaySelection
    }

    /// AppKit's view-local anchor for Writing Tools panels and keyboard context
    /// menus. This is presentation geometry, so it remains available while a
    /// system panel owns focus; retained input-method clients remain gated.
    public var selectionAnchorRect: NSRect {
        guard !isRetired, !isHiddenOrHasHiddenAncestor, window?.isVisible == true,
              let selection = presentedSelectionState,
              let geometry = InputSelectionGeometry.geometry(selection: selection, marked: nil, in: self) else { return .null }
        let viewport = unobscuredContentViewport(visibleRect).intersection(bounds)
        let rects = geometry.caretRect.map { [$0] } ?? geometry.selectionRects
        return rects.reduce(CGRect.null) { result, rect in
            let clipped = rect.intersection(viewport)
            return clipped.isNull || clipped.isEmpty ? result : result.union(clipped)
        }
    }

    /// Selects and reveals one validated canonical UTF-16 range without
    /// requiring an active input context. Hosts use this for navigation that
    /// must remain available while the editor is read-only.
    @discardableResult
    func selectAndRevealDocumentRange(_ range: NSRange) -> Bool {
        precondition(Thread.isMainThread)
        let length = manager.stringView.string.length
        guard !isRetired, range.location >= 0, range.length >= 0,
              range.location <= length, range.length <= length - range.location else { return false }
        updateDisplaySelection(range)
        scheduleAccessibilitySelectionChanged()
        scrollTextFinderRangeToVisible(range)
        return true
    }

    /// A suppressed input context keeps its dirty flags until it is active
    /// again; a queued turn alone does not imply that accessibility can read it.
    func flushAccessibilityNotificationsIfNeeded() {
        guard !isRetired else { return }
        if accessibilityValueDirty && !accessibilityValueNotificationPending {
            accessibilityValueNotificationPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let available = self.accessibilityTextState() != nil && !self.isRetired
                self.accessibilityValueNotificationPending = false
                guard self.accessibilityValueDirty, available else { return }
                self.accessibilityValueDirty = false
                self.accessibilityNotificationPoster(self, .valueChanged)
            }
        }
        if accessibilitySelectionDirty && !accessibilitySelectionNotificationPending {
            accessibilitySelectionNotificationPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let available = self.accessibilityTextState()?.selection != nil && !self.isRetired
                self.accessibilitySelectionNotificationPending = false
                guard self.accessibilitySelectionDirty, available else { return }
                self.accessibilitySelectionDirty = false
                self.accessibilityNotificationPoster(self, .selectedTextChanged)
            }
        }
    }

    private func validAccessibilityRange(_ range: NSRange, in text: NSString) -> Bool {
        range.location >= 0 && range.length >= 0 && range.location <= text.length &&
            range.length <= text.length - range.location &&
            isScalarBoundary(range.location, in: text) && isScalarBoundary(range.location + range.length, in: text)
    }

    public override var acceptsFirstResponder: Bool {
        !isRetired && super.acceptsFirstResponder
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        isRetired ? nil : super.hitTest(point)
    }

    /// Permanently quarantines a view whose input owner was unexpectedly lost.
    /// The no-callout flag can be set on any thread; AppKit cleanup runs on main.
    func retireInputView() {
        guard markInputViewRetired() else { return }
        if Thread.isMainThread { finishRetirement() }
        else { DispatchQueue.main.async { [self] in finishRetirement() } }
    }

    /// Immediately prevents access without AppKit callouts, including on main.
    /// Keep the view alive until its deferred main-thread cleanup has completed.
    func quarantineInputViewWithoutCallouts() {
        guard markInputViewRetired() else { return }
        DispatchQueue.main.async { [self] in finishRetirement() }
    }

    private func markInputViewRetired() -> Bool {
        retirementLock.lock()
        defer { retirementLock.unlock() }
        guard !retired else { return false }
        retired = true
        return true
    }

    private func finishRetirement() {
        cancelFoldingAnimation()
        guard !retirementFinished else { return }
        retirementFinished = true
        writingToolsPresentationDidChange = nil
        writingToolsProtectedRangeProvider = nil
        cancelWritingToolsReflowAnimation()
        writingToolsGrammarClick = nil
        writingToolsGrammarCheckingDidChange = nil
        writingToolsGrammarRanges = []
        setWritingToolsPresentation(hiddenRanges: [], dimmedRanges: [])
        showWritingToolsTemporaryText(nil)
        syntaxConfiguration?.highlighter.cancel()
        syntaxConfiguration = nil
        syntaxCaptures.removeAll()
        availableSyntaxFolds.removeAll()
        collapsedSyntaxFoldHeaders.removeAll()
        visibleLayout = nil
        pendingViewportUpdate = false
        viewportRecoveryToken = UUID()
        inputInvalidation.detach()
        removeViewportObservers()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        super.isHidden = true
        if let window = window, let responder = window.firstResponder as? NSView,
           responder === self || responder.isDescendant(of: self) {
            _ = window.makeFirstResponder(nil)
        }
        removeFromSuperview()
    }

    /// Creates a view containing a copy of the supplied attributed string.
    /// Attribute values are not deep-copied and should be treated as immutable.
    public convenience init(content: NSAttributedString) {
        self.init(snapshot: content, fallbackHeight: 16)
    }

    /// The closest insertion position for a mouse point in this view's
    /// coordinates, matching NSTextView's insertion-query convention. Unlike
    /// NSTextInputClient.characterIndex(for:), this also resolves blank space.
    /// Returns NSNotFound when current viewport geometry is unavailable.
    public func characterIndexForInsertion(at point: NSPoint) -> Int {
        guard !isRetired, let window else { return NSNotFound }
        let screen = window.convertPoint(toScreen: convert(point, to: nil))
        return InputScreenRangeGeometry.caretTargetForPointer(for: screen, in: self)?.location ?? NSNotFound
    }

    /// A copy of the current document snapshot, or an empty snapshot after this
    /// view has been permanently retired by an internal input owner.
    public var content: NSAttributedString {
        guard !isRetired else { return NSAttributedString(string: "") }
        return NSAttributedString(attributedString: snapshot)
    }

    /// Installs or removes presentation-only syntax highlighting.
    ///
    /// The configuration's highlighter is owned exclusively by this view while
    /// installed. Parsing is incremental across edits, stale work is cancelled,
    /// and semantic queries are limited to currently visible logical lines.
    /// Canonical attributes, selection, input, and undo state are unchanged.
    public func applySyntaxConfiguration(_ configuration: RunestoneAppKitSyntaxConfiguration?,
                                         prefersStyledFirstPaint: Bool = false) {
        precondition(Thread.isMainThread)
        guard !isRetired else { return }
        cancelFoldingAnimation()
        syntaxConfiguration?.highlighter.cancel()
        syntaxConfiguration = configuration
        clearSyntaxPresentation()
        availableSyntaxFolds.removeAll()
        collapsedSyntaxFoldHeaders.removeAll()
        invalidatePresentationControllers()
        // Give a small document a short chance to render with its final
        // typography. Parsing stays asynchronous and larger files paint immediately.
        if prefersStyledFirstPaint, configuration != nil, (1...131_072).contains(snapshot.length) {
            let token = UUID()
            initialSyntaxPaintToken = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard self?.initialSyntaxPaintToken == token else { return }
                self?.finishInitialSyntaxPaint()
            }
        }
        scheduleSyntaxUpdate()
        updateViewport()
    }

    /// Requests fold ranges from the current parsed generation. The completion
    /// is always delivered on the main thread. Folding presentation is left to
    /// the host and does not alter this view's document model.
    public func syntaxFolds(completion: @escaping (Result<[RunestoneSyntaxFold], RunestoneSyntaxError>) -> Void) {
        precondition(Thread.isMainThread)
        guard let highlighter = syntaxConfiguration?.highlighter,
              syntaxParsedRevision == contentRevision else {
            completion(.failure(.cancelled))
            return
        }
        let revision = contentRevision
        highlighter.folds { [weak self, weak highlighter] result in
            DispatchQueue.main.async {
                guard let self, let highlighter,
                      self.syntaxConfiguration?.highlighter === highlighter,
                      self.contentRevision == revision, self.syntaxParsedRevision == revision else {
                    completion(.failure(.cancelled))
                    return
                }
                completion(result)
            }
        }
    }

    /// Rows that currently begin foldable syntax regions. Collapsed headers
    /// remain visible while their returned row range is hidden.
    public var syntaxFoldRows: [Int] {
        availableSyntaxFolds.keys.sorted()
    }

    /// The fold header at the current caret/selection start, if any. This remains
    /// available while the host has made the editor read-only.
    public var syntaxFoldRowAtSelection: Int? {
        guard displaySelection.range.location != NSNotFound,
              let line = manager.line(containingCharacterAt: displaySelection.range.location) else { return nil }
        return availableSyntaxFolds[line.index] == nil ? nil : line.index
    }

    public func isSyntaxFoldCollapsed(atRow row: Int) -> Bool {
        collapsedSyntaxFoldHeaders.contains(row)
    }

    /// Collapses or expands a parsed region beginning on `row`.
    /// A collapse is refused while the current selection intersects its body.
    @discardableResult
    public func toggleSyntaxFold(atRow row: Int) -> Bool {
        toggleSyntaxFold(atRow: row, animated: true)
    }

    private func toggleSyntaxFold(atRow row: Int, animated: Bool) -> Bool {
        precondition(Thread.isMainThread)
        guard displayConfiguration.isCodeFoldingEnabled,
              let hiddenRows = availableSyntaxFolds[row] else { return false }
        cancelFoldingAnimation()
        let collapsing = !collapsedSyntaxFoldHeaders.contains(row)
        // Capture only the viewport; fold size must not determine allocation size.
        let viewport = enclosingScrollView?.contentView.bounds ?? .zero
        let header = manager.line(atRow: row)
        let bodyTop = header.yPosition + header.data.lineHeight
        let following = hiddenRows.upperBound + 1 < manager.lineCount ? manager.line(atRow: hiddenRows.upperBound + 1) : nil
        let oldTailTop = following?.yPosition ?? manager.contentHeight
        let shouldAnimate = animated && window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !isLiveScrolling && bodyTop > viewport.minY && bodyTop < viewport.maxY
        let before = shouldAnimate ? foldingSnapshot(in: viewport, excludingIndicatorAt: row) : nil
        if collapsedSyntaxFoldHeaders.contains(row) {
            collapsedSyntaxFoldHeaders.remove(row)
        } else {
            let hiddenStart = manager.line(atRow: hiddenRows.lowerBound).location
            let hiddenEndLine = manager.line(atRow: hiddenRows.upperBound)
            let hiddenEnd = hiddenEndLine.location + hiddenEndLine.data.totalLength
            let hiddenRange = NSRange(location: hiddenStart, length: max(0, hiddenEnd - hiddenStart))
            guard displaySelection.range.location == NSNotFound ||
                    (displaySelection.range.length == 0
                        ? !NSLocationInRange(displaySelection.range.location, hiddenRange)
                        : NSIntersectionRange(displaySelection.range, hiddenRange).length == 0) else { return false }
            collapsedSyntaxFoldHeaders.insert(row)
        }
        // Keep AppKit from clamping the scroll origin as the document shrinks.
        // The snapshots must share one viewport for the entire transition.
        if before != nil { foldingMinimumFrameHeight = frame.height }
        applyCollapsedSyntaxFolds()
        let newTailTop = following?.yPosition ?? manager.contentHeight
        if let before, enclosingScrollView?.contentView.bounds == viewport,
           let after = foldingSnapshot(in: viewport, excludingIndicatorAt: row) {
            let height = visibleLayout?.lines.first(where: { $0.line.index == row }).flatMap(firstFragmentHeight(in:))
                ?? header.data.lineHeight
            let transition = SyntaxFoldingTransitionView(
                viewport: viewport, before: before, after: after, bodyTop: bodyTop,
                oldTailTop: oldTailTop, newTailTop: newTailTop, collapsing: collapsing,
                chevronCenter: CGPoint(x: gutterWidth - foldingGutterWidth / 2, y: header.yPosition + height / 2),
                chevronColor: gutterForegroundColor(for: header),
                backgroundColor: enclosingScrollView?.backgroundColor ?? .textBackgroundColor,
                layoutRevision: inputLayoutRevision)
            foldingTransition = transition
            addSubview(transition, positioned: .above, relativeTo: nil)
            transition.start { [weak self, weak transition] in
                guard self?.foldingTransition === transition else { return }
                self?.foldingTransition = nil
                self?.foldingMinimumFrameHeight = nil
                self?.updateViewport()
            }
        }
        if foldingTransition == nil, foldingMinimumFrameHeight != nil {
            foldingMinimumFrameHeight = nil
            updateViewport()
        }
        return true
    }

    private var snapshotOmittedFoldIndicatorRow: Int?

    private func foldingSnapshot(in viewport: CGRect, excludingIndicatorAt row: Int) -> NSImage? {
        guard !viewport.isEmpty, let bitmap = bitmapImageRepForCachingDisplay(in: viewport) else { return nil }
        let previous = snapshotOmittedFoldIndicatorRow
        snapshotOmittedFoldIndicatorRow = row
        defer { snapshotOmittedFoldIndicatorRow = previous }
        cacheDisplay(in: viewport, to: bitmap)
        let image = NSImage(size: viewport.size)
        image.addRepresentation(bitmap)
        return image
    }

    public func unfoldAllSyntax() {
        precondition(Thread.isMainThread)
        guard !collapsedSyntaxFoldHeaders.isEmpty else { return }
        cancelFoldingAnimation()
        collapsedSyntaxFoldHeaders.removeAll()
        applyCollapsedSyntaxFolds()
    }

    public func foldAllSyntax() {
        precondition(Thread.isMainThread)
        guard displayConfiguration.isCodeFoldingEnabled else { return }
        for row in availableSyntaxFolds.keys.sorted() where !collapsedSyntaxFoldHeaders.contains(row) {
            _ = toggleSyntaxFold(atRow: row, animated: false)
        }
    }

    /// The input session uses this only while holding its view transaction.
    func snapshotForInputSession() -> NSAttributedString { NSAttributedString(attributedString: snapshot) }

    /// Replaces the snapshot and resets the scroll position to the start.
    /// Subsequent mutations of the attributed string do not affect the view;
    /// attribute values themselves are not deep-copied. Rebuilding layout takes
    /// time proportional to the size of the document. While an internal input
    /// host owns the view, direct replacements are ignored.
    public func setContent(_ content: NSAttributedString) {
        _ = setContentReturningRevision(content)
    }

    /// Publishes the fully installed model before any layout notification can run.
    /// The synchronous hook must only publish matching internal session state.
    @discardableResult
    func setContentReturningRevision(_ content: NSAttributedString, permit: InputMutationPermit? = nil,
                                     transaction: InputMutationTransaction? = nil,
                                     didCommit: (UUID) -> Void = { _ in }) -> UUID? {
        guard allowsMutation(with: permit, transaction: transaction) else { return nil }
        inputInvalidation.suspend()
        defer { inputInvalidation.resume() }
        snapshot = NSMutableAttributedString(attributedString: content)
        resetWritingToolsEditProtection()
        cancelWritingToolsReflowAnimation()
        let revision = UUID()
        contentRevision = revision
        availableSyntaxFolds.removeAll()
        collapsedSyntaxFoldHeaders.removeAll()
        clearSyntaxPresentation()
        resetLayout(width: 0)
        scheduleSyntaxUpdate()
        didCommit(revision)
        scheduleAccessibilityValueChanged()
        noteInputCoordinatesChanged()
        needsDisplay = true
        if let scroll = enclosingScrollView {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        updateViewport()
        return revision
    }

    /// Replaces a UTF-16 range with attributed content without resetting the document.
    ///
    /// Returns `false` and leaves the document unchanged if the range is out of
    /// bounds or either endpoint splits a UTF-16 surrogate pair. The supplied
    /// attributed string is copied; its attribute values are not deep-copied.
    /// The scroll position is clamped after layout, but a particular text anchor
    /// is not guaranteed to stay at the same screen position. This programmatic
    /// operation does not provide input, selection, undo, or change notifications.
    /// Returns `false` while an internal input host owns the view.
    @discardableResult
    public func replaceContent(in range: NSRange, with content: NSAttributedString) -> Bool {
        replaceContentReturningRevision(in: range, with: content) != nil
    }

    /// Publishes the fully installed model before any layout notification can run.
    /// The synchronous hook must only publish matching internal session state.
    func replaceContentReturningRevision(in range: NSRange, with content: NSAttributedString,
                                         permit: InputMutationPermit? = nil,
                                         transaction: InputMutationTransaction? = nil,
                                         didCommit: (UUID) -> Void = { _ in }) -> UUID? {
        guard allowsMutation(with: permit, transaction: transaction) else { return nil }
        inputInvalidation.suspend()
        defer { inputInvalidation.resume() }
        let text = manager.stringView.string
        guard range.location >= 0, range.length >= 0, range.location <= text.length,
              range.length <= text.length - range.location,
              isScalarBoundary(range.location, in: text),
              isScalarBoundary(range.location + range.length, in: text) else { return nil }
        if range.length == 0 && content.length == 0 {
            didCommit(contentRevision)
            return contentRevision
        }
        finishInitialSyntaxPaint()
        let previousHorizontalTextInset = horizontalTextInset
        let anchor = pendingReflowAnchor ?? resizeAnchor()
        let replacement = NSAttributedString(attributedString: content)
        let changesText = range.length != replacement.length ||
            !text.substring(with: range).utf16.elementsEqual(replacement.string.utf16)
        guard let affectedIDs = updateLineIndex(for: range, with: replacement.string, changesText: changesText) else {
            return nil
        }
        snapshot.replaceCharacters(in: range, with: replacement)
        if changesText {
            (self as? PreparedInputResponderView)?.rebaseTextCheckingAnnotations(afterReplacing: range, withLength: replacement.length)
        }
        writingToolsEditProtection.didReplace(range, withLength: replacement.length)
        let revision = UUID()
        contentRevision = revision
        // Accepting marked text often changes only its attributes.
        if changesText {
            rebaseSyntaxCaptures(afterReplacing: range, withLength: replacement.length)
        }
        if pendingReflowAnchor != nil || horizontalTextInset != previousHorizontalTextInset {
            let translated = changesText ? anchor.map { anchor in
                reflowAnchor(anchor, afterReplacing: range, withLength: replacement.length)
            } : anchor
            invalidateLayoutForReflow(preserving: translated)
        } else {
            inputLayoutRevision = UUID()
            for id in affectedIDs { controllers.removeValue(forKey: id)?.invalidate() }
            controllerOrder.removeAll { affectedIDs.contains($0) }
            visibleLayout = nil
        }
        scheduleSyntaxUpdate()
        didCommit(revision)
        scheduleAccessibilityValueChanged()
        noteInputCoordinatesChanged()
        needsDisplay = true
        updateViewport()
        return revision
    }

    private func updateLineIndex(for range: NSRange, with replacement: String, changesText: Bool) -> Set<DocumentLineNodeID>? {
        if changesText {
            guard let edit = LineEditTransaction.replace(in: manager, range: range, with: replacement) else {
                return nil
            }
            return Set(edit.lineChanges.editedLines.union(edit.lineChanges.removedLines).map(\.id))
        }
        // Updating attributes leaves every line and its measured height in the index.
        return Set(controllers.values.compactMap { controller in
            let line = controller.line
            let lineRange = NSRange(location: line.location, length: line.data.totalLength)
            return NSIntersectionRange(range, lineRange).length > 0 ? line.id : nil
        })
    }

    /// A host must disconnect its input context before releasing this permit.
    func claimInputMutation() -> InputMutationPermit? {
        guard !isRetired, inputMutationPermit == nil, inputMutationDepth == 0 else { return nil }
        let permit = InputMutationPermit()
        inputMutationPermit = permit
        return permit
    }

    @discardableResult
    func releaseInputMutation(_ permit: InputMutationPermit) -> Bool {
        guard inputMutationPermit === permit, inputMutationDepth == 0 else { return false }
        inputMutationPermit = nil
        inputMutationAuthority = nil
        return true
    }

    private func allowsMutation(with permit: InputMutationPermit?, transaction: InputMutationTransaction?) -> Bool {
        guard !isRetired, permitsMutation(with: permit) else { return false }
        if inputMutationPermit != nil { return transaction != nil && activeInputTransaction === transaction }
        return true
    }

    /// Call on the main thread after the context client has been detached.
    func releaseInputMutationWhenIdle(_ permit: InputMutationPermit) {
        guard inputMutationPermit === permit else { return }
        if inputMutationDepth == 0 { _ = releaseInputMutation(permit) }
        else { pendingInputPermitRelease = permit }
    }

    func permitsMutation(with permit: InputMutationPermit?) -> Bool {
        guard !isRetired else { return false }
        if let owner = inputMutationPermit { return owner === permit }
        return permit == nil
    }

    /// A permit belongs to exactly one session for its entire lifetime.
    func bindInputSession(to permit: InputMutationPermit?) -> InputMutationAuthority? {
        guard !isRetired else { return nil }
        guard let permit = permit else { return inputMutationPermit == nil ? InputMutationAuthority() : nil }
        guard inputMutationPermit === permit, !permit.hasSession else { return nil }
        permit.hasSession = true
        let authority = InputMutationAuthority()
        inputMutationAuthority = authority
        return authority
    }

    /// Keeps ownership stable through synchronous layout and change callbacks.
    func beginInputMutation(with permit: InputMutationPermit?, authority: InputMutationAuthority) -> InputMutationTransaction? {
        guard inputMutationDepth == 0, permitsMutation(with: permit) else { return nil }
        if inputMutationPermit != nil && inputMutationAuthority !== authority { return nil }
        let transaction = InputMutationTransaction()
        activeInputTransaction = transaction
        inputMutationDepth += 1
        inputInvalidation.suspend()
        return transaction
    }

    func endInputMutation(_ transaction: InputMutationTransaction) {
        precondition(inputMutationDepth == 1 && activeInputTransaction === transaction)
        activeInputTransaction = nil
        inputMutationDepth -= 1
        if let permit = pendingInputPermitRelease {
            pendingInputPermitRelease = nil
            _ = releaseInputMutation(permit)
        }
        inputInvalidation.resume()
    }

    /// Builds an immutable candidate using two full document copies. Callers
    /// should only request one when a committed-edit owner needs to validate it.
    func candidateContent(replacing range: NSRange, with replacement: NSAttributedString) -> NSAttributedString {
        let candidate = NSMutableAttributedString(attributedString: snapshot)
        candidate.replaceCharacters(in: range, with: replacement)
        return NSAttributedString(attributedString: candidate)
    }

    /// The caller must validate this UTF-16 range against the current document.
    func attributedContent(in range: NSRange) -> NSAttributedString {
        snapshot.attributedSubstring(from: range)
    }

    private func isScalarBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset > 0 && offset < text.length else { return true }
        let previous = text.character(at: offset - 1)
        let next = text.character(at: offset)
        return !(0xD800...0xDBFF).contains(previous) || !(0xDC00...0xDFFF).contains(next)
    }

    init(snapshot: NSAttributedString, fallbackHeight: CGFloat,
         inputInvalidation: InputInvalidationDelivery = InputInvalidationDelivery(),
         viewportRecoveryScheduler: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }, viewportRecoveryClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        precondition(fallbackHeight.isFinite && fallbackHeight > 0)
        self.snapshot = NSMutableAttributedString(attributedString: snapshot)
        self.inputInvalidation = inputInvalidation
        self.viewportRecoveryScheduler = viewportRecoveryScheduler
        self.viewportRecoveryClock = viewportRecoveryClock
        self.fallbackHeight = fallbackHeight
        self.manager = LineManager(stringView: StringView(string: snapshot.string))
        super.init(frame: .zero)
        resetLayout(width: 0)
    }

    public required init?(coder: NSCoder) { nil }

    deinit {
        viewportObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelFoldingAnimation()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        guard !isRetired else { return }
        if let window = window {
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.noteInputCoordinatesChanged()
                })
            }
        }
        noteInputCoordinatesChanged()
        scheduleUnwrappedWidthMeasurementIfNeeded()
    }

    /// The owner also calls this when an ancestor moves inside a stationary window.
    func noteInputCoordinatesChanged() {
        guard !isRetired else { return }
        scheduleWritingToolsNotification()
        if !updatingViewport {
            let needsRecovery = viewportRetryExhausted
            resetViewportRecovery()
            if needsRecovery {
                pendingViewportUpdate = true
                inputInvalidation.suspend()
                if !scheduleViewportUpdate() { inputInvalidation.resume() }
            }
        }
        inputGeometryRevision = UUID()
        inputInvalidation.invalidate()
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        removeViewportObservers()
        guard !isRetired else { return }
        if let scroll = enclosingScrollView {
            let center = NotificationCenter.default
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            viewportObservers = [
                center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                    self?.noteInputCoordinatesChanged()
                    self?.updateViewport()
                },
                center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                    self?.isLiveScrolling = true
                },
                center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                    self?.isLiveScrolling = false
                }
            ]
        }
        noteInputCoordinatesChanged()
        updateViewport()
    }

    private func removeViewportObservers() {
        viewportObservers.forEach { NotificationCenter.default.removeObserver($0) }
        viewportObservers.removeAll()
        isLiveScrolling = false
        isRubberBanding = false
    }

    public override func layout() {
        super.layout()
        updateViewport()
    }

    /// Runs a single input step with one budget shared by synchronous bounds
    /// notifications and nested layout. An incomplete step may schedule one
    /// separately budgeted geometry recovery; it never replays the input.
    func withBoundedViewportWork<T>(_ budget: PreparedInputViewportWorkBudget,
                                    scheduleRecovery: Bool = true, _ body: () -> T) -> T? {
        guard !isRetired, !updatingViewport, boundedViewportBudget == nil,
              !pendingViewportUpdate, !viewportUpdateScheduled, !viewportRetryExhausted,
              !viewportRecoveryScheduled, let clip = enclosingScrollView?.contentView,
              clip.bounds.width == layoutWidth, budget.check() else { return nil }
        let initialBounds = clip.bounds
        boundedViewportBudget = budget
        defer {
            boundedViewportBudget = nil
            if (budget.exhausted && clip.bounds != initialBounds) || pendingViewportUpdate || visibleLayout == nil {
                pendingViewportUpdate = false
                boundedAbortClip = clip
                boundedAbortBounds = clip.bounds
                boundedAbortContentRevision = contentRevision
                boundedAbortGeneration = UUID()
                visibleLayout = nil
                if scheduleRecovery { scheduleBoundedViewportRecovery(clip: clip) }
            }
        }
        return body()
    }

    /// At most one recovery runs for each failed step. A failed recovery leaves
    /// layout unavailable until an independent viewport or content change.
    private func scheduleBoundedViewportRecovery(clip: NSClipView) {
        let generation = boundedAbortGeneration
        let bounds = clip.bounds
        let revision = contentRevision
        viewportRecoveryScheduler(0) { [weak self, weak clip] in
            guard let self = self, let clip = clip, !self.isRetired,
                  self.boundedAbortGeneration == generation, self.boundedAbortClip === clip,
                  self.boundedAbortBounds == bounds, clip.bounds == bounds,
                  self.contentRevision == revision, self.enclosingScrollView?.contentView === clip,
                  let budget = PreparedInputViewportWorkBudget(clock: self.viewportRecoveryClock, timeLimit: 0.016) else { return }
            _ = self.withBoundedViewportWork(budget, scheduleRecovery: false) {
                self.updateViewport()
            }
            if self.boundedAbortGeneration == generation,
               self.visibleLayout?.isComplete == true, self.visibleLayout?.viewport == clip.bounds {
                self.boundedAbortClip = nil
                self.boundedAbortBounds = nil
                self.boundedAbortContentRevision = nil
                self.boundedAbortGeneration = UUID()
            }
        }
    }

    /// Resolves against the clip bounds, never the dirty drawing rectangle.
    func updateViewport() {
        guard !isRetired else { return }
        if updatingViewport {
            let clip = enclosingScrollView?.contentView
            if clip !== updatingClip || clip?.bounds != updatingBounds || contentRevision != updatingContentRevision {
                pendingViewportUpdate = true
            }
            return
        }
        guard let clip = enclosingScrollView?.contentView else { return }
        if let transition = foldingTransition,
           transition.frame != clip.bounds || transition.layoutRevision != inputLayoutRevision {
            cancelFoldingAnimation()
        }
        if boundedViewportBudget == nil, boundedAbortBounds != nil {
            guard clip !== boundedAbortClip || clip.bounds != boundedAbortBounds ||
                    contentRevision != boundedAbortContentRevision else { return }
            boundedAbortClip = nil
            boundedAbortBounds = nil
            boundedAbortContentRevision = nil
            boundedAbortGeneration = UUID()
        }
        if viewportRetryExhausted {
            guard clip !== exhaustedClip || clip.bounds != exhaustedBounds || contentRevision != exhaustedContentRevision else { return }
            resetViewportRecovery()
        }
        guard clip.bounds.width.isFinite, clip.bounds.width > 0,
              clip.bounds.height.isFinite, clip.bounds.height > 0 else { return }
        let previousGeometry = inputLayoutSignature()
        inputInvalidation.suspend()
        updatingViewport = true
        updatingContentRevision = contentRevision
        updatingClip = clip
        updatingBounds = clip.bounds
        inputGeometryRevision = UUID()
        defer {
            updatingViewport = false
            updatingContentRevision = nil
            updatingClip = nil
            updatingBounds = nil
            inputGeometryRevision = UUID()
            if isRetired { visibleLayout = nil; pendingViewportUpdate = false }
            updateGutter()
            if boundedViewportBudget != nil {
                if pendingViewportUpdate { visibleLayout = nil }
                if !isRetired && previousGeometry != inputLayoutSignature() { inputInvalidation.invalidate() }
                inputInvalidation.resume()
            } else {
                if pendingViewportUpdate && viewportRetryCount >= 3 {
                    pendingViewportUpdate = false
                    viewportRetryExhausted = true
                    exhaustedClip = clip
                    exhaustedBounds = clip.bounds
                    exhaustedContentRevision = contentRevision
                    visibleLayout = nil
                    needsLayout = true
                    scheduleViewportRecovery()
                }
                if !isRetired && previousGeometry != inputLayoutSignature() { inputInvalidation.invalidate() }
                if !pendingViewportUpdate || !scheduleViewportUpdate() {
                    if !pendingViewportUpdate {
                        viewportRetryCount = 0
                        if !viewportRetryExhausted { viewportRecoveryDelay = 0.05 }
                    }
                    inputInvalidation.resume()
                }
            }
        }
        let viewportRevision = contentRevision
        let width = clip.bounds.width
        if width != layoutWidth {
            guard boundedViewportBudget == nil else { visibleLayout = nil; return }
            // Rebuild currently scales with document line count; preserving an anchor
            // deep in one wrapped line also typesets that line up to the anchor.
            let anchor = pendingReflowAnchor ?? resizeAnchor()
            resetLayout(width: width)
            if let anchor = anchor, let line = manager.visibleLine(containingCharacterAt: anchor.location),
               let controller = controller(for: line) {
                let local = min(line.data.length, max(0, anchor.location - line.location))
                let placements = controller.layout(.toLocation(local))
                let fragment = placements.first { placement in
                    let range = placement.documentRange
                    return range.location <= anchor.location && anchor.location < range.location + range.length
                } ?? placements.last
                let documentY = fragment?.frame.minY ?? line.yPosition
                let size = documentFrameSize(for: clip)
                if frame.size != size { setFrameSize(size) }
                guard !isRetired, contentRevision == viewportRevision else { visibleLayout = nil; needsLayout = true; return }
                var proposed = clip.bounds
                proposed.origin.y = documentY - anchor.screenY
                clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
                enclosingScrollView?.reflectScrolledClipView(clip)
                guard !isRetired, contentRevision == viewportRevision else { visibleLayout = nil; needsLayout = true; return }
            }
        }
        // Frame changes and scroll clamping can alter the clip's actual bounds.
        // Re-resolve against those bounds before publishing frames for drawing.
        for _ in 0..<3 {
            guard !isRetired, enclosingScrollView?.contentView === clip, clip.bounds.width == width else {
                visibleLayout = nil
                pendingViewportUpdate = true
                return
            }
            let requested = clip.bounds
            // Spring-back can continue after the live gesture has ended.
            isRubberBanding = (isLiveScrolling || isRubberBanding) && !clip.documentRect.contains(requested)
            guard boundedViewportBudget?.check() ?? true else { visibleLayout = nil; return }
            let result: ViewportLayoutCoordinator.Result
            if boundedViewportBudget != nil, !displayConfiguration.isLineWrappingEnabled,
               let existing = visibleLayout, existing.isComplete,
               existing.viewport.size == requested.size, existing.viewport.minY == requested.minY {
                // Horizontal scrolling does not change the prepared rows or glyph positions.
                result = .init(viewport: requested, contentOffsetAdjustmentY: 0, lines: existing.lines, isComplete: true)
            } else if let updated = coordinator.layout(in: requested, budget: boundedViewportBudget) {
                result = updated
            } else {
                visibleLayout = nil
                return
            }
            let size = documentFrameSize(for: clip)
            if frame.size != size { setFrameSize(size) }
            guard !isRetired, contentRevision == viewportRevision else { visibleLayout = nil; needsLayout = true; return }
            // AppKit drives the clip origin during elastic scrolling. Applying
            // the usual viewport correction would interrupt the bounce.
            if !isRubberBanding {
                var proposed = clip.bounds
                proposed.origin.y = result.viewport.minY
                let constrained = clip.constrainBoundsRect(proposed)
                if clip.bounds.origin != constrained.origin {
                    // The coordinator has already resolved this anchor correction.
                    // Its synchronous bounds notification needs no second pass.
                    updatingBounds = constrained
                    clip.scroll(to: constrained.origin)
                    enclosingScrollView?.reflectScrolledClipView(clip)
                    guard !isRetired, contentRevision == viewportRevision else { visibleLayout = nil; needsLayout = true; return }
                }
            }
            guard !isRetired, enclosingScrollView?.contentView === clip,
                  clip.bounds.width == requested.width, clip.bounds.height == requested.height else {
                visibleLayout = nil
                pendingViewportUpdate = true
                return
            }
            if result.isComplete && clip.bounds.minX == result.viewport.minX &&
                abs(clip.bounds.minY - result.viewport.minY) < 0.01 {
                // AppKit may align a constrained scroll origin by a subpixel.
                // Publish the actual bounds while preserving the old tolerance.
                visibleLayout = ViewportLayoutCoordinator.Result(viewport: clip.bounds,
                    contentOffsetAdjustmentY: clip.bounds.minY - requested.minY, lines: result.lines, isComplete: true)
                trimControllers(keeping: Set(result.lines.map { $0.line.id }))
                requestVisibleSyntaxIfNeeded()
                needsDisplay = true
                return
            }
            if !result.isComplete { visibleLayout = nil; return }
        }
        visibleLayout = nil
        needsLayout = true
    }

    private func resetViewportRecovery() {
        viewportRetryExhausted = false
        viewportRetryCount = 0
        viewportRecoveryDelay = 0.05
        viewportRecoveryScheduled = false
        viewportRecoveryToken = UUID()
    }

    /// A pathological observer may repeatedly change bounds during layout. Retry
    /// at a bounded rate so a later stable view can recover without a new event.
    private func scheduleViewportRecovery() {
        guard !isRetired, boundedViewportBudget == nil, !viewportRecoveryScheduled else { return }
        viewportRecoveryScheduled = true
        let delay = viewportRecoveryDelay
        let token = UUID()
        viewportRecoveryToken = token
        viewportRecoveryDelay = min(2, delay * 2)
        viewportRecoveryScheduler(delay) { [weak self] in
            guard let self = self, self.viewportRecoveryToken == token else { return }
            self.viewportRecoveryScheduled = false
            guard self.viewportRetryExhausted else { return }
            self.viewportRetryExhausted = false
            self.viewportRetryCount = 0
            self.updateViewport()
        }
    }

    private func scheduleViewportUpdate() -> Bool {
        guard !isRetired, boundedViewportBudget == nil, !viewportUpdateScheduled else { return false }
        viewportUpdateScheduled = true
        viewportRetryCount += 1
        let invalidation = inputInvalidation
        DispatchQueue.main.async { [weak self, invalidation] in
            defer { invalidation.resume() }
            guard let self = self else { return }
            self.viewportUpdateScheduled = false
            guard self.pendingViewportUpdate else { return }
            self.pendingViewportUpdate = false
            self.updateViewport()
        }
        return true
    }

    private final class GutterView: NSView {
        weak var editor: ReadOnlyDocumentView?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let editor, !editor.isWaitingForInitialSyntaxPaint, let layout = editor.visibleLayout,
                  let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.clip(to: bounds)
            context.translateBy(x: 0, y: -frame.minY)
            editor.drawGutter(layout, in: context)
            context.restoreGState()
        }
    }

    private var gutterView: GutterView?
    var searchOccurrencePresentationView: SearchOccurrencePresentationView?

    private func updateGutter() {
        defer { updateSearchOccurrencePresentation() }
        guard let viewport = enclosingScrollView?.contentView.bounds,
              !isRetired, gutterWidth > 0 else {
            gutterView?.isHidden = true
            return
        }
        let gutter: GutterView
        if let gutterView {
            gutter = gutterView
        } else {
            gutter = GutterView()
            gutter.editor = self
            gutter.setAccessibilityElement(false)
            addSubview(gutter, positioned: .above, relativeTo: nil)
            gutterView = gutter
        }
        gutter.frame = CGRect(x: viewport.minX, y: viewport.minY, width: gutterWidth, height: viewport.height)
        gutter.isHidden = false
        gutter.needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard !isRetired, !isWaitingForInitialSyntaxPaint else { return }
        super.draw(dirtyRect)
        guard let result = visibleLayout, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let gutter = gutterWidth
        context.clip(to: CGRect(x: result.viewport.minX + gutter, y: result.viewport.minY,
                                width: max(0, result.viewport.width - gutter), height: result.viewport.height))
        drawBackgroundPresentation(result, in: context)
        drawSelectionBackground(dirtyRect)
        drawWritingToolsGrammar(in: context)
        context.saveGState()
        clipWritingToolsHiddenText(in: context)
        for line in result.lines {
            line.controller.draw(line.placements, in: context)
            drawInvisibleCharacters(in: line)
        }
        context.restoreGState()
        drawWritingToolsDimmedText(in: context)
        // A replacement preview repeats part of this content; keep it current.
        searchOccurrencePresentationView?.needsDisplay = true
    }

    /// Draws the document's content inside `rect` again, moved right by `shift`.
    /// A replacement preview uses this to make room on a visual line for text
    /// that is not in the document.
    func drawDocumentContent(in rect: CGRect, shiftedBy shift: CGFloat, in context: CGContext) {
        guard !isRetired, rect.width > 0, rect.height > 0, let result = visibleLayout else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: shift, y: 0)
        context.clip(to: rect)
        context.setFillColor((enclosingScrollView?.backgroundColor ?? .textBackgroundColor).cgColor)
        context.fill(rect)
        drawBackgroundPresentation(result, in: context)
        drawSelectionBackground(rect)
        for line in result.lines where line.placements.contains(where: { $0.frame.intersects(rect) }) {
            line.controller.draw(line.placements, in: context)
            drawInvisibleCharacters(in: line)
        }
    }

    /// Draw selection above editor backgrounds and below text, preserving color alpha.
    func drawSelectionBackground(_ dirtyRect: NSRect) {}

    public override func mouseDown(with event: NSEvent) {
        if handleWritingToolsGrammarClick(event) { return }
        if handleSyntaxFoldingClick(event) { return }
        super.mouseDown(with: event)
    }

    private func drawBackgroundPresentation(_ result: ViewportLayoutCoordinator.Result, in context: CGContext) {
        for rect in selectedLineHighlightRects(in: result) {
            context.setFillColor(selectedLineHighlightColor(displayConfiguration.selectedLineBackgroundColor).cgColor)
            context.fill(rect)
        }
        if let column = displayConfiguration.pageGuideColumn, column > 0 {
            let x = horizontalTextInset + CGFloat(column) * safeCharacterWidth
            if x < bounds.width {
                context.setFillColor(displayConfiguration.pageGuideColor.cgColor)
                context.fill(CGRect(x: x, y: result.viewport.minY, width: 1, height: result.viewport.height))
            }
        }
    }

    private func drawGutter(_ result: ViewportLayoutCoordinator.Result, in context: CGContext) {
        let gutter = gutterWidth
        if gutter > 0 {
            let background = gutter > horizontalTextPadding ? displayConfiguration.gutterBackgroundColor
                : (enclosingScrollView?.backgroundColor ?? .textBackgroundColor)
            context.setFillColor(background.cgColor)
            context.fill(CGRect(x: 0, y: result.viewport.minY, width: gutter, height: result.viewport.height))
        }
        let selectedGutterColor = displayConfiguration.showsLineNumbers ? displayConfiguration.selectedGutterBackgroundColor : nil
        if let color = selectedGutterColor ?? (horizontalTextPadding > 0 ? displayConfiguration.selectedLineBackgroundColor : nil) {
            context.setFillColor(selectedLineHighlightColor(color).cgColor)
            for rect in selectedLineHighlightRects(in: result) {
                context.fill(CGRect(x: 0, y: rect.minY, width: gutter, height: rect.height))
            }
        }
        if displayConfiguration.showsLineNumbers {
            for layout in result.lines {
                guard let baseline = lineNumberBaseline(in: layout) else { continue }
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: displayConfiguration.lineNumberFont,
                    .foregroundColor: gutterForegroundColor(for: layout.line)
                ]
                let value = String(layout.line.index + 1)
                let size = (value as NSString).size(withAttributes: attributes)
                let x = max(4, gutter - foldingGutterWidth - size.width - 3)
                let numberLine = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
                LineFragmentRenderer.drawGlyphs(numberLine, at: CGPoint(x: x, y: baseline), in: context)
            }
        }
        if displayConfiguration.isCodeFoldingEnabled {
            for layout in result.lines where availableSyntaxFolds[layout.line.index] != nil {
                guard let height = firstFragmentHeight(in: layout) else { continue }
                drawFoldIndicator(row: layout.line.index, y: layout.line.yPosition,
                                  height: height, in: context)
            }
        }
        if gutter > horizontalTextPadding, let color = displayConfiguration.gutterHairlineColor {
            let width = 1 / (window?.backingScaleFactor ?? 1)
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: gutter - width, y: result.viewport.minY, width: width, height: result.viewport.height))
        }
    }

    func lineNumberBaseline(in layout: ViewportLayoutCoordinator.LineLayout) -> CGFloat? {
        if let fragment = firstFragment(in: layout) {
            return layout.line.yPosition + fragment.verticalGeometry.topDownBaseline
        }
        guard layout.line.data.totalLength == 0 else { return nil }
        let geometry = LineFragmentVerticalGeometry(
            baseHeight: emptyLineTextHeight,
            scaledHeight: layout.line.data.lineHeight,
            descent: emptyLineFontMetrics?.descent ?? -displayConfiguration.lineNumberFont.descender
        )
        return layout.line.yPosition + geometry.topDownBaseline
    }

    private func firstFragmentHeight(in layout: ViewportLayoutCoordinator.LineLayout) -> CGFloat? {
        if layout.line.data.totalLength == 0 {
            return layout.line.data.lineHeight
        }
        return firstFragment(in: layout)?.scaledSize.height
    }

    private func firstFragment(in layout: ViewportLayoutCoordinator.LineLayout) -> LineFragment? {
        // Viewport layout may omit the first fragment when the line starts above the viewport.
        return layout.placements.first { $0.fragment.yPosition == 0 }?.fragment
    }

    private func isSelected(_ line: DocumentLineNode) -> Bool {
        guard displaySelection.range.location != NSNotFound else { return false }
        if displaySelection.range.length == 0 {
            return displaySelection.range.location >= line.location && displaySelection.range.location <= line.location + line.data.length
        }
        return NSIntersectionRange(displaySelection.range,
            NSRange(location: line.location, length: line.data.totalLength)).length > 0
    }

    /// The gutter is a separate view and must redraw alongside the text when focus changes.
    func invalidateSelectedLinePresentation() {
        gutterView?.needsDisplay = true
        needsDisplay = true
    }

    var shouldHighlightSelectedLine: Bool { displayConfiguration.showsSelectedLines }
    var emphasizesSelectedLineNumbers: Bool { shouldHighlightSelectedLine }

    /// Read-only previews remain emphasized; editable presentations dim when unfocused.
    var selectedLineHighlightOpacity: CGFloat { 1 }

    func selectedLineHighlightColor(_ color: NSColor) -> NSColor {
        color.withAlphaComponent(color.alphaComponent * selectedLineHighlightOpacity)
    }

    func selectedLineHighlightRects(in result: ViewportLayoutCoordinator.Result) -> [CGRect] {
        guard shouldHighlightSelectedLine, displaySelection.range.length == 0 else { return [] }
        let gutter = gutterWidth
        return result.lines.filter { isSelected($0.line) }.flatMap { layout -> [CGRect] in
            let width = max(0, bounds.width - gutter)
            if displayConfiguration.selectedLineHighlightGranularity == .line || layout.line.data.totalLength == 0 {
                // The empty final line has a row in the line index but no text fragment.
                return [CGRect(x: gutter, y: layout.line.yPosition, width: width, height: layout.line.data.lineHeight)]
            }
            let selection = displaySelection.range
            let placements: [LogicalLineLayoutController.Placement]
            if selection.length == 0 {
                let local = selection.location - layout.line.location
                let affinity = displaySelection.affinity
                let upstream = affinity?.layoutRevision == inputLayoutRevision && affinity?.wrapSide == .upstream
                let index = upstream || local == layout.line.data.length ? max(0, local - 1) : local
                placements = layout.placements.filter {
                    NSLocationInRange(index, $0.fragment.range) || ($0.fragment.range.length == 0 && index == 0)
                }
            } else {
                placements = layout.placements.filter {
                    NSIntersectionRange(selection, $0.documentRange).length > 0
                }
            }
            return placements.map { placement in
                CGRect(x: gutter, y: placement.frame.minY, width: width, height: placement.frame.height)
            }
        }
    }

    private func drawInvisibleCharacters(in layout: ViewportLayoutCoordinator.LineLayout) {
        let configuration = displayConfiguration
        guard configuration.showsTabs || configuration.showsSpaces || configuration.showsNonBreakingSpaces ||
                configuration.showsLineBreaks || configuration.showsSoftLineBreaks else { return }
        let source = snapshot.string as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: configuration.lineNumberFont,
            .foregroundColor: configuration.invisibleCharacterColor
        ]
        for placement in layout.placements {
            let range = placement.documentRange
            guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= source.length else { continue }
            var offset = 0
            for character in source.substring(with: range) {
                let symbol: String?
                switch character {
                case "\t" where configuration.showsTabs: symbol = configuration.tabSymbol
                case " " where configuration.showsSpaces: symbol = configuration.spaceSymbol
                case "\u{00A0}" where configuration.showsNonBreakingSpaces: symbol = configuration.nonBreakingSpaceSymbol
                case "\u{2028}" where configuration.showsSoftLineBreaks: symbol = configuration.softLineBreakSymbol
                case "\n" where configuration.showsLineBreaks: symbol = configuration.lineBreakSymbol
                case "\r" where configuration.showsLineBreaks: symbol = configuration.lineBreakSymbol
                default: symbol = nil
                }
                if let symbol {
                    let index = placement.fragment.visibleRange.location + offset
                    let x = placement.frame.minX + CTLineGetOffsetForStringIndex(placement.fragment.line, index, nil)
                    let size = (symbol as NSString).size(withAttributes: attributes)
                    (symbol as NSString).draw(at: CGPoint(x: x, y: placement.frame.minY + max(0, (placement.frame.height - size.height) / 2)),
                                              withAttributes: attributes)
                }
                offset += String(character).utf16.count
            }
        }
    }

    private struct InputLayoutSignature: Equatable {
        struct Fragment: Equatable {
            let range: NSRange
            let frame: CGRect
            let textTop: CGFloat
            let textHeight: CGFloat
        }
        struct Line: Equatable {
            let location: Int
            let y: CGFloat
            let height: CGFloat
            let fragments: [Fragment]
        }
        let viewport: CGRect
        let lines: [Line]
    }

    private func inputLayoutSignature() -> InputLayoutSignature? {
        guard let layout = visibleLayout else { return nil }
        return InputLayoutSignature(viewport: layout.viewport, lines: layout.lines.map { line in
            InputLayoutSignature.Line(location: line.line.location, y: line.line.yPosition,
                                      height: line.line.data.lineHeight, fragments: line.placements.map { placement in
                InputLayoutSignature.Fragment(range: placement.documentRange, frame: placement.frame,
                                              textTop: placement.fragment.verticalGeometry.textTop,
                                              textHeight: placement.fragment.baseSize.height)
            })
        })
    }

    private func resizeAnchor() -> (location: Int, screenY: CGFloat)? {
        guard let result = visibleLayout, let first = result.lines.first else { return nil }
        if let placement = first.placements.first {
            return (placement.documentRange.location, placement.frame.minY - result.viewport.minY)
        }
        return (first.line.location, first.line.yPosition - result.viewport.minY)
    }

    private func reflowAnchor(_ anchor: (location: Int, screenY: CGFloat), afterReplacing range: NSRange, withLength length: Int)
        -> (location: Int, screenY: CGFloat) {
        let location = anchor.location >= NSMaxRange(range)
            ? anchor.location - range.length + length
            : min(anchor.location, range.location)
        return (location: location, screenY: anchor.screenY)
    }

    private func invalidateLayoutForReflow(preserving anchor: (location: Int, screenY: CGFloat)?) {
        pendingReflowAnchor = anchor
        layoutWidth = 0
        inputLayoutRevision = UUID()
        visibleLayout = nil
    }

    private func resetLayout(width: CGFloat) {
        pendingReflowAnchor = nil
        rangeRevealGeneration = UUID()
        inputLayoutRevision = UUID()
        layoutWidth = width
        measuredUnwrappedContentWidth = 0
        unwrappedWidthMeasurementGeneration = UUID()
        controllers.removeAll()
        controllerOrder.removeAll()
        manager = LineManager(stringView: StringView(string: snapshot.string))
        manager.estimatedLineHeight = emptyLineTextHeight * safeLineHeightMultiplier
        manager.rebuild()
        applyCollapsedSyntaxFolds(updatePresentation: false)
        coordinator = ViewportLayoutCoordinator(manager: manager, cachedControllerForLine: { [weak self] line in
            self?.controllers[line.id]
        }, horizontalInset: { [weak self] in self?.horizontalTextInset ?? 0 }) { [weak self] line in
            self?.controller(for: line)
        }
        visibleLayout = nil
        scheduleUnwrappedWidthMeasurementIfNeeded()
    }

    private func controller(for line: DocumentLineNode) -> LogicalLineLayoutController? {
        if let controller = controllers[line.id] {
            controllerOrder.removeAll { $0 == line.id }
            controllerOrder.append(line.id)
            return controller
        }
        let range = NSRange(location: line.location, length: line.data.totalLength)
        guard range.location >= 0, range.length >= 0, range.location <= snapshot.length,
              range.length <= snapshot.length - range.location else { return nil }
        let controller = LogicalLineLayoutController(manager: manager, line: line)
        guard controller.prepare(presentationAttributedSubstring(from: range), width: effectiveTextWidth,
                                 heightMultiplier: safeLineHeightMultiplier, fallbackHeight: emptyLineTextHeight,
                                 wrapsLines: displayConfiguration.isLineWrappingEnabled) else { return nil }
        if !displayConfiguration.isLineWrappingEnabled {
            measuredUnwrappedContentWidth = max(measuredUnwrappedContentWidth,
                                                horizontalTextInset + controller.measuredTextWidth)
        }
        controllers[line.id] = controller
        controllerOrder.append(line.id)
        return controller
    }

    private var safeCharacterWidth: CGFloat {
        let width = displayConfiguration.characterWidth
        return width.isFinite && width > 0 ? width : 8
    }

    private var safeLineHeightMultiplier: CGFloat {
        let value = displayConfiguration.lineHeightMultiplier
        return value.isFinite && value > 0 ? value : 1
    }

    private var safeKern: CGFloat {
        let value = displayConfiguration.kern
        return value.isFinite ? value : 0
    }

    private func safeOverscrollFactor(_ value: CGFloat) -> CGFloat {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    func presentationAttributedSubstring(from range: NSRange) -> NSAttributedString {
        let attributed = snapshot.attributedSubstring(from: range)
        let kern = safeKern
        guard attributed.length > 0 else { return attributed }
        let presented = NSMutableAttributedString(attributedString: attributed)
        if kern != 0 {
            presented.addAttribute(.kern, value: kern, range: NSRange(location: 0, length: presented.length))
        }
        if let configuration = syntaxConfiguration {
            for capture in syntaxCaptures {
                let intersection = NSIntersectionRange(range, capture.range)
                guard intersection.length > 0, let style = configuration.style(for: capture.name) else { continue }
                let local = NSRange(location: intersection.location - range.location, length: intersection.length)
                if let color = style.foregroundColor { presented.addAttribute(.foregroundColor, value: color, range: local) }
                if let color = style.backgroundColor { presented.addAttribute(.backgroundColor, value: color, range: local) }
                if let font = style.font { presented.addAttribute(.font, value: font, range: local) }
            }
        }
        return presented
    }

    private func scheduleSyntaxUpdate() {
        guard let highlighter = syntaxConfiguration?.highlighter else { return }
        let revision = contentRevision
        let text = snapshot.string
        syntaxParsedRevision = nil
        pendingSyntaxCaptureRange = nil
        syntaxRequestToken = UUID()
        highlighter.update(text) { [weak self, weak highlighter] result in
            DispatchQueue.main.async {
                guard let self, let highlighter,
                      self.syntaxConfiguration?.highlighter === highlighter,
                      self.contentRevision == revision else { return }
                guard case .success = result else {
                    self.finishInitialSyntaxPaint()
                    return
                }
                self.syntaxParsedRevision = revision
                self.requestVisibleSyntaxIfNeeded()
                self.requestSyntaxFoldsIfNeeded()
            }
        }
    }

    private func requestVisibleSyntaxIfNeeded() {
        // A destination query can replace controllers and cancel a cold first fold.
        // The completion viewport update requests its colors after the snapshots finish.
        guard foldingMinimumFrameHeight == nil else { return }
        guard let highlighter = syntaxConfiguration?.highlighter,
              syntaxParsedRevision == contentRevision,
              let lines = visibleLayout?.lines, let first = lines.first, let last = lines.last else { return }
        let start = first.line.location
        let end = last.line.location + last.line.data.totalLength
        let range = NSRange(location: start, length: max(0, end - start))
        if syntaxCaptureRevision == contentRevision, let existing = syntaxCaptureRange,
           range.location >= existing.location, NSMaxRange(range) <= NSMaxRange(existing) { return }
        if let pending = pendingSyntaxCaptureRange,
           range.location >= pending.location, NSMaxRange(range) <= NSMaxRange(pending) { return }
        let revision = contentRevision
        let token = UUID()
        syntaxRequestToken = token
        pendingSyntaxCaptureRange = range
        highlighter.captures(in: range) { [weak self, weak highlighter] result in
            DispatchQueue.main.async {
                guard let self, let highlighter,
                      self.syntaxConfiguration?.highlighter === highlighter,
                      self.contentRevision == revision, self.syntaxParsedRevision == revision,
                      self.syntaxRequestToken == token else { return }
                self.pendingSyntaxCaptureRange = nil
                // A query already in flight may finish after folding has started.
                // Leave its range uncached so the completion viewport update retries it.
                guard self.foldingMinimumFrameHeight == nil else { return }
                defer { self.finishInitialSyntaxPaint() }
                guard case .success(let captures) = result else { return }
                let previous = self.syntaxCaptures
                self.syntaxCaptures = captures
                self.syntaxCaptureRange = range
                self.syntaxCaptureRevision = revision
                guard previous != captures else { return }
                self.invalidateControllersWithChangedSyntax(previous: previous, current: captures)
            }
        }
    }

    /// Keep the last styled snapshot usable until the new parse finishes.
    /// Captures wholly removed by the edit are discarded; surviving spans
    /// follow their text in UTF-16 coordinates.
    private func rebaseSyntaxCaptures(afterReplacing range: NSRange, withLength length: Int) {
        let shift = length - range.length
        syntaxCaptures = syntaxCaptures.compactMap { capture in
            let span = capture.range
            if span.upperBound <= range.location { return capture }
            if span.location >= range.upperBound {
                return RunestoneSyntaxCapture(range: NSRange(location: span.location + shift, length: span.length),
                                              name: capture.name)
            }
            guard span.location < range.location || span.upperBound > range.upperBound else { return nil }
            let start = span.location < range.location ? span.location : range.location + length
            let end = span.upperBound > range.upperBound ? span.upperBound + shift : range.location
            guard end > start else { return nil }
            return RunestoneSyntaxCapture(range: NSRange(location: start, length: end - start), name: capture.name)
        }
        syntaxCaptureRange = nil
        syntaxCaptureRevision = nil
    }

    private func invalidateControllersWithChangedSyntax(previous: [RunestoneSyntaxCapture], current: [RunestoneSyntaxCapture]) {
        let changed = controllers.compactMap { id, controller -> DocumentLineNodeID? in
            let line = controller.line
            let range = NSRange(location: line.location, length: line.data.totalLength)
            func intersects(_ capture: RunestoneSyntaxCapture) -> Bool {
                NSIntersectionRange(range, capture.range).length > 0
            }
            return previous.filter(intersects) == current.filter(intersects) ? nil : id
        }
        guard !changed.isEmpty else { return }
        let ids = Set(changed)
        for id in ids { controllers.removeValue(forKey: id)?.invalidate() }
        controllerOrder.removeAll { ids.contains($0) }
        inputLayoutRevision = UUID()
        visibleLayout = nil
        unwrappedWidthMeasurementGeneration = UUID()
        scheduleUnwrappedWidthMeasurementIfNeeded()
        needsDisplay = true
        updateViewport()
    }

    private func clearSyntaxPresentation() {
        finishInitialSyntaxPaint()
        syntaxCaptures.removeAll()
        syntaxParsedRevision = nil
        syntaxCaptureRevision = nil
        syntaxCaptureRange = nil
        pendingSyntaxCaptureRange = nil
        syntaxRequestToken = UUID()
        syntaxFoldRequestToken = UUID()
    }

    private func invalidatePresentationControllers() {
        inputLayoutRevision = UUID()
        controllers.values.forEach { $0.invalidate() }
        controllers.removeAll()
        controllerOrder.removeAll()
        visibleLayout = nil
        unwrappedWidthMeasurementGeneration = UUID()
        scheduleUnwrappedWidthMeasurementIfNeeded()
    }

    private var emptyLineTextHeight: CGFloat {
        guard let height = emptyLineFontMetrics?.height, height.isFinite, height > 0 else { return fallbackHeight }
        return height
    }

    func emptyLineCaretRect(y: CGFloat, rowHeight: CGFloat, width: CGFloat) -> NSRect {
        let height = emptyLineTextHeight
        return NSRect(x: horizontalTextInset, y: y + (rowHeight - height) / 2, width: width, height: height)
    }

    private var horizontalTextPadding: CGFloat {
        let padding = displayConfiguration.horizontalTextPadding
        return padding.isFinite ? max(0, padding) : 0
    }

    var horizontalTextInset: CGFloat {
        let hasGutter = displayConfiguration.showsLineNumbers || displayConfiguration.isCodeFoldingEnabled
        return gutterWidth + (hasGutter ? horizontalTextPadding : 0)
    }

    /// The pinned gutter ends before the leading text padding.
    var gutterWidth: CGFloat {
        let folding = horizontalTextPadding + foldingGutterWidth
        guard displayConfiguration.showsLineNumbers else { return folding }
        let digits = max(displayConfiguration.minimumGutterCharacterCount, String(max(1, manager.lineCount)).count)
        let sample = String(repeating: "8", count: max(1, digits)) as NSString
        return folding + ceil(sample.size(withAttributes: [.font: displayConfiguration.lineNumberFont]).width) + 7
    }

    private var foldingGutterWidth: CGFloat {
        displayConfiguration.isCodeFoldingEnabled ? 24 : 0
    }

    private func requestSyntaxFoldsIfNeeded() {
        guard displayConfiguration.isCodeFoldingEnabled,
              let highlighter = syntaxConfiguration?.highlighter,
              syntaxParsedRevision == contentRevision else { return }
        let revision = contentRevision
        let token = UUID()
        syntaxFoldRequestToken = token
        highlighter.folds { [weak self, weak highlighter] result in
            DispatchQueue.main.async {
                guard let self, let highlighter,
                      self.syntaxConfiguration?.highlighter === highlighter,
                      self.contentRevision == revision, self.syntaxParsedRevision == revision,
                      self.syntaxFoldRequestToken == token, case .success(let folds) = result else { return }
                var mapped: [Int: ClosedRange<Int>] = [:]
                for fold in folds where fold.range.length > 0 {
                    guard let first = self.manager.line(containingCharacterAt: fold.range.location) else { continue }
                    let end = max(fold.range.location, NSMaxRange(fold.range) - 1)
                    guard let last = self.manager.line(containingCharacterAt: end), last.index > first.index else { continue }
                    let hidden = (first.index + 1)...last.index
                    if let existing = mapped[first.index], existing.upperBound >= hidden.upperBound { continue }
                    mapped[first.index] = hidden
                }
                let previous = self.collapsedSyntaxFoldHeaders.compactMap { self.availableSyntaxFolds[$0] }.sorted { $0.lowerBound < $1.lowerBound }
                self.availableSyntaxFolds = mapped
                self.collapsedSyntaxFoldHeaders.formIntersection(mapped.keys)
                let current = self.collapsedSyntaxFoldHeaders.compactMap { mapped[$0] }.sorted { $0.lowerBound < $1.lowerBound }
                if previous != current {
                    self.applyCollapsedSyntaxFolds()
                } else {
                    self.gutterView?.needsDisplay = true
                }
            }
        }
    }

    private func applyCollapsedSyntaxFolds(updatePresentation: Bool = true) {
        let ranges = collapsedSyntaxFoldHeaders.compactMap { availableSyntaxFolds[$0] }
        manager.setCollapsedLineRanges(ranges)
        guard updatePresentation else { return }
        inputLayoutRevision = UUID()
        invalidatePresentationControllers()
        noteInputCoordinatesChanged()
        needsDisplay = true
        updateViewport()
    }

    func handleSyntaxFoldingClick(_ event: NSEvent) -> Bool {
        guard displayConfiguration.isCodeFoldingEnabled, let window, event.window === window else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let x = point.x - (enclosingScrollView?.contentView.bounds.minX ?? 0)
        guard x >= gutterWidth - foldingGutterWidth, x < gutterWidth,
              let line = manager.line(containingYOffset: point.y), availableSyntaxFolds[line.index] != nil else { return false }
        return toggleSyntaxFold(atRow: line.index)
    }

    func gutterForegroundColor(for line: DocumentLineNode) -> NSColor {
        isSelected(line) && emphasizesSelectedLineNumbers
            ? displayConfiguration.selectedLineNumberColor : displayConfiguration.lineNumberColor
    }

    private func drawFoldIndicator(row: Int, y: CGFloat, height: CGFloat, in context: CGContext) {
        guard row != snapshotOmittedFoldIndicatorRow else {
            return
        }
        let center = CGPoint(x: gutterWidth - foldingGutterWidth / 2, y: y + height / 2)
        SyntaxFoldIndicator.draw(at: center, collapsed: collapsedSyntaxFoldHeaders.contains(row),
                                 color: gutterForegroundColor(for: manager.line(atRow: row)), in: context)
    }

    private var effectiveTextWidth: CGFloat {
        let available = max(1, layoutWidth - horizontalTextInset - horizontalTextPadding)
        guard displayConfiguration.isLineWrappingEnabled else { return available }
        guard let column = displayConfiguration.maximumContentWidthColumn, column > 0 else { return available }
        return min(available, CGFloat(column) * safeCharacterWidth)
    }

    private func documentFrameSize(for clip: NSClipView) -> NSSize {
        let baseWidth = displayConfiguration.isLineWrappingEnabled ? layoutWidth : max(layoutWidth, measuredUnwrappedContentWidth + horizontalTextPadding + max(2, displayConfiguration.usesBlockCaret ? safeCharacterWidth : 0))
        let viewportHeight = max(1, unobscuredContentViewport(clip.bounds).height)
        let baseHeight = max(viewportHeight, manager.contentHeight)
        let horizontalScrollable = max(0, baseWidth - clip.bounds.width)
        let verticalScrollable = max(0, baseHeight - viewportHeight)
        return NSSize(
            width: baseWidth + horizontalScrollable * safeOverscrollFactor(displayConfiguration.horizontalOverscrollFactor),
            height: max(foldingMinimumFrameHeight ?? 0,
                        baseHeight + verticalScrollable * safeOverscrollFactor(displayConfiguration.verticalOverscrollFactor))
        )
    }

    /// Measures unwrapped logical lines in bounded main-thread batches. The
    /// horizontal extent grows monotonically for one content/configuration
    /// generation, while edits or wrapping changes cancel stale work.
    private func scheduleUnwrappedWidthMeasurementIfNeeded() {
        guard !isRetired, !displayConfiguration.isLineWrappingEnabled else { return }
        let generation = unwrappedWidthMeasurementGeneration
        measureUnwrappedWidths(startingAt: 0, maximum: measuredUnwrappedContentWidth, generation: generation)
    }

    private func measureUnwrappedWidths(startingAt row: Int, maximum: CGFloat, generation: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isRetired,
                  !self.displayConfiguration.isLineWrappingEnabled,
                  self.unwrappedWidthMeasurementGeneration == generation else { return }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.008
            var row = row
            var maximum = maximum
            while row < self.manager.lineCount && ProcessInfo.processInfo.systemUptime < deadline {
                let line = self.manager.line(atRow: row)
                let range = NSRange(location: line.location, length: line.data.totalLength)
                guard range.location >= 0, range.length >= 0,
                      range.location <= self.snapshot.length,
                      range.length <= self.snapshot.length - range.location else { return }
                let attributed = self.presentationAttributedSubstring(from: range)
                let coreTextLine = CTLineCreateWithAttributedString(attributed)
                let width = CGFloat(CTLineGetTypographicBounds(coreTextLine, nil, nil, nil))
                if width.isFinite { maximum = max(maximum, self.horizontalTextInset + ceil(width)) }
                row += 1
            }
            guard self.unwrappedWidthMeasurementGeneration == generation else { return }
            if maximum > self.measuredUnwrappedContentWidth {
                self.measuredUnwrappedContentWidth = maximum
                self.updateDocumentFrameSize()
            }
            if row < self.manager.lineCount {
                self.measureUnwrappedWidths(startingAt: row, maximum: maximum, generation: generation)
            }
        }
    }

    private func updateDocumentFrameSize() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let size = documentFrameSize(for: clip)
        if frame.size != size { setFrameSize(size) }
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private func trimControllers(keeping visible: Set<DocumentLineNodeID>) {
        while controllers.count > max(cacheLimit, visible.count),
              let index = controllerOrder.firstIndex(where: { !visible.contains($0) }) {
            let id = controllerOrder.remove(at: index)
            controllers.removeValue(forKey: id)
        }
    }
}
#endif
