import Observation
import SailAPI
import SailChat
import SailDesign
import SailTouchLook
import SwiftUI
import UIKit

/// The composer's field and what it tells the screen: the text view and its storage, the edits that are more than an edit (a mark
/// typed that makes a style, Return and Backspace in a list, a mention that is one unit), and what the screen draws of it (whether
/// there are words, how tall the field is, which `@` is being typed). The text view holds the words; this holds nothing a draft
/// is not made of, so a thread's draft is its ``markdown``.
@MainActor @Observable
final class ComposerController: NSObject, UITextViewDelegate {
    @ObservationIgnored let textView = ComposerTextView()
    @ObservationIgnored private var dress: ComposerDress
    private(set) var hasWords = false
    /// No character and a plain paragraph: only then does the placeholder stand in the field.
    private(set) var isBlank = true
    private(set) var height = 0.0
    /// The box's measures, which the one line's height (a bar, scaled with the text) and the text's line give.
    private(set) var metrics: ComposerMetrics
    /// The `@` being typed, and what follows it.
    private(set) var query: ComposerEditing.Query?
    private(set) var tooLong: String?

    var look: Look {
        didSet { if look != oldValue { redress() } }
    }

    /// Called after every change of the words: what a draft is kept from.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onSend: (() -> Void)? {
        didSet { textView.onSend = onSend }
    }

    /// The edit about to be made: where it starts, how long what replaces the range is, and the kind the paragraph is where it starts.
    @ObservationIgnored private var pending: (location: Int, length: Int, kind: ComposedText.Kind, replacement: String)?
    @ObservationIgnored private var settling = false
    /// The words typed next were just set to no style: the selection moves a mark's edit made are not a person's, and leave them.
    @ObservationIgnored private var holdingTyping = false

    /// How many composers have been made: a test counts that a screen making its view again makes no new one.
    nonisolated(unsafe) static var made = 0

    init(look: Look) {
        Self.made += 1
        self.look = look
        dress = ComposerDress(look: look)
        metrics = ComposerMetrics(lineHeight: dress.lineHeight, oneLine: Look.Size.bar)
        super.init()
        textView.delegate = self
        // The width comes in the middle of a layout pass, which is no time to change what the layout is made from.
        textView.onWidth = { [weak self] _ in DispatchQueue.main.async { self?.measure(animated: false) } }
        textView.onBackspaceAtStart = { [weak self] in self?.backspaceAtStart() ?? false }
        textView.layout.look = look
        textView.layout.dress = dress
        textView.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: ComposerTextView, _) in
            self?.redress(sizeChanged: true)
        }
        height = metrics.oneLine
        fit()
        textView.typingAttributes = dress.typing(.paragraph, after: nil)
    }

    // MARK: What it holds

    private var storage: NSTextStorage {
        textView.textStorage
    }

    /// What the person composed.
    var composed: ComposedText {
        ComposerStyle.composed(storage, last: textView.lastKind)
    }

    /// What is sent: the words as Markdown, a mention written as its member's id, a reference as its label's words.
    var markdown: String {
        composed.markdown
    }

    /// What a draft is kept as: ``markdown``, but each reference as the link a draft keeps it by (``ComposerDraft``).
    var draft: String {
        ComposerDraft.written(storage, last: textView.lastKind)
    }

    /// What a send refers to: each thing standing in the words, once, in the order they first stand, at most ``MessageRef/most``.
    var references: [MessageRef] {
        ComposerReference.sent(ComposerEditing.references(in: storage))
    }

    /// Whether the words refer to as many things as a message may: a reference to another is refused.
    var referencesFull: Bool {
        references.count >= MessageRef.most
    }

    /// `markdown` in place of what the field held, the caret at its end, a mention's id named by `name` shown as the member's
    /// words; a token no member is named by stays as written; a reference a draft kept stands as the reference.
    func load(markdown: String, name: (String) -> String?) {
        let read = ComposerDraft.composed(markdown, name: name)
        let styled = ComposerStyle.styled(read.text, references: read.references)
        // What was written before is no more: a step of undo holds the words and the places of a field that is gone (after a send, or
        // for another thread), so none outlives a replacement from outside.
        textView.history.removeAllActions()
        settling = true
        storage.setAttributedString(styled.text)
        textView.lastKind = styled.last
        textView.selectedRange = NSRange(location: storage.length, length: 0)
        settling = false
        settle()
    }

    func clear() {
        load(markdown: "", name: { _ in nil })
    }

    /// The height of the box at rest, which the screen scales with the text size; the words are centred in it.
    func setOneLine(_ oneLine: Double) {
        guard oneLine != metrics.oneLine else { return }
        metrics.oneLine = oneLine
        fit()
        measure(animated: false)
    }

    /// The room over and under the words that centres one line in the box.
    private func fit() {
        textView.textContainerInset = UIEdgeInsets(top: metrics.inset, left: 0, bottom: metrics.inset, right: 0)
    }

    func focus() {
        textView.becomeFirstResponder()
    }

    /// Takes the keyboard as soon as the field can: at once where it stands in a window, else as it is put in one (a sheet, a page
    /// still on its way to the screen). Nothing waits on a clock.
    func focusOnceShown() {
        textView.takesKeysOnceShown = true
    }

    func unfocus() {
        textView.resignFirstResponder()
    }

    // MARK: Undo

    /// The words, their styles, the caret and what the empty last paragraph is: all a step of undo puts back.
    struct Snapshot: @unchecked Sendable {
        let text: NSAttributedString
        let selection: NSRange
        let last: ComposedText.Kind
    }

    func snapshot() -> Snapshot {
        Snapshot(text: NSAttributedString(attributedString: storage), selection: textView.selectedRange, last: textView.lastKind)
    }

    /// An edit of the composer's own, `body`, as one step of undo (shake or Command Z) called `name`: the words as they were before
    /// it come back, and redo brings it again.
    func edit(_ name: String, from before: Snapshot? = nil, _ body: () -> Void) {
        let before = before ?? snapshot()
        body()
        let history = textView.history
        history.beginUndoGrouping()
        history.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restore(before, as: name, redo: target.snapshot()) }
        }
        history.setActionName(name)
        history.endUndoGrouping()
    }

    private func restore(_ snapshot: Snapshot, as name: String, redo: Snapshot) {
        let history = textView.history
        history.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restore(redo, as: name, redo: target.snapshot()) }
        }
        history.setActionName(name)
        pending = nil
        settling = true
        storage.setAttributedString(snapshot.text)
        textView.lastKind = snapshot.last
        textView.selectedRange = snapshot.selection
        settling = false
        settle()
    }

    // MARK: Mentions

    /// Puts the member where the `@` being typed stands.
    func insertMention(id: String, name: String) {
        guard let query else { return }
        edit("Mention") {
            let caret = ComposerEditing.insertMention(id: id, name: name, replacing: query, in: storage)
            settling = true
            textView.selectedRange = NSRange(location: caret, length: 0)
            settling = false
            settle()
        }
    }

    /// Puts `reference` where the `@` being typed stands; refused (false) while nothing is typed after an `@`, and while the words
    /// refer to as many things as a message may and this is not one of them.
    @discardableResult
    func insertReference(_ reference: ComposerReference) -> Bool {
        guard let query else { return false }
        let standing = ComposerEditing.references(in: storage)
        guard !referencesFull || standing.contains(where: { $0.same(as: reference) }) else { return false }
        edit("Reference") {
            let caret = ComposerEditing.insertReference(reference, replacing: query, in: storage)
            settling = true
            textView.selectedRange = NSRange(location: caret, length: 0)
            settling = false
            settle()
        }
        return true
    }

    /// The `@` button: an `@` at the caret, started a word.
    func typeAt() {
        focus()
        let before = textView.selectedRange.location > 0 ? (storage.string as NSString).substring(with: NSRange(location: textView.selectedRange.location - 1, length: 1)) : " "
        textView.insertText(before.allSatisfy(\.isWhitespace) ? "@" : " @")
    }

    // MARK: Editing

    func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !settling, textView.markedTextRange == nil else { return true }
        let widened = ComposerEditing.widened(range, over: storage)
        if widened != range {
            replace(widened, with: text)
            return false
        }
        let kind = ComposerEditing.kind(at: range.location, in: storage, last: textView.lastKind)
        if text == "\n", range.length == 0, kind != .paragraph, paragraphIsEmpty(at: range.location) {
            // Return on an empty item, quote or code line ends it.
            setKind(.paragraph, atParagraphAt: range.location)
            return false
        }
        pending = (range.location, (text as NSString).length, kind, text)
        return true
    }

    func textViewDidChange(_: UITextView) {
        guard !settling else { return }
        edited()
    }

    func textViewDidChangeSelection(_: UITextView) {
        guard !settling else { return }
        var selected = textView.selectedRange
        var widened = selected
        if selected.length == 0, let mention = ComposerEditing.inside(selected.location, of: storage) {
            let nearer = selected.location - mention.location < NSMaxRange(mention) - selected.location ? mention.location : NSMaxRange(mention)
            widened = NSRange(location: nearer, length: 0)
        } else if selected.length > 0 {
            widened = ComposerEditing.widened(selected, over: storage)
        }
        if widened != selected {
            selected = widened
            settling = true
            textView.selectedRange = selected
            settling = false
        }
        if !holdingTyping { typing() }
        publishQuery()
    }

    private func holdTyping() {
        holdingTyping = true
        DispatchQueue.main.async { [weak self] in self?.holdingTyping = false }
    }

    /// An edit of the characters is whole: the paragraphs it touched take their kind, the mentions it cut are no more, a mark typed
    /// makes its style, and the paragraphs are dressed.
    private func edited() {
        settling = true
        defer { settling = false }
        let edit = pending
        pending = nil
        if let edit, storage.length > 0 {
            ComposerEditing.set(edit.kind, over: NSRange(location: min(edit.location, storage.length), length: min(edit.length, storage.length - min(edit.location, storage.length))), in: storage)
        }
        if let edit, ComposerStyle.endsEmpty(storage.string as NSString) { textView.lastKind = edit.kind }
        // While an input method composes, its marked words are its own: a mention beside them is looked at once they are made.
        if textView.markedTextRange == nil { ComposerEditing.normalizeMentions(storage) }
        let typed = edit?.replacement.utf16.count == 1 ? snapshot() : nil
        if let edit, let typed, textView.markedTextRange == nil,
           let applied = ComposerEditing.shorthand(storage, caret: textView.selectedRange.location, typed: edit.replacement) {
            // One undo puts the marks back as they were typed.
            let history = textView.history
            history.beginUndoGrouping()
            history.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { target.restore(typed, as: "Format", redo: target.snapshot()) }
            }
            history.setActionName("Format")
            history.endUndoGrouping()
            textView.selectedRange = NSRange(location: applied.caret, length: 0)
            if let kind = applied.kind, storage.length == 0 || ComposerStyle.endsEmpty(storage.string as NSString) { textView.lastKind = kind }
            dressAll()
            textView.typingAttributes = dress.typing(applied.kind ?? kindAtCaret, after: previousKind())
            holdTyping()
        } else {
            dressAll()
            typing()
        }
        publish()
    }

    /// Replaces `range` with plain `text` as an edit of its own (the text view is not asked), the caret after it.
    private func replace(_ range: NSRange, with text: String) {
        let kind = ComposerEditing.kind(at: range.location, in: storage, last: textView.lastKind)
        edit(text.isEmpty ? "Delete mention" : "Typing") {
            settling = true
            storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: [ComposerStyle.kind: kind.boxed]))
            textView.selectedRange = NSRange(location: range.location + (text as NSString).length, length: 0)
            settling = false
            settle()
        }
    }

    /// An edit the text view did not make: normalises and dresses, as after its own.
    private func settle() {
        settling = true
        defer { settling = false }
        ComposerEditing.normalizeMentions(storage)
        dressAll()
        typing()
        publish()
    }

    private func paragraphIsEmpty(at index: Int) -> Bool {
        let string = storage.string as NSString
        return index >= string.length ? ComposerStyle.endsEmpty(string) : ComposerStyle.paragraph(of: string, at: index).words.length == 0
    }

    /// The paragraph at `index` is of `kind` now.
    func setKind(_ kind: ComposedText.Kind, atParagraphAt index: Int) {
        edit(kind == .paragraph ? "End list" : "Format") {
            settling = true
            defer { settling = false }
            let string = storage.string as NSString
            if index >= string.length || ComposerStyle.paragraph(of: string, at: index).whole.length == 0 {
                textView.lastKind = kind
            } else {
                ComposerEditing.set(kind, over: NSRange(location: index, length: 0), in: storage)
                if ComposerStyle.endsEmpty(string), NSMaxRange(ComposerStyle.paragraph(of: string, at: index).whole) == string.length { textView.lastKind = kind }
            }
            dressAll()
            typing()
            publish()
        }
    }

    /// Backspace at the start of a list item, a quote or a code line makes it a paragraph before it joins the line above.
    private func backspaceAtStart() -> Bool {
        let at = textView.selectedRange.location
        let string = storage.string as NSString
        let start = at >= string.length ? string.length : ComposerStyle.paragraph(of: string, at: at).whole.location
        guard at == start || (at == string.length && ComposerStyle.endsEmpty(string)) else { return false }
        let kind = ComposerEditing.kind(at: at, in: storage, last: textView.lastKind)
        guard kind != .paragraph else { return false }
        setKind(.paragraph, atParagraphAt: at)
        return true
    }

    // MARK: What it looks like

    private var kindAtCaret: ComposedText.Kind {
        ComposerEditing.kind(at: textView.selectedRange.location, in: storage, last: textView.lastKind)
    }

    /// The kind of the paragraph before the caret's, nil for the text's first.
    private func previousKind() -> ComposedText.Kind? {
        let string = storage.string as NSString
        let at = min(textView.selectedRange.location, string.length)
        let start = at >= string.length && ComposerStyle.endsEmpty(string) ? string.length : ComposerStyle.paragraph(of: string, at: at).whole.location
        guard start > 0 else { return nil }
        return ComposerStyle.kind(storage.attributes(at: start - 1, effectiveRange: nil))
    }

    private func dressAll() {
        dress.look = look
        dress.dress(storage, lastKind: textView.lastKind, keepingUnderlines: textView.markedTextRange != nil)
        textView.layout.dress = dress
        textView.layout.look = look
        textView.layout.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
        textView.setNeedsDisplay()
    }

    /// The words typed next: in the style of the word before the caret, in the paragraph the caret is in.
    private func typing() {
        let at = textView.selectedRange.location
        var inline = ComposerStyle.Inline()
        let string = storage.string as NSString
        if at > 0, at <= string.length, ComposerStyle.paragraph(of: string, at: at - 1).words.location < at, !(string.character(at: at - 1) == 10) {
            let attributes = storage.attributes(at: at - 1, effectiveRange: nil)
            if attributes[ComposerStyle.mention] == nil { inline = ComposerStyle.Inline(attributes) }
            inline.link = nil
        }
        textView.typingAttributes = dress.typing(kindAtCaret, inline: inline, after: previousKind())
    }

    private func redress(sizeChanged: Bool = false) {
        if sizeChanged {
            dress = ComposerDress(look: look, traits: textView.traitCollection)
            metrics.lineHeight = dress.lineHeight
            fit()
        }
        settling = true
        dressAll()
        typing()
        settling = false
        measure(animated: false)
    }

    // MARK: What the screen draws

    private func publish() {
        hasWords = ComposerBox.hasWords(storage.string)
        isBlank = storage.length == 0 && textView.lastKind == .paragraph
        tooLong = ComposerBox.tooLong(markdown.utf16.count)
        publishQuery()
        measure(animated: true)
        onChange?()
    }

    private func publishQuery() {
        let selected = textView.selectedRange
        let next = selected.length == 0 && textView.markedTextRange == nil && kindAtCaret != .code ? ComposerEditing.query(in: storage, caret: selected.location) : nil
        if next != query { query = next }
    }

    /// The field's height: its text's, the least one line, the most ``ComposerMetrics/tallest`` lines, past which it scrolls.
    func measure(animated: Bool) {
        let width = textView.bounds.width
        guard width > 0, let container = textView.textContainer as NSTextContainer? else { return }
        let layout = textView.layout
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))
        layout.ensureLayout(for: container)
        let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentTextContainer != nil ? layout.extraLineFragmentRect.maxY : 0)
        let fitted = metrics.fit(used)
        textView.isScrollEnabled = fitted.scrolls
        guard abs(fitted.height - height) > 0.5 else { return }
        if animated {
            TouchMotion.moved(Look.Timing.panel, reduced: UIAccessibility.isReduceMotionEnabled) { height = fitted.height }
        } else {
            height = fitted.height
        }
    }
}
