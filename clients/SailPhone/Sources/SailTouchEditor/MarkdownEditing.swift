import Foundation
import Observation
import SailDesign
import SailPanels
import SailTouchLook
import UIKit

/// What the formatting bar does: a text style, an inline style or a list toggled (or, in Markdown text, its marks put in), the link
/// sheet asked, or the keyboard put away.
public enum MarkdownBarAct: Equatable {
    case style(MarkdownStyle)
    case bold, italic, bullets, checklist, link, code, heading
    case dismiss
}

/// The link sheet's question: the words it links, where they stand, the address they link to now (empty for a new link), and
/// whether it may be changed here.
public struct MarkdownLinkAsk: Identifiable, Equatable {
    public let id = UUID()
    let selection: NSRange
    let words: String
    let address: String
    /// The address may be changed here: an inline link's, or a new link's; a reference link's is shown, not changed.
    let editable: Bool
}

/// One Markdown file being edited, rich or as its Markdown text, in one text view whose text IS the file: the editor never prints a
/// tree back, so nothing the person did not touch changes (``MarkdownEditor``). Every change of the text, typed or made by an act,
/// passes through the storage's one edit, which tells the outline what changed and repaints only the blocks read again. The text view's
/// own undo holds every step, an act's edits as one; a change of mode repaints and keeps them all.
///
/// What the page and the bar read: the mode, what the selection has (``MarkdownState``), whether there is a step to undo or redo, the
/// link sheet's question. The page reads the words only when it saves (``text``); typing marks the draft once (``touched``).
@MainActor
@Observable
public final class MarkdownEditing {
    public private(set) var mode: MarkdownMode
    private(set) var state = MarkdownState()
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    public private(set) var opened = false
    public var linkAsk: MarkdownLinkAsk?
    /// The formatting bar's text styles are open over it.
    public var stylesShown = false
    /// The text styles' menu is on screen: from when it shows until it has faded out, a little after ``stylesShown`` falls.
    var stylesStanding = false
    /// Styles turned on with the caret in no word: they wait for what is typed next, so no empty marks go in (``MarkdownEditor/typing(_:at:styled:)``).
    private(set) var waiting: [MarkdownInlineStyle] = []
    @ObservationIgnored let view = MarkdownTextView()
    /// The person changed the words.
    @ObservationIgnored public var touched: () -> Void = {}
    /// The registry's Save was pressed.
    @ObservationIgnored public var saves: () -> Void = {}
    @ObservationIgnored private var glue: MarkdownGlue?
    @ObservationIgnored private var outline = MarkdownOutline("")
    @ObservationIgnored private var dress: MarkdownDress?
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var openLine: Int?
    @ObservationIgnored private var previous = NSRange(location: 0, length: 0)
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var painting = 0
    @ObservationIgnored private var owed: Range<Int>?
    /// The undo came back to a step: the words, for the page to tell its draft (an undo back to the saved bytes leaves nothing to save).
    @ObservationIgnored public var returned: (String) -> Void = { _ in }
    /// The text as it was before the edit the storage is making: every edit is made to it too, so an edit the editor did not
    /// answer (an input method's, dictation's) is reconciled against the words it replaced.
    @ObservationIgnored private var shadow = NSMutableString()
    /// Edits of the storage the editor answered or made, still to come: an edit that is none of these is reconciled.
    @ObservationIgnored private var trusted = 0
    /// The window of whole lines an edit the editor did not answer changed: where it starts and ends in the text now, and its words
    /// before.
    @ObservationIgnored private var unanswered: (start: Int, end: Int, old: String)?

    public init(mode: MarkdownMode) {
        self.mode = mode
        let glue = MarkdownGlue(self)
        self.glue = glue
        view.delegate = glue
        view.textStorage.delegate = glue
        view.onBackspace = { [weak self] in self?.backspace() ?? false }
        view.onKey = { [weak self] action in self?.pressed(action) }
        view.actions = { [weak self] in self?.taskActions() ?? [] }
        typingFor(mode)
        let tap = UITapGestureRecognizer(target: glue, action: #selector(MarkdownGlue.tapped(_:)))
        tap.delegate = glue
        view.addGestureRecognizer(tap)
        NotificationCenter.default.addObserver(glue, selector: #selector(MarkdownGlue.stepped), name: .NSUndoManagerDidCloseUndoGroup, object: view.history)
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(glue, selector: #selector(MarkdownGlue.landed), name: name, object: view.history)
        }
    }

    /// The words, as the page saves them.
    public var text: String {
        view.textStorage.string
    }

    /// Whether a save may read `editing`'s words: never from an editor still opening, whose text view holds nothing yet; with no rich
    /// editor (a plain one), always.
    public static func sends(_ editing: MarkdownEditing?) -> Bool {
        editing?.opened ?? true
    }

    /// The keyboard up in the text view, the caret where it stands.
    public func focus() {
        view.becomeFirstResponder()
    }

    // MARK: Opening and painting

    /// Opens `text`: read into an outline and painted off the main actor, then put in the view whole, with no step to undo.
    public func open(_ text: String, dress: MarkdownDress) async {
        self.dress = dress
        view.layout.dress = dress
        view.layout.look = dress.look
        let mode = mode
        let built = await Task.detached(priority: .userInitiated) { () -> MarkdownBuilt in
            MarkdownBuilt.make(text, mode: mode, dress: dress)
        }.value
        loading = true
        view.textStorage.setAttributedString(built.storage)
        loading = false
        outline = built.outline
        shadow = NSMutableString(string: text)
        unanswered = nil
        edits += 1
        view.history.removeAllActions()
        opened = true
        view.selectedRange = NSRange(location: 0, length: 0)
        stepped()
        selectionChanged()
    }

    /// Opens `text` in the look it was last opened in; nothing before it was first opened.
    public func reopen(_ text: String) async {
        guard let dress else { return }
        await open(text, dress: dress)
    }

    /// Shows the words as `mode`: painted again off the main actor, the text and its steps kept.
    public func show(_ new: MarkdownMode) async {
        guard new != mode else { return }
        mode = new
        typingFor(new)
        await repaint()
        selectionChanged()
    }

    /// The look or the type size changed: the whole painted again.
    public func redress(_ new: MarkdownDress) async {
        dress = new
        view.layout.dress = new
        view.layout.look = new.look
        await repaint()
    }

    /// The whole painted again off the main actor, then its attributes put on the text a slice at a time between the main actor's
    /// turns, so no part of a repaint of a long file holds the main actor; an edit meanwhile starts it again from the new words.
    private func repaint() async {
        guard let dress, opened else { return }
        painting += 1
        let ticket = painting
        while ticket == painting {
            let seen = edits
            let words = text
            let mode = mode
            let built = await Task.detached(priority: .userInitiated) { () -> MarkdownBuilt in
                MarkdownBuilt.make(words, mode: mode, dress: dress)
            }.value
            guard ticket == painting, seen == edits else { continue }
            let total = built.storage.length
            var from = 0
            var stable = true
            while from < total {
                guard ticket == painting, seen == edits else {
                    stable = false
                    break
                }
                let slice = NSRange(location: from, length: min(Self.slice, total - from))
                let storage = view.textStorage
                storage.beginEditing()
                built.storage.enumerateAttributes(in: slice) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
                storage.endEditing()
                from = NSMaxRange(slice)
                if from < total { await Task.yield() }
            }
            guard stable else { continue }
            openLine = nil
            view.setNeedsDisplay()
            return
        }
    }

    /// How many units of a repaint go on the text in one turn of the main actor.
    static let slice = 32768

    /// The storage's one edit of its characters: the outline told, the blocks read again repainted (after an input method's
    /// marked words are done), the draft touched.
    fileprivate func edited(_ storage: NSTextStorage, range: NSRange, change: Int) {
        guard !loading else { return }
        edits += 1
        let replaced = NSRange(location: range.location, length: range.length - change)
        if applying || trusted > 0 {
            if !applying { trusted -= 1 }
        } else {
            remember(replaced, now: range)
        }
        shadow.replaceCharacters(in: replaced, with: storage.mutableString.substring(with: range))
        outline.edited(storage.mutableString, replaced: replaced, length: range.length)
        let lines = outline.repaint.isEmpty ? outline.line(at: range.location) ..< (outline.line(at: range.location) + 1) : outline.repaint
        if view.markedTextRange != nil {
            owed = owed.map { min($0.lowerBound, lines.lowerBound) ..< max($0.upperBound, lines.upperBound) } ?? lines
        } else {
            paint(lines, in: storage)
        }
        touched()
    }

    private func paint(_ lines: Range<Int>, in storage: NSTextStorage) {
        guard let dress else { return }
        let clamped = max(0, lines.lowerBound) ..< min(outline.lines.count, lines.upperBound)
        MarkdownPaint.paint(storage, lines: clamped, outline: outline, mode: mode, dress: dress, open: openLine)
    }

    fileprivate func changed() {
        if view.markedTextRange == nil, let owed {
            self.owed = nil
            paint(owed, in: view.textStorage)
        }
        if view.markedTextRange == nil, unanswered != nil { reconcile() }
    }

    /// An edit the editor did not answer: the whole lines it changed, before, joined to any such edit still waiting.
    private func remember(_ replaced: NSRange, now range: NSRange) {
        let words = shadow as NSString
        var start = replaced.location, end = NSMaxRange(replaced)
        if let held = unanswered {
            start = min(start, held.start)
            end = max(end, held.end - (range.length - replaced.length))
        }
        while start > 0, !Self.isBreak(words.character(at: start - 1)) { start -= 1 }
        while end < words.length, !Self.isBreak(words.character(at: end)) { end += 1 }
        var old = words.substring(with: NSRange(location: start, length: end - start))
        if let held = unanswered, held.start >= start {
            let before = words.substring(with: NSRange(location: start, length: held.start - start))
            let afterStart = min(words.length, held.end - (range.length - replaced.length))
            let after = afterStart < end ? words.substring(with: NSRange(location: afterStart, length: end - afterStart)) : ""
            old = before + held.old + after
        }
        unanswered = (start, end + range.length - replaced.length, old)
    }

    private static func isBreak(_ unit: unichar) -> Bool {
        unit == 10 || unit == 13
    }

    /// The edit the editor did not answer held to the post-condition once composing is done: repaired (or undone) as a step of its own
    /// where it broke a mark.
    private func reconcile() {
        guard view.markedTextRange == nil, let held = unanswered else { return }
        unanswered = nil
        let storage = view.textStorage
        let end = min(held.end, storage.length)
        let window = NSRange(location: min(held.start, end), length: max(0, end - held.start))
        let now = storage.mutableString.substring(with: window)
        guard let fixed = MarkdownEditor.reconciled(old: held.old, new: now, top: window.location == 0, lineBreak: editor().lineBreak) else { return }
        apply(MarkdownChange(edits: [MarkdownEdit(range: window, text: fixed)], selection: NSRange(location: window.location + (fixed as NSString).length, length: 0)))
    }

    // MARK: The selection

    fileprivate func selectionChanged() {
        guard !applying, opened else { return }
        if stylesShown { stylesShown = false }
        if !waiting.isEmpty, view.selectedRange != previous { waiting = [] }
        let selection = view.selectedRange
        if mode == .rich, view.markedTextRange == nil {
            let snapped = editor().snap(selection, from: previous)
            if snapped != selection {
                applying = true
                view.selectedRange = snapped
                applying = false
            }
        }
        previous = view.selectedRange
        openBlankLine()
        let held = editor()
        let now = held.state(view.selectedRange)
        refreshState(now)
        plainInput(mode == .text || now.code || held.inCode(view.selectedRange))
    }

    /// What the bar shows: the selection's styles, with those waiting for what is typed next.
    private func refreshState(_ read: MarkdownState? = nil) {
        var now = read ?? editor().state(view.selectedRange)
        if waiting.contains(.bold) { now.bold.toggle() }
        if waiting.contains(.italic) { now.italic.toggle() }
        if waiting.contains(.code) { now.code.toggle() }
        if now != state { state = now }
    }

    /// The keyboard's help for `mode`: in Markdown text, none that changes what is typed (no capitals put in, no correction);
    /// in rich text, the person's own, but smart quotes, dashes and insert-delete stay off always (they change words silently).
    private func typingFor(_ mode: MarkdownMode) {
        view.rich = mode == .rich
        view.autocapitalizationType = mode == .text ? .none : .sentences
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        if view.isFirstResponder { view.reloadInputViews() }
    }

    /// The keyboard as plain as code wants (no autocorrection, no spell check) in Markdown text and inside code; asked again of the
    /// keyboard only where it changes.
    private func plainInput(_ plain: Bool) {
        let correction: UITextAutocorrectionType = plain ? .no : .default
        guard view.autocorrectionType != correction else { return }
        view.autocorrectionType = correction
        view.spellCheckingType = plain ? .no : .default
        if view.isFirstResponder { view.reloadInputViews() }
    }

    /// The blank line the caret stands on drawn a line tall, the one it left the gap between blocks again.
    private func openBlankLine() {
        guard let dress else { return }
        var line: Int?
        if mode == .rich, view.selectedRange.length == 0 {
            let index = outline.line(at: view.selectedRange.location)
            if outline.blocks[outline.block(atLine: index)].kind == .blank { line = index }
        }
        guard line != openLine else { return }
        let left = openLine
        openLine = line
        for index in [left, line].compactMap({ $0 }) where index < outline.lines.count {
            MarkdownPaint.paint(view.textStorage, lines: index ..< (index + 1), outline: outline, mode: mode, dress: dress, open: line)
        }
    }

    // MARK: Acts

    private func editor() -> MarkdownEditor {
        MarkdownEditor(text: view.textStorage.mutableString, outline: outline)
    }

    /// Makes the change `make` answers, if it answers one: every edit as one step of the undo, the selection where it says.
    @discardableResult
    private func act(_ make: (MarkdownEditor) -> MarkdownChange?) -> Bool {
        guard let change = make(editor()) else { return false }
        apply(change)
        return true
    }

    /// Makes `change` in the storage itself (the text view is not asked, so it keeps no step of its own for it) as one step of the
    /// undo, whose undo is the change's inverse: the words each edit replaced put back where its words now stand, the selection as it
    /// was. Undoing registers the redo the same way.
    private func apply(_ change: MarkdownChange) {
        guard !change.edits.isEmpty else {
            view.selectedRange = change.selection
            previous = change.selection
            selectionChanged()
            return
        }
        view.unmarkText()
        let before = view.selectedRange
        let storage = view.textStorage
        let words = storage.mutableString
        var inverse: [MarkdownEdit] = []
        var shift = 0
        for edit in change.edits {
            let written = (edit.text as NSString).length
            inverse.append(MarkdownEdit(range: NSRange(location: edit.range.location + shift, length: written), text: words.substring(with: edit.range)))
            shift += written - edit.range.length
        }
        applying = true
        view.inputDelegate?.selectionWillChange(view)
        view.inputDelegate?.textWillChange(view)
        for edit in change.lastFirst {
            storage.replaceCharacters(in: edit.range, with: edit.text)
        }
        view.selectedRange = change.selection
        view.inputDelegate?.textDidChange(view)
        view.inputDelegate?.selectionDidChange(view)
        applying = false
        let history = view.history
        history.beginUndoGrouping()
        history.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.apply(MarkdownChange(edits: inverse, selection: before)) }
        }
        history.endUndoGrouping()
        previous = change.selection
        selectionChanged()
        stepped()
        view.scrollRangeToVisible(change.selection)
    }

    /// Every edit the text view would make, answered by the editor so no edit touches part of a mark: Return in a list or a quote,
    /// a blank line between blocks, marks kept whole, the file's line breaks, the double space kept. The text view makes an answer
    /// that is its own edit itself (so its typing, autocorrection and undo stay its own); any other answer is made here and the
    /// text view's edit refused. An input method's words still being composed are its own.
    fileprivate func typing(_ range: NSRange, _ words: String) -> Bool {
        guard !applying, !loading else { return true }
        guard view.markedTextRange == nil else { return true }
        let selection = view.selectedRange
        let held = editor()
        let change: MarkdownChange
        switch mode {
        case .rich where !waiting.isEmpty && range.length == 0 && !words.isEmpty && !words.contains(where: \.isNewline):
            change = held.typing(words, at: range, styled: waiting)
            waiting = []
        case .rich:
            change = words == "\n" && range.length == 0 ? held.returnKey(range) ?? held.replace(range, with: words, selection: selection) : held.replace(range, with: words, selection: selection)
        case .text:
            change = held.textEdit(range, with: words, selection: selection)
        }
        if change.isPlain(range, words) {
            trusted += 1
            return true
        }
        apply(change)
        return false
    }

    /// Backspace: the editor's answer in rich text (at a block's start, after hidden marks, a selection), made as the text view's own
    /// where it is the text view's own edit; the text view's own in Markdown text. True where the editor made it.
    private func backspace() -> Bool {
        guard mode == .rich else { return false }
        let selection = view.selectedRange
        let change = editor().backspace(selection)
        let own = selection.length > 0 ? selection : (view.textStorage.mutableString as NSString).rangeOfComposedCharacterSequence(at: max(0, selection.location - 1))
        if selection.location > 0 || selection.length > 0, change.isPlain(own, "") {
            trusted += 1
            return false
        }
        apply(change)
        return true
    }

    public func perform(_ bar: MarkdownBarAct) {
        let selection = view.selectedRange
        switch (bar, mode) {
        case (.dismiss, _): view.resignFirstResponder()
        case let (.style(style), .rich): act { $0.style(style, selection) }
        case (.bold, .rich): style(.bold, selection)
        case (.italic, .rich): style(.italic, selection)
        case (.code, .rich): style(.code, selection)
        case (.bullets, .rich): act { $0.list(.bullets, selection) }
        case (.checklist, .rich): act { $0.list(.checklist, selection) }
        case (.link, .rich): askLink(selection)
        case (.heading, .rich): act { $0.style(.heading, selection) }
        case (.heading, .text), (.style, .text): act { $0.mark(.heading, selection) }
        case (.bold, .text): act { $0.mark(.bold, selection) }
        case (.italic, .text): act { $0.toggle(.italic, selection) }
        case (.code, .text): act { $0.mark(.code, selection) }
        case (.bullets, .text): act { $0.mark(.bullets, selection) }
        case (.checklist, .text): act { $0.mark(.checklist, selection) }
        case (.link, .text): act { $0.mark(.link, selection) }
        }
    }

    /// Bold, italic or code at the selection; with the caret in no word, the style waits for what is typed next (or, waiting
    /// already, stops waiting), and nothing goes in yet.
    private func style(_ style: MarkdownInlineStyle, _ selection: NSRange) {
        if act({ $0.toggle(style, selection) }) { return }
        guard selection.length == 0 else { return }
        if let at = waiting.firstIndex(of: style) { waiting.remove(at: at) } else { waiting.append(style) }
        refreshState()
    }

    private func pressed(_ action: KeyAction) {
        switch action {
        case .bold: perform(.bold)
        case .italic: perform(.italic)
        case .link: perform(.link)
        case .code: perform(.code)
        case .save: saves()
        default: break
        }
    }

    private func askLink(_ selection: NSRange) {
        let editor = editor()
        if let found = editor.link(at: selection) {
            linkAsk = MarkdownLinkAsk(selection: selection, words: found.text, address: found.address, editable: found.editable)
        } else {
            linkAsk = MarkdownLinkAsk(selection: selection, words: (editor.text as NSString).substring(with: selection), address: "", editable: true)
        }
    }

    /// The link sheet answered: the link made, changed, or (an empty address) taken away; nothing for no address.
    public func link(_ address: String?, for ask: MarkdownLinkAsk) {
        linkAsk = nil
        view.becomeFirstResponder()
        guard let address else { return }
        act { $0.link(address, ask.selection) }
    }

    /// The first of `words` selected (a launch's, for the demo's frames); words that end in `|` put the caret after them instead.
    public func select(_ words: String) {
        let caret = words.hasSuffix("|")
        let found = (view.textStorage.string as NSString).range(of: caret ? String(words.dropLast()) : words)
        guard found.location != NSNotFound else { return }
        view.selectedRange = caret ? NSRange(location: NSMaxRange(found), length: 0) : found
        selectionChanged()
    }

    public func undo() {
        view.history.undo()
    }

    public func redo() {
        view.history.redo()
    }

    fileprivate func stepped() {
        canUndo = view.history.canUndo
        canRedo = view.history.canRedo
    }

    /// An undo or a redo landed: the words told to the page (an undo back to the saved bytes leaves nothing to save).
    fileprivate func landed() {
        stepped()
        returned(text)
    }

    /// A tap on a task's box ticks it. True where the tap was the editor's; a tap anywhere else (link words too) places the caret,
    /// and a link's sheet is asked from the bar's link button or its key.
    fileprivate func tapped(at point: CGPoint, acting: Bool) -> Bool {
        guard mode == .rich, opened else { return false }
        let inside = CGPoint(x: point.x - view.textContainerInset.left, y: point.y - view.textContainerInset.top)
        let layout = view.layout
        let glyph = layout.glyphIndex(for: inside, in: view.textContainer)
        let index = layout.characterIndexForGlyph(at: glyph)
        guard index < view.textStorage.length else { return false }
        let line = outline.line(at: index)
        let marks = outline.marks(line: line, in: view.textStorage.mutableString)
        if marks.item?.box != nil, let decor = view.textStorage.attribute(MarkdownKey.decor, at: marks.line.start, effectiveRange: nil) as? MarkdownDecor,
           inside.x < decor.indent {
            if acting { act { $0.tick(line: line) } }
            return true
        }
        return false
    }

    /// The tasks on the lines shown, as VoiceOver's actions: each ticks or unticks its box.
    func taskActions() -> [UIAccessibilityCustomAction] {
        guard mode == .rich, opened else { return [] }
        let shown = view.layout.characterRange(forGlyphRange: view.layout.glyphRange(forBoundingRect: view.bounds.offsetBy(dx: 0, dy: -view.textContainerInset.top), in: view.textContainer), actualGlyphRange: nil)
        guard shown.length > 0 else { return [] }
        let words = view.textStorage.mutableString
        var actions: [UIAccessibilityCustomAction] = []
        for line in outline.line(at: shown.location) ... outline.line(at: NSMaxRange(shown)) {
            let marks = outline.marks(line: line, in: words)
            guard let item = marks.item, item.box != nil, actions.count < Self.taskActionsShown else { continue }
            let name = (item.ticked ? MarkdownWords.untick : MarkdownWords.tick) + " " + words.substring(with: marks.words)
            actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.act { $0.tick(line: line) }
                return true
            })
        }
        return actions
    }

    /// How many of the shown tasks VoiceOver's actions name.
    static let taskActionsShown = 20
}

/// The view's delegates, apart from the observed editing so UIKit's protocols stay off it.
@MainActor
final class MarkdownGlue: NSObject, UITextViewDelegate, NSTextStorageDelegate, UIGestureRecognizerDelegate {
    private weak var editing: MarkdownEditing?

    init(_ editing: MarkdownEditing) {
        self.editing = editing
    }

    nonisolated func textStorage(_ storage: NSTextStorage, didProcessEditing edited: NSTextStorage.EditActions, range: NSRange, changeInLength delta: Int) {
        guard edited.contains(.editedCharacters) else { return }
        nonisolated(unsafe) let held = storage
        MainActor.assumeIsolated { editing?.edited(held, range: range, change: delta) }
    }

    func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        editing?.typing(range, text) ?? true
    }

    func textViewDidChangeSelection(_: UITextView) {
        editing?.selectionChanged()
    }

    func textViewDidChange(_: UITextView) {
        editing?.changed()
    }

    @objc func stepped() {
        editing?.stepped()
    }

    @objc func landed() {
        editing?.landed()
    }

    @objc func tapped(_ tap: UITapGestureRecognizer) {
        guard let editing else { return }
        _ = editing.tapped(at: tap.location(in: editing.view), acting: true)
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let editing else { return false }
        return editing.tapped(at: gesture.location(in: editing.view), acting: false)
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
        true
    }
}

/// A file read and painted off the main actor: its outline and its painted words.
struct MarkdownBuilt: @unchecked Sendable {
    let outline: MarkdownOutline
    let storage: NSMutableAttributedString

    static func make(_ text: String, mode: MarkdownMode, dress: MarkdownDress) -> MarkdownBuilt {
        let storage = NSMutableAttributedString(string: text)
        let outline = MarkdownOutline(storage.mutableString)
        MarkdownPaint.paint(storage, lines: 0 ..< outline.lines.count, outline: outline, mode: mode, dress: dress)
        return MarkdownBuilt(outline: outline, storage: storage)
    }
}
