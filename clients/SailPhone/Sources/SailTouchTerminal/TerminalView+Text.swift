import SailSurface
import SailVT
import UIKit

/// A place in the text an input method is composing, counted in UTF-16 as UIKit counts.
final class ComposedPlace: UITextPosition {
    let offset: Int

    init(_ offset: Int) {
        self.offset = offset
    }
}

/// A run of the text an input method is composing.
final class ComposedRange: UITextRange {
    let from: ComposedPlace, to: ComposedPlace

    init(_ from: Int, _ to: Int) {
        self.from = ComposedPlace(min(from, to))
        self.to = ComposedPlace(max(from, to))
    }

    override var start: UITextPosition {
        from
    }

    override var end: UITextPosition {
        to
    }

    override var isEmpty: Bool {
        from.offset == to.offset
    }
}

/// The phone's keyboard and its input methods. A terminal keeps no text of its own to edit: all
/// the text system is given to work on is what an input method is composing, drawn at the cursor
/// and never sent until it is committed, once (V4). What the keyboard inserts and erases goes
/// through the kit's ``TouchTyping`` to the screen's encoder. The keyboard corrects nothing,
/// capitalises nothing and swaps no quote or dash: a command is typed as it is.
extension TerminalView: UITextInput {
    public var hasText: Bool {
        true
    }

    public func insertText(_ text: String) {
        let wasComposing = composition.isComposing
        composition.unmark()
        strike(typing.typed(text))
        if wasComposing { needFrame() }
    }

    public func deleteBackward() {
        guard !composition.isComposing else {
            composition.mark(String(composition.marked.dropLast()))
            return needFrame()
        }
        strike([typing.erased()])
    }

    public func setMarkedText(_ markedText: String?, selectedRange _: NSRange) {
        composition.mark(markedText ?? "")
        needFrame()
    }

    /// The keyboard keeps what was composed: sent once, as it stands.
    public func unmarkText() {
        let kept = composition.committed()
        guard !kept.isEmpty else { return }
        strike(typing.typed(kept))
        needFrame()
    }

    public func text(in range: UITextRange) -> String? {
        guard let range = range as? ComposedRange else { return nil }
        let marked = Array(composition.marked.utf16), from = min(range.from.offset, marked.count), to = min(range.to.offset, marked.count)
        return String(utf16CodeUnits: Array(marked[from ..< to]), count: to - from)
    }

    /// The keyboard replacing what it composed is the composition going on; anything else it
    /// would replace is text the terminal never kept.
    public func replace(_ range: UITextRange, withText text: String) {
        guard composition.isComposing, let range = range as? ComposedRange else { return insertText(text) }
        var marked = Array(composition.marked.utf16)
        let from = min(range.from.offset, marked.count), to = min(range.to.offset, marked.count)
        marked.replaceSubrange(from ..< to, with: Array(text.utf16))
        composition.mark(String(utf16CodeUnits: marked, count: marked.count))
        needFrame()
    }

    public var selectedTextRange: UITextRange? {
        get { ComposedRange(composedLength, composedLength) }
        set {}
    }

    public var markedTextRange: UITextRange? {
        composition.isComposing ? ComposedRange(0, composedLength) : nil
    }

    public var markedTextStyle: [NSAttributedString.Key: Any]? {
        get { nil }
        set {}
    }

    public var beginningOfDocument: UITextPosition {
        ComposedPlace(0)
    }

    public var endOfDocument: UITextPosition {
        ComposedPlace(composedLength)
    }

    private var composedLength: Int {
        composition.marked.utf16.count
    }

    public func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let from = fromPosition as? ComposedPlace, let to = toPosition as? ComposedPlace else { return nil }
        return ComposedRange(from.offset, to.offset)
    }

    public func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let place = position as? ComposedPlace, (0 ... composedLength).contains(place.offset + offset) else { return nil }
        return ComposedPlace(place.offset + offset)
    }

    public func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        self.position(from: position, offset: direction == .left || direction == .up ? -offset : offset)
    }

    public func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let first = (position as? ComposedPlace)?.offset ?? 0, second = (other as? ComposedPlace)?.offset ?? 0
        return first < second ? .orderedAscending : first > second ? .orderedDescending : .orderedSame
    }

    public func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        ((toPosition as? ComposedPlace)?.offset ?? 0) - ((from as? ComposedPlace)?.offset ?? 0)
    }

    public var inputDelegate: (any UITextInputDelegate)? {
        get { textDelegate }
        set { textDelegate = newValue }
    }

    public var tokenizer: any UITextInputTokenizer {
        words
    }

    public func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    public func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let place = position as? ComposedPlace else { return nil }
        return direction == .left || direction == .up ? ComposedRange(0, place.offset) : ComposedRange(place.offset, composedLength)
    }

    public func baseWritingDirection(for _: UITextPosition, in _: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    public func setBaseWritingDirection(_: NSWritingDirection, for _: UITextRange) {}

    /// The cursor's cell: where the input method puts what it offers.
    public func firstRect(for _: UITextRange) -> CGRect {
        cursorRect
    }

    public func caretRect(for _: UITextPosition) -> CGRect {
        cursorRect
    }

    public func selectionRects(for _: UITextRange) -> [UITextSelectionRect] {
        []
    }

    public func closestPosition(to _: CGPoint) -> UITextPosition? {
        endOfDocument
    }

    public func closestPosition(to _: CGPoint, within range: UITextRange) -> UITextPosition? {
        range.end
    }

    public func characterRange(at _: CGPoint) -> UITextRange? {
        nil
    }

    public var autocorrectionType: UITextAutocorrectionType {
        get { .no }
        set {}
    }

    public var autocapitalizationType: UITextAutocapitalizationType {
        get { .none }
        set {}
    }

    public var spellCheckingType: UITextSpellCheckingType {
        get { .no }
        set {}
    }

    public var smartQuotesType: UITextSmartQuotesType {
        get { .no }
        set {}
    }

    public var smartDashesType: UITextSmartDashesType {
        get { .no }
        set {}
    }

    public var smartInsertDeleteType: UITextSmartInsertDeleteType {
        get { .no }
        set {}
    }

    public var inlinePredictionType: UITextInlinePredictionType {
        get { .no }
        set {}
    }

    /// The cursor's cell in the view's points, the top-left cell when the cursor is out of view.
    public var cursorRect: CGRect {
        let scale = metrics.scale, origin = metrics.origin(of: cursor ?? CellPoint(x: 0, y: 0))
        return CGRect(x: Double(origin.x) / scale, y: Double(origin.y) / scale, width: Double(metrics.width) / scale, height: Double(metrics.height) / scale)
    }
}

