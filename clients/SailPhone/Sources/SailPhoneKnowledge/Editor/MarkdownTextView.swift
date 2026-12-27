import SailDesign
import SailTouchChat
import SailTouchLook
import UIKit

/// Lays the editor's text out with its hidden marks as nothing (a glyph of no width, never drawn), and draws beside each line what
/// its decoration says: a bullet, a task's box (ticked, a check in it), a quote's bar, a rule's hairline, a code block's ground;
/// inline code in a well. Nothing is put in the text for any of it.
final class MarkdownLayoutManager: WellLayoutManager, NSLayoutManagerDelegate {
    var dress: MarkdownDress?

    override init() {
        super.init()
        wellKeys = [MarkdownKey.well]
        delegate = self
        allowsNonContiguousLayout = true
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>, font: UIFont, forGlyphRange range: NSRange
    ) -> Int {
        guard let storage = textStorage, range.length > 0 else { return 0 }
        let first = characterIndexes[0], last = characterIndexes[range.length - 1]
        var anyHidden = false
        storage.enumerateAttribute(MarkdownKey.hidden, in: NSRange(location: first, length: last - first + 1)) { value, _, stop in
            if value != nil {
                anyHidden = true
                stop.pointee = true
            }
        }
        guard anyHidden else { return 0 }
        let changed = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: range.length)
        defer { changed.deallocate() }
        var hiddenUntil = -1
        var hidden = false
        for offset in 0 ..< range.length {
            let index = characterIndexes[offset]
            if index >= hiddenUntil {
                var effective = NSRange(location: index, length: 1)
                hidden = storage.attribute(MarkdownKey.hidden, at: index, effectiveRange: &effective) != nil
                hiddenUntil = NSMaxRange(effective)
            }
            changed[offset] = hidden ? .null : properties[offset]
        }
        layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, let container = textContainers.first, let dress else {
            return super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        var grounds: [CGRect] = []
        storage.enumerateAttribute(MarkdownKey.decor, in: characters) { value, range, _ in
            guard let decor = value as? MarkdownDecor else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            if decor.kind == .code {
                let top = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let bottom = lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                let rect = CGRect(x: origin.x, y: origin.y + top.minY, width: container.size.width, height: bottom.maxY - top.minY)
                if let last = grounds.last, abs(last.maxY - rect.minY) < 1 { grounds[grounds.count - 1] = last.union(rect) } else { grounds.append(rect) }
                return
            }
            var paragraphStart = range.location
            let words = storage.string as NSString
            while paragraphStart < NSMaxRange(range) {
                let paragraph = words.paragraphRange(for: NSRange(location: paragraphStart, length: 0))
                let end = min(NSMaxRange(paragraph), NSMaxRange(range))
                let first = shown(from: paragraph.location, to: end, in: storage)
                let last = max(first, end - 1)
                draw(decor, line: lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: first), effectiveRange: nil), last: lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: last), effectiveRange: nil), origin: origin, dress: dress, container: container)
                paragraphStart = NSMaxRange(paragraph)
            }
        }
        for ground in grounds {
            let rect = ground.insetBy(dx: 0, dy: -dress.lineSpacing)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: Look.Corner.control)
            UIColor(look.fillWell).setFill()
            path.fill()
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// The first character from `from` that is not hidden (a hidden one has no line of its own to stand on), else the last before
    /// `end`.
    private func shown(from: Int, to end: Int, in storage: NSTextStorage) -> Int {
        var at = from
        while at < end {
            var effective = NSRange(location: at, length: 1)
            guard storage.attribute(MarkdownKey.hidden, at: at, effectiveRange: &effective) != nil else { return at }
            at = NSMaxRange(effective)
        }
        return max(from, end - 1)
    }

    private func draw(_ decor: MarkdownDecor, line: CGRect, last: CGRect, origin: CGPoint, dress: MarkdownDress, container: NSTextContainer) {
        let body = dress.words.regular
        let firstLine = CGRect(x: origin.x + line.minX, y: origin.y + line.minY, width: line.width, height: line.height - dress.lineSpacing)
        switch decor.kind {
        case .bullet:
            let side = (body.pointSize * 0.3).rounded()
            let x = origin.x + decor.indent - ConversationMeasure.markerGap * TouchScale.growth - side * 1.5
            let dot = CGRect(x: x, y: firstLine.midY - side / 2, width: side, height: side)
            UIColor(look.textSecondary).setFill()
            UIBezierPath(ovalIn: dot).fill()
        case let .box(ticked):
            let side = (body.capHeight * 1.5).rounded()
            let x = origin.x + decor.indent - ConversationMeasure.markerGap * TouchScale.growth - side
            let box = CGRect(x: x, y: firstLine.midY - side / 2, width: side, height: side)
            let path = UIBezierPath(roundedRect: box, cornerRadius: Look.Corner.mark)
            if ticked {
                UIColor(look.inverse).setFill()
                path.fill()
                let check = UIBezierPath()
                check.move(to: CGPoint(x: box.minX + side * 0.27, y: box.midY))
                check.addLine(to: CGPoint(x: box.minX + side * 0.44, y: box.minY + side * 0.68))
                check.addLine(to: CGPoint(x: box.minX + side * 0.74, y: box.minY + side * 0.32))
                check.lineWidth = Look.hairline * 3
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                UIColor(look.onInverse).setStroke()
                check.stroke()
            } else {
                path.lineWidth = Look.hairline * 2
                UIColor(look.textTertiary).setStroke()
                path.stroke()
            }
        case let .quote(depth):
            UIColor(look.separatorDashed).setFill()
            for level in 0 ..< max(1, min(6, depth)) {
                let x = origin.x + dress.quote * Double(level)
                let bar = CGRect(x: x, y: origin.y + line.minY, width: ConversationMeasure.quoteBar, height: last.maxY - line.minY)
                UIBezierPath(roundedRect: bar, cornerRadius: Look.Corner.full(ConversationMeasure.quoteBar)).fill()
            }
        case .rule:
            let rule = CGRect(x: origin.x, y: firstLine.midY, width: container.size.width, height: Look.hairline)
            UIColor(look.separator).setFill()
            UIRectFill(rule)
        case .code:
            break
        }
    }
}

/// Refuses every drop of text into the editor: a drop is not an edit the editor can answer before it lands (drag text out still works).
final class MarkdownDrops: NSObject, UITextDropDelegate {
    func textDroppableView(_: UIView & UITextDroppable, proposalForDrop _: UITextDropRequest) -> UITextDropProposal {
        UITextDropProposal(operation: .forbidden)
    }
}

/// The editor's text view: TextKit 1 over ``MarkdownLayoutManager``, plain words in and out (a paste is the pasteboard's words, never
/// rich text), its own undo (so a mode's change keeps the steps, and nothing typed elsewhere is undone here), and the keys of the
/// registry for bold, italic, a link, code and save on a hardware keyboard.
@MainActor
final class MarkdownTextView: UITextView {
    let layout = MarkdownLayoutManager()
    let history = UndoManager()
    /// Backspace with nothing selected: true where the editor took it.
    var onBackspace: (() -> Bool)?
    /// A key of the registry pressed.
    var onKey: ((KeyAction) -> Void)?
    /// VoiceOver's actions for what is shown (each task's tick).
    var actions: (() -> [UIAccessibilityCustomAction])?

    override var undoManager: UndoManager? {
        history
    }

    init() {
        let storage = NSTextStorage()
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        backgroundColor = .clear
        allowsEditingTextAttributes = false
        autocapitalizationType = .sentences
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        writingToolsBehavior = .none
        textDropDelegate = MarkdownTextView.drops
        accessibilityIdentifier = "knowledge-editor"
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The words as VoiceOver reads them: the marks the editor hides left out.
    override var accessibilityValue: String? {
        get {
            let storage = textStorage
            let shown = NSMutableString(string: storage.string)
            var hidden: [NSRange] = []
            storage.enumerateAttribute(MarkdownKey.hidden, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if value != nil { hidden.append(range) }
            }
            for range in hidden.reversed() {
                shown.replaceCharacters(in: range, with: "")
            }
            return shown as String
        }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { actions?() ?? super.accessibilityCustomActions }
        set { super.accessibilityCustomActions = newValue }
    }

    override func deleteBackward() {
        if selectedRange.length == 0, markedTextRange == nil, onBackspace?() == true { return }
        super.deleteBackward()
    }

    /// A paste is the pasteboard's words as plain text, asked of the editor as typing is.
    override func paste(_ sender: Any?) {
        guard let words = UIPasteboard.general.string else { return super.paste(sender) }
        type(words)
    }

    /// Whether the words are shown as rich text (their marks hidden): what a copy and a cut put on the pasteboard is then the words
    /// shown, plain, never a fragment of Markdown whose marks would not pair when pasted back.
    var rich = true

    /// The selection's words as copied: the words shown, the marks the editor hides left out, in rich text; the Markdown itself in
    /// Markdown text.
    func copied(_ selection: NSRange) -> String {
        guard rich else { return textStorage.mutableString.substring(with: selection) }
        let shown = NSMutableString(string: textStorage.mutableString.substring(with: selection))
        var hidden: [NSRange] = []
        textStorage.enumerateAttribute(MarkdownKey.hidden, in: selection) { value, range, _ in
            if value != nil { hidden.append(NSRange(location: range.location - selection.location, length: range.length)) }
        }
        for range in hidden.reversed() {
            shown.replaceCharacters(in: range, with: "")
        }
        return shown as String
    }

    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        UIPasteboard.general.string = copied(selectedRange)
    }

    /// A cut copies the selection's words as shown and asks the editor for its deletion, as Backspace over it does.
    override func cut(_ sender: Any?) {
        let selection = selectedRange
        guard selection.length > 0 else { return }
        UIPasteboard.general.string = copied(selection)
        if asks(selection, "") { replace(selection) }
    }

    /// The selection taken as the text view's own deletion, the editor having left it to it.
    private func replace(_ selection: NSRange) {
        guard let start = position(from: beginningOfDocument, offset: selection.location), let end = position(from: start, offset: selection.length),
              let range = textRange(from: start, to: end)
        else { return }
        replace(range, withText: "")
    }

    /// `words` typed over the selection, asked of the editor first (a call of `insertText` from code does not ask the delegate as
    /// the keyboard's does): made here where the editor leaves it to the text view.
    func type(_ words: String) {
        if asks(selectedRange, words) { insertText(words) }
    }

    /// Whether the delegate leaves the edit of `range` to `words` to the text view.
    private func asks(_ range: NSRange, _ words: String) -> Bool {
        delegate?.textView?(self, shouldChangeTextIn: range, replacementText: words) ?? true
    }

    static let keys: [KeyAction] = [.bold, .italic, .link, .code, .save]
    static let drops = MarkdownDrops()

    override var keyCommands: [UIKeyCommand]? {
        Self.keys.map { (action: KeyAction) -> UIKeyCommand in
            let chord = Keys.chord(action)
            var flags: UIKeyModifierFlags = []
            if chord.command { flags.insert(.command) }
            if chord.shift { flags.insert(.shift) }
            if chord.option { flags.insert(.alternate) }
            if chord.control { flags.insert(.control) }
            let command = UIKeyCommand(title: Keys.binding(action).title, action: #selector(pressed(_:)), input: chord.key.lowercased(), modifierFlags: flags, propertyList: action.id)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func pressed(_ command: UIKeyCommand) {
        guard let id = command.propertyList as? String, let action = Self.keys.first(where: { $0.id == id }) else { return }
        onKey?(action)
    }

    /// The text view's own Bold and Italic (its edit menu, a keyboard's) are the editor's marks, never attributes.
    override func toggleBoldface(_: Any?) {
        onKey?(.bold)
    }

    override func toggleItalics(_: Any?) {
        onKey?(.italic)
    }

    override func toggleUnderline(_: Any?) {}
}
