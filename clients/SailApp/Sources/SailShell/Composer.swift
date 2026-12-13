import AppKit
import SailChat
import SailControls
import SailLook

/// The composer at the conversation's foot (4b, 1d, 4g; the owner's box of 1 Dec): a box on the
/// page in the quiet field's hairline (`FieldPaint.quiet`) with round corners and the raised shadow,
/// never the accent's edge or a halo, focused or not (the caret keeps the accent); a field that
/// grows to eight lines and then scrolls, ⏎ sending and ⇧⏎ a new line (never while an input method
/// is composing); along its foot the mode control at the start, its words starting where the
/// field's do, shown only where it fits whole; the model control before Send and Stop, its name
/// cut at its end to the room the mode control leaves it, and gone only where even a cut name
/// cannot stand or the mode control does not fit, which it gives way to; and at the end Send, an
/// arrow up: the one
/// primary while there is something to send, neutral and dimmed while there is not, Queue while a
/// turn is open, secondary while a card waits, whose button is then the one primary; Stop (⌘.), a
/// neutral square of Send's size, before it while a turn is open, turning once asked; mirrored
/// right to left. Over its text the chips of the files it holds to send (``AttachedChips``), and
/// before Send, while Send waits for their uploads, the words that say so; while a drag of files is
/// over the chat it wears the accent's 1 pt edge, where input would go. Above it the queued
/// messages, and one quiet line for what went wrong. Gone once the chat ended, a line in its place.
@MainActor
package final class ComposerView: NSView {
    static let foot = ConversationMeasure.composer.foot, lineHeight = TextStyle.body.lineHeight, most = 8, inset = (x: Look.Space.l, top: Look.Space.m, bottom: Look.Space.xs), least = 40.0
    /// The room its foot's controls keep from its sides and its bottom.
    static let edge = Look.Space.s
    /// Its foot: the controls, their room under them and a cluster's over them.
    static let bar = edge + ButtonSize.small.height + Look.Space.xs
    /// Its foot's buttons: small, in a control's corners like every button, `edge` inside the box's.
    static let control = ButtonSize.small
    /// The least room the model control's name is read in, cut: a few letters and the mark of the cut.
    static let leastName = 40.0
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
    let mode: ModeMenu
    let model: ModelMenu
    /// The line above it: a refusal, a message that may have been sent, Reconnecting; or, ended,
    /// what stands in its place.
    let notice = Words.wrapping(copyable: true)
    /// The files held to send, over the text.
    let attached: AttachedChips
    /// Why Send waits, said before it on its line.
    let waiting = NSTextField(labelWithString: "")
    /// A drag of what the chat attaches is over it: the accent's edge says where it would go.
    var over = false {
        didSet { box.layer?.borderColor = NSColor(over ? Tint(ink.look.accent) : FieldPaint.quiet(look: ink.look)).cgColor }
    }

    private(set) var chips: [NSView] = []
    private var chipped: [String] = []
    /// Where the ended line's hairlines run, once the chat ended.
    private var divider: (y: Double, from: Double, to: Double)?
    let box = FlippedView()
    private let ink: ChatInk
    /// Whether it is gone, the chat ended or gone: the line says so in its place.
    private(set) var closed = false
    /// A card waits on the person: its button is the one primary.
    private var answering = false

    var onSend: @MainActor (String) -> Void = { _ in }
    var onStop: @MainActor () -> Void = {}
    var onDraft: @MainActor (String) -> Void = { _ in }
    /// A key the field's ⏎, arrows or Escape would act on, offered first to what floats over the
    /// composer: true when that took it.
    var onKey: @MainActor (Selector) -> Bool = { _ in false }
    /// A drag holding this is over the field, or (nil) gone: what the chat does with it, nothing
    /// for a drag the field keeps.
    var onDrag: @MainActor (NSPasteboard?) -> NSDragOperation = { _ in [] }
    var onDropped: @MainActor (NSPasteboard) -> Bool = { _ in false }
    /// ⌘V asks this first: true once the chat attached what the pasteboard holds.
    var onPaste: @MainActor (NSPasteboard) -> Bool = { _ in false }

    package init(ink: ChatInk) {
        self.ink = ink
        field = ComposerField()
        raised = ShadowView(.raised, look: ink.look)
        send = SailButton(icon: .up, label: "Send", kind: .primary, size: Self.control, look: ink.look, target: nil, action: nil)
        stop = SailButton(icon: .stop, label: "Stop", kind: .secondary, size: Self.control, look: ink.look, target: nil, action: nil)
        mode = ModeMenu(ink: ink)
        model = ModelMenu(ink: ink)
        attached = AttachedChips(look: ink.look)
        super.init(frame: .zero)
        waiting.font = .interface(.small)
        waiting.textColor = NSColor(ink.look.textTertiary)
        waiting.isHidden = true
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.Corner.panel
        box.layer?.borderWidth = Look.hairline
        box.layer?.borderColor = NSColor(FieldPaint.quiet(look: ink.look)).cgColor
        box.layer?.backgroundColor = NSColor(ink.look.surface).cgColor
        raised.radius = Look.Corner.panel
        field.composer = self
        field.font = ink.bodyFont
        field.textColor = NSColor(ink.look.text)
        field.insertionPointColor = NSColor(ink.look.accent)
        field.typingAttributes = [.font: ink.bodyFont, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: Self.lines(ink)]
        field.paintSelection(ink.look)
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
        send.hint("⏎", through: field, mono: ink.mono)
        stop.target = self
        stop.action = #selector(stopPressed)
        addSubview(raised)
        addSubview(notice)
        addSubview(box)
        for view in [attached, fieldScroll, placeholder, mode.button, waiting, model.button, stop, send] as [NSView] {
            box.addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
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

    /// What it offers now, from `composer`; `placeholder` what its words do; whether a card is
    /// `answering`; `queued` the messages waiting above it; `line` what is said
    /// above it; `ended` the words in its place once the chat ended or is gone. The mode control is
    /// shown on its own (``mode``), the files it holds on their own (``attached``): `holds` whether
    /// it holds any, which Send sends with no words too; `waits` why Send waits.
    package func show(_ composer: Composer, placeholder words: String, answering: Bool, queued: [String], line: (words: String, tone: Tint, tip: String?)?, ended: String?, holds: Bool = false, waits: String? = nil) {
        closed = ended != nil
        self.holds = holds
        waiting.stringValue = waits ?? ""
        waiting.isHidden = waits == nil
        box.isHidden = closed
        let verb = composer.verb
        self.answering = answering
        send.title = verb == .queue ? "Queue" : "Send"
        sendAllowed = verb != nil
        offerSend()
        stop.isHidden = composer.stop == nil
        stop.keyEquivalent = composer.stop == .stop ? "." : ""
        stop.keyEquivalentModifierMask = .command
        if composer.stop == .stop, !stopKeyed {
            stop.shortcut(".", modifiers: .command, mono: ink.mono)
            stopKeyed = true
        }
        stop.fly(composer.stop == .stopping ? "Stopping" : nil)
        if placeholder.stringValue != words {
            placeholder.attributedStringValue = NSAttributedString(string: words, attributes: [.font: ink.bodyFont, .foregroundColor: NSColor(ink.look.textTertiary), .paragraphStyle: Self.lines(ink)])
        }
        showChips(queued)
        if let ended {
            notice.attributedStringValue = Draw.eyebrow(ended, mono: ink.mono, ink: ink.look.textTertiary)
            notice.tip = nil
        } else {
            notice.stringValue = line?.words ?? ""
            notice.textColor = line.map { NSColor($0.tone) }
            notice.tip = line?.tip
        }
        notice.isHidden = line == nil && ended == nil
        needsLayout = true
    }

    private func showChips(_ queued: [String]) {
        guard queued != chipped else { return }
        chipped = queued
        chips.forEach { $0.removeFromSuperview() }
        chips = queued.map { QueuedChip(words: $0, ink: ink) }
        chips.forEach(addSubview)
    }

    /// Its height `width` wide: the line above, its words at the box's edge, the chips, the field
    /// at its lines (at least 40 pt), the bar; its margin around the box. Once the chat
    /// ended, its line alone in the eyebrow's capitals, set apart as a divider across the column.
    package func fit(_ width: Double) -> Double {
        let boxWidth = max(0, width - 2 * Self.room), start = Self.room
        var y = Self.room
        divider = nil
        if !notice.isHidden {
            let size = notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: boxWidth, height: 1000)) ?? .zero
            if closed {
                y += Look.Space.m
                let wide = min(Double(size.width), boxWidth)
                notice.frame = NSRect(x: start + (boxWidth - wide) / 2, y: y, width: wide, height: Double(size.height))
                divider = (y + Double(size.height) / 2, start, start + boxWidth)
                needsDisplay = true
                return y + Double(size.height) + Self.foot
            }
            notice.frame = NSRect(x: start - NSTextField.labelPadding, y: y, width: boxWidth + 2 * NSTextField.labelPadding, height: Double(size.height))
            y += Double(size.height) + Self.lineFoot
        }
        for chip in chips {
            chip.frame = NSRect(x: start, y: y, width: boxWidth, height: QueuedChip.height)
            chip.needsLayout = true
            y += QueuedChip.height + ConversationMeasure.composer.chipGap
        }
        guard !closed else { return y + Self.foot }
        let inner = boxWidth - 2 * Self.inset.x
        let lines = min(Double(Self.most), max(1, (field.textHeight(inner) / Self.lineHeight).rounded()))
        let hint = placeholder.isHidden ? 0 : Double(placeholder.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner + 2 * NSTextField.labelPadding, height: 1000)).height ?? 0)
        let fieldHeight = max(Self.least, lines * Self.lineHeight, hint)
        attached.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        let held = attached.fit(inner), top = Self.inset.top + Look.hairline + (held > 0 ? held + Look.Space.m : 0)
        attached.frame = NSRect(x: Self.inset.x, y: Self.inset.top + Look.hairline, width: inner, height: held)
        let boxHeight = top + fieldHeight + Self.inset.bottom + Self.bar + Look.hairline
        box.frame = NSRect(x: start, y: y, width: boxWidth, height: boxHeight)
        raised.frame = box.frame
        fieldScroll.frame = NSRect(x: Self.inset.x, y: top, width: inner, height: fieldHeight)
        field.frame.size.width = inner
        field.textContainer?.size = NSSize(width: inner, height: CGFloat.greatestFiniteMagnitude)
        placeholder.frame = NSRect(x: Self.inset.x - NSTextField.labelPadding, y: top, width: inner + 2 * NSTextField.labelPadding, height: max(Self.lineHeight, hint))
        layoutBar(width: boxWidth, top: boxHeight - Self.bar - Look.hairline)
        needsDisplay = true
        return y + boxHeight + Self.foot
    }

    /// The foot's buttons, Send at the end, the model control before it and the mode control at the
    /// start, its words where the field's start: a small quiet button's words sit its padding
    /// inside its edge. The model control takes the room the mode control leaves, its name cut to
    /// it; where that is less than a cut name stands in it goes, and the mode stays: the mode says
    /// what the agent does without asking.
    private func layoutBar(width: Double, top: Double) {
        let middle = top + Self.bar + Look.hairline - Self.edge - ButtonSize.small.height / 2
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func place(_ button: SailButton, at x: Double) {
            let size = button.intrinsicContentSize, start = rightToLeft ? width - x - Double(size.width) : x
            button.frame = button.frame(forAlignmentRect: NSRect(x: start, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)))
        }
        var trailing = width - Self.edge
        for button in [send, stop] where !button.isHidden {
            trailing -= Double(button.intrinsicContentSize.width)
            place(button, at: trailing)
            trailing -= ConversationMeasure.composer.buttonGap
        }
        if !waiting.isHidden {
            let size = waiting.intrinsicContentSize
            trailing -= Double(size.width)
            waiting.frame = waiting.frame(forAlignmentRect: NSRect(x: rightToLeft ? width - trailing - Double(size.width) : trailing, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)))
            trailing -= Look.Space.s
        }
        let leading = Self.inset.x - ButtonSize.small.padding - Look.hairline
        let modeEnd = mode.shows ? leading + Double(mode.button.intrinsicContentSize.width) + Look.Space.s : leading
        model.button.widest = max(0, trailing - modeEnd)
        model.button.isHidden = !model.shows || trailing - modeEnd < Self.control.width(label: Self.leastName, mark: false, hint: ButtonSize.chevron)
        if !model.button.isHidden {
            trailing -= Double(model.button.intrinsicContentSize.width)
            place(model.button, at: trailing)
        }
        mode.button.isHidden = !mode.shows || leading + Double(mode.button.intrinsicContentSize.width) > trailing - Look.Space.s
        if !mode.button.isHidden { place(mode.button, at: leading) }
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

    func textChanged() {
        placeholder.isHidden = !field.string.isEmpty
        offerSend()
        onDraft(field.string)
        needsLayout = true
        superview?.needsLayout = true
    }

    private var stopKeyed = false

    /// Whether the composer's verb lets a message go now.
    var sendAllowed = true
    /// Whether it holds files to send.
    private var holds = false

    /// Send takes a message only when the verb lets one go and the field holds words or the box
    /// files: then it is the accent's one fill in the box, unless a card waits; else it is neutral,
    /// dimmed.
    private func offerSend() {
        send.isEnabled = sendAllowed && (holds || ComposerBox.hasWords(field.string))
        send.kind = ComposerBox.primary(sends: send.isEnabled, answering: answering) ? .primary : .secondary
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        _ = fit(Double(bounds.width))
    }

    /// The ended line's rules either side of its words (A7's `.endl`), each a hairline on whole
    /// pixels, the gap counted from the words, not the label's padding around them.
    override package func draw(_: NSRect) {
        if let divider {
            NSColor(ink.look.separator).setFill()
            let gap = Look.Space.m, y = divider.y - Look.hairline / 2, words = notice.frame.insetBy(dx: NSTextField.labelPadding, dy: 0)
            for (from, to) in [(divider.from, Double(words.minX) - gap), (Double(words.maxX) + gap, divider.to)] where to > from {
                backingAlignedRect(NSRect(x: from, y: y, width: to - from, height: Look.hairline), options: .alignAllEdgesNearest).fill()
            }
        }
    }
}

extension ComposerView: NSTextViewDelegate {
    package func textDidChange(_: Notification) {
        textChanged()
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
    /// The pasteboard ⌘V reads: the general one, unless a test gives another.
    var pasteboard = NSPasteboard.general
    /// The drag over it is one the chat attaches, the pane's and not the text view's.
    var attaching = false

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

    /// ⇧⏎ is the same command as ⌥⏎, a new line: AppKit's key bindings give ⇧⏎ the plain ⏎'s
    /// `insertNewline:`, which sends.
    override func keyDown(with event: NSEvent) {
        let shiftReturn = event.modifierFlags.contains(.shift) && [36, 76].contains(event.keyCode)
        guard shiftReturn, !hasMarkedText() else { return super.keyDown(with: event) }
        doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
    }
}

/// A message queued while a turn is open: its words, in a dashed box above the composer, until it
/// is delivered.
@MainActor
final class QueuedChip: NSView {
    static let height = Look.Size.controlSmall

    let words = NSTextField(labelWithString: "")
    let waits = NSTextField(labelWithString: ChatWords.queued)

    init(words said: String, ink: ChatInk) {
        super.init(frame: .zero)
        wantsLayer = true
        let edge = CAShapeLayer()
        edge.fillColor = NSColor(ink.look.surface).cgColor
        edge.strokeColor = NSColor(ink.look.separatorStrong).cgColor
        edge.lineDashPattern = [3, 2]
        edge.lineWidth = Look.hairline
        layer?.addSublayer(edge)
        words.stringValue = ChatWords.queued(said)
        words.font = .interface(.small)
        words.textColor = NSColor(ink.look.textSecondary)
        words.lineBreakMode = .byTruncatingTail
        waits.font = .interface(.small)
        waits.textColor = NSColor(ink.look.textTertiary)
        addSubview(words)
        addSubview(waits)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        (layer?.sublayers?.first as? CAShapeLayer)?.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Look.Corner.control, cornerHeight: Look.Corner.control, transform: nil)
        layer?.sublayers?.first?.frame = bounds
        let waitsWidth = Double(waits.fittingSize.width), height = Double(words.fittingSize.height)
        waits.frame = NSRect(x: Double(bounds.width) - ConversationMeasure.composer.chipPad - waitsWidth, y: (Self.height - height) / 2, width: waitsWidth, height: height)
        words.frame = NSRect(x: ConversationMeasure.composer.chipPad, y: (Self.height - height) / 2, width: max(0, Double(bounds.width) - 3 * ConversationMeasure.composer.chipPad - waitsWidth), height: height)
    }
}
