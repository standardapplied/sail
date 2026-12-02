import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook
import SailWorkbench

/// A chat in its tab's room under the tab's bar: the conversation in its column and the composer
/// at its foot; a new chat says where it will work until its first message. What the bar says of
/// it is ``barWords``. Every read is told at once, so its tab's mark keeps up wherever the pane
/// is; what changed is drawn at most once a display frame, and only while it is in sight: a pane
/// out of sight draws when it shows again.
@MainActor
final class ChatPane: NSView, CardHost {
    let id: PaneID
    let conversation: ChatConversation
    let rows: ConversationView
    private(set) var composer: ComposerView
    private(set) var empty: EmptyChat
    /// The chat box's one picker: the / list over the box, the modes over the mode control.
    let picker: Picker
    /// The draft the picker closed over: the / list stays closed until the draft changes.
    private var slashClosed: String?
    /// Where the picker stood on screen at the last layout, nil while closed: as it shows, moves or
    /// goes, the conversation under it answers a still pointer where the picker now leaves it.
    private var pickerPlaced: NSRect?
    let banner: Card
    private let scrim = Scrim()
    private var ink: ChatInk
    private let titles: TitleFont
    private let readers: ChatReaders
    private var frameLink: CADisplayLink?
    private var ticker: Timer?
    /// What the tab's bar says of it: where it runs and since when, its state's word and mark.
    private(set) var barWords = BarWords()

    /// How many times it drew: once a display frame at most, however many reads came.
    private(set) var draws = 0
    /// A change is waiting to be drawn: at the next display frame, or once it is in sight.
    private(set) var drawPending = false

    /// Told of every read, drawn or not.
    var onRead: @MainActor (ChatPane) -> Void = { _ in }
    var onDraft: @MainActor (String) -> Void = { _ in }
    var onFocus: @MainActor () -> Void = {}
    /// Told when ``barWords`` changed.
    var onBarWords: @MainActor () -> Void = {}
    var now: @MainActor () -> Date = { Date() }

    /// Dimmed, another pane has the keys: the picker, which floats over the scrim, closes.
    var isDimmed = false {
        didSet {
            scrim.isHidden = !isDimmed
            if isDimmed { picker.close() }
        }
    }

    var look: Look {
        ink.look
    }

    /// `conversation`, read by its one reader among `readers`, its draft the pane's.
    init(_ pane: Pane, conversation: ChatConversation, readers: ChatReaders, look: Look, mono: LabelFont, titles: TitleFont) {
        id = pane.id
        self.conversation = conversation
        self.readers = readers
        self.titles = titles
        ink = ChatInk(look: look, mono: mono)
        (empty, composer) = Self.parts(conversation, ink: ink, titles: titles)
        picker = Picker(look: look, mono: mono)
        rows = ConversationView(ink: ink)
        banner = Card(look: look)
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        wantsLayer = true
        rows.host = self
        addSubview(rows)
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.isHidden = true
        addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.topAnchor.constraint(equalTo: topAnchor, constant: Look.Space.m),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Look.Space.l),
        ])
        scrim.wantsLayer = true
        scrim.isHidden = true
        addSubview(scrim)
        place(draft: pane.draft)
        conversation.onChange = { [weak self] in self?.changed() }
        drawNow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// The empty state and the composer, in `ink`.
    private static func parts(_ conversation: ChatConversation, ink: ChatInk, titles: TitleFont) -> (EmptyChat, ComposerView) {
        let workspace = conversation.place.names, harness = conversation.agent.display
        return (EmptyChat(harness, workspace: workspace, ink: ink, titles: titles), ComposerView(ink: ink))
    }

    /// The parts placed under the banner and told what to do, the composer holding `draft`; the
    /// ground painted.
    private func place(draft: String) {
        for view in [empty, composer] as [NSView] {
            addSubview(view, positioned: .below, relativeTo: banner)
        }
        composer.text = draft
        composer.onDraft = { [weak self] text in self?.drafted(text) }
        composer.onSend = { [weak self] text in self?.send(text) }
        composer.onStop = { [weak self] in self?.stop() }
        composer.onKey = { [weak self] key in self?.skillsKey(key) ?? false }
        composer.mode.onOpen = { [weak self] in self?.openModes() }
        composer.mode.onChoose = { [weak self] mode in self?.setMode(mode) }
        composer.mode.onRetry = { [conversation] in Task { await conversation.readModes() } }
        picker.onClose = { [weak self] in self?.pickerClosed() }
        layer?.backgroundColor = NSColor(ink.look.canvas).cgColor
        scrim.layer?.backgroundColor = NSColor(ink.look.canvas).withAlphaComponent(TerminalPane.dimming).cgColor
        needsLayout = true
    }

    /// Painted in `look`: its parts made again around the same conversation, keeping the draft, the
    /// place scrolled to, a banner shown, the keys, and the / list where it was open.
    func paint(_ look: Look) {
        guard look != ink.look else { return }
        let closed = slashClosed
        picker.close()
        slashClosed = closed
        picker.look = look
        let held = KeyHolder.isFirst(composer.field), typing = rows.typing
        let draft = composer.text
        ink = ChatInk(look: look, mono: ink.mono)
        [empty, composer].forEach { $0.removeFromSuperview() }
        (empty, composer) = Self.parts(conversation, ink: ink, titles: titles)
        place(draft: draft)
        rows.paint(ink)
        banner.look = look
        drawNow()
        if held { focusField() }
        rows.type(in: typing)
    }

    /// Follows the chat from the last seq it took, a new chat once it opens, and reads what its
    /// workspace says of its harness's sign-in and, for a chat New session did not open, its modes.
    func follow() {
        conversation.follow(readers)
        Task { [conversation] in await conversation.readSignIn() }
        Task { [conversation] in await conversation.readModes() }
    }

    /// Reads no more and draws no more: the pane is gone, and what its conversation hears after is
    /// for the pane that takes it back.
    func stopFollowing() {
        conversation.stopFollowing()
        conversation.onChange = {}
        frameLink?.invalidate()
        frameLink = nil
        ticker?.invalidate()
        ticker = nil
    }

    /// The composer's field takes the keys.
    func focusField() {
        guard !composer.closed else { return }
        window?.makeFirstResponder(composer.field)
    }

    var holdsKeys: Bool {
        KeyHolder.holds(composer.field)
    }

    private func changed() {
        onRead(self)
        drawPending = true
        drawSoon()
    }

    /// At the next display frame while in sight; at once with no window (a test's).
    private func drawSoon() {
        guard window != nil else { return drawNow() }
        guard !isHiddenOrHasHiddenAncestor else { return }
        if frameLink == nil {
            let link = displayLink(target: self, selector: #selector(frameCame))
            link.add(to: .main, forMode: .common)
            frameLink = link
        }
        frameLink?.isPaused = false
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if drawPending { drawSoon() }
    }

    @objc private func frameCame() {
        frameLink?.isPaused = true
        guard drawPending else { return }
        drawNow()
    }

    /// Draws what changed since the last draw, now.
    func drawNow() {
        drawPending = false
        draws += 1
        let model = conversation.model, working = conversation.working
        rows.draw(model, working: working, now: now())
        conversation.drawn()
        showBarWords()
        showComposer()
        empty.isHidden = !model.rows.isEmpty || !model.sending.isEmpty || model.gone != nil
        rows.isHidden = !empty.isHidden
        tickWhile(working != nil)
        needsLayout = true
    }

    private func tickWhile(_ working: Bool) {
        guard working else {
            ticker?.invalidate()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let working = self.conversation.working else { return }
                self.rows.tick(working, now: self.now())
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// The bar's line: a new chat's its workspace on the menu that moves it, then its project and
    /// harness (1d); once open, its harness, workspace, project and start, and its state's.
    private func showBarWords() {
        let workspace = conversation.place.names
        let words = conversation.chat == nil
            ? BarWords(place: "\(workspace.project) · \(conversation.agent.display)", workspace: workspace.name)
            : BarWords(
                place: ChatWords.place(harness: conversation.agent.display, workspace: workspace.name, project: workspace.project, started: conversation.model.rows.first?.at),
                state: conversation.stateWord, mark: ChatStateMark.mark(conversation.model.state)
            )
        guard words != barWords else { return }
        barWords = words
        onBarWords()
    }

    /// The person's draft, kept by the tab; an unsent message whose words left it let go; the /
    /// list following what is typed after "/".
    private func drafted(_ text: String) {
        onDraft(text)
        let before = conversation.notices, after = conversation.draft(text)
        if after != text { composer.text = after }
        if conversation.notices != before { changed() }
        if text != slashClosed { slashClosed = nil }
        listSkills()
    }

    /// The / list while "/" and a name are being typed and the chat has not ended: what the session
    /// names that holds what was typed, over the chat box, the keys left with the field. Closed, it
    /// stays closed until the draft changes.
    private func listSkills() {
        let typed = composer.closed || composer.text == slashClosed ? nil : ChatWords.slash(composer.text)
        let named = typed.map { conversation.named($0) } ?? []
        guard !named.isEmpty else { return closeSkills() }
        let items = named.map { Picker.Item(MenuRow.Content("/" + $0.name), head: $0.skill ? "Skills" : "Commands") }
        picker.open(items, from: composer.box, withKeys: true, takingKeys: false) { [weak self] index in self?.pick(named[index]) }
        needsLayout = true
    }

    private var skillsListed: Bool {
        picker.anchor === composer.box
    }

    private func closeSkills() {
        if skillsListed { picker.close() }
    }

    /// ↑↓, ⏎, ⇥ and Escape are the / list's while it shows.
    private func skillsKey(_ key: Selector) -> Bool {
        guard skillsListed else { return false }
        switch key {
        case #selector(NSResponder.moveUp(_:)): picker.move(-1)
        case #selector(NSResponder.moveDown(_:)): picker.move(1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): picker.chooseHighlighted()
        case #selector(NSResponder.cancelOperation(_:)): picker.close()
        default: return false
        }
        return true
    }

    /// "/name " in the field in place of what was typed after "/".
    private func pick(_ command: ChatCommand) {
        composer.text = "/\(command.name) "
        focusField()
    }

    /// The modes over the mode control, in place of the / list; pressed while they show, they go.
    /// The current mode is highlighted when the keys pressed the control.
    private func openModes() {
        let mode = composer.mode
        guard picker.anchor !== mode.button else { return picker.close() }
        slashClosed = composer.text
        picker.open(mode.items, from: mode.button, withKeys: KeyHolder.isFirst(mode.button)) { [weak mode] index in mode?.choose(index) }
        needsLayout = true
    }

    /// The modes go when they are no longer what the chat offers: a turn opened, or they changed.
    private func closeStaleModes() {
        let mode = composer.mode
        if picker.anchor === mode.button, !mode.button.isEnabled || mode.items != picker.list.items { picker.close() }
    }

    /// However the picker closed, the / list stays closed until the draft changes.
    private func pickerClosed() {
        slashClosed = composer.text
        needsLayout = true
    }

    override func viewDidHide() {
        super.viewDidHide()
        picker.close()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { picker.close() }
    }

    private func setMode(_ mode: String) {
        Task { [weak self] in await self?.conversation.setMode(mode) }
    }

    /// Denies request `id` with the composer's words, none when it is blank; they leave the field,
    /// and come back to it, still empty, when the denial was not taken.
    func deny(_ id: String) {
        let words = composer.text.allSatisfy(\.isWhitespace) ? nil : composer.text
        if words != nil { composer.text = "" }
        Task { [weak self] in
            guard let self, !(await conversation.answer(id, with: .deny(words))), let words, composer.text.isEmpty else { return }
            composer.text = words
        }
    }

    /// Card `card`'s height changed under the pointer: it is measured again now, what is in sight
    /// staying where it is while its foot stays in sight.
    func resized(_ card: CardRow) {
        rows.keep(card)
        drawNow()
    }

    func keysLeft() {
        focusField()
    }

    /// Try Again: `text` sent again as a new message, the field left as it is.
    func sendAgain(_ text: String) {
        Task { [weak self] in
            guard let self else { return }
            _ = await conversation.send(text, following: readers)
        }
    }

    private func showComposer() {
        let draft = conversation.draft(composer.text)
        if draft != composer.text { composer.text = draft }
        let model = conversation.model
        let ended = model.gone.map(\.message) ?? (model.ended ? ChatWords.ended : nil)
        let queued = model.queued.map(\.text) + model.sending.filter(\.queued).map(\.text)
        let offers = conversation.composer
        composer.show(offers, placeholder: conversation.placeholder, answering: !model.held.isEmpty, queued: queued, line: line(), ended: ended)
        composer.mode.show(conversation.modes, mode: conversation.mode, changes: offers.changesMode, unread: conversation.modesUnread)
        closeStaleModes()
        listSkills()
    }

    /// The notices as one quiet line each, in the error ink while one says a refusal.
    private func line() -> (words: String, tone: Tint, tip: String?)? {
        let notices = conversation.notices, tips = notices.compactMap(\.tip)
        guard let first = notices.first else { return nil }
        let tone = notices.contains { $0.tone == .error } ? ChatWords.Tone.error : first.tone
        return (notices.map(\.words).joined(separator: "\n"), ink.tint(tone), tips.isEmpty ? nil : tips.joined(separator: "\n"))
    }

    /// Sends `text`; words that come back go into the field only while it is still empty. The pane
    /// is kept across a change of look, so they come back to the field in sight.
    private func send(_ text: String) {
        composer.text = ""
        Task { [weak self] in
            guard let self else { return }
            let back = await conversation.send(text, following: readers)
            if let back, composer.text.isEmpty { composer.text = back }
        }
    }

    private func stop() {
        Task { [weak self] in await self?.conversation.stop() }
    }

    /// The end did not come: the tab stays, saying so, offering to end it again or to close it
    /// anyway, which leaves the chat running.
    func showUnended(_ why: SailError, endAgain: @escaping @MainActor () -> Void, closeAnyway: @escaping @MainActor () -> Void) {
        banner.show(
            Said.sentence(why.description) + " The chat may still be running.", tone: .warning, button: "End Again",
            handler: { MainActor.assumeIsolated { endAgain() } }, second: "Close Anyway", secondHandler: { MainActor.assumeIsolated { closeAnyway() } }
        )
    }

    func hideBanner() {
        banner.hide()
    }

    override func mouseDown(with event: NSEvent) {
        onFocus()
        super.mouseDown(with: event)
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width), height = Double(bounds.height)
        let column = ChatColumn(pane: width), room = ComposerView.room
        let composerHeight = composer.fit(column.width + 2 * room)
        composer.frame = NSRect(x: column.start - room, y: height - composerHeight, width: column.width + 2 * room, height: composerHeight)
        let body = NSRect(x: 0, y: 0, width: width, height: max(0, height - composerHeight))
        if rows.frame != body { rows.frame = body }
        empty.frame = body
        scrim.frame = bounds
        picker.place()
        readUnderPicker()
    }

    /// The conversation read again against a still pointer, which is on none of it under the picker.
    private func readUnderPicker() {
        let placed = picker.isOpen ? picker.popover.frame : nil
        guard placed != pickerPlaced else { return }
        pickerPlaced = placed
        let pointer = Hover.pointer(in: window, placed: rows.pointer)
        let covered = pointer.flatMap { at in window.map { placed?.contains($0.convertPoint(toScreen: at)) == true } } ?? false
        Hover.read(under: rows, at: covered ? nil : pointer)
    }
}

/// A new chat before its first message (1d): the harness's chip and where it will work; the
/// composer's placeholder says what to ask.
@MainActor
final class EmptyChat: NSView {
    let chip: HarnessChip
    let title = Words.wrapping()

    init(_ harness: String, workspace: (project: String, name: String), ink: ChatInk, titles: TitleFont) {
        chip = HarnessChip(NewSessionWords.monogram(harness), ink: ink)
        super.init(frame: .zero)
        title.attributedStringValue = ink.centred("Start a conversation in \(workspace.name)", titles.font(.title2) as NSFont, ink.look.text, line: 1.2)
        addSubview(chip)
        addSubview(title)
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
        let column = ChatColumn(pane: Double(bounds.width)), start = column.start, width = column.width
        let titleHeight = Double(title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 30)
        var y = (Double(bounds.height) - HarnessChip.height - 14 - titleHeight) / 2
        chip.frame = NSRect(x: (Double(bounds.width) - chip.width) / 2, y: y, width: chip.width, height: HarnessChip.height)
        y += HarnessChip.height + 14
        title.frame = NSRect(x: start, y: y, width: width, height: titleHeight)
    }
}

/// A harness's chip over an empty chat: its monogram in mono on its accent's wash, ringed in it
/// (`hchip`), 22 pt.
@MainActor
final class HarnessChip: NSView {
    static let height = 22.0

    private let letters: String
    private let ink: ChatInk

    init(_ letters: String, ink: ChatInk) {
        self.letters = letters
        self.ink = ink
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private var label: NSAttributedString {
        Draw.text(letters, ink.mono.font(11, .semibold) as NSFont, Tint(ink.look.accentText), tracking: 0.04)
    }

    var width: Double {
        max(28, Double(label.size().width).rounded(.up) + 6)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: Self.height)
    }

    override func draw(_: NSRect) {
        let hue = ink.look.accentText
        Draw.box(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Look.Corner.control, fill: Tint(hue, alpha: 0.13), edge: Tint(hue, alpha: 0.26))
        let size = label.size()
        label.draw(at: NSPoint(x: (Double(bounds.width) - Double(size.width)) / 2, y: (Double(bounds.height) - Double(size.height)) / 2))
    }
}

/// The one column a chat is read and written in, from its pane's width alone: the pane less its
/// side margins, at most a reading measure, centred. The conversation, the chat box and a new
/// chat's words stand in it, so their edges meet. 760 pt is about 115 characters of 14 pt prose.
struct ChatColumn {
    static let most = 760.0, margin = 24.0, narrowMargin = 16.0
    /// At most this narrow, the pane keeps the narrow margins (4o).
    static let narrow = 480.0

    let start: Double, width: Double

    init(pane: Double) {
        let margin = pane <= Self.narrow ? Self.narrowMargin : Self.margin
        width = max(0, min(Self.most, pane - 2 * margin))
        start = (pane - width) / 2
    }
}
