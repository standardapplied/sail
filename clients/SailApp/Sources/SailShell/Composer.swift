import AppKit
import SailChat
import SailControls
import SailLook

/// A thread's composer at the conversation's foot (DESIGN-SYSTEM.md section 5, Composer): a card on the `field` ground in the
/// `line-2` hairline (`FieldPaint.quiet`), the composer's corner and the raised shadow, its edge the same focused or not (the caret
/// is the mark), its words and its toolbar 12 pt inside it; a field of plain words, a paste taken as plain text, that grows to 40%
/// of its pane and then scrolls, ⏎ sending and ⇧⏎ a new line (never while an input method is composing), a mention standing in
/// its text in the medium weight. Its toolbar, 28 tall at its foot: at the start where a thread offers one, the agent chip
/// (``AgentChoice``), a quiet small button with its chevron: the agent a send brings in or the thread's own, opening the channel's
/// agents where the person may choose one, dimmed with why where not; at the end Send, a 28 square with an arrow up: the primary,
/// its fill shown while there is something to send and the disabled primary's neutral well while not, Queue while the agent's
/// turn is open, secondary while a card waits, whose button is then the one primary; Stop (⌘.), a neutral square of Send's size,
/// before it while a turn the person may stop is open, turning once asked; mirrored right to left. Above the card, one quiet line
/// for what went wrong or why the person's words are a comment. No attach and no voice: nothing behind them yet.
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

    let field: ComposerField
    /// The box's shadow, behind it: lifted a little off the page.
    let raised: ShadowView
    let fieldScroll = NSScrollView()
    let placeholder = Words.wrapping()
    let send: SailButton
    let stop: SailButton
    /// The agent chip; hidden where nothing shows it.
    let agent: SailButton
    /// The line above it: a refusal, or why the person's words are a comment.
    let notice = Words.wrapping(copyable: true)

    let box = FlippedView()
    private var ink: ChatInk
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

    var onSend: @MainActor (String) -> Void = { _ in }
    var onStop: @MainActor () -> Void = {}
    var onDraft: @MainActor (String) -> Void = { _ in }
    /// The text changed (true), or only the caret moved (false).
    var onTyped: @MainActor (Bool) -> Void = { _ in }
    /// The agent chip was pressed.
    var onAgent: @MainActor () -> Void = {}
    /// A key the field's ⏎, arrows or Escape would act on, offered first to what floats over the
    /// composer: true when that took it.
    var onKey: @MainActor (Selector) -> Bool = { _ in false }

    package init(ink: ChatInk) {
        self.ink = ink
        field = ComposerField()
        raised = ShadowView(.raised, look: ink.look)
        send = SailButton(icon: .up, label: "Send", kind: .primary, size: Self.control, look: ink.look, target: nil, action: nil)
        stop = SailButton(icon: .stop, label: "Stop", kind: .secondary, size: Self.control, look: ink.look, target: nil, action: nil)
        agent = SailButton(AgentChoice.noAgent, kind: .quiet, size: Self.control, popUp: true, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.Corner.chatBox
        box.layer?.borderWidth = Look.hairline
        raised.radius = Look.Corner.chatBox
        field.composer = self
        field.font = ink.bodyFont
        field.typingAttributes = [.font: ink.bodyFont, .paragraphStyle: Self.lines(ink)]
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
        addSubview(raised)
        addSubview(notice)
        addSubview(box)
        for view in [fieldScroll, placeholder, agent, stop, send] as [NSView] {
            box.addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Its box, its field's words, caret and selection, its placeholder and its buttons in its look's inks: what a change of look
    /// changes, and nothing else.
    private func paint() {
        let look = ink.look
        box.layer?.borderColor = NSColor(FieldPaint.quiet(look: look)).cgColor
        box.layer?.backgroundColor = NSColor(Tint(look.surface).over(look.field)).cgColor
        raised.look = look
        for button in [send, stop, agent] {
            button.look = look
        }
        field.textColor = NSColor(look.text)
        field.insertionPointColor = NSColor(look.text)
        field.typingAttributes[.foregroundColor] = NSColor(look.text)
        field.paintSelection(look)
        if !placeholder.stringValue.isEmpty { placeholder.attributedStringValue = placed(placeholder.stringValue) }
    }

    /// `words` as its placeholder draws them.
    private func placed(_ words: String) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: ink.bodyFont, .foregroundColor: NSColor(ink.look.textTertiary), .paragraphStyle: Self.lines(ink)])
    }

    /// The field's lines, which its placeholder shares so both sit on one baseline.
    private static func lines(_ ink: ChatInk) -> NSParagraphStyle {
        TextSetting.interface(.body).lines()
    }

    override package var isFlipped: Bool {
        true
    }

    var text: String {
        get { field.string }
        set {
            field.string = newValue
            textChanged()
        }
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
        notice.stringValue = line?.words ?? ""
        notice.textColor = line.map { NSColor($0.tone) }
        notice.tip = line?.tip
        notice.isHidden = line == nil
        needsLayout = true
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

    /// The mentions standing at `ranges` of its text in the medium weight, the rest in the body's: drawn again whole, so a letter
    /// typed against a mention never keeps its weight.
    func emphasise(_ ranges: [NSRange]) {
        guard let storage = field.textStorage, !field.hasMarkedText() else { return }
        let strong = NSFont.interface(.body.weighted(.medium))
        storage.beginEditing()
        storage.addAttribute(.font, value: ink.bodyFont, range: NSRange(location: 0, length: storage.length))
        for range in ranges where NSMaxRange(range) <= storage.length {
            storage.addAttribute(.font, value: strong, range: range)
        }
        storage.endEditing()
        field.typingAttributes[.font] = ink.bodyFont
    }

    /// Its height `width` wide: the line above, its words at the box's edge, the field at its lines (one at least, at most as many as
    /// 40% of its pane holds), the toolbar; its margin around the box.
    package func fit(_ width: Double) -> Double {
        let boxWidth = max(0, width - 2 * Self.room), start = Self.room
        var y = Self.room
        if !notice.isHidden {
            let size = notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: boxWidth, height: 1000)) ?? .zero
            notice.frame = NSRect(x: start - NSTextField.labelPadding, y: y, width: boxWidth + 2 * NSTextField.labelPadding, height: Double(size.height))
            y += Double(size.height) + Self.lineFoot
        }
        let inner = boxWidth - 2 * (Self.padding + Look.hairline), chrome = 2 * (Self.padding + Look.hairline) + Self.barGap + Self.bar
        let most = max(1, ((pane * ConversationMeasure.composer.tallest - chrome) / Self.lineHeight).rounded(.down))
        let lines = min(most, max(1, (field.textHeight(inner) / Self.lineHeight).rounded()))
        let hint = placeholder.isHidden ? 0 : Double(placeholder.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner + 2 * NSTextField.labelPadding, height: 1000)).height ?? 0)
        let fieldHeight = max(lines * Self.lineHeight, hint)
        let top = Self.padding + Look.hairline
        let boxHeight = top + fieldHeight + Self.barGap + Self.bar + top
        box.frame = NSRect(x: start, y: y, width: boxWidth, height: boxHeight)
        raised.frame = box.frame
        fieldScroll.frame = NSRect(x: top, y: top, width: inner, height: fieldHeight)
        field.frame.size.width = inner
        field.textContainer?.size = NSSize(width: inner, height: CGFloat.greatestFiniteMagnitude)
        placeholder.frame = NSRect(x: top - NSTextField.labelPadding, y: top, width: inner + 2 * NSTextField.labelPadding, height: max(Self.lineHeight, hint))
        layoutBar(width: boxWidth, top: top + fieldHeight + Self.barGap)
        return y + boxHeight + Self.foot
    }

    /// The toolbar's buttons in their 28 row from `top`, `padding` inside the card's sides: Send at the end and Stop before it,
    /// the agent chip at the start; its name is cut to the room Send and Stop leave it.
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
        let leading = edge
        if !agent.isHidden {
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

    @objc func sendPressed() {
        guard send.isEnabled else { return }
        let said = text
        onSend(said)
    }

    @objc func stopPressed() {
        onStop()
    }

    @objc func agentPressed() {
        onAgent()
    }

    func textChanged() {
        placeholder.isHidden = !field.string.isEmpty
        offerSend()
        onDraft(field.string)
        onTyped(true)
        needsLayout = true
        superview?.needsLayout = true
    }

    private var stopKeyed = false

    /// Whether the composer's verb lets a message go now.
    var sendAllowed = true
    /// Send takes a message only when the verb lets one go and the field holds words: then the primary's fill, unless a card
    /// waits; else the disabled primary's neutral well.
    private func offerSend() {
        send.isEnabled = sendAllowed && ComposerBox.hasWords(field.string)
        send.kind = ComposerBox.primary(answering: answering) ? .primary : .secondary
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
        onTyped(false)
    }

    /// ⏎ sends; ⌥⏎, and ⇧⏎ through ``ComposerField``, make a new line; nothing sends while an input
    /// method composes, which takes ⏎ itself.
    package func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !view.hasMarkedText() else { return false }
        if onKey(command) { return true }
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        sendPressed()
        return true
    }
}

/// The composer's field: plain text only, pasted as plain text.
@MainActor
final class ComposerField: ArrowTextView {
    weak var composer: ComposerView?

    convenience init() {
        self.init(NSAttributedString(), tracksWidth: true)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
    }

    /// Its text's height at `width`, lines wrapping.
    func textHeight(_ width: Double) -> Double {
        guard let layout = layoutManager, let container = textContainer else { return ComposerView.lineHeight }
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = Double(layout.usedRect(for: container).height)
        let extra = string.hasSuffix("\n") ? ComposerView.lineHeight : 0
        return max(ComposerView.lineHeight, used + extra)
    }

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    /// ⇧⏎ is the same command as ⌥⏎, a new line: AppKit's key bindings give ⇧⏎ the plain ⏎'s
    /// `insertNewline:`, which sends.
    override func keyDown(with event: NSEvent) {
        let shiftReturn = event.modifierFlags.contains(.shift) && [36, 76].contains(event.keyCode)
        guard shiftReturn, !hasMarkedText() else { return super.keyDown(with: event) }
        doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
    }
}
