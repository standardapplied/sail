import AppKit
import SailLook

/// Inline code as the app draws it among words (the chat's, a banner's command): mono 1.5 pt under
/// the words around it, on a wash drawn around its glyphs with room each side, never a line-tall
/// background.
public enum InlineCode {
    /// The wash's colour, on the code's characters.
    public static let wash = NSAttributedString.Key("SailInlineCode")
    /// The wash's room before and after the code's glyphs.
    public static let padding = Look.Space.xs

    /// Code among words in `font`: in `mono` where there is one, on the look's hover fill.
    public static func attributes(_ font: NSFont, mono: LabelFont?, look: Look) -> [NSAttributedString.Key: Any] {
        [.font: mono.map { $0.font(.code) as NSFont } ?? font, wash: NSColor(look.fillHover)]
    }

    /// Room after the character at `index`, as before code and after its last character.
    public static func pad(_ text: NSMutableAttributedString, at index: Int) {
        guard index >= 0, index < text.length else { return }
        text.addAttribute(.kern, value: padding, range: NSRange(location: index, length: 1))
    }

    /// Each run of code's wash in `view`, line by line: its glyphs and their padding, as tall as its
    /// font and a point more each way, never the line's height; in the colour the layout draws it
    /// with now where a change of look gave it one (``SelectableText/ink(as:)``).
    /// How far above and below its glyphs a wash stands.
    static let rise = 1.0

    @MainActor
    public static func washes(in view: NSTextView) -> [(box: NSRect, wash: NSColor)] {
        guard let storage = view.textStorage, let layout = view.layoutManager else { return [] }
        var washes: [(box: NSRect, wash: NSColor)] = []
        storage.enumerateAttribute(wash, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            let inked = layout.temporaryAttribute(wash, atCharacterIndex: range.location, effectiveRange: nil)
            guard let wash = (inked ?? value) as? NSColor else { return }
            washes += boxes(of: range, in: view).map { ($0, wash) }
        }
        return washes
    }

    /// The boxes of one run of code's wash, the characters at `range` of `view`'s text, a box on each line it stands on.
    @MainActor
    public static func boxes(of range: NSRange, in view: NSTextView) -> [NSRect] {
        guard let storage = view.textStorage, let layout = view.layoutManager, let container = view.textContainer, range.length > 0, NSMaxRange(range) <= storage.length,
              let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        else { return [] }
        var boxes: [NSRect] = []
        let origin = view.textContainerOrigin, glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, line, _ in
            let part = NSIntersectionRange(glyphs, line)
            guard part.length > 0 else { return }
            let box = layout.boundingRect(forGlyphRange: part, in: container), baseline = Double(fragment.minY) + Double(layout.location(forGlyphAt: part.location).y)
            boxes.append(NSRect(
                x: Double(box.minX) - padding + Double(origin.x), y: baseline - Double(font.ascender) - rise + Double(origin.y),
                width: Double(box.width) + padding, height: Double(font.ascender - font.descender) + 2 * rise
            ))
        }
        return boxes
    }

    @MainActor
    public static func drawWashes(in view: NSTextView) {
        for (box, wash) in washes(in: view) {
            wash.setFill()
            NSBezierPath(roundedRect: box, xRadius: Look.Corner.mark, yRadius: Look.Corner.mark).fill()
        }
    }
}

/// The words of a banner or a card, which the person can select and copy with ⌘C. The command it
/// is given, where the words hold it, is drawn as inline code with a copy icon right after it on its
/// line, which puts exactly the command on the pasteboard; the words are drawn as they are written.
@MainActor
public final class SaidText: NSView {
    static let copyGap = Look.Space.xs
    /// Holds the copy icon's room after the command, kept out of what ⌘C copies.
    static let room = NSAttributedString.Key("SailCopyRoom")

    /// The kit's copy icon, after a command the words hold.
    public let copyControl: SailButton
    /// The command the words hold and offer to copy; nil when they hold none.
    public var command: String? {
        asked.flatMap { (shown.string as NSString).range(of: $0).location == NSNotFound ? nil : $0 }
    }

    let text = SelectableText()
    private let mono: LabelFont?
    private var shown = NSAttributedString()
    private var asked: String?

    /// A new look gives the command's wash its colour and measures nothing: no size depends on it.
    public var look: Look {
        didSet {
            copyControl.look = look
            text.paintSelection(look)
            text.ink(as: marked)
        }
    }

    /// What ⌘C and Copy write to: the person's pasteboard; a test's own.
    public var pasteboard: NSPasteboard {
        get { text.pasteboard }
        set { text.pasteboard = newValue }
    }

    public init(look: Look, mono: LabelFont?) {
        self.look = look
        self.mono = mono
        copyControl = SailButton(icon: .copy, label: "Copy", kind: .quiet, size: .row, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        copyControl.target = self
        copyControl.action = #selector(copyCommand)
        copyControl.isHidden = true
        text.paintSelection(look)
        addSubview(text)
        addSubview(copyControl)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// The words as the person reads and copies them.
    public var string: String {
        text.plain(NSRange(location: 0, length: text.textStorage?.length ?? 0))
    }

    /// Shows `words` as they are written, and `command`, where they hold it, as code with the copy
    /// icon after it. The words it shows already, in other colours, are only drawn in those.
    public func show(_ words: NSAttributedString, command: String? = nil) {
        guard !shown.isEqual(to: words) || asked != command else { return }
        let recoloured = asked == command && Self.shape(shown).isEqual(to: Self.shape(words))
        shown = words
        asked = command
        let marked = marked
        if !recoloured {
            text.textStorage?.setAttributedString(marked)
            copyControl.isHidden = self.command == nil
            needsLayout = true
            invalidateIntrinsicContentSize()
        }
        text.ink(as: marked)
    }

    /// `words` less their colour: what their lines and their size come of.
    private static func shape(_ words: NSAttributedString) -> NSAttributedString {
        let shape = NSMutableAttributedString(attributedString: words)
        shape.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: shape.length))
        return shape
    }

    /// The words as the text holds them: the command as code on the look's wash, the copy icon's
    /// room after it.
    private var marked: NSAttributedString {
        let marked = NSMutableAttributedString(attributedString: shown)
        guard let command else { return marked }
        let found = (shown.string as NSString).range(of: command)
        let font = shown.attribute(.font, at: found.location, effectiveRange: nil) as? NSFont ?? .interface(.label)
        var room = shown.attributes(at: found.upperBound - 1, effectiveRange: nil)
        room[.font] = NSFont.spacer
        room[.kern] = 2 * Self.copyGap + Double(copyControl.intrinsicContentSize.width)
        room[Self.room] = true
        marked.insert(NSAttributedString(string: "\u{202F}", attributes: room), at: found.upperBound)
        marked.addAttributes(InlineCode.attributes(font, mono: mono, look: look), range: found)
        InlineCode.pad(marked, at: found.location - 1)
        InlineCode.pad(marked, at: found.upperBound - 1)
        return marked
    }

    /// The words' height at `width`, wrapping: the copy icon sits in their line.
    public func height(width: Double) -> Double {
        text.fit(width)
    }

    /// Where its last `count` characters are laid out, in its own coordinates: each one's box, its line's height, and its
    /// baseline down from the box's top. A card draws typed dots over the room its words hold for them so.
    package func lastBoxes(_ count: Int) -> [(box: NSRect, baseline: Double)] {
        guard let storage = text.textStorage, let layout = text.layoutManager, let container = text.textContainer, storage.length >= count else { return [] }
        layout.ensureLayout(for: container)
        let origin = text.textContainerOrigin, at = text.frame.origin
        return (storage.length - count ..< storage.length).map { index in
            let glyph = layout.glyphIndexForCharacter(at: index)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let box = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let placed = NSRect(x: Double(at.x + origin.x + box.minX), y: Double(at.y + origin.y + line.minY), width: Double(box.width), height: Double(line.height))
            return (placed, Double(layout.location(forGlyphAt: glyph).y))
        }
    }

    /// The words' width unwrapped, as wide as their longest line, the copy icon's room in it.
    public var unwrappedWidth: Double {
        text.widest()
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(width: bounds.width > 0 ? Double(bounds.width) : SelectableText.unwrapped))
    }

    override public func setFrameSize(_ newSize: NSSize) {
        let widened = newSize.width != frame.width
        super.setFrameSize(newSize)
        needsLayout = true
        if widened { invalidateIntrinsicContentSize() }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width)
        text.frame = NSRect(x: 0, y: 0, width: width, height: text.fit(width))
        guard !copyControl.isHidden, let room = text.room, let chip = InlineCode.washes(in: text).last?.box else { return }
        let size = copyControl.intrinsicContentSize
        copyControl.frame = NSRect(
            x: Double(room.midX) - Double(size.width) / 2, y: Double(chip.midY) - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)
        )
    }

    @objc func copyCommand() {
        guard let command else { return }
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        copyControl.icon = .check
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Look.Timing.said))
            self?.copyControl.icon = .copy
        }
    }
}

/// Words that are selected as text is and never edited; ⌘C writes the selection as plain words.
/// They take the keys only from a click in them, never from the key-view loop, a view giving the
/// keys up or a window looking for a view to give them to; the click takes them from whoever held
/// them, a terminal or a field under a card, and gives them back on Escape, on a key typed (which
/// goes on to that holder), on a click elsewhere, and when the words hide or leave the window.
@MainActor
final class SelectableText: NSTextView {
    var pasteboard = NSPasteboard.general
    private var clicked = false
    private weak var holder: NSResponder?
    private var clicks: Any?

    override var acceptsFirstResponder: Bool {
        clicked
    }

    override func becomeFirstResponder() -> Bool {
        guard clicked, super.becomeFirstResponder() else { return false }
        clicks = clicks ?? NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.clickedElsewhere(event) }
            return event
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        takeKeys()
        super.mouseDown(with: event)
    }

    /// A press in the words: they take the keys before AppKit tracks the press, as AppKit asks
    /// ``acceptsFirstResponder`` before the press and they refuse it unclicked, remembering who held
    /// them to give them back.
    func takeKeys() {
        guard let window, window.firstResponder !== self else { return }
        holder = window.firstResponder
        clicked = true
        if !window.makeFirstResponder(self) { clicked = false }
    }

    override func keyDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { return super.keyDown(with: event) }
        guard let typedTo = giveBack(), typedTo !== window, event.keyCode != Self.escape else { return }
        typedTo.keyDown(with: event)
    }

    /// Hidden, AppKit may move the keys on before ``viewDidHide()``: they still go back to their
    /// holder there.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, !isHiddenOrHasHiddenAncestor { letGo() }
        return resigned
    }

    override func viewDidHide() {
        super.viewDidHide()
        giveBack()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { giveBack() }
        super.viewWillMove(toWindow: newWindow)
    }

    private static let escape: UInt16 = 53

    /// A click anywhere in the app, as the words' monitor sees it while they hold the keys.
    func clickedElsewhere(_ event: NSEvent) {
        guard clicked, event.window === window else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !bounds.contains(point) { giveBack() }
    }

    /// The keys back with whoever held them before the click, while it is still in this window; the
    /// window's own when it is not. Answers who holds them now; nil when no click gave them these words.
    @discardableResult
    private func giveBack() -> NSResponder? {
        guard clicked, let window else { return nil }
        let back = holder.flatMap { ($0 as? NSView)?.window === window || $0 === window ? $0 : nil }
        if back == nil || !window.makeFirstResponder(back) { window.makeFirstResponder(nil) }
        letGo()
        return window.firstResponder
    }

    private func letGo() {
        clicked = false
        holder = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
    }

    init() {
        let storage = NSTextStorage(), layout = SelectionLayout(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        textContainerInset = .zero
        isEditable = false
        isSelectable = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Draws its words in the colours `words`, the same words, has: the layout's own to draw with,
    /// over the storage's, so new colours leave every line where it was measured.
    func ink(as words: NSAttributedString) {
        guard let layout = layoutManager else { return }
        for colour in [NSAttributedString.Key.foregroundColor, InlineCode.wash] {
            words.enumerateAttribute(colour, in: NSRange(location: 0, length: words.length)) { value, range, _ in
                if let value {
                    layout.addTemporaryAttribute(colour, value: value, forCharacterRange: range)
                } else {
                    layout.removeTemporaryAttribute(colour, forCharacterRange: range)
                }
            }
        }
        needsDisplay = true
    }

    /// Its height at `width`, lines wrapping.
    func fit(_ width: Double) -> Double {
        textContainer?.size = NSSize(width: max(width, 1), height: CGFloat.greatestFiniteMagnitude)
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        layout.ensureLayout(for: container)
        return Double(layout.usedRect(for: container).height).rounded(.up)
    }

    /// Its width unwrapped, as wide as its longest line: laid out apart from its own layout, which
    /// keeps the lines and the width it was laid out at.
    func widest() -> Double {
        let storage = NSTextStorage(attributedString: textStorage ?? NSAttributedString()), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: Self.unwrapped, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return Double(layout.usedRect(for: container).width).rounded(.up)
    }

    static let unwrapped = 10000.0

    override func copy(_: Any?) {
        let selected = plain(selectedRange())
        guard !selected.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(selected, forType: .string)
    }

    /// The words in `range` as the person reads them, without the copy icon's room.
    func plain(_ range: NSRange) -> String {
        guard let storage = textStorage else { return "" }
        let words = NSMutableString()
        storage.enumerateAttribute(SaidText.room, in: range) { room, part, _ in
            if room == nil { words.append(storage.attributedSubstring(from: part).string) }
        }
        return words as String
    }

    /// The copy icon's room after the command, in the view; nil when the words hold none.
    var room: NSRect? {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(SaidText.room, in: NSRange(location: 0, length: storage.length)) { room, part, stop in
            guard room != nil else { return }
            found = part
            stop.pointee = true
        }
        guard let found else { return nil }
        let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: found, actualCharacterRange: nil), in: container)
        return box.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        InlineCode.drawWashes(in: self)
        super.draw(dirtyRect)
    }
}
