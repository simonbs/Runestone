#if canImport(AppKit)
import AppKit

/// Internal state for prepared AppKit text input. The session exclusively owns
/// content changes to its view; callers must not mutate the view independently.
/// It does not implement NSTextInputClient, undo, selection drawing, or input
/// method geometry and must not be exposed as an interactive editor on its own.
///
/// `contentDidChange` is synchronous and receives a copied attributed snapshot
/// after a successful text or attribute mutation and after state is updated.
/// Attribute values are not deep-copied. Replacing a range with identical
/// attributed content and changing only selection or marked state do not notify.
/// In prepared sessions, marked edits are provisional and only a committed
/// composition can produce an accepted-content callback.
/// Reentrant session operations are rejected until the callback returns. A
/// external content update makes the session reject operations until refresh.
/// As with the underlying view, attribute values must be treated as immutable.
final class DocumentInputSession {
    /// A prepared change owns a reservation of the canonical document state.
    /// `publish` must only install already validated canonical state. It must
    /// not fail, call out, notify observers, or enter an event loop. `finish`
    /// performs undo registration, synchronization and notifications after the
    /// view has laid out; it must not mutate this session or its view directly.
    /// Undo belongs to the document owner: register at most one logical undo
    /// action for the accepted edit, and close any owned group before returning.
    /// No group may remain open across provisional composition events. The owner
    /// must guard save/undo decisions until edited-state publication is complete.
    enum PublicationConflictPhase {
        case beforeFinish
        case afterFinish
        case afterNotification
    }

    enum UndoBehavior {
        case standalone
        case typing
        case deletion
        case automaticCorrection
    }

    struct PreparedChange {
        let publish: () -> Void
        let finish: () -> Void
        /// Reconciles this ticket without overwriting newer canonical state.
        /// The reservation and session guard remain held during this callback.
        let reconcile: (PublicationConflictPhase) -> Void
        var recordHistory: ((RunestoneInputHistoryEdit) -> Void)?
    }

    /// Prepares a complete candidate without changing observable state.
    /// nil rejects the edit; returned closures must retain any reservation until
    /// consumed or discarded. The owner must serialize document transactions.
    /// The session and canonical document must begin at the same revision.
    /// The owner holds its gate through layout and finish. If this contract is
    /// violated after publication, the prepared ticket's reconciliation must
    /// preserve newer document state and repair the accepted edit's undo history
    /// before releasing its reservation. Session mutation remains guarded.
    typealias PrepareChange = (NSAttributedString) -> PreparedChange?

    private struct Composition {
        let baseline: NSAttributedString
        let selection: InputSelectionState
        let documentRevision: UUID
        // The host supplies committed typing attributes separately from the
        // marked attributed string, whose runs can contain IME decorations.
        let typingAttributes: [NSAttributedString.Key: Any]
        // Mirrors presentation text while excluding transient IME attributes.
        var candidate: NSAttributedString
        // Every provisional edit is confined to this range in candidate coordinates.
        var editedRange: NSRange

        var baselineRange: NSRange {
            NSRange(location: editedRange.location,
                    length: baseline.length - (candidate.length - editedRange.length))
        }
    }

    private enum ChangeKind {
        case ordinary
        case provisional
        case compositionCommit
    }

    private let view: ReadOnlyDocumentView
    private let mutationPermit: ReadOnlyDocumentView.InputMutationPermit?
    private let prepareChange: PrepareChange?
    private let compositionAttributes: (() -> [NSAttributedString.Key: Any])?
    // A side-effect-free, no-callout read that must not enter an event loop.
    // The owner advances it for every canonical content, encoding or metadata
    // replacement before callouts.
    private let documentRevision: (() -> UUID?)?
    private let mutationAuthority: ReadOnlyDocumentView.InputMutationAuthority?
    private var expectedRevision: UUID
    private var installedDocumentRevision: UUID?
    /// The canonical revision paired with the currently installed session state.
    var installedRevisionForInput: UUID? { installedDocumentRevision }
    /// Provisional text must be resolved before the owned view is reused.
    var hasProvisionalComposition: Bool { composition != nil }
    private var isApplyingChange = false

    private var storedSelectionState = InputSelectionState.rangeOnly(NSRange(location: 0, length: 0))
    private var storedSelection: NSRange {
        get { storedSelectionState.range }
        set { storedSelectionState = .rangeOnly(newValue) }
    }
    private var storedMarkedRange: NSRange?
    private var composition: Composition?
    /// The context must disconnect and adopt the canonical document when true.
    /// Queries remain valid so AppKit can safely complete disconnection.
    private(set) var hasDocumentConflict = false
    /// A policy veto before preparation leaves the input session usable.
    var writingToolsEditWasRejected = false
    /// A stale session reports an unavailable selection and no marked range.
    var selectedRange: NSRange { contentMatches ? storedSelection : NSRange(location: NSNotFound, length: 0) }
    var selectionState: InputSelectionState? {
        guard contentMatches else { return nil }
        if let affinity = storedSelectionState.affinity,
           affinity.layoutRevision != view.inputLayoutRevision { return nil }
        return storedSelectionState
    }
    /// Geometry uses the stored identity to distinguish stale affinity from a
    /// genuinely range-only selection; stale identity must not fall back to a
    /// primary caret.
    var selectionStateForGeometry: InputSelectionState? { contentMatches ? storedSelectionState : nil }
    var markedRange: NSRange? { contentMatches ? storedMarkedRange : nil }
    var isStale: Bool { !contentMatches }
    var contentDidChange: ((NSAttributedString) -> Void)?

    init(view: ReadOnlyDocumentView, mutationPermit: ReadOnlyDocumentView.InputMutationPermit? = nil,
         prepareChange: PrepareChange? = nil,
         compositionAttributes: (() -> [NSAttributedString.Key: Any])? = nil,
         initialDocumentRevision: UUID? = nil,
         documentRevision: (() -> UUID?)? = nil) {
        self.view = view
        self.mutationPermit = mutationPermit
        self.prepareChange = prepareChange
        self.compositionAttributes = compositionAttributes
        self.documentRevision = documentRevision
        // Atomic publication is only valid with exclusive view ownership.
        self.mutationAuthority = (prepareChange == nil || (mutationPermit != nil && initialDocumentRevision != nil && documentRevision != nil))
            ? view.bindInputSession(to: mutationPermit) : nil
        self.expectedRevision = view.contentRevision
        // The owner captures this token atomically with the initial view snapshot.
        // The provider must be a side-effect-free read of the current revision.
        self.installedDocumentRevision = initialDocumentRevision
        view.updateDisplaySelection(storedSelectionState)
    }

    /// Silently replaces the document and clears selection and composition.
    /// Call this to adopt a new document or recover after outside mutation.
    /// Prepared sessions reject refresh until document-driven synchronization is available.
    @discardableResult
    func refresh(content: NSAttributedString) -> Bool {
        guard prepareChange == nil, let authority = mutationAuthority, !isApplyingChange,
              let transaction = view.beginInputMutation(with: mutationPermit, authority: authority) else { return false }
        isApplyingChange = true
        defer {
            isApplyingChange = false
            view.endInputMutation(transaction)
        }
        guard view.setContentReturningRevision(content, permit: mutationPermit, transaction: transaction, didCommit: { revision in
            expectedRevision = revision
            storedSelection = NSRange(location: 0, length: 0)
            storedMarkedRange = nil
        }) != nil else { return false }
        view.updateDisplaySelection(storedSelectionState)
        return contentMatches
    }

    /// Replaces provisional or stale presentation from a canonical snapshot.
    /// The caller owns the document reservation and has quiesced all input
    /// clients. No accepted-change callback, canonical write or undo occurs.
    @discardableResult
    func adoptCanonicalSnapshot(
        _ content: NSAttributedString, revision: UUID, selection: NSRange? = nil,
        rebaseSelection: (NSRange, UUID) -> NSRange? = { _, _ in nil }
    ) -> Bool {
        guard prepareChange != nil, let documentRevision = documentRevision,
              documentRevision() == revision, let authority = mutationAuthority,
              !isApplyingChange,
              let transaction = view.beginInputMutation(with: mutationPermit, authority: authority) else { return false }
        isApplyingChange = true
        defer { isApplyingChange = false; view.endInputMutation(transaction) }
        let oldSelection = storedSelectionState
        // A reset can be caused by ordinary focus loss. The old selection is
        // meaningful only when the owner still has exactly the same canonical
        // snapshot and revision; in a provisional composition it belongs to
        // the original baseline, not the temporary marked text.
        let baseline = composition?.baseline ?? view.content
        let candidate = composition?.selection.range ?? storedSelection
        let mayPreserve = !hasDocumentConflict && contentMatches && installedDocumentRevision == revision &&
            (composition == nil || composition?.documentRevision == revision) && baseline.isEqual(to: content) &&
            PreparedInputCommandInterpreter.isValidSelectionRange(candidate, in: content.string as NSString) &&
            contentMatches && documentRevision() == revision
        let historySelection = selection.flatMap { range in
            installedDocumentRevision != revision && PreparedInputCommandInterpreter.isValidSelectionRange(range, in: content.string as NSString)
                ? range : nil
        }
        let rebased = installedDocumentRevision.flatMap { previous in
            previous != revision && historySelection == nil && contentMatches
                ? rebaseSelection(candidate, previous) : nil
        }.flatMap { range in
            PreparedInputCommandInterpreter.isValidSelectionRange(range, in: content.string as NSString) ? range : nil
        }
        let restoredSelection = historySelection ?? rebased ?? (mayPreserve ? candidate : NSRange(location: 0, length: 0))
        guard documentRevision() == revision else { return false }
        let replacement = CanonicalInputReplacement.difference(from: view.content, to: content)
        guard view.replaceContentReturningRevision(in: replacement.range, with: replacement.content, permit: mutationPermit,
                                                    transaction: transaction, didCommit: { viewRevision in
            expectedRevision = viewRevision
            installedDocumentRevision = revision
            storedSelection = restoredSelection
            storedMarkedRange = nil
            composition = nil
            hasDocumentConflict = false
        }) != nil else { return false }
        if oldSelection != storedSelectionState {
            view.updateDisplaySelection(storedSelectionState)
            view.scheduleAccessibilitySelectionChanged()
        }
        if let historySelection {
            view.scrollTextFinderRangeToVisible(historySelection)
        }
        view.noteInputCoordinatesChanged()
        guard contentMatches, documentRevision() == revision else {
            hasDocumentConflict = true
            return false
        }
        return true
    }

    /// Sets a document-relative UTF-16 selection, rejecting invalid ranges.
    @discardableResult
    func setSelection(_ range: NSRange) -> Bool {
        setSelection(.rangeOnly(range))
    }

    @discardableResult
    func setSelection(_ state: InputSelectionState) -> Bool {
        let range = state.range
        guard isCurrent, isValid(range, in: view.manager.stringView.string) else { return false }
        guard (range.length == 0 && state.activeEndpoint == .caret) ||
                (range.length > 0 && state.activeEndpoint != .caret) else { return false }
        guard state.affinity != nil || !InputCaretAffinityGeometry.requiresAffinity(
            at: state.activeLocation, in: view) else { return false }
        if let affinity = state.affinity {
            guard affinity.layoutRevision == view.inputLayoutRevision,
                  state.activeLocation == range.location || state.activeLocation == range.upperBound,
                  InputCaretAffinityGeometry.documentRect(for: InputCaretTarget(
                    location: state.activeLocation, affinity: affinity), in: view) != nil else { return false }
        }
        if storedSelectionState != state {
            storedSelectionState = state
            view.updateDisplaySelection(storedSelectionState)
            view.scheduleAccessibilitySelectionChanged()
            view.noteInputCoordinatesChanged()
        }
        return true
    }

    /// Inserts plain text using caller-supplied attributes. NSNotFound chooses
    /// the marked range when present, otherwise the current selection.
    @discardableResult
    func insertText(_ text: String, replacementRange: NSRange,
                    attributes: [NSAttributedString.Key: Any]) -> Bool {
        insertText(NSAttributedString(string: text, attributes: attributes), replacementRange: replacementRange)
    }

    /// Preserves the supplied attributed runs in an accepted insertion.
    @discardableResult
    func insertText(_ content: NSAttributedString, replacementRange: NSRange, selectedRange: NSRange? = nil,
                    undoBehavior: UndoBehavior = .standalone, isWritingToolsReplacement: Bool = false) -> Bool {
        guard isCurrent, !isWritingToolsReplacement || composition == nil else { return false }
        let range = resolvedReplacementRange(replacementRange)
        let inserted: NSAttributedString
        if let composition = composition {
            inserted = NSAttributedString(string: content.string, attributes: composition.typingAttributes)
        } else {
            inserted = NSAttributedString(attributedString: content)
        }
        let document = view.manager.stringView.string
        guard isValid(range, in: document), inserted.length <= Int.max - (document.length - range.length) else { return false }
        let caret = NSRange(location: range.location + inserted.length, length: 0)
        return apply(range: range, replacement: inserted, selection: selectedRange ?? caret, marked: nil,
                     kind: composition == nil ? .ordinary : .compositionCommit, undoBehavior: undoBehavior,
                     isWritingToolsReplacement: isWritingToolsReplacement)
    }

    /// Replaces the requested document range with marked text. The provided
    /// selection is UTF-16 relative to the new marked text, not the document.
    /// NSNotFound chooses the existing marked range or current selection.
    @discardableResult
    func setMarkedText(_ text: String, selectedRange relativeSelection: NSRange,
                       replacementRange: NSRange, attributes: [NSAttributedString.Key: Any]) -> Bool {
        setMarkedText(NSAttributedString(string: text, attributes: attributes), selectedRange: relativeSelection,
                      replacementRange: replacementRange)
    }

    /// Preserves attributed runs in provisional marked content. Prepared sessions
    /// rebuild committed text using host typing attributes, without IME decoration.
    @discardableResult
    func setMarkedText(_ content: NSAttributedString, selectedRange relativeSelection: NSRange,
                       replacementRange: NSRange) -> Bool {
        guard isCurrent, prepareChange == nil || (compositionAttributes != nil && documentRevision != nil) else { return false }
        let range = resolvedReplacementRange(replacementRange)
        let inserted = NSAttributedString(attributedString: content)
        let document = view.manager.stringView.string
        guard isValid(range, in: document), inserted.length <= Int.max - (document.length - range.length),
              isValid(relativeSelection, in: inserted.string as NSString) else { return false }
        let selection = NSRange(location: range.location + relativeSelection.location, length: relativeSelection.length)
        let marked = inserted.length == 0 ? nil : NSRange(location: range.location, length: inserted.length)
        return apply(range: range, replacement: inserted, selection: selection, marked: marked,
                     kind: prepareChange == nil ? .ordinary : .provisional)
    }

    /// Finalizes a prepared composition; otherwise clears its marked state.
    @discardableResult
    func unmarkText() -> Bool {
        guard isCurrent else { return false }
        if let composition = composition {
            let range = storedMarkedRange ?? NSRange(location: storedSelection.location, length: 0)
            let clean = composition.candidate.attributedSubstring(from: range)
            return apply(range: range, replacement: clean, selection: storedSelection,
                         marked: nil, kind: .compositionCommit)
        }
        if storedMarkedRange != nil {
            storedMarkedRange = nil
            view.noteInputCoordinatesChanged()
        }
        return true
    }

    private var isCurrent: Bool {
        !isApplyingChange && !hasDocumentConflict && contentMatches
    }

    private var contentMatches: Bool {
        mutationAuthority != nil && view.contentRevision == expectedRevision && view.permitsMutation(with: mutationPermit)
    }

    /// Marked text can include a typed prefix, such as the "d" of an inline prediction.
    /// Keep that prefix outside the history change only when it is identical and the rest extends the caret.
    private static func compositionHistoryEdit(
        before: NSString, replacing old: NSRange, after: NSString, committed new: NSRange, selectionBefore: NSRange
    ) -> RunestoneInputTextReplacement {
        let caret = selectionBefore.location
        if selectionBefore.length == 0, old.upperBound == caret, new.length > old.length,
           (0..<old.length).allSatisfy({ before.character(at: old.location + $0) == after.character(at: new.location + $0) }) {
            return RunestoneInputTextReplacement(range: NSRange(location: caret, length: 0), length: new.length - old.length)
        }
        return RunestoneInputTextReplacement(range: old, length: new.length)
    }

    private func resolvedReplacementRange(_ requested: NSRange) -> NSRange {
        requested.location == NSNotFound ? (storedMarkedRange ?? storedSelection) : requested
    }

    /// Discards only the local provisional overlay. The caller must also tell
    /// the input context to discard its conversion session before exposing the
    /// view to more input; context discard can itself synchronously call back.
    @discardableResult
    func cancelComposition() -> Bool {
        guard isCurrent, let baseline = composition, let authority = mutationAuthority,
              let transaction = view.beginInputMutation(with: mutationPermit, authority: authority) else { return false }
        isApplyingChange = true
        defer { isApplyingChange = false; view.endInputMutation(transaction) }
        guard documentIsCurrent(), compositionIsCurrent(baseline) else { return false }
        let restored = restore(baseline, selection: baseline.selection, transaction: transaction)
        return restored && documentIsCurrent() && compositionIsCurrent(baseline)
    }

    private func documentIsCurrent() -> Bool {
        if prepareChange == nil && (installedDocumentRevision == nil || documentRevision == nil) { return true }
        guard let installed = installedDocumentRevision, let documentRevision = documentRevision,
              let current = documentRevision(), current == installed else {
            hasDocumentConflict = true
            return false
        }
        return true
    }

    private func compositionIsCurrent(_ composition: Composition) -> Bool {
        guard let documentRevision = documentRevision,
              documentRevision() == composition.documentRevision else {
            hasDocumentConflict = true
            return false
        }
        return true
    }

    private func restore(_ baseline: Composition, selection: InputSelectionState,
                         transaction: ReadOnlyDocumentView.InputMutationTransaction) -> Bool {
        let oldSelection = storedSelectionState
        let restored = baseline.baseline.attributedSubstring(from: baseline.baselineRange)
        guard view.replaceContentReturningRevision(in: baseline.editedRange, with: restored, permit: mutationPermit,
                                                    transaction: transaction, didCommit: { revision in
            expectedRevision = revision
            storedSelectionState = selection
            storedMarkedRange = nil
            composition = nil
        }) != nil, contentMatches else { return false }
        if oldSelection != storedSelectionState {
            view.updateDisplaySelection(storedSelectionState)
            view.scheduleAccessibilitySelectionChanged()
        }
        view.noteInputCoordinatesChanged()
        return true
    }

    private func apply(range: NSRange, replacement: NSAttributedString,
                       selection: NSRange, marked: NSRange?, kind: ChangeKind = .ordinary,
                       undoBehavior: UndoBehavior = .standalone, isWritingToolsReplacement: Bool = false) -> Bool {
        // Set the guard before invoking the view, whose layout can synchronously
        // deliver AppKit notifications, and retain it through the callback.
        guard let authority = mutationAuthority,
              let transaction = view.beginInputMutation(with: mutationPermit, authority: authority) else { return false }
        isApplyingChange = true
        defer {
            isApplyingChange = false
            view.endInputMutation(transaction)
        }
        guard contentMatches else { return false }
        guard view.allowsWritingToolsEdit(in: range, isSystemReplacement: isWritingToolsReplacement) else {
            writingToolsEditWasRejected = true
            return false
        }
        let previousComposition = composition
        guard prepareChange == nil || documentIsCurrent() else { return false }
        if case .provisional = kind {
            if let existing = composition {
                guard compositionIsCurrent(existing) else { return false }
            } else {
                guard let compositionAttributes = compositionAttributes, let documentRevision = documentRevision else { return false }
                guard let revision = documentRevision() else {
                    hasDocumentConflict = true
                    return false
                }
                let baseline = view.content
                let selection = storedSelectionState
                let attributes = compositionAttributes()
                guard contentMatches, documentIsCurrent(), documentRevision() == revision else {
                    hasDocumentConflict = true
                    return false
                }
                composition = Composition(baseline: baseline, selection: selection, documentRevision: revision,
                                          typingAttributes: attributes, candidate: baseline,
                                          editedRange: NSRange(location: range.location, length: 0))
            }
        }
        let oldSelection = storedSelectionState
        let oldMarked = storedMarkedRange
        var nextComposition = composition
        if case .provisional = kind, var next = nextComposition {
            let candidate = NSMutableAttributedString(attributedString: next.candidate)
            candidate.replaceCharacters(in: range, with: NSAttributedString(string: replacement.string,
                                                                               attributes: next.typingAttributes))
            next.candidate = NSAttributedString(attributedString: candidate)
            next.editedRange = NSUnionRange(next.editedRange, range)
            next.editedRange.length = next.editedRange.length - range.length + replacement.length
            nextComposition = next
        }
        var viewRange = range
        var viewReplacement = replacement
        var prepared: PreparedChange?
        var changesCanonicalText = false
        var committedEdit = RunestoneInputTextReplacement(range: range, length: replacement.length)
        var historyBehavior = undoBehavior
        if case .compositionCommit = kind {
            guard let baseline = composition, let prepareChange = prepareChange,
                  compositionIsCurrent(baseline) else { return false }
            let mutableCandidate = NSMutableAttributedString(attributedString: baseline.candidate)
            mutableCandidate.replaceCharacters(in: range, with: replacement)
            let candidate = NSAttributedString(attributedString: mutableCandidate)
            if candidate.string.utf16.elementsEqual(baseline.baseline.string.utf16) {
                let restored = restore(baseline, selection: .rangeOnly(selection), transaction: transaction)
                return restored && documentIsCurrent() && compositionIsCurrent(baseline)
            }
            let accepted = prepareChange(candidate)
            guard contentMatches, documentIsCurrent(), compositionIsCurrent(baseline) else { return false }
            guard let accepted = accepted else {
                // Rejecting a final candidate abandons the entire overlay;
                // no canonical publication or accepted callback occurs.
                _ = restore(baseline, selection: baseline.selection, transaction: transaction)
                _ = documentIsCurrent()
                return false
            }
            prepared = accepted
            changesCanonicalText = true // Equal-to-baseline text returned above.
            // Every earlier marked run must be cleaned, including portions no
            // longer covered by the latest mark.
            viewRange = NSUnionRange(baseline.editedRange, range)
            let committedRange = NSRange(location: viewRange.location, length: viewRange.length - range.length + replacement.length)
            viewReplacement = candidate.attributedSubstring(from: committedRange)
            let originalRange = NSRange(location: viewRange.location, length: viewRange.length + baseline.baseline.length - baseline.candidate.length)
            committedEdit = Self.compositionHistoryEdit(
                before: baseline.baseline.string as NSString, replacing: originalRange,
                after: candidate.string as NSString, committed: committedRange, selectionBefore: baseline.selection.range
            )
            historyBehavior = selection == NSRange(location: committedRange.upperBound, length: 0) ? .typing : .deletion
        }
        let previous = view.attributedContent(in: viewRange)
        let didChange = !previous.isEqual(to: viewReplacement)
        if case .ordinary = kind, didChange, let prepareChange = prepareChange {
            let candidate = view.candidateContent(replacing: range, with: replacement)
            let accepted = prepareChange(candidate)
            guard contentMatches, documentIsCurrent(), let accepted = accepted else { return false }
            prepared = accepted
            changesCanonicalText = !candidate.string.utf16.elementsEqual((view.manager.stringView.string as String).utf16)
        }
        if didChange || prepared != nil {
            guard view.replaceContentReturningRevision(in: viewRange, with: viewReplacement, permit: mutationPermit, transaction: transaction, didCommit: { revision in
                expectedRevision = revision
                storedSelection = selection
                storedMarkedRange = marked
                if case .compositionCommit = kind { composition = nil }
                else if case .provisional = kind { composition = nextComposition }
                let previousDocumentRevision = installedDocumentRevision
                prepared?.publish()
                if prepared != nil, let documentRevision = documentRevision {
                    guard let publishedRevision = documentRevision() else {
                        installedDocumentRevision = nil
                        hasDocumentConflict = true
                        return
                    }
                    if changesCanonicalText && publishedRevision == previousDocumentRevision {
                        hasDocumentConflict = true
                    }
                    installedDocumentRevision = publishedRevision
                }
            }) != nil else {
                composition = previousComposition
                return false
            }
            // Layout may synchronously notify an outside observer that replaces
            // the document. Never adopt that observer's revision as our own.
            guard contentMatches else {
                if let prepared = prepared { prepared.reconcile(.beforeFinish); return true }
                return false
            }
        } else {
            storedSelection = selection
            storedMarkedRange = marked
            if case .provisional = kind { composition = nextComposition }
        }
        if oldSelection != storedSelectionState {
            view.updateDisplaySelection(storedSelectionState)
            view.scheduleAccessibilitySelectionChanged()
        }
        // An IME can start or finish an empty provisional composition without
        // changing the selected range. It must still invalidate keyboard anchors.
        if case .provisional = kind { view.invalidateInputSelectionTracking() }
        if case .compositionCommit = kind { view.invalidateInputSelectionTracking() }
        if didChange || oldSelection != storedSelectionState || oldMarked != storedMarkedRange {
            view.noteInputCoordinatesChanged()
        }
        // A document owner must hold its reservation through finish. If it
        // nevertheless changes during layout, do not register undo out of order;
        // hand the already-published conflict to the owner's reconciliation path.
        if prepared != nil && (!contentMatches || hasDocumentConflict || !documentIsCurrent()) {
            prepared?.reconcile(.beforeFinish)
            return true
        }
        if changesCanonicalText {
            let selectionBefore = previousComposition?.selection.range ?? oldSelection.range
            let redoSelection = historyBehavior == .automaticCorrection
                ? NSRange(location: range.location + replacement.length, length: 0) : selection
            prepared?.recordHistory?(RunestoneInputHistoryEdit(
                replacementRange: committedEdit.range, replacementLength: committedEdit.length,
                selectionBefore: selectionBefore, selectionAfter: selection,
                undoSelection: historyBehavior == .standalone ? selectionBefore : committedEdit.range,
                redoSelection: redoSelection, coalescesTyping: historyBehavior == .typing
            ))
        }
        prepared?.finish()
        if prepared != nil && (!contentMatches || hasDocumentConflict || !documentIsCurrent()) {
            prepared?.reconcile(.afterFinish)
            return true
        }
        if case .provisional = kind {
            guard let composition = composition else { return false }
            return documentIsCurrent() && compositionIsCurrent(composition)
        }
        if didChange || prepared != nil, let contentDidChange = contentDidChange { contentDidChange(view.snapshotForInputSession()) }
        if prepared != nil && (!contentMatches || hasDocumentConflict || !documentIsCurrent()) {
            prepared?.reconcile(.afterNotification)
        }
        return true
    }

    private func isValid(_ range: NSRange, in text: NSString) -> Bool {
        guard range.location >= 0, range.length >= 0, range.location <= text.length,
              range.length <= text.length - range.location else { return false }
        return isScalarBoundary(range.location, in: text) && isScalarBoundary(range.location + range.length, in: text)
    }

    private func isScalarBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset > 0 && offset < text.length else { return true }
        let previous = text.character(at: offset - 1)
        let next = text.character(at: offset)
        return !(0xD800...0xDBFF).contains(previous) || !(0xDC00...0xDFFF).contains(next)
    }
}
#endif
