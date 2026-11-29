import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook

/// What a card needs of its pane: the conversation it answers in; a denial carrying the composer's
/// words; and a message sent again.
@MainActor
protocol CardHost: AnyObject {
    var conversation: ChatConversation { get }
    func deny(_ id: String)
    func sendAgain(_ text: String)
}

/// A card on the conversation's column (2a, 4c, 4i): the surface in content corners under a
/// hairline, its parts one under the other at 12 pt sides, and a footer of buttons that wrap when
/// they run out of room. Needs you edges it in the error's ink and its 3 pt ring.
@MainActor
class CardRow: RowView {
    static let pad = 12.0, gap = 8.0
    let ink: ChatInk
    weak var host: CardHost?
    private(set) var parts: [NSView] = []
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

    func setParts(_ views: [NSView]) {
        parts.forEach { $0.removeFromSuperview() }
        parts = views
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

    /// Its parts from `top` with `gap` between, at the sides' padding, then the footer under its
    /// hairline; its height.
    override func fit(_ width: Double) -> Double {
        ring.frame = bounds.insetBy(dx: -3, dy: -3)
        let inner = max(1, width - 2 * Self.pad), shown = parts.filter { !$0.isHidden }
        var y = top
        for (index, part) in shown.enumerated() {
            let height = Self.height(of: part, inner)
            part.frame = NSRect(x: Self.pad, y: y, width: inner, height: height)
            y += height + (index == shown.count - 1 ? 0 : Self.gap)
        }
        guard !foot.isHidden else { return y + Self.pad }
        y += foot.plain ? Self.gap : Self.pad
        let footHeight = foot.fit(width)
        foot.frame = NSRect(x: 0, y: y, width: width, height: footHeight)
        return y + footHeight
    }

    /// Where its parts start.
    var top: Double {
        Self.pad
    }

    override func layout() {
        super.layout()
        ring.frame = bounds.insetBy(dx: -3, dy: -3)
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
/// a permission's words, what it acts on in mono, why, and every sentence Always Allow keeps; each
/// question with its choices and Other; a plan in Markdown. Its decisions in the footer, the first
/// the one primary. Pressed, that button stays down and none takes a press until the log answers
/// it; refused, the server's words above the footer, or in its place once the request closed.
@MainActor
final class RequestCard: CardRow {
    private(set) var request: ChatModel.Request?
    let eyebrow = NSTextField(labelWithString: "")
    let glyph: StateGlyph
    /// The eyebrow whole, and short where the card is too narrow for it (4o).
    private var eyebrows = (whole: NSAttributedString(), short: NSAttributedString())
    private(set) var refusal: MessageText?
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
            Draw.text(words, font, tint, tracking: Look.Tracking.eyebrow, upper: true)
        }
        eyebrows = (inked(ChatWords.asking(request.asked, harness: harness)), inked(ChatWords.needsYou))
        foot.isHidden = !open
        for (kind, button) in chosen {
            button.held = request.sending?.decision == kind
        }
        refreshAnswer()
        edge(needs: open)
        glyph.isHidden = !open
        return true
    }

    private var harness: String {
        host?.conversation.agent.display ?? ""
    }

    private func build(_ request: ChatModel.Request) {
        let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        var views: [NSView] = []
        (choices, chosen, answerButton) = ([], [:], nil)
        switch request.asked {
        case let .permission(permission):
            views.append(said(permission.words, titleFont, ink.look.text))
            let lines = ChatWords.detail(permission.detail)
            if !lines.isEmpty { views.append(DetailBox(lines.joined(separator: "\n"), ink: ink)) }
            if let reason = permission.reason { views.append(said(reason, .systemFont(ofSize: 13), ink.look.textSecondary)) }
            if let always = ChatWords.always(permission) { views.append(alwaysKeeps(always)) }
            foot.show(leading: [button("Allow", .primary, .allow)] + (request.offersAlways ? [button("Always Allow", .secondary, .allowAlways)] : []), trailing: [button("Don’t Allow", .quiet, .deny)])
        case let .question(question):
            for (index, asked) in question.questions.enumerated() {
                if let header = asked.header, header != asked.question { views.append(said(header, .systemFont(ofSize: 12, weight: .semibold), ink.look.textSecondary)) }
                if let words = asked.question { views.append(said(words, titleFont, ink.look.text)) }
                let rows = asked.choices.map { ChoiceRow(label: $0.label, about: $0.about, multiple: asked.multiSelect, ink: ink) } + [ChoiceRow(label: nil, about: nil, multiple: asked.multiSelect, ink: ink)]
                for row in rows {
                    row.onChoose = { [weak self] in self?.choose(row.label, in: index, multiple: asked.multiSelect) }
                    row.onWords = { [weak self] words in self?.write(words, in: index, multiple: asked.multiSelect) }
                }
                choices += rows
                views += rows as [NSView]
            }
            let answer = button("Answer", .primary, .answer)
            answerButton = answer
            foot.show(leading: [], trailing: [answer])
        case let .plan(plan):
            views.append(BlockStack(MessageBlocks(plan.plan).blocks, ink: ink))
            foot.show(leading: [button("Approve", .primary, .allow)], trailing: [button("Keep Planning", .quiet, .deny)])
        case .unreadable: break
        }
        let refused = MessageText(NSAttributedString())
        refusal = refused
        setParts(views + [refused])
        refreshChoices()
    }

    /// "Always Allow keeps this:" in its own ink, then every sentence whole, wrapping.
    private func alwaysKeeps(_ sentences: String) -> MessageText {
        let font = NSFont.systemFont(ofSize: 12), words = NSMutableAttributedString(string: ChatWords.alwaysKeeps + " ", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(ink.look.textSecondary), .paragraphStyle: ink.style(font, line: 1.5),
        ])
        words.append(ink.inline(sentences, font, ink: ink.look.textTertiary, line: 1.5))
        return MessageText(words)
    }

    private func button(_ title: String, _ kind: ButtonKind, _ answer: ChatDecision) -> SailButton {
        let button = SailButton(title, kind: kind, size: .small, look: ink.look, target: self, action: #selector(pressed(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(answer.rawValue)
        chosen[answer] = button
        return button
    }

    @objc func pressed(_ button: SailButton) {
        guard let request, let id = request.id, request.sending == nil, request.closed == nil, let kind = button.identifier.flatMap({ ChatDecision(rawValue: $0.rawValue) }), let host else { return }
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

    private func choose(_ label: String?, in index: Int, multiple: Bool) {
        guard let id = request?.id, let host else { return }
        host.conversation.drafts[id, default: QuestionDraft()].choose(label, in: index, multiple: multiple)
        refreshChoices()
    }

    private func write(_ words: String, in index: Int, multiple: Bool) {
        guard let id = request?.id, let host else { return }
        var draft = host.conversation.drafts[id] ?? QuestionDraft()
        draft.write(words, in: index)
        if !draft.chose(nil, in: index) { draft.choose(nil, in: index, multiple: multiple) }
        host.conversation.drafts[id] = draft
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
        refreshAnswer()
    }

    private func refreshAnswer() {
        guard let request, case let .question(question) = request.asked, let id = request.id else { return }
        answerButton?.isEnabled = (host?.conversation.drafts[id] ?? QuestionDraft()).answer(question) != nil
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

/// One choice of a question (4d): its mark, a ring for one choice and a box for several, its
/// label and what it means under it, in a bordered row the whole of which chooses; chosen, edged
/// and marked in the accent. Other takes the person's words in a field of its own, which chooses
/// it as they type.
@MainActor
final class ChoiceRow: Fitted {
    static let pad = (x: 12.0, y: 9.0), mark = 14.0
    let label: String?
    let multiple: Bool
    let name: MessageText
    let about: MessageText?
    let field: SailTextField?
    private(set) var chosen = false
    private let ink: ChatInk
    var onChoose: @MainActor () -> Void = {}
    var onWords: @MainActor (String) -> Void = { _ in }

    init(label: String?, about: String?, multiple: Bool, ink: ChatInk) {
        self.label = label
        self.multiple = multiple
        self.ink = ink
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold), small = NSFont.systemFont(ofSize: 12)
        name = MessageText(NSAttributedString(string: label ?? "Other", attributes: [.font: font, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: ink.style(font, line: 1.4)]))
        self.about = about.map { MessageText(NSAttributedString(string: $0, attributes: [.font: small, .foregroundColor: NSColor(ink.look.textSecondary), .paragraphStyle: ink.style(small, line: 1.4)])) }
        field = label == nil ? SailTextField(label: nil, placeholder: "Type your own answer", size: .small, look: ink.look, mono: ink.mono) : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.contentRadius
        layer?.borderWidth = Look.hairline
        for text in [name, self.about].compactMap(\.self) {
            text.isSelectable = false
            addSubview(text)
        }
        if let field {
            field.field.delegate = self
            addSubview(field)
        }
        show(chosen: false, words: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(chosen: Bool, words: String) {
        self.chosen = chosen
        if let field, field.field.stringValue != words { field.field.stringValue = words }
        layer?.borderColor = NSColor(chosen ? Tint(ink.look.accent) : ink.look.separatorStrong).cgColor
        layer?.backgroundColor = NSColor(chosen ? Tint(ink.look.accent, alpha: 0.06) : Tint(ink.look.surface)).cgColor
        needsDisplay = true
    }

    override func mouseDown(with _: NSEvent) {
        onChoose()
        if let field { window?.makeFirstResponder(field.field) }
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
            let height = FieldSize.small.height + 2 * Look.haloRoom
            field.frame = NSRect(x: start - Look.haloRoom, y: y + 6 - Look.haloRoom, width: inner + 2 * Look.haloRoom, height: height)
            y += 6 + FieldSize.small.height
        }
        return y + Self.pad.y
    }

    /// Its mark: a ring, filled in the accent with a dot when chosen; a box, filled with a check.
    override func draw(_: NSRect) {
        let box = NSRect(x: Self.pad.x, y: Self.pad.y + 2.5, width: Self.mark, height: Self.mark), radius = multiple ? 3.5 : Self.mark / 2
        Draw.box(box, radius: radius, fill: chosen ? Tint(ink.look.accent) : nil, edge: chosen ? nil : ink.look.separatorStrong)
        guard chosen else { return }
        if multiple {
            Draw.icon(.check, in: box.insetBy(dx: 1, dy: 1), ink: Tint(ink.look.onAccent))
        } else {
            NSColor(ink.look.onAccent).setFill()
            NSBezierPath(ovalIn: box.insetBy(dx: 4.5, dy: 4.5)).fill()
        }
    }
}

extension ChoiceRow: NSTextFieldDelegate {
    func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        onWords(field.stringValue)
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
