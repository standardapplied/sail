import AppKit
import SailChat
import SailControls
import SailLook

/// The composer at the conversation's foot (4b, 1d, 4g): a field that grows to eight lines and
/// then scrolls, ⏎ sending and ⇧⏎ a new line (never while an input method is composing); Send the
/// one primary, Queue while a turn is open, each secondary and the field without its halo while a
/// card waits, whose button is then the one primary; Stop (⌘.) while one is, Stopping after;
/// Skills and the mode menu at its foot's start, each shown only where it fits whole; above it the
/// queued messages, and one quiet line for what went wrong. Gone once the chat ended, a line in
/// its place.
@MainActor
final class ComposerView: NSView {
    static let width = 548.0, foot = 14.0, lineHeight = 21.0, most = 8, inset = (x: 13.0, top: 11.0, bottom: 4.0), bar = 36.0, least = 40.0
    /// Room around the box for the focus halo, which the composer draws outside it.
    static let room = Halo.width
    /// Under the line above the box, as far as the working line's words end above it.
    static let lineFoot = 13.0

    let field: ComposerField
    let fieldScroll = NSScrollView()
    let placeholder = Words.wrapping()
    let send: SailButton
    let stop: SailButton
    let skills: SailButton
    let mode: ModeMenu
    let newLine = NSTextField(labelWithString: "⇧⏎ new line")
    /// The line above it: a refusal, a message that may have been sent, Reconnecting; or, ended,
    /// what stands in its place.
    let notice = Words.wrapping(copyable: true)
    private(set) var chips: [NSView] = []
    private var chipped: [String] = []
    /// Where the ended line's hairlines run, once the chat ended.
    private var divider: (y: Double, from: Double, to: Double)?
    let box = FlippedView()
    private let ink: ChatInk
    private var holder: HolderWatch?
    /// Whether it is gone, the chat ended or gone: the line says so in its place.
    private(set) var closed = false
    /// A card waits on the person: its button is the one primary and its ring the one ring.
    private var answering = false

    var onSend: @MainActor (String) -> Void = { _ in }
    var onStop: @MainActor () -> Void = {}
    var onDraft: @MainActor (String) -> Void = { _ in }
    var onSkills: @MainActor () -> Void = {}
    /// A key the field's ⏎, arrows or Escape would act on, offered first to what floats over the
    /// composer: true when that took it.
    var onKey: @MainActor (Selector) -> Bool = { _ in false }

    init(ink: ChatInk) {
        self.ink = ink
        field = ComposerField()
        send = SailButton("Send", kind: .primary, size: .small, look: ink.look, target: nil, action: nil)
        stop = SailButton("Stop", kind: .secondary, size: .small, look: ink.look, target: nil, action: nil)
        skills = SailButton("Skills", kind: .quiet, size: .small, icon: .slash, look: ink.look, target: nil, action: nil)
        mode = ModeMenu(ink: ink)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.borderWidth = Look.hairline
        box.layer?.backgroundColor = NSColor(ink.look.surface).cgColor
        box.layer?.shadowOpacity = 0.06
        box.layer?.shadowRadius = 9
        box.layer?.shadowOffset = CGSize(width: 0, height: -6)
        field.composer = self
        field.font = ink.bodyFont
        field.textColor = NSColor(ink.look.text)
        field.insertionPointColor = NSColor(ink.look.accent)
        field.typingAttributes = [.font: ink.bodyFont, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: Self.lines(ink)]
        field.selectedTextAttributes = [.backgroundColor: NSColor(ink.look.textSelection)]
        field.delegate = self
        fieldScroll.documentView = field
        fieldScroll.hasVerticalScroller = true
        fieldScroll.autohidesScrollers = true
        fieldScroll.scrollerStyle = .overlay
        fieldScroll.drawsBackground = false
        newLine.font = ink.codeFont(10.5)
        newLine.textColor = NSColor(ink.look.textTertiary)
        notice.font = .systemFont(ofSize: Look.Step.footnote.points)
        notice.isHidden = true
        send.target = self
        send.action = #selector(sendPressed)
        send.hint("⏎", through: field, mono: ink.mono)
        stop.target = self
        stop.action = #selector(stopPressed)
        skills.target = self
        skills.action = #selector(skillsPressed)
        addSubview(notice)
        addSubview(box)
        for view in [fieldScroll, placeholder, skills, mode.button, newLine, stop, send] as [NSView] {
            box.addSubview(view)
        }
        paintEdge()
        holder = HolderWatch { [weak self] in self?.keysMoved() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The field's lines, which its placeholder shares so both sit on one baseline.
    private static func lines(_ ink: ChatInk) -> NSParagraphStyle {
        ink.style(ink.bodyFont, line: 1.5)
    }

    override var isFlipped: Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        holder?.watch(window)
        keysMoved()
    }

    var text: String {
        get { field.string }
        set {
            field.string = newValue
            textChanged()
        }
    }

    /// What it offers now, from `composer`; `placeholder` what its words do; Skills while `skills`;
    /// whether a card is `answering`; `queued` the messages waiting above it; `line` what is said
    /// above it; `ended` the words in its place once the chat ended or is gone. The mode menu is
    /// shown on its own (``mode``).
    func show(_ composer: Composer, placeholder words: String, skills offered: Bool, answering: Bool, queued: [String], line: (words: String, tone: Tint, tip: String?)?, ended: String?) {
        closed = ended != nil
        box.isHidden = closed
        let verb = composer.verb
        self.answering = answering
        send.kind = answering ? .secondary : .primary
        send.title = verb == .queue ? "Queue" : "Send"
        newLine.stringValue = verb == .queue ? "⏎ queue" : "⇧⏎ new line"
        sendAllowed = verb != nil
        send.isEnabled = sendAllowed && !text.allSatisfy(\.isWhitespace)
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
        skillsOffered = offered
        showChips(queued)
        if let ended {
            notice.attributedStringValue = Draw.text(ended, ink.mono.font(Look.Step.caption.points) as NSFont, ink.look.textTertiary, tracking: Look.Tracking.eyebrow, upper: true)
            notice.toolTip = nil
        } else {
            notice.stringValue = line?.words ?? ""
            notice.textColor = line.map { NSColor($0.tone) }
            notice.toolTip = line?.tip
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
    /// at its lines (at least 40 pt), the bar; the halo's room around the box. Once the chat
    /// ended, its line alone in the eyebrow's capitals, set apart as a divider across the column.
    func fit(_ width: Double) -> Double {
        let boxWidth = min(Self.width, max(0, width - 2 * Self.room))
        let start = (width - boxWidth) / 2
        var y = Self.room
        divider = nil
        if !notice.isHidden {
            let size = notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: boxWidth, height: 1000)) ?? .zero
            if closed {
                y += 12
                let wide = min(Double(size.width), boxWidth)
                notice.frame = NSRect(x: start + (boxWidth - wide) / 2, y: y, width: wide, height: Double(size.height))
                divider = (y + Double(size.height) / 2, start, start + boxWidth)
                needsDisplay = true
                return y + Double(size.height) + Self.foot
            }
            notice.frame = NSRect(x: start - ChatInk.labelPadding, y: y, width: boxWidth + 2 * ChatInk.labelPadding, height: Double(size.height))
            y += Double(size.height) + Self.lineFoot
        }
        for chip in chips {
            chip.frame = NSRect(x: start, y: y, width: boxWidth, height: QueuedChip.height)
            chip.needsLayout = true
            y += QueuedChip.height + 6
        }
        guard !closed else { return y + Self.foot }
        let inner = boxWidth - 2 * Self.inset.x
        let lines = min(Double(Self.most), max(1, (field.textHeight(inner) / Self.lineHeight).rounded()))
        let hint = placeholder.isHidden ? 0 : Double(placeholder.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner + 2 * ChatInk.labelPadding, height: 1000)).height ?? 0)
        let fieldHeight = max(Self.least, lines * Self.lineHeight, hint)
        let boxHeight = Self.inset.top + fieldHeight + Self.inset.bottom + Self.bar + 2 * Look.hairline
        box.frame = NSRect(x: start, y: y, width: boxWidth, height: boxHeight)
        fieldScroll.frame = NSRect(x: Self.inset.x, y: Self.inset.top + Look.hairline, width: inner, height: fieldHeight)
        field.frame.size.width = inner
        field.textContainer?.size = NSSize(width: inner, height: CGFloat.greatestFiniteMagnitude)
        placeholder.frame = NSRect(x: Self.inset.x - ChatInk.labelPadding, y: Self.inset.top + Look.hairline, width: inner + 2 * ChatInk.labelPadding, height: max(Self.lineHeight, hint))
        layoutBar(width: boxWidth, top: boxHeight - Self.bar - Look.hairline)
        needsDisplay = true
        return y + boxHeight + Self.foot
    }

    private func layoutBar(width: Double, top: Double) {
        let middle = top + (Self.bar - 6) / 2 + 2
        var trailing = width - 6
        for button in [send, stop] where !button.isHidden {
            let size = button.intrinsicContentSize
            trailing -= Double(size.width)
            button.frame = button.frame(forAlignmentRect: NSRect(x: trailing, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)))
            trailing -= 6
        }
        if !newLine.isHidden {
            let size = newLine.fittingSize
            trailing -= Double(size.width) + 2
            newLine.frame = NSRect(x: trailing, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height))
        }
        var leading = 6.0
        for (tool, offered) in [(skills, skillsOffered), (mode.button, !mode.offers.isEmpty)] {
            let size = tool.intrinsicContentSize
            tool.isHidden = !offered || leading + Double(size.width) > trailing - 8
            guard !tool.isHidden else { continue }
            tool.frame = tool.frame(forAlignmentRect: NSRect(x: leading, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height)))
            leading += Double(size.width) + 2
        }
    }

    /// Skills is offered: the chat's session item came, naming them.
    private var skillsOffered = false

    @objc func sendPressed() {
        guard send.isEnabled else { return }
        let said = text
        onSend(said)
    }

    @objc func stopPressed() {
        onStop()
    }

    @objc func skillsPressed() {
        onSkills()
    }

    func textChanged() {
        placeholder.isHidden = !field.string.isEmpty
        send.isEnabled = sendAllowed && !field.string.allSatisfy(\.isWhitespace)
        onDraft(field.string)
        needsLayout = true
        superview?.needsLayout = true
    }

    private var stopKeyed = false

    /// Whether the composer's verb lets a message go now.
    var sendAllowed = true

    /// The field holds the keys: the edge in the accent with its halo, and ⇧⏎ said.
    private func keysMoved() {
        paintEdge()
    }

    private func paintEdge() {
        let focused = KeyHolder.holds(field)
        box.layer?.borderColor = NSColor(focused ? Tint(ink.look.accent) : ink.look.separatorStrong).cgColor
        box.layer?.shadowOpacity = focused ? 0 : 0.06
        newLine.isHidden = !focused
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        _ = fit(Double(bounds.width))
    }

    /// The focus halo around the box, as the house fields draw theirs (4b's 3 pt ring), or the
    /// ended line's rules either side of its words (A7's `.endl`), each a hairline on whole pixels,
    /// the gap counted from the words, not the label's padding around them.
    override func draw(_: NSRect) {
        if let divider {
            NSColor(ink.look.separator).setFill()
            let gap = 12.0, y = divider.y - Look.hairline / 2, words = notice.frame.insetBy(dx: ChatInk.labelPadding, dy: 0)
            for (from, to) in [(divider.from, Double(words.minX) - gap), (Double(words.maxX) + gap, divider.to)] where to > from {
                backingAlignedRect(NSRect(x: from, y: y, width: to - from, height: Look.hairline), options: .alignAllEdgesNearest).fill()
            }
        }
        guard !closed, !answering, KeyHolder.holds(field) else { return }
        Draw.halo(Halo(ring: ink.look.focusHalo, gap: nil, gapWidth: 0), around: box.frame, radius: 8)
    }
}

extension ComposerView: NSTextViewDelegate {
    func textDidChange(_: Notification) {
        textChanged()
    }

    /// ⏎ sends and ⇧⏎ (or ⌥⏎) makes a new line; nothing sends while an input method composes,
    /// which takes ⏎ itself.
    func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !view.hasMarkedText() else { return false }
        if onKey(command) { return true }
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            view.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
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
}

/// A message queued while a turn is open: its words, in a dashed box above the composer, until it
/// is delivered.
@MainActor
final class QueuedChip: NSView {
    static let height = 30.0

    let words = NSTextField(labelWithString: "")
    let waits = NSTextField(labelWithString: "Queued")

    init(words said: String, ink: ChatInk) {
        super.init(frame: .zero)
        wantsLayer = true
        let edge = CAShapeLayer()
        edge.fillColor = NSColor(ink.look.surface).cgColor
        edge.strokeColor = NSColor(ink.look.separatorStrong).cgColor
        edge.lineDashPattern = [3, 2]
        edge.lineWidth = Look.hairline
        layer?.addSublayer(edge)
        words.stringValue = "“\(said.split(whereSeparator: \.isNewline).joined(separator: " "))”"
        words.font = .systemFont(ofSize: Look.Step.footnote.points)
        words.textColor = NSColor(ink.look.textSecondary)
        words.lineBreakMode = .byTruncatingTail
        waits.font = .systemFont(ofSize: Look.Step.footnote.points)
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
        (layer?.sublayers?.first as? CAShapeLayer)?.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Look.contentRadius, cornerHeight: Look.contentRadius, transform: nil)
        layer?.sublayers?.first?.frame = bounds
        let waitsWidth = Double(waits.fittingSize.width), height = Double(words.fittingSize.height)
        waits.frame = NSRect(x: Double(bounds.width) - 10 - waitsWidth, y: (Self.height - height) / 2, width: waitsWidth, height: height)
        words.frame = NSRect(x: 10, y: (Self.height - height) / 2, width: max(0, Double(bounds.width) - 30 - waitsWidth), height: height)
    }
}
