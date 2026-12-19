import AppKit
import SailChat
import SailControls
import SailLook

/// A thread's composer at the conversation's foot (DESIGN-SYSTEM.md section 5, Composer): a card on the `field` ground in the
/// `line-2` hairline (`FieldPaint.quiet`), the composer's corner and the raised shadow, its edge the same focused or not (the caret
/// is the mark), its words and its rows 12 pt inside it. Its field (``ComposerField``) shows the words as they will read once
/// sent: strong, stressed, struck, code and links, lists, quotes and code blocks, a mention standing in the medium weight; it grows
/// to 40% of its pane and then scrolls, ⏎ sending and ⇧⏎ a new line, but in a list, a quote or a code block, where ⏎ makes the next
/// line and on an empty one leaves the block (never while an input method is composing). What is sent, and what a draft keeps, is
/// its Markdown (``text``), at most ``ComposerBox/longest`` long: a longer one stays and the line above the card says by how much.
///
/// Over the words, while `Aa` shows it, the formatting row (``ComposerFormatBar``), a choice kept on this Mac. Its toolbar, 28
/// tall at its foot: at the start `@`, which types one and so opens the list of whom to mention, and `Aa`; after them, where a
/// thread offers one, the agent chip (``AgentChoice``), a quiet small button with its chevron: the agent a send brings in or the
/// thread's own, opening the channel's agents where the person may choose one, dimmed with why where not; at the end Send, a 28
/// square with an arrow up: the primary, its fill shown while there is something to send and the disabled primary's neutral well
/// while not, Queue while the agent's turn is open, secondary while a card waits, whose button is then the one primary; Stop (⌘.),
/// a neutral square of Send's size, before it while a turn the person may stop is open, turning once asked; mirrored right to
/// left. Above the card, one quiet line for what went wrong or why the person's words are a comment. No attach and no voice:
/// nothing behind them yet.
@MainActor
package final class ComposerView: NSView {
    static let foot = ConversationMeasure.composer.foot, lineHeight = TextStyle.body.lineHeight, padding = ConversationMeasure.composer.padding
    /// Its toolbar: the controls' row, and the room over it.
    static let bar = ConversationMeasure.composer.bar, barGap = ConversationMeasure.composer.barGap
    /// Its foot's buttons: small, in a control's corners like every button, `edge` inside the box's.
    static let control = ButtonSize.small
    /// The margin the composer keeps around its box.
    package static let room = ConversationMeasure.composer.room
    /// Under the line above the box, as far as the working line's words end above it.
    static let lineFoot = Look.Space.l
    /// Where the formatting row's being shown is kept on this Mac.
    static let formattingKey = "sail.composer.formatting"
    static let mentionSomeone = "Mention someone", showFormatting = "Show formatting", hideFormatting = "Hide formatting"

    let field: ComposerField
    /// The box's shadow, behind it: lifted a little off the page.
    let raised: ShadowView
    let fieldScroll = NSScrollView()
    let placeholder = Words.wrapping()
    let send: SailButton
    let stop: SailButton
    /// The agent chip; hidden where nothing shows it.
    let agent: SailButton
    /// `@`: types one, which lists whom to mention.
    let mention: SailButton
    /// `Aa`: shows and hides the formatting row.
    let formats: SailButton
    let formatBar: ComposerFormatBar
    /// The line above it: a refusal, or why the person's words are a comment.
    let notice = Words.wrapping(copyable: true)

    let box = FlippedView()
    private var ink: ChatInk
    private let defaults: UserDefaults?
    /// Its look: a change repaints it where it stands, its words, their selection, the keys and what floats over it kept.
    package var look: Look {
        get { ink.look }
        set {
            guard newValue != ink.look else { return }
            ink = ChatInk(look: newValue, mono: ink.mono, titles: ink.titles)
            paint()
        }
    }
    /// A card waits on the person: its button is the one primary.
    private var answering = false
    /// The pane's height it may grow to a share of (``ConversationMeasure/composer``); none, one line's.
    package var pane = 0.0
    /// Whether the formatting row shows: the person's choice, kept on this Mac.
    private(set) var formatting: Bool

    var onSend: @MainActor (String) -> Void = { _ in }
    var onStop: @MainActor () -> Void = {}
    /// Its words changed: what a draft keeps is read from ``text`` when it is wanted, never as each key lands.
    var onDraft: @MainActor () -> Void = {}
    /// The text changed (true), or only the caret moved (false).
    var onTyped: @MainActor (Bool) -> Void = { _ in }
    /// The agent chip was pressed.
    var onAgent: @MainActor () -> Void = {}
    /// A key the field's ⏎, arrows or Escape would act on, offered first to what floats over the
    /// composer: true when that took it.
    var onKey: @MainActor (Selector) -> Bool = { _ in false }
    /// Link was asked for words that link to the address given, or to none: the address to link them to is answered, nil for no
    /// link, or nothing where the person lets it be.
    var onLink: @MainActor (URL?, @escaping @MainActor (URL?) -> Void) -> Void = { _, _ in }

    package init(ink: ChatInk, defaults: UserDefaults? = nil) {
        self.ink = ink
        self.defaults = defaults
        formatting = defaults?.bool(forKey: Self.formattingKey) ?? false
        field = ComposerField(look: ink.look, mono: ink.mono)
        raised = ShadowView(.raised, look: ink.look)
        send = SailButton(icon: .up, label: "Send", kind: .primary, size: Self.control, look: ink.look, target: nil, action: nil)
        stop = SailButton(icon: .stop, label: "Stop", kind: .secondary, size: Self.control, look: ink.look, target: nil, action: nil)
        agent = SailButton(AgentChoice.noAgent, kind: .quiet, size: Self.control, popUp: true, look: ink.look, target: nil, action: nil)
        mention = SailButton("@", kind: .quiet, size: Self.control, look: ink.look, target: nil, action: nil)
        formats = SailButton("Aa", kind: .quiet, size: Self.control, look: ink.look, target: nil, action: nil)
        formatBar = ComposerFormatBar(look: ink.look, mono: ink.mono)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.Corner.chatBox
        box.layer?.borderWidth = Look.hairline
        raised.radius = Look.Corner.chatBox
        field.composer = self
        paint()
        field.delegate = self
        fieldScroll.documentView = field
        fieldScroll.hasVerticalScroller = true
        fieldScroll.autohidesScrollers = true
        fieldScroll.scrollerStyle = .overlay
        fieldScroll.drawsBackground = false
        notice.font = .interface(.small)
        notice.isHidden = true
        send.target = self
        send.action = #selector(sendPressed)
        send.hint(Keys.chord(.send).key, through: field, mono: ink.mono)
        stop.target = self
        stop.action = #selector(stopPressed)
        agent.target = self
        agent.action = #selector(agentPressed)
        agent.isHidden = true
        mention.target = self
        mention.action = #selector(mentionPressed)
        mention.tip = Self.mentionSomeone
        mention.setAccessibilityLabel(Self.mentionSomeone)
        formats.target = self
        formats.action = #selector(formatsPressed)
        formatBar.onFormat = { [weak self] format in self?.format(format) }
        addSubview(raised)
        addSubview(notice)
        addSubview(box)
        for view in [formatBar, fieldScroll, placeholder, mention, formats, agent, stop, send] as [NSView] {
            box.addSubview(view)
        }
        showFormatting()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Its box, its field's caret, selection and what it draws, its placeholder and its buttons in its look's inks: what a
    /// change of look changes, and nothing else.
    private func paint() {
        let look = ink.look
        box.layer?.borderColor = NSColor(FieldPaint.quiet(look: look)).cgColor
        box.layer?.backgroundColor = NSColor(Tint(look.surface).over(look.field)).cgColor
        raised.look = look
        for button in [send, stop, agent, mention, formats] {
            button.look = look
        }
        formatBar.look = look
        field.look = look
        if !placeholder.stringValue.isEmpty { placeholder.attributedStringValue = placed(placeholder.stringValue) }
        if !notice.isHidden { showNotice() }
    }

    /// `words` as its placeholder draws them.
    private func placed(_ words: String) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: ink.bodyFont, .foregroundColor: NSColor(ink.look.textTertiary), .paragraphStyle: ComposerDress.body.lines()])
    }

    override package var isFlipped: Bool {
        true
    }

    /// Its words as Markdown: what is sent, and what a draft keeps and is shown from again, styled, the spaces it ends with kept,
    /// so a draft's last word still waits for its next.
    var text: String {
        get { field.composed.markdown }
        set {
            field.load(ComposerField.spaced(ComposedText(markdown: newValue), as: newValue))
            textChanged()
        }
    }

    /// Its words as they stand, no style: what a mention's name is looked for in.
    var words: String {
        field.words
    }

    /// What it offers now, from `composer`; `placeholder` what its words do; whether a card is `answering`; `line` what is said
    /// above it.
    package func show(_ composer: Composer, placeholder words: String, answering: Bool, line: (words: String, tone: Tint, tip: String?)?) {
        let verb = composer.verb
        self.answering = answering
        send.title = verb == .queue ? "Queue" : "Send"
        sendAllowed = verb != nil
        offerSend()
        stop.isHidden = composer.stop == nil
        stop.keyEquivalent = composer.stop == .stop ? Keys.chord(.stop).key : ""
        stop.keyEquivalentModifierMask = Keys.chord(.stop).flags
        if composer.stop == .stop, !stopKeyed {
            stop.shortcut(Keys.chord(.stop).key, modifiers: Keys.chord(.stop).flags, mono: ink.mono)
            stopKeyed = true
        }
        stop.fly(composer.stop == .stopping ? "Stopping" : nil)
        if placeholder.stringValue != words {
            placeholder.attributedStringValue = placed(words)
        }
        said = line
        showNotice()
        showFormats()
        needsLayout = true
    }

    /// What the pane says above it.
    private var said: (words: String, tone: Tint, tip: String?)?
    /// Why the words were not sent: they are longer than a message may be. Said above it, in place of the pane's line, until
    /// the words change.
    private var tooLong: String?

    private func showNotice() {
        let line = tooLong.map { (words: $0, tone: Tint(ink.look.error), tip: String?.none) } ?? said
        let changed = notice.stringValue != (line?.words ?? "") || notice.isHidden != (line == nil)
        notice.stringValue = line?.words ?? ""
        notice.textColor = line.map { NSColor($0.tone) }
        notice.tip = line?.tip
        notice.isHidden = line == nil
        if changed { fitNeeded() }
    }

    /// The agent chip as `offer` says it; nil hides it.
    func show(agent offer: AgentChoice?) {
        agent.isHidden = offer == nil
        guard let offer else { return }
        agent.title = offer.says
        agent.isEnabled = offer.chooses
        agent.why = offer.chooses ? nil : offer.tip
        needsLayout = true
    }

    /// The formatting row and `Aa` as the person's choice has them.
    private func showFormatting() {
        formatBar.isHidden = !formatting
        formats.held = formatting
        formats.tip = formatting ? Self.hideFormatting : Self.showFormatting
        formats.setAccessibilityLabel(formats.tip)
        revealsCaret = true
        showFormats()
        fitNeeded()
    }

    /// Each format's button as the selection has it, while the row shows: on, or off and why; all off while the words are not
    /// the person's to change.
    func showFormats() {
        guard formatting else { return }
        formatBar.locked = !field.isEditable
        formatBar.show { format in (field.has(format), field.off(format)) }
        formatBar.names(keys: KeyHolder.holds(field))
    }

    /// It is laid out again, and what holds it with it: its height may have changed.
    func fitNeeded() {
        needsLayout = true
        superview?.needsLayout = true
    }

    /// Its height `width` wide: the line above, its words at the box's edge; in the box the formatting row where it shows, the
    /// field as tall as its words (one line at least, at most what 40% of its pane holds), the toolbar; its margin around the box.
    package func fit(_ width: Double) -> Double {
        let boxWidth = max(0, width - 2 * Self.room), start = Self.room
        var y = Self.room
        if !notice.isHidden {
            let size = notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: boxWidth, height: 1000)) ?? .zero
            notice.frame = NSRect(x: start - NSTextField.labelPadding, y: y, width: boxWidth + 2 * NSTextField.labelPadding, height: Double(size.height))
            y += Double(size.height) + Self.lineFoot
        }
        let top = Self.padding + Look.hairline, row = formatting ? Self.bar + Self.barGap : 0
        let inner = boxWidth - 2 * top, chrome = 2 * top + row + Self.barGap + Self.bar
        let most = max(1, ((pane * ConversationMeasure.composer.tallest - chrome) / Self.lineHeight).rounded(.down)) * Self.lineHeight
        let hint = placeholder.isHidden ? 0 : Double(placeholder.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner + 2 * NSTextField.labelPadding, height: 1000)).height ?? 0)
        let fieldHeight = max(min(most, field.textHeight(inner)), hint)
        let boxHeight = top + row + fieldHeight + Self.barGap + Self.bar + top
        box.frame = NSRect(x: start, y: y, width: boxWidth, height: boxHeight)
        raised.frame = box.frame
        formatBar.frame = NSRect(x: top, y: top, width: inner, height: Self.bar)
        fieldScroll.frame = NSRect(x: top, y: top + row, width: inner, height: fieldHeight)
        field.frame.size.width = inner
        field.textContainer?.size = NSSize(width: inner, height: CGFloat.greatestFiniteMagnitude)
        placeholder.frame = NSRect(x: top - NSTextField.labelPadding, y: top + row, width: inner + 2 * NSTextField.labelPadding, height: max(Self.lineHeight, hint))
        layoutBar(width: boxWidth, top: top + row + fieldHeight + Self.barGap)
        if revealsCaret {
            revealsCaret = false
            field.revealCaret()
        }
        return y + boxHeight + Self.foot
    }

    /// The toolbar's buttons in their 28 row from `top`, `padding` inside the card's sides: Send at the end and Stop before it;
    /// at the start `@` and `Aa`, 4 pt apart, then the agent chip, its name cut to the room Send and Stop leave it.
    private func layoutBar(width: Double, top: Double) {
        let middle = top + Self.bar / 2, edge = Self.padding + Look.hairline
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func place(_ button: SailButton, at x: Double) {
            let size = button.intrinsicContentSize, start = rightToLeft ? width - x - Double(size.width) : x
            button.frame = button.frame(forAlignmentRect: NSRect(x: start, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)))
        }
        var trailing = width - edge
        for button in [send, stop] where !button.isHidden {
            trailing -= Double(button.intrinsicContentSize.width)
            place(button, at: trailing)
            trailing -= ConversationMeasure.composer.buttonGap
        }
        var leading = edge
        for button in [mention, formats] {
            place(button, at: leading)
            leading += Double(button.intrinsicContentSize.width) + Look.Space.xs
        }
        if !agent.isHidden {
            leading += Look.Space.xs
            agent.widest = max(0, trailing - leading - Look.Space.s)
            place(agent, at: leading)
        }
    }

    /// A click on the card that none of its controls takes goes to the field, as a person clicking into the composer means it: the
    /// placeholder is words drawn over the empty field, and the card's padding is the field's edge, never targets of their own.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === placeholder || hit === box ? field : hit
    }

    /// Hidden, it gives up the keys: no one sees what is typed in it, or sent from it.
    override package func viewDidHide() {
        super.viewDidHide()
        if KeyHolder.isFirst(field) { window?.makeFirstResponder(nil) }
    }

    /// Send: the words go as their Markdown, an empty line at their end left behind; words longer than a message may be stay,
    /// and the line above says by how much.
    @objc func sendPressed() {
        guard send.isEnabled else { return }
        var composed = field.composed
        while let last = composed.lines.last, last.text.isEmpty { composed.lines.removeLast() }
        let said = composed.markdown
        tooLong = ComposerBox.tooLong(said.utf16.count)
        showNotice()
        guard tooLong == nil else { return }
        onSend(said)
    }

    @objc func stopPressed() {
        onStop()
    }

    @objc func agentPressed() {
        onAgent()
    }

    /// `@`: the field takes the keys and an `@` is typed where the caret is, after a space where it would not start a word, so
    /// the list of whom to mention opens as if the person had typed it.
    @objc func mentionPressed() {
        guard field.isEditable, !field.hasMarkedText(), window?.makeFirstResponder(field) == true else { return }
        let caret = field.selectedRange().location, length = field.textStorage?.length ?? 0
        let before = caret > 0 && caret <= length ? field.textStorage.flatMap { UnicodeScalar($0.mutableString.character(at: caret - 1)) } : nil
        let spaced = before.map { !CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
        field.insertText(spaced ? " @" : "@", replacementRange: field.selectedRange())
    }

    @objc func formatsPressed() {
        formatting.toggle()
        defaults?.set(formatting, forKey: Self.formattingKey)
        showFormatting()
    }

    /// `format` asked by its button, or by its key through the menu bar: the field takes the keys and does it.
    func format(_ format: ComposerFormat) {
        if !KeyHolder.isFirst(field) { window?.makeFirstResponder(field) }
        field.apply(format)
        showFormats()
    }

    /// Link's address asked for what the field would link (``ComposerField/linkTarget``), and put on it, or taken off, as it
    /// is answered.
    func askLink() {
        guard let target = field.linkTarget else { return }
        onLink(target.url) { [weak self] url in
            self?.field.link(url, over: target.range)
            self?.showFormats()
        }
    }

    /// The words changed since it was last laid out: the caret is brought into sight once it is, where the words outgrew it.
    private var revealsCaret = false

    func textChanged() {
        revealsCaret = true
        placeholder.isHidden = !field.isBlank
        if tooLong != nil {
            tooLong = nil
            showNotice()
        }
        offerSend()
        showFormats()
        onDraft()
        onTyped(true)
        fitNeeded()
    }

    private var stopKeyed = false

    /// Whether the composer's verb lets a message go now.
    var sendAllowed = true
    /// Send takes a message only when the verb lets one go and the field holds words: then the primary's fill, unless a card
    /// waits; else the disabled primary's neutral well.
    private func offerSend() {
        send.isEnabled = sendAllowed && field.hasWords
        send.kind = ComposerBox.primary(answering: answering) ? .primary : .secondary
    }

    /// The formats' tooltips name their keys only while the field holds the keys.
    private lazy var keysWatch = HolderWatch { [weak self] in self?.showFormats() }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keysWatch.watch(window)
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        _ = fit(Double(bounds.width))
    }
}

extension ComposerView: NSTextViewDelegate {
    package func textDidChange(_: Notification) {
        textChanged()
    }

    package func textViewDidChangeSelection(_: Notification) {
        showFormats()
        onTyped(false)
    }

    /// ⏎ sends; ⌥⏎, and ⇧⏎ through ``ComposerField``, make a new line; in a list, a quote or a code block ⏎ and ⌫ are the
    /// block's first (``ComposerField/takes(_:)``); nothing sends while an input method composes, which takes ⏎ itself.
    package func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !view.hasMarkedText() else { return false }
        if onKey(command) { return true }
        if field.takes(command) { return true }
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        sendPressed()
        return true
    }
}
