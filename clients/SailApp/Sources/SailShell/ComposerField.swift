import AppKit
import SailChat
import SailControls
import SailLook
import SailPanels

/// The composer's field: the person's words as they will read once sent. Its text storage holds the words and their styles
/// (``ComposerStyle``) and never a mark for one, so the text's offsets are the words' own; once an edit is whole the paragraphs it
/// touched are dressed, and no others (``ComposerDress``, an edit of attributes after the edit of characters, which leaves the
/// caret where the edit put it), and the field draws what stands beside the words (a list's markers, a quote's bar,
/// code's grounds) and the words' ink from its look, so a change of look edits nothing and lays nothing out.
///
/// What a paragraph is stands on its characters, its line break among them. The text's last paragraph may have none (an empty
/// text, or one that ends in a line break): the field holds that one's kind (``lastKind``), and the typing attributes carry its
/// lines, which is what TextKit lays the empty last line out by.
///
/// Formatting is done three ways, all one edit (``replace(_:with:last:select:)``) and one undo step each: a format's
/// button or key (``apply(_:)``), a mark typed (``ComposerShorthand``: one undo puts the typed marks back), and Return and
/// Backspace in a list, a quote or a code block (``takes(_:)``). None acts while an input method composes. A paste is plain words,
/// or what was copied from a composer with its styles, or over a selection an address that links it.
@MainActor
final class ComposerField: ArrowTextView {
    /// What a copy from a composer carries beside its plain words: its Markdown.
    static let composedType = NSPasteboard.PasteboardType("dev.sail.composer.markdown")

    weak var composer: ComposerView?
    var pasteboard = NSPasteboard.general
    /// Its look: what it draws beside its words, and their ink, in. A new one is drawn where the words stand.
    var look = Look.light {
        didSet { if look != oldValue { paint() } }
    }

    /// The members picked from the `@` list: where one's name stands it is in the medium weight.
    var picks: [Mentions.Pick] = []
    /// What the text's last paragraph is; the one place its kind is kept while it has no character.
    private(set) var lastKind = ComposedText.Kind.paragraph
    /// How many paragraphs were dressed since it was made: an edit dresses those it touched and the one after them.
    private(set) var restyled = 0
    /// What VoiceOver was last told the caret's line is.
    private(set) var saidKind: String?

    private(set) var dress: ComposerDress?
    /// The kind where the edit about to be made starts: what an emptied last paragraph stays.
    private var pendingKind: ComposedText.Kind?
    /// An edit of its own is under way, which says what the last paragraph is itself.
    private var replacing = false
    /// An input method is setting its marked text, whose underline is its own.
    private var composing = false
    /// The part of the text edited and not yet dressed.
    private var undressed: NSRange?
    /// The dressing pass is under way: its own edit of attributes is no edit to dress.
    private var dressing = false
    /// A paste is being typed in: no mark of it is read as a format's.
    private var pasting = false
    /// The kind of the caret's line, as VoiceOver was last told.
    private var caretKind = ComposedText.Kind.paragraph
    /// The room kept over the first line and under the last for a code block's ground there.
    private(set) var rooms = (top: 0.0, bottom: 0.0)
    private let history = UndoManager()
    private var undoWatch: [any NSObjectProtocol] = []

    convenience init(look: Look, mono: LabelFont) {
        self.init(NSAttributedString(), tracksWidth: true)
        dress = ComposerDress(mono: mono)
        self.look = look
        isRichText = true
        importsGraphics = false
        allowsUndo = true
        usesFontPanel = false
        usesRuler = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        autoresizingMask = [.width]
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        smartInsertDeleteEnabled = false
        textStorage?.delegate = self
        layoutManager?.delegate = self
        let undone: @MainActor () -> Void = { [weak self] in self?.undone() }
        undoWatch = [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: history, queue: nil) { _ in
                MainActor.assumeIsolated { undone() }
            }
        }
        paint()
        typingAttributes = [:]
    }

    /// Its own undo: what was written in one thread is never undone in another, and a draft shown starts with nothing to undo.
    override var undoManager: UndoManager? {
        history
    }

    /// Edit ▸ Undo and Redo: the window answers them from its own undo manager, which holds none of the field's steps, so the
    /// field answers them first.
    @objc(undo:) func undoStep(_: Any?) {
        guard !hasMarkedText() else { return }
        history.undo()
    }

    @objc(redo:) func redoStep(_: Any?) {
        guard !hasMarkedText() else { return }
        history.redo()
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoStep(_:)): isEditable && history.canUndo
        case #selector(redoStep(_:)): isEditable && history.canRedo
        default: super.validateMenuItem(item)
        }
    }

    private func paint() {
        insertionPointColor = NSColor(look.text)
        paintSelection(look)
        needsDisplay = true
    }

    // MARK: What it holds

    /// Its words as they stand, no style: what a mention is looked for in.
    var words: String {
        string
    }

    /// Whether it holds nothing at all: no character, its one line a paragraph. Only then does a placeholder stand in it.
    var isBlank: Bool {
        (textStorage?.length ?? 0) == 0 && lastKind == .paragraph
    }

    /// Whether it holds words to send, looked for from its start as far as the first: blank lines go nowhere.
    var hasWords: Bool {
        textStorage.map { $0.mutableString.rangeOfCharacter(from: Self.inked).location != NSNotFound } ?? false
    }

    private static let inked = CharacterSet.whitespacesAndNewlines.inverted

    /// The words of the line `index` is on, and where it starts in the text.
    func line(at index: Int) -> (words: String, start: Int) {
        guard let string = textStorage?.mutableString, index <= string.length else { return ("", 0) }
        let words = ComposerStyle.paragraph(of: string, at: index).words
        return (string.substring(with: words), words.location)
    }

    /// What the person composed.
    var composed: ComposedText {
        textStorage.map { ComposerStyle.composed($0, last: lastKind) } ?? ComposedText()
    }

    /// What the person composed as it is sent: each mention standing in the words (``Mentions/written(_:in:)``) a run that
    /// names its member, written as their id.
    var sent: ComposedText {
        textStorage.map { ComposerStyle.composed($0, last: lastKind, mentions: Mentions.written(picks, in: words)) } ?? ComposedText()
    }

    /// `composed` in place of what it held, the caret at its end, nothing to undo, and the next words in no style: none typed
    /// for what it held before is carried into it.
    func load(_ composed: ComposedText) {
        guard let storage = textStorage else { return }
        let styled = ComposerStyle.styled(composed)
        breakUndoCoalescing()
        history.removeAllActions()
        replacing = true
        storage.setAttributedString(styled.text)
        replacing = false
        lastKind = styled.last
        setSelectedRange(NSRange(location: storage.length, length: 0))
        typingAttributes = [:]
        settle()
    }

    /// The kind of the paragraph at `index`, the last one's past the text's end.
    func kind(at index: Int) -> ComposedText.Kind {
        guard let storage = textStorage, storage.length > 0 else { return lastKind }
        guard index < storage.length else {
            return ComposerStyle.endsEmpty(storage.mutableString) ? lastKind : kind(of: storage.length - 1)
        }
        return kind(of: index)
    }

    /// Its text's height at `width`, lines wrapping, with the room a code block at its start or end keeps.
    func textHeight(_ width: Double) -> Double {
        guard let layout = layoutManager, let container = textContainer else { return ComposerView.lineHeight }
        dressEdited()
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = max(Double(layout.usedRect(for: container).maxY), Double(layout.extraLineFragmentRect.maxY))
        return max(ComposerView.lineHeight, used.rounded(.up) + rooms.top + rooms.bottom)
    }

    /// Where the caret's line stands in the field; the text's end with the room under a code block there, where the caret is at it.
    private var caretLine: NSRect {
        guard let storage = textStorage, let layout = layoutManager else { return .zero }
        let caret = NSMaxRange(selectedRange()), origin = textContainerOrigin
        guard caret < storage.length else {
            let last = layout.extraLineFragmentTextContainer != nil ? layout.extraLineFragmentRect : layout.numberOfGlyphs > 0 ? layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil) : .zero
            return NSRect(x: 0, y: Double(last.minY) + Double(origin.y), width: 1, height: Double(last.height) + rooms.bottom)
        }
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: caret), effectiveRange: nil)
        return NSRect(x: 0, y: Double(line.minY) + Double(origin.y), width: 1, height: Double(line.height))
    }

    /// Whether the caret's line shows whole in the room the field has.
    var caretInSight: Bool {
        visibleRect.insetBy(dx: 0, dy: -0.5).contains(NSRect(x: visibleRect.minX, y: caretLine.minY, width: 1, height: caretLine.height))
    }

    /// The caret's line brought into sight where the text is taller than its room, the field first as tall as its text.
    func revealCaret() {
        sizeToFit()
        scrollToVisible(caretLine)
    }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: 0, y: rooms.top)
    }

    override func viewWillDraw() {
        dressEdited()
        super.viewWillDraw()
    }

    override func draw(_ dirtyRect: NSRect) {
        drawDecorations(in: dirtyRect)
        super.draw(dirtyRect)
    }

    // MARK: Dressing

    /// The typing attributes are the styles the next words take, the caret's paragraph's kind among them, and the lines and the
    /// font of the text's last paragraph, which TextKit lays an empty last line out by, wherever the caret is: what is typed
    /// is dressed from its styles as it lands. A link is not carried on past its end, and code holds no other style.
    override var typingAttributes: [NSAttributedString.Key: Any] {
        get { super.typingAttributes }
        set {
            let before = super.typingAttributes, next = typing(ComposerStyle.styles(newValue))
            super.typingAttributes = next
            let lines = next[.paragraphStyle] as? NSParagraphStyle, font = next[.font] as? NSFont
            if lines != before[.paragraphStyle] as? NSParagraphStyle || font != before[.font] as? NSFont { relayLastLine() }
        }
    }

    private func typing(_ styles: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var typing = styles
        let caret = selectedRange().location, kind = kind(at: caret)
        typing[ComposerStyle.kind] = kind.boxed
        if kind == .code {
            for key in ComposerStyle.all where key != ComposerStyle.kind { typing[key] = nil }
        }
        if typing[ComposerStyle.code] != nil {
            for key in [ComposerStyle.strong, ComposerStyle.emphasis, ComposerStyle.struck] { typing[key] = nil }
        }
        if let link = typing[ComposerStyle.link] as? URL, self.link(at: caret) != link { typing[ComposerStyle.link] = nil }
        guard let storage = textStorage else { return typing }
        let before = storage.length > 0 && ComposerStyle.endsEmpty(storage.mutableString) ? self.kind(at: storage.length - 1) : nil
        typing[.font] = dress?.base(lastKind)
        typing[.paragraphStyle] = dress?.lines(lastKind, after: before)
        typing[.baselineOffset] = dress?.rise(lastKind)
        return typing
    }

    /// The address of the link the character at `index` is in, on its paragraph; nil where there is none.
    private func link(at index: Int) -> URL? {
        guard let storage = textStorage, index < storage.length else { return nil }
        return storage.attribute(ComposerStyle.link, at: index, effectiveRange: nil) as? URL
    }

    /// The empty last line laid out again by the typing attributes as they are now.
    private func relayLastLine() {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, ComposerStyle.endsEmpty(storage.mutableString) else { return }
        if storage.length > 0 {
            layout.invalidateLayout(forCharacterRange: NSRange(location: storage.length - 1, length: 1), actualCharacterRange: nil)
        } else {
            layout.textContainerChangedGeometry(container)
        }
        needsDisplay = true
        composer?.fitNeeded()
    }

    /// The typing attributes for where the caret is now.
    private func retype() {
        typingAttributes = super.typingAttributes
    }

    /// After any change of its text: what was edited dressed, the last paragraph's kind its own where it has a character, the
    /// room for a code block's ground at its ends, the typing attributes, what stands beside its words drawn again, and
    /// VoiceOver told where the caret's line became another kind.
    private func settle() {
        guard let storage = textStorage else { return }
        dressEdited()
        if storage.length > 0, !ComposerStyle.endsEmpty(storage.mutableString) { lastKind = kind(of: storage.length - 1) }
        let first = storage.length > 0 ? kind(at: 0) : lastKind, room = ComposerDress.codeRoom.y
        let next = (top: first == .code ? room : 0, bottom: lastKind == .code ? room : 0)
        if next != rooms {
            rooms = next
            textContainerInset = NSSize(width: 0, height: (next.top + next.bottom) / 2)
            invalidateTextContainerOrigin()
        }
        retype()
        needsDisplay = true
        sayKind()
    }

    private func sayKind() {
        let kind = kind(at: selectedRange().location)
        guard kind != caretKind else { return }
        caretKind = kind
        let said = kind.said ?? "Paragraph"
        saidKind = said
        guard KeyHolder.holds(self) else { return }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: said, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    override func didChangeText() {
        settle()
        super.didChangeText()
    }

    /// An undo or a redo changed the text, which no `textDidChange` follows.
    private func undone() {
        settle()
        composer?.textChanged()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !stillSelecting, !replacing else { return }
        retype()
        sayKind()
    }

    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        pendingKind = kind(at: range.location)
        return super.shouldChangeText(in: range, replacementString: replacementString)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        composing = true
        defer { composing = false }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        dressEdited()
    }

    /// An edit of the characters at `range`, `change` longer than what stood there: the part to dress noted, and the kind of an
    /// empty last paragraph kept right: the kind of the line break typed or pasted at the text's end where that made it; the
    /// kind where a deletion that emptied it began. One with characters says its own once dressed (``settle()``).
    fileprivate func edited(_ range: NSRange, by change: Int) {
        guard !dressing, let storage = textStorage else { return }
        if let noted = undressed {
            let moved = noted.location > range.location
                ? NSRange(location: max(range.location, noted.location + change), length: noted.length)
                : NSRange(location: noted.location, length: noted.length + max(0, change))
            undressed = NSUnionRange(moved, range)
        } else {
            undressed = range
        }
        guard !replacing else { return }
        let string = storage.mutableString
        if ComposerStyle.endsEmpty(string), NSMaxRange(range) == string.length {
            lastKind = range.length > 0 ? kind(of: string.length - 1) : pendingKind ?? lastKind
        }
        pendingKind = nil
    }

    /// The kind the character at `index` holds.
    private func kind(of index: Int) -> ComposedText.Kind {
        ComposedText.Kind(boxed: textStorage?.attribute(ComposerStyle.kind, at: index, effectiveRange: nil)) ?? .paragraph
    }

    /// The paragraphs edited since the last pass dressed from their styles: an edit of attributes of its own, made once the edit
    /// of characters is whole, so the caret stays where that edit put it.
    private func dressEdited() {
        guard let range = undressed, let storage = textStorage else { return }
        undressed = nil
        let picks = picks, start = min(range.location, storage.length)
        let mentions: ((String) -> [NSRange])? = picks.isEmpty ? nil : { words in Mentions.standing(picks, in: words).map(\.range) }
        dressing = true
        storage.beginEditing()
        restyled += dress?.dress(storage, around: NSRange(location: start, length: min(range.length, storage.length - start)), keepingUnderlines: composing || hasMarkedText(), mentions: mentions) ?? 0
        storage.endEditing()
        dressing = false
    }

    // MARK: Formats

    /// Whether the selection has `format`: its words all in the style (the next words typed, where nothing is selected), its
    /// lines all of the kind, or its start in a link.
    func has(_ format: ComposerFormat) -> Bool {
        guard let storage = textStorage else { return false }
        let selected = selectedRange()
        if let kind = format.kind { return kinds(of: selected).allSatisfy { $0 == kind } }
        guard let style = format.style else { return linkTarget?.url != nil }
        guard selected.length > 0 else { return typingAttributes[style] != nil }
        var styled = 0, bare = 0
        let string = storage.mutableString
        storage.enumerateAttributes(in: selected) { attributes, range, _ in
            let words = Self.words(in: range, of: string)
            guard words > 0, ComposerStyle.kind(attributes) != .code, style == ComposerStyle.code || attributes[ComposerStyle.code] == nil else { return }
            if attributes[style] != nil { styled += words } else { bare += words }
        }
        return styled > 0 && bare == 0
    }

    /// Why `format` can do nothing now; nil where it can.
    func off(_ format: ComposerFormat) -> String? {
        if format.kind != nil { return nil }
        if kinds(of: selectedRange()).allSatisfy({ $0 == .code }) { return ComposerFormat.plainInCode }
        return format == .link && linkTarget == nil ? ComposerFormat.selectToLink : nil
    }

    /// `format` done or undone as its button or key asks: a style of words turned on over the selection unless all of it has it,
    /// then off, or for the words typed next; the selection's lines made the kind unless all are, then paragraphs; for a link,
    /// its address asked.
    func apply(_ format: ComposerFormat) {
        guard isEditable, !hasMarkedText(), off(format) == nil else { return }
        if let kind = format.kind {
            let selected = selectedRange()
            return make(kinds(of: selected).allSatisfy { $0 == kind } ? .paragraph : kind, lines: selected)
        }
        guard let style = format.style else { return composer?.askLink() ?? () }
        let selected = selectedRange()
        guard selected.length > 0 else {
            var typing = typingAttributes
            typing[style] = typing[style] == nil ? true : nil
            typingAttributes = typing
            composer?.showFormats()
            return
        }
        let on = has(format)
        edit(selected) { text in Self.set(style, on: !on, in: text) }
    }

    /// How many of the characters of `string` at `range` are words, not line breaks.
    private static func words(in range: NSRange, of string: NSString) -> Int {
        (range.location ..< NSMaxRange(range)).count { !isBreak(string.character(at: $0)) }
    }

    private static func isBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2029 || unit == 0x85
    }

    /// `style` put on or taken off the words of `text` outside its code blocks; code takes the other styles of words off, and no
    /// other style is put on code.
    private static func set(_ style: NSAttributedString.Key, on: Bool, in text: NSMutableAttributedString) {
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            guard ComposerStyle.kind(attributes) != .code else { return }
            guard on else { return text.removeAttribute(style, range: range) }
            if style == ComposerStyle.code {
                for other in [ComposerStyle.strong, ComposerStyle.emphasis, ComposerStyle.struck] { text.removeAttribute(other, range: range) }
            } else if attributes[ComposerStyle.code] != nil {
                return
            }
            text.addAttribute(style, value: true, range: range)
        }
    }

    /// The kinds of the paragraphs `range` touches, the empty last one among them where it reaches the text's end.
    private func kinds(of range: NSRange) -> [ComposedText.Kind] {
        guard let storage = textStorage else { return [lastKind] }
        let string = storage.mutableString, span = string.paragraphRange(for: range)
        var kinds: [ComposedText.Kind] = [], at = span.location
        while at < NSMaxRange(span) {
            kinds.append(kind(at: at))
            at = NSMaxRange(ComposerStyle.paragraph(of: string, at: at).whole)
        }
        if reachesLast(range) { kinds.append(lastKind) }
        return kinds
    }

    /// Whether `range` reaches the empty paragraph the text ends in.
    private func reachesLast(_ range: NSRange) -> Bool {
        guard let string = textStorage?.mutableString else { return true }
        return NSMaxRange(range) >= string.length && ComposerStyle.endsEmpty(string)
    }

    /// The paragraphs `range` touches made `kind`; a code block's words lose their styles.
    private func make(_ kind: ComposedText.Kind, lines range: NSRange, select: NSRange? = nil) {
        guard let storage = textStorage else { return }
        let span = storage.mutableString.paragraphRange(for: range)
        let text = NSMutableAttributedString(attributedString: ComposerStyle.styles(storage.attributedSubstring(from: span))), whole = NSRange(location: 0, length: text.length)
        if kind == .code {
            for key in ComposerStyle.all { text.removeAttribute(key, range: whole) }
        }
        text.addAttribute(ComposerStyle.kind, value: kind.boxed, range: whole)
        replace(span, with: text, last: reachesLast(range) ? kind : lastKind, select: select ?? selectedRange())
    }

    /// The styles of `range` changed by `change`, the selection kept.
    private func edit(_ range: NSRange, _ change: (NSMutableAttributedString) -> Void) {
        guard let storage = textStorage else { return }
        let text = NSMutableAttributedString(attributedString: ComposerStyle.styles(storage.attributedSubstring(from: range)))
        change(text)
        replace(range, with: text, last: lastKind, select: selectedRange())
    }

    /// The one edit every format is: `text`, its styles alone, in place of `range`, the empty last paragraph `last`, `select`
    /// selected after it; one undo step, which puts back what stood there, the last paragraph's kind and the selection.
    /// The step starts apart from what was typed or done before it in the same event, so undoing it leaves that: the marks a
    /// format was typed with stay as typed.
    func replace(_ range: NSRange, with text: NSAttributedString, last: ComposedText.Kind, select: NSRange) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        breakUndoCoalescing()
        if history.groupsByEvent, history.groupingLevel == 1, !history.isUndoing, !history.isRedoing {
            history.endUndoGrouping()
            history.beginUndoGrouping()
        }
        let old = ComposerStyle.styles(storage.attributedSubstring(from: range)), oldLast = lastKind, oldSelection = selectedRange()
        let now = NSRange(location: range.location, length: text.length)
        history.registerUndo(withTarget: self) { field in
            MainActor.assumeIsolated { field.replace(now, with: old, last: oldLast, select: oldSelection) }
        }
        replacing = true
        storage.replaceCharacters(in: range, with: text)
        lastKind = last
        setSelectedRange(NSRange(location: min(select.location, storage.length), length: min(select.length, storage.length - min(select.location, storage.length))))
        replacing = false
        didChangeText()
    }

    // MARK: Links

    /// What Link acts on: the selection, with the address of a link its start is in; or, with nothing selected, the link the
    /// caret is in or at the end of. Nil where there is neither, and in a code block.
    var linkTarget: (range: NSRange, url: URL?)? {
        guard let storage = textStorage else { return nil }
        let selected = selectedRange()
        guard kind(at: selected.location) != .code else { return nil }
        if selected.length > 0 { return (selected, link(at: selected.location)) }
        for index in [selected.location, selected.location - 1] where index >= 0 && index < storage.length {
            var range = NSRange()
            let words = ComposerStyle.paragraph(of: storage.mutableString, at: index).words
            guard NSLocationInRange(index, words), let url = storage.attribute(ComposerStyle.link, at: index, longestEffectiveRange: &range, in: words) as? URL else { continue }
            return (range, url)
        }
        return nil
    }

    /// The words at `range` linked to `url`, or no link's where it is nil; never a code block's.
    func link(_ url: URL?, over range: NSRange) {
        guard isEditable, !hasMarkedText(), let storage = textStorage, range.length > 0, NSMaxRange(range) <= storage.length else { return }
        edit(range) { text in
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, part, _ in
                guard ComposerStyle.kind(attributes) != .code else { return }
                if let url { text.addAttribute(ComposerStyle.link, value: url, range: part) } else { text.removeAttribute(ComposerStyle.link, range: part) }
            }
        }
    }

    /// `words` as an address a link may have (``InlineText/opens(_:)``): one word, `http`, `https` with a host, or `mailto`.
    static func address(_ words: String) -> URL? {
        let word = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !word.contains(where: \.isWhitespace), let url = URL(string: word).flatMap(InlineText.opens) else { return nil }
        return url.scheme?.lowercased() == "mailto" || url.host?.isEmpty == false ? url : nil
    }

    // MARK: Keys

    /// Return and Backspace in a list, a quote or a code block: Return makes the next item or line, and on an empty one leaves
    /// the block, the line a paragraph again; Backspace at a line's start makes it a paragraph. False where the key is not the
    /// block's to take: in a paragraph, where Return sends, and while an input method composes.
    func takes(_ command: Selector) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let selected = selectedRange()
        guard kind(at: selected.location) != .paragraph else { return false }
        let words = ComposerStyle.paragraph(of: storage.mutableString, at: selected.location).words
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            if selected.length == 0, words.length == 0 {
                make(.paragraph, lines: selected)
            } else {
                insertNewlineIgnoringFieldEditor(nil)
            }
        case #selector(NSResponder.deleteBackward(_:)):
            guard selected.length == 0, selected.location == words.location else { return false }
            make(.paragraph, lines: selected)
        default:
            return false
        }
        return true
    }

    /// ⇧⏎ is the same command as ⌥⏎, a new line: AppKit's key bindings give ⇧⏎ the plain ⏎'s
    /// `insertNewline:`, which sends.
    override func keyDown(with event: NSEvent) {
        let shiftReturn = event.modifierFlags.contains(.shift) && [36, 76].contains(event.keyCode)
        guard shiftReturn, !hasMarkedText() else { return super.keyDown(with: event) }
        doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
    }

    /// A character typed may close a mark typed before it (``ComposerShorthand``).
    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let typed = string as? String ?? (string as? NSAttributedString)?.string ?? ""
        guard typed.utf16.count == 1, " `*_~".contains(typed), !pasting, !hasMarkedText(), isEditable else { return }
        shorten()
    }

    /// The mark just typed made a format, where it is one: at a paragraph's start the block it starts, its mark taken out; else
    /// the words it closes in their style, both marks taken out and the style not carried on. Never in code.
    private func shorten() {
        guard let storage = textStorage else { return }
        let caret = selectedRange(), string = storage.mutableString
        guard caret.length == 0, caret.location <= string.length else { return }
        let kind = kind(at: caret.location), paragraph = ComposerStyle.paragraph(of: string, at: caret.location)
        guard kind != .code, caret.location >= paragraph.words.location else { return }
        let typed = NSRange(location: paragraph.words.location, length: caret.location - paragraph.words.location), line = string.substring(with: typed)
        if kind == .paragraph, let block = ComposerShorthand.block(line) {
            let rest = NSMutableAttributedString(attributedString: ComposerStyle.styles(storage.attributedSubstring(from: paragraph.whole)))
            rest.deleteCharacters(in: NSRange(location: 0, length: typed.length))
            let whole = NSRange(location: 0, length: rest.length)
            if block == .code {
                for key in ComposerStyle.all { rest.removeAttribute(key, range: whole) }
            }
            rest.addAttribute(ComposerStyle.kind, value: block.boxed, range: whole)
            let last = NSMaxRange(paragraph.whole) == string.length && NSMaxRange(paragraph.words) == NSMaxRange(paragraph.whole)
            replace(paragraph.whole, with: rest, last: last ? block : lastKind, select: NSRange(location: paragraph.whole.location, length: 0))
            return
        }
        guard let closed = ComposerShorthand.closed(line) else { return }
        let range = NSRange(location: typed.location + closed.open.lowerBound, length: closed.close.upperBound - closed.open.lowerBound)
        var plain = NSRange()
        guard storage.attribute(ComposerStyle.code, at: range.location, longestEffectiveRange: &plain, in: range) == nil, plain == range else { return }
        let text = NSMutableAttributedString(attributedString: ComposerStyle.styles(storage.attributedSubstring(from: range)))
        text.deleteCharacters(in: NSRange(location: text.length - closed.close.count, length: closed.close.count))
        text.deleteCharacters(in: NSRange(location: 0, length: closed.open.count))
        let style = Self.style(closed.style)
        Self.set(style, on: true, in: text)
        replace(range, with: text, last: lastKind, select: NSRange(location: range.location + text.length, length: 0))
        var typing = typingAttributes
        typing[style] = nil
        typingAttributes = typing
        composer?.showFormats()
    }

    private static func style(_ style: ComposerShorthand.Style) -> NSAttributedString.Key {
        switch style {
        case .strong: ComposerStyle.strong
        case .emphasis: ComposerStyle.emphasis
        case .struck: ComposerStyle.struck
        case .code: ComposerStyle.code
        }
    }

    // MARK: Copy and paste

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [Self.composedType, .string]
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [Self.composedType, .string]
    }

    /// A copy is the selection's plain words, and beside them its Markdown, which only a composer reads: a part of one line is
    /// copied as words in their styles, whole lines as what they are.
    override func writeSelection(to pasteboard: NSPasteboard, types _: [NSPasteboard.PasteboardType]) -> Bool {
        guard let storage = textStorage else { return false }
        let selected = selectedRange()
        guard selected.length > 0 else { return false }
        let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selected)), string = storage.mutableString
        let line = ComposerStyle.paragraph(of: string, at: selected.location).words
        if NSMaxRange(selected) <= NSMaxRange(line), selected != line { part.removeAttribute(ComposerStyle.kind, range: NSRange(location: 0, length: part.length)) }
        pasteboard.declareTypes([Self.composedType, .string], owner: nil)
        pasteboard.setString(part.string, forType: .string)
        pasteboard.setString(ComposerStyle.composed(part, last: kind(at: NSMaxRange(selected))).markdown, forType: Self.composedType)
        return true
    }

    override func copy(_: Any?) {
        _ = writeSelection(to: pasteboard, types: writablePasteboardTypes)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, writeSelection(to: pasteboard, types: writablePasteboardTypes) else { return }
        delete(sender)
    }

    override func paste(_: Any?) {
        _ = take(from: pasteboard)
    }

    override func pasteAsPlainText(_: Any?) {
        guard let plain = pasteboard.string(forType: .string) else { return }
        typeIn(plain)
    }

    /// A drop is read as a paste is.
    override func readSelection(from pasteboard: NSPasteboard, type _: NSPasteboard.PasteboardType) -> Bool {
        take(from: pasteboard)
    }

    /// What `pasteboard` holds in place of the selection: a composer's copy with its styles, words copied from inside a line
    /// taking the kind of the line they land in; an address over selected words
    /// their link; any other words plain, in the styles being typed. Nothing else brings a style in.
    private func take(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let selected = selectedRange(), plain = pasteboard.string(forType: .string)
        if let markdown = pasteboard.string(forType: Self.composedType) {
            let composed = Self.spaced(ComposedText(markdown: markdown), as: plain ?? ""), styled = ComposerStyle.styled(composed)
            var text = styled.text, last = NSMaxRange(selected) == storage.length ? styled.last : lastKind
            if composed.lines.count == 1, composed.lines.first?.kind == .paragraph {
                let words = NSMutableAttributedString(attributedString: text), whole = NSRange(location: 0, length: words.length), line = kind(at: selected.location)
                if line == .code {
                    for key in ComposerStyle.all { words.removeAttribute(key, range: whole) }
                }
                words.addAttribute(ComposerStyle.kind, value: line.boxed, range: whole)
                (text, last) = (words, lastKind)
            }
            replace(selected, with: text, last: last, select: NSRange(location: selected.location + text.length, length: 0))
            return true
        }
        guard let plain else { return false }
        if selected.length > 0, let url = Self.address(plain), linkTarget != nil {
            link(url, over: selected)
            return true
        }
        typeIn(plain)
        return true
    }

    /// `plain` typed in place of the selection, its line ends of any sort line breaks.
    private func typeIn(_ plain: String) {
        var words = plain.replacingOccurrences(of: "\r\n", with: "\n")
        for end in ["\r", "\u{2028}", "\u{2029}", "\u{85}"] { words = words.replacingOccurrences(of: end, with: "\n") }
        pasting = true
        defer { pasting = false }
        insertText(words, replacementRange: selectedRange())
    }

    /// `composed`, read from Markdown, with the spaces `plain` starts and ends with, which Markdown drops from a paragraph's ends:
    /// `plain` is the Markdown itself for a draft, whose last word may wait for its next, and a copy's plain words for a paste.
    static func spaced(_ composed: ComposedText, as plain: String) -> ComposedText {
        var composed = composed
        let lead = String(plain.prefix { $0 == " " }), tail = String(plain.reversed().prefix { $0 == " " })
        guard !composed.lines.isEmpty, lead.count < plain.count else { return composed }
        if !lead.isEmpty, composed.lines[0].kind != .code, !composed.lines[0].text.hasPrefix(" ") { composed.lines[0].spans.insert(ComposedText.Span(lead), at: 0) }
        let end = composed.lines.count - 1
        if !tail.isEmpty, composed.lines[end].kind != .code, !composed.lines[end].text.hasSuffix(" ") { composed.lines[end].spans.append(ComposedText.Span(tail)) }
        return composed
    }
}

extension ComposerField: NSTextStorageDelegate {
    /// Told on the main thread, where the text is edited: the field, a text view and so no `Sendable`, is its own there.
    nonisolated func textStorage(_: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
        guard mask.contains(.editedCharacters) else { return }
        nonisolated(unsafe) let field = self
        MainActor.assumeIsolated { field.edited(range, by: changeInLength) }
    }
}
