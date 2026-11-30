import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook

/// What a card needs of its pane: the conversation it answers in; a denial carrying the composer's
/// words; a message sent again; and a draw, which measures again a card whose height changed.
@MainActor
protocol CardHost: AnyObject {
    var conversation: ChatConversation { get }
    func deny(_ id: String)
    func sendAgain(_ text: String)
    func resized(_ card: CardRow)
    /// A row that held the keys left: the composer takes them.
    func keysLeft()
}

/// A card on the conversation's column (2a, 4c, 4i): the surface in content corners under a
/// hairline, its parts one under the other at 12 pt sides, each its own room above it, and a footer
/// of buttons that wrap when they run out of room. Needs you edges it in the error's ink and its
/// 3 pt ring.
@MainActor
class CardRow: RowView {
    static let pad = 12.0, gap = 8.0
    let ink: ChatInk
    weak var host: CardHost?
    private(set) var parts: [NSView] = []
    private var room: [Double] = []
    let foot = CardFoot()
    private let ring = CALayer()

    init(ink: ChatInk, host: CardHost?) {
        self.ink = ink
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.contentRadius
        layer?.borderWidth = Look.hairline
        layer?.masksToBounds = false
        ring.cornerRadius = Look.contentRadius + 3
        ring.borderWidth = 3
        layer?.addSublayer(ring)
        foot.look = ink.look
        addSubview(foot)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Edged quietly on the surface, or as needing the person; `fill` in place of the surface.
    func edge(needs: Bool, fill: Tint? = nil, line: Tint? = nil) {
        layer?.backgroundColor = NSColor(fill ?? Tint(ink.look.surface)).cgColor
        layer?.borderColor = NSColor(line ?? (needs ? Tint(ink.look.error, alpha: 0.45) : ink.look.separatorStrong)).cgColor
        ring.borderColor = NSColor(Tint(ink.look.error, alpha: 0.1)).cgColor
        ring.isHidden = !needs
    }

    /// `views` as its parts, each `room` below the one shown before it, the card's gap by default.
    func setParts(_ views: [NSView], room: [Double]? = nil) {
        parts.forEach { $0.removeFromSuperview() }
        parts = views
        self.room = room ?? views.map { _ in Self.gap }
        parts.forEach(addSubview)
    }

    /// `words` in `font` and `tint`, lines `line` times the font's size.
    func attributed(_ words: String, _ font: NSFont, _ tint: Tint, line: Double = 1.45) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NSColor(tint), .paragraphStyle: ink.style(font, line: line)])
    }

    /// Selectable words in `font` and `tint`.
    func said(_ words: String, _ font: NSFont, _ tint: Tint, line: Double = 1.45) -> MessageText {
        MessageText(attributed(words, font, tint, line: line))
    }

    /// Its parts shown from `top`, each its room below the one before, at the sides' padding, then
    /// the footer under its hairline, and the ring around it all; its height.
    override func fit(_ width: Double) -> Double {
        let inner = max(1, width - 2 * Self.pad)
        var y = top, first = true
        for (part, room) in zip(parts, room) where !part.isHidden {
            y += first ? 0 : room
            first = false
            let height = Self.height(of: part, inner)
            part.frame = NSRect(x: Self.pad, y: y, width: inner, height: height)
            y += height
        }
        y += foot.isHidden ? Self.pad : foot.plain ? Self.gap : Self.pad
        if !foot.isHidden {
            foot.frame = NSRect(x: 0, y: y, width: width, height: foot.fit(width))
            y += Double(foot.frame.height)
        }
        ring.frame = NSRect(x: -3, y: -3, width: width + 6, height: y + 6)
        return y
    }

    /// Where its parts start.
    var top: Double {
        Self.pad
    }

    static func height(of view: NSView, _ width: Double) -> Double {
        switch view {
        case let text as MessageText: text.fit(width)
        case let fitted as Fitted: fitted.fit(width)
        default: Double(view.fittingSize.height)
        }
    }
}

/// A card's footer (`.cft`): its buttons in a row on the faintest wash under a hairline, the leading
/// ones from the start and the trailing ones at the end, wrapping onto lines of their own when the
/// card is too narrow for them.
@MainActor
final class CardFoot: Fitted {
    static let pad = (x: 12.0, y: 10.0), gap = 6.0
    var look = Look.light
    /// Its buttons alone, in the card's body: no hairline, no wash, no room above them.
    var plain = false
    private(set) var leading: [SailButton] = []
    private(set) var trailing: [SailButton] = []

    func show(leading: [SailButton], trailing: [SailButton]) {
        (self.leading + self.trailing).forEach { $0.removeFromSuperview() }
        self.leading = leading
        self.trailing = trailing
        (leading + trailing).forEach(addSubview)
        isHidden = leading.isEmpty && trailing.isEmpty
    }

    var buttons: [SailButton] {
        leading + trailing
    }

    override func fit(_ width: Double) -> Double {
        let room = width - 2 * Self.pad.x, height = ButtonSize.small.height
        var x = 0.0, y = plain ? 0 : Self.pad.y
        func place(_ button: SailButton, at left: Double) {
            let size = button.intrinsicContentSize
            button.frame = button.frame(forAlignmentRect: NSRect(x: Self.pad.x + left, y: y, width: Double(size.width), height: height))
        }
        for button in leading {
            let wide = Double(button.intrinsicContentSize.width)
            if x > 0, x + wide > room {
                x = 0
                y += height + Self.gap
            }
            place(button, at: x)
            x += wide + Self.gap
        }
        let tail = trailing.reduce(0.0) { $0 + Double($1.intrinsicContentSize.width) } + Double(max(0, trailing.count - 1)) * Self.gap
        if x > 0, x + tail > room {
            y += height + Self.gap
        }
        var end = room
        for button in trailing.reversed() {
            end -= Double(button.intrinsicContentSize.width)
            place(button, at: max(0, end))
            end -= Self.gap
        }
        needsDisplay = true
        return y + height + (plain ? CardRow.pad : Self.pad.y)
    }

    override func draw(_: NSRect) {
        guard !plain else { return }
        NSColor(Tint(look.surface.blended(toward: look.text.rgb, by: 0.02))).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Look.hairline).fill()
    }
}

/// A request the agent holds, as a card (4c, 4d, 2a): needs you and what it asks in the eyebrow;
/// a permission's words, what it acts on in mono, why, and one quiet line that opens every
/// sentence Always Allow keeps in place, whole; each question with its choices and Other; a plan
/// in Markdown. Its decisions in the footer, the first the one primary. Pressed, that button stays
/// down until the log answers it, the conversation taking no second answer; refused, the server's
/// words above the footer, or in its place once the request closed.
@MainActor
final class RequestCard: CardRow {
    private(set) var request: ChatModel.Request?
    let eyebrow = NSTextField(labelWithString: "")
    let glyph: StateGlyph
    /// The eyebrow whole, and short where the card is too narrow for it (4o).
    private var eyebrows = (whole: NSAttributedString(), short: NSAttributedString())
    private(set) var refusal: MessageText?
    private(set) var always: Disclosure?
    private var keeps: MessageText?
    private(set) var choices: [ChoiceRow] = []
    private var answerButton: SailButton?
    private var chosen: [ChatDecision: SailButton] = [:]

    override init(ink: ChatInk, host: CardHost?) {
        glyph = StateGlyph(side: 8, look: ink.look)
        super.init(ink: ink, host: host)
        glyph.mark = .needsYou
        addSubview(glyph)
        addSubview(eyebrow)
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .request(request) = row.kind, request.asksOnACard else { return false }
        let made = self.request?.asked == request.asked
        self.request = request
        if !made { build(request) }
        let open = request.closed == nil, words = request.refusal.flatMap(ChatWords.refusal)
        refusal?.isHidden = words == nil
        refusal?.show(attributed(words ?? "", .systemFont(ofSize: 12.5), Tint(ink.look.error)))
        let font = ink.mono.font(Look.Step.caption.points, .medium) as NSFont, tint = open ? Tint(ink.look.error) : ink.look.textTertiary
        func inked(_ words: String) -> NSAttributedString {
            Draw.text(words, font, tint, tracking: Look.Tracking.label, upper: true)
        }
        eyebrows = (inked(ChatWords.asking(request.asked, harness: harness)), inked(ChatWords.needsYou))
        foot.isHidden = !open
        for (kind, button) in chosen {
            button.held = request.sending?.decision == kind
            button.isEnabled = request.sending == nil || button.held
        }
        let answerable = open && request.sending == nil
        if !answerable, choices.contains(where: { $0.field.map(KeyHolder.isFirst) == true }) {
            window?.makeFirstResponder(nil)
            host?.keysLeft()
        }
        for choice in choices {
            choice.isEnabled = answerable
        }
        refreshChoices()
        _ = refresh()
        edge(needs: open)
        glyph.isHidden = !open
        return true
    }

    /// What Always Allow keeps, opened or closed as the person left it: true when that changed.
    override func refresh() -> Bool {
        guard let keeps, let id = request?.id else { return false }
        let open = host?.conversation.disclosed.contains(id) == true
        always?.open = open
        guard keeps.isHidden == open else { return false }
        keeps.isHidden = !open
        return true
    }

    private var harness: String {
        host?.conversation.agent.display ?? ""
    }

    private func build(_ request: ChatModel.Request) {
        let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        var views: [NSView] = [], room: [Double] = []
        func add(_ view: NSView, below space: Double = Self.gap) {
            views.append(view)
            room.append(space)
        }
        (choices, chosen, answerButton, always, keeps) = ([], [:], nil, nil, nil)
        switch request.asked {
        case let .permission(permission):
            add(said(permission.words, titleFont, ink.look.text))
            let lines = ChatWords.detail(permission.detail)
            if !lines.isEmpty { add(DetailBox(lines.joined(separator: "\n"), ink: ink)) }
            if let reason = permission.reason { add(said(reason, .systemFont(ofSize: 13), ink.look.textSecondary)) }
            if let sentences = ChatWords.always(permission) {
                let line = Disclosure(ChatWords.alwaysKeeps, ink: ink), words = MessageText(ink.inline(sentences, .systemFont(ofSize: 12), ink: ink.look.textTertiary, line: 1.5, code: ink.look.textSecondary))
                line.onToggle = { [weak self] in self?.toggleKeeps() }
                words.isHidden = true
                (always, keeps) = (line, words)
                add(line)
                add(words, below: 4)
            }
            foot.show(leading: [button("Allow", .primary, .allow)] + (request.offersAlways ? [button("Always Allow", .secondary, .allowAlways)] : []), trailing: [button("Don’t Allow", .quiet, .deny)])
        case let .question(question):
            for (index, asked) in question.questions.enumerated() {
                let header = asked.header.flatMap { $0 == asked.question ? nil : $0 }
                if let header { add(said(header, .systemFont(ofSize: 12, weight: .semibold), ink.look.textSecondary), below: 20) }
                if let words = asked.question { add(said(words, titleFont, ink.look.text), below: header == nil ? 20 : 4) }
                let rows = asked.choices.map { ChoiceRow(label: $0.label, about: $0.about, multiple: asked.multiSelect, ink: ink) } + [ChoiceRow(label: nil, about: nil, multiple: asked.multiSelect, ink: ink)]
                for (at, row) in rows.enumerated() {
                    row.onChoose = { [weak self] in self?.change(question.id) { $0.choose(row.label, in: index, multiple: asked.multiSelect) } }
                    row.onWords = { [weak self] words in self?.change(question.id) { $0.write(words, in: index, multiple: asked.multiSelect) } }
                    add(row, below: at == 0 ? 6 : 2)
                }
                choices += rows
            }
            let answer = button("Answer", .primary, .answer)
            answerButton = answer
            foot.show(leading: [], trailing: [answer])
        case let .plan(plan):
            add(BlockStack(MessageBlocks(plan.plan).blocks, ink: ink))
            foot.show(leading: [button("Approve", .primary, .allow)], trailing: [button("Keep Planning", .quiet, .deny)])
        case .unreadable: break
        }
        let refused = MessageText(NSAttributedString())
        refusal = refused
        add(refused)
        setParts(views, room: room)
    }

    /// Opens or closes what Always Allow keeps; pressing Always Allow never waits on it.
    private func toggleKeeps() {
        guard let id = request?.id, let host else { return }
        host.conversation.disclosed.formSymmetricDifference([id])
        host.resized(self)
    }

    private func button(_ title: String, _ kind: ButtonKind, _ answer: ChatDecision) -> SailButton {
        let button = SailButton(title, kind: kind, size: .small, look: ink.look, target: self, action: #selector(pressed(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(answer.rawValue)
        chosen[answer] = button
        return button
    }

    @objc func pressed(_ button: SailButton) {
        guard let request, let id = request.id, let kind = button.identifier.flatMap({ ChatDecision(rawValue: $0.rawValue) }), let host else { return }
        let answer: ChatAnswer
        switch kind {
        case .allow: answer = .allow
        case .allowAlways: answer = .allowAlways
        case .deny: return host.deny(id)
        case .answer:
            guard case let .question(question) = request.asked, let given = host.conversation.drafts[id]?.answer(question) else { return }
            answer = given
        }
        Task { await host.conversation.answer(id, with: answer) }
    }

    private func change(_ id: String, _ edit: (inout QuestionDraft) -> Void) {
        guard let host else { return }
        edit(&host.conversation.drafts[id, default: QuestionDraft()])
        refreshChoices()
    }

    /// Each choice as the draft has it, and Answer only once every question has an answer.
    private func refreshChoices() {
        guard let request, case let .question(question) = request.asked, let id = request.id else { return }
        let draft = host?.conversation.drafts[id] ?? QuestionDraft()
        var at = 0
        for (index, asked) in question.questions.enumerated() {
            for row in choices[at ..< at + asked.choices.count + 1] {
                row.show(chosen: draft.chose(row.label, in: index), words: draft.words(in: index))
            }
            at += asked.choices.count + 1
        }
        answerButton?.isEnabled = draft.answer(question) != nil
    }

    /// Under the eyebrow, 10 pt from the card's top and 6 pt above the parts (`.chd`, `.cbd`).
    override var top: Double {
        10 + Double(eyebrow.frame.height) + 6
    }

    /// The eyebrow whole on one line where it fits, else short.
    override func fit(_ width: Double) -> Double {
        let glyphRoom = glyph.isHidden ? 0 : 16.0, room = max(1, width - 2 * Self.pad - glyphRoom)
        eyebrow.attributedStringValue = Double(eyebrows.whole.size().width) <= room ? eyebrows.whole : eyebrows.short
        let height = Double(eyebrow.fittingSize.height)
        eyebrow.frame = NSRect(x: Self.pad + glyphRoom - ChatInk.labelPadding, y: 10, width: room + 2 * ChatInk.labelPadding, height: height)
        glyph.frame.origin = NSPoint(x: Self.pad, y: 10 + (height - glyph.side) / 2)
        return super.fit(width)
    }
}

/// One choice of a question (4d): its mark at the leading edge, a ring for one choice and a box for
/// several, its label and what it means under it, the whole row choosing, as a button does, on a
/// release over it; chosen, in the soft accent fill under an accent hairline, unboxed otherwise, on
/// a row's hover fill under the pointer and the pressed fill while a press is held on it. Other's
/// second line is the person's own words, typed in place, which choose it. While its card cannot
/// be answered (its answer sending, or refused) it answers neither the pointer nor a click, so it
/// never shows a choice that was not sent.
@MainActor
final class ChoiceRow: Fitted {
    static let pad = (x: 10.0, y: 7.0), mark = 14.0
    let label: String?
    let multiple: Bool
    let name: MessageText
    let about: MessageText?
    let field: NSTextField?
    private(set) var chosen = false
    /// Its card can be answered.
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            field?.isEnabled = isEnabled
            if !isEnabled { pressed = false }
            paint()
        }
    }

    /// A press is held on it, the pointer still over it.
    private(set) var pressed = false {
        didSet { if pressed != oldValue { paint() } }
    }

    private let ink: ChatInk
    private var hover: Hover?
    var onChoose: @MainActor () -> Void = {}
    var onWords: @MainActor (String) -> Void = { _ in }

    /// Its fill: the pressed fill while a press is held on it, the soft accent chosen, a row's
    /// hover fill under the pointer while its card can be answered.
    var fill: Tint? {
        pressed ? ink.look.fillPressed : chosen ? ink.look.fillSelected : RowPaint(RowState(hovered: isEnabled && hover?.inside == true)).fill(ink.look)
    }

    init(label: String?, about: String?, multiple: Bool, ink: ChatInk) {
        self.label = label
        self.multiple = multiple
        self.ink = ink
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold), small = NSFont.systemFont(ofSize: 12)
        name = MessageText(NSAttributedString(string: label ?? "Other", attributes: [.font: font, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: ink.style(font, line: 1.4)]))
        self.about = about.map { MessageText(NSAttributedString(string: $0, attributes: [.font: small, .foregroundColor: NSColor(ink.look.textSecondary), .paragraphStyle: ink.style(small, line: 1.4)])) }
        field = label == nil ? Self.ownWords(ink) : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.contentRadius
        for text in [name, self.about].compactMap(\.self) {
            text.isSelectable = false
            addSubview(text)
        }
        if let field {
            field.delegate = self
            addSubview(field)
        }
        hover = Hover(over: self) { [weak self] in self?.paint() }
        show(chosen: false, words: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Other's second line: a field with no box, its placeholder in the secondary ink.
    private static func ownWords(_ ink: ChatInk) -> NSTextField {
        let field = NSTextField(string: ""), font = NSFont.systemFont(ofSize: 12)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = NSColor(ink.look.text)
        field.placeholderAttributedString = NSAttributedString(string: "Type your own answer", attributes: [.font: font, .foregroundColor: NSColor(ink.look.textSecondary)])
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        return field
    }

    func show(chosen: Bool, words: String) {
        self.chosen = chosen
        if let field, field.stringValue != words { field.stringValue = words }
        paint()
    }

    private func paint() {
        layer?.borderWidth = chosen ? Look.hairline : 0
        layer?.borderColor = NSColor(Tint(ink.look.accent)).cgColor
        layer?.backgroundColor = fill.map { NSColor($0).cgColor }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        pressed = isEnabled && holds(event)
    }

    override func mouseDragged(with event: NSEvent) {
        pressed = isEnabled && holds(event)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        guard isEnabled, holds(event) else { return }
        onChoose()
        if let field { window?.makeFirstResponder(field) }
    }

    private func holds(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// A click anywhere but in Other's field chooses.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let field, hit.isDescendant(of: field) { return hit }
        return self
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func fit(_ width: Double) -> Double {
        let start = Self.pad.x + Self.mark + 10, inner = max(1, width - start - Self.pad.x)
        var y = Self.pad.y
        name.frame.origin = NSPoint(x: start, y: y)
        y += name.fit(inner)
        if let about {
            about.frame.origin = NSPoint(x: start, y: y + 1)
            y += 1 + about.fit(inner)
        }
        if let field {
            let height = Double(field.fittingSize.height)
            field.frame = NSRect(x: start - 2, y: y + 1, width: inner + 2, height: height)
            y += 1 + height
        }
        return y + Self.pad.y
    }

    /// Its mark: a ring, filled in the accent with a dot when chosen; a box, filled with a check.
    override func draw(_: NSRect) {
        let box = NSRect(x: Self.pad.x, y: Self.pad.y + 2.5, width: Self.mark, height: Self.mark)
        guard !multiple else { return Draw.checkBox(box, checked: chosen, radius: 3.5, look: ink.look) }
        Draw.box(box, radius: Self.mark / 2, fill: chosen ? Tint(ink.look.accent) : nil, edge: chosen ? nil : ink.look.separatorStrong)
        guard chosen else { return }
        NSColor(ink.look.onAccent).setFill()
        NSBezierPath(ovalIn: box.insetBy(dx: 4.5, dy: 4.5)).fill()
    }
}

extension ChoiceRow: NSTextFieldDelegate {
    func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        onWords(field.stringValue)
    }
}

/// A line that opens what it names in place (`›` What Always Allow keeps): quiet, its chevron
/// turning down while open, it and its words one step brighter under the pointer, as a menu's
/// segment, and one more while a press is held on it; a click anywhere on it opens or closes, on
/// a release over it, as a button's.
@MainActor
final class Disclosure: Fitted {
    let words: MessageText
    private let title: String
    private let ink: ChatInk
    private var hover: Hover?
    var onToggle: @MainActor () -> Void = {}
    var open = false {
        didSet { if open != oldValue { needsDisplay = true } }
    }

    /// A press is held on it, the pointer still over it.
    private(set) var pressed = false {
        didSet { if pressed != oldValue { paint() } }
    }

    /// Its words' and chevron's ink: the tertiary, the secondary under the pointer, the text's
    /// while pressed.
    var wordsInk: Tint {
        pressed ? ink.look.text : hover?.inside == true ? ink.look.textSecondary : ink.look.textTertiary
    }

    init(_ title: String, ink: ChatInk) {
        self.title = title
        self.ink = ink
        words = MessageText(NSAttributedString())
        super.init(frame: .zero)
        words.isSelectable = false
        addSubview(words)
        hover = Hover(over: self) { [weak self] in self?.paint() }
        paint()
    }

    private func paint() {
        let font = NSFont.systemFont(ofSize: 12)
        words.show(NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor(wordsInk), .paragraphStyle: ink.style(font, line: 1.5)]))
        needsDisplay = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func mouseDown(with event: NSEvent) {
        pressed = holds(event)
    }

    override func mouseDragged(with event: NSEvent) {
        pressed = holds(event)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        guard holds(event) else { return }
        onToggle()
    }

    private func holds(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func fit(_ width: Double) -> Double {
        words.frame.origin = NSPoint(x: 14, y: 0)
        return words.fit(max(1, width - 14))
    }

    override func draw(_: NSRect) {
        Draw.disclosure(open: open, in: NSRect(x: 0, y: (Double(bounds.height) - 10) / 2, width: 10, height: 10), ink: wordsInk, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
    }
}

/// What a call acts on, in mono on the canvas in a hairline box (`.cmd`), whole and selectable.
@MainActor
final class DetailBox: Fitted {
    static let pad = (x: 9.0, y: 7.0)
    let text: MessageText

    init(_ lines: String, ink: ChatInk) {
        let font = ink.codeFont(12)
        text = MessageText(NSAttributedString(string: lines, attributes: [.font: font, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: ink.style(font, line: 1.5)]))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.smallRadius
        layer?.borderWidth = Look.hairline
        layer?.borderColor = NSColor(ink.look.separator).cgColor
        layer?.backgroundColor = NSColor(ink.look.canvas).cgColor
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func fit(_ width: Double) -> Double {
        text.frame.origin = NSPoint(x: Self.pad.x, y: Self.pad.y)
        return text.fit(max(1, width - 2 * Self.pad.x)) + 2 * Self.pad.y
    }
}

/// A turn that failed (4i): its words, what came of the login, and Try Again while it is the
/// chat's last failure and no turn is open, which sends the message before it again; on the
/// error's faint wash under its edge.
@MainActor
final class FailedCard: CardRow {
    private(set) var row: ChatModel.Row?
    let again: SailButton

    override init(ink: ChatInk, host: CardHost?) {
        again = SailButton("Try Again", kind: .secondary, size: .small, look: ink.look, target: nil, action: nil)
        super.init(ink: ink, host: host)
        again.target = self
        again.action = #selector(tryAgain)
        foot.plain = true
        edge(needs: false, fill: Tint(ink.look.surface.blended(toward: ink.look.error, by: 0.05)), line: Tint(ink.look.error, alpha: 0.35))
    }

    override func show(_ row: ChatModel.Row) -> Bool {
        guard case let .failed(failed) = row.kind else { return false }
        self.row = row
        let views = [said(failed.words, .systemFont(ofSize: 13, weight: .semibold), ink.look.text)] + [ChatWords.login(failed.login)].compactMap { $0.map { said($0, .systemFont(ofSize: 12.5), ink.look.textSecondary) } }
        setParts(views)
        _ = refresh()
        return true
    }

    /// Try Again offered or not as the chat stands now: true when that changed its height.
    override func refresh() -> Bool {
        let offered = row.flatMap { host?.conversation.retry($0) } != nil
        let changed = foot.buttons.isEmpty == offered
        foot.show(leading: offered ? [again] : [], trailing: [])
        return changed
    }

    @objc func tryAgain() {
        guard let row, let host, let text = host.conversation.retry(row) else { return }
        host.sendAgain(text)
    }
}
