import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook
import SailWorkbench

/// A chat in its tab's room: the header, the conversation in its column, and the composer at its
/// foot; a new chat says where it will work until its first message. What changes is drawn at most
/// once a display frame, only the rows appended and changed since it last drew.
@MainActor
final class ChatPane: NSView {
    let id: PaneID
    let conversation: ChatConversation
    let header: ChatHeader
    let rows: ConversationView
    let composer: ComposerView
    let empty: EmptyChat
    let banner: Card
    private let scrim = Scrim()
    private let ink: ChatInk
    private let readers: ChatReaders
    private var frameLink: CADisplayLink?
    private var ticker: Timer?
    /// The tab's title as the strip names it.
    var tabTitle = Workbench.newChat {
        didSet { if tabTitle != oldValue { showHeader() } }
    }

    /// How many times it drew: once a display frame at most, however many reads came.
    private(set) var draws = 0
    /// A change is waiting for the next display frame.
    private(set) var drawPending = false

    var onDrawn: @MainActor (ChatPane) -> Void = { _ in }
    var onDraft: @MainActor (String) -> Void = { _ in }
    var onFocus: @MainActor () -> Void = {}
    var onMore: @MainActor () -> NSMenu? = { nil }
    var now: @MainActor () -> Date = { Date() }

    var isDimmed = false {
        didSet { scrim.isHidden = !isDimmed }
    }

    var look: Look {
        ink.look
    }

    /// `conversation`, read by its one reader among `readers`, its draft the pane's.
    init(_ pane: Pane, conversation: ChatConversation, readers: ChatReaders, look: Look, mono: LabelFont, titles: TitleFont) {
        id = pane.id
        self.conversation = conversation
        self.readers = readers
        ink = ChatInk(look: look, mono: mono)
        header = ChatHeader(harness: conversation.agent.display, ink: ink)
        rows = ConversationView(ink: ink)
        let workspace = Self.workspace(conversation.place)
        composer = ComposerView(ink: ink, placeholder: "Ask \(conversation.agent.display) to change, explain or build something in \(workspace.project)")
        empty = EmptyChat(conversation.agent.display, workspace: workspace, ink: ink, titles: titles)
        banner = Card(look: look)
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        wantsLayer = true
        layer?.backgroundColor = NSColor(look.canvas).cgColor
        for view in [rows, empty, composer, header] as [NSView] {
            addSubview(view)
        }
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.isHidden = true
        addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.topAnchor.constraint(equalTo: topAnchor, constant: ChatHeader.height + Look.Space.m),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Look.Space.l),
        ])
        scrim.wantsLayer = true
        scrim.isHidden = true
        scrim.layer?.backgroundColor = NSColor(look.canvas).withAlphaComponent(TerminalPane.dimming).cgColor
        addSubview(scrim)
        composer.text = pane.draft
        composer.onDraft = { [weak self] text in self?.drafted(text) }
        composer.onSend = { [weak self] text in self?.send(text) }
        composer.onStop = { [weak self] in self?.stop() }
        header.more.target = self
        header.more.action = #selector(openMore)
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

    static func workspace(_ place: Place) -> (project: String, name: String) {
        guard case let .workspace(project, name) = place else { return ("", "") }
        return (project, name)
    }

    /// Follows the chat from the last seq it took; a new chat follows once it opens.
    func follow() {
        conversation.follow(readers)
    }

    func stopFollowing() {
        conversation.stopFollowing()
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
        drawPending = true
        guard window != nil else { return drawNow() }
        if frameLink == nil {
            let link = displayLink(target: self, selector: #selector(frameCame))
            link.add(to: .main, forMode: .common)
            frameLink = link
        }
        frameLink?.isPaused = false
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
        showHeader()
        showComposer()
        empty.isHidden = !model.rows.isEmpty || !model.sending.isEmpty || model.gone != nil
        rows.isHidden = !empty.isHidden
        tickWhile(working != nil)
        needsLayout = true
        onDrawn(self)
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

    private func showHeader() {
        let workspace = Self.workspace(conversation.place), display = conversation.agent.display
        guard conversation.chat != nil else {
            return header.show(title: Workbench.newChat, place: "in \(workspace.name) · \(workspace.project) · \(display)", state: nil, mark: .none)
        }
        let started = conversation.model.rows.first.map { " · started " + $0.at.formatted(Date.FormatStyle(date: .omitted, time: .shortened)) } ?? ""
        header.show(
            title: tabTitle, place: "\(display) · \(workspace.name) · \(workspace.project)\(started)", state: conversation.stateWord,
            mark: ChatStateMark.mark(conversation.chat == nil ? nil : conversation.model.state)
        )
    }

    /// The person's draft, kept by the tab; an unsent message whose words left it let go.
    private func drafted(_ text: String) {
        onDraft(text)
        let before = conversation.notices, after = conversation.draft(text)
        if after != text { composer.text = after }
        if conversation.notices != before { changed() }
    }

    private func showComposer() {
        let draft = conversation.draft(composer.text)
        if draft != composer.text { composer.text = draft }
        let model = conversation.model
        let ended = model.gone.map(\.message) ?? (model.ended ? "Chat ended" : nil)
        let queued = model.queued.map(\.text) + model.sending.filter(\.queued).map(\.text)
        composer.show(conversation.composer, mode: modeWords, queued: queued, line: line(), ended: ended)
    }

    /// The mode in its words from New session, while the chat is still in that mode.
    var modeWords: String? {
        let agent = conversation.agent
        return conversation.model.mode.map { $0 == agent.mode } ?? true ? agent.modeLabel : nil
    }

    /// The notices as one quiet line each, in the error ink while one says a refusal.
    private func line() -> (words: String, tone: Tint, tip: String?)? {
        let said = conversation.notices.map { Self.said($0, look: look) }, tips = said.compactMap(\.tip)
        guard let first = said.first else { return nil }
        let tone = said.contains { $0.tone == Tint(look.error) } ? Tint(look.error) : first.tone
        return (said.map(\.words).joined(separator: "\n"), tone, tips.isEmpty ? nil : tips.joined(separator: "\n"))
    }

    static func said(_ notice: ChatConversation.Notice, look: Look) -> (words: String, tone: Tint, tip: String?) {
        switch notice {
        case let .refused(words): (words, Tint(look.error), nil)
        case let .notSent(text, reason): ("Not sent: “\(short(text))”. \(reason)", Tint(look.error), text)
        case let .maybeSent(reason): ("May have been sent: \(reason)", look.textSecondary, nil)
        case let .reconnecting(why): ("Reconnecting", look.textTertiary, why)
        }
    }

    /// A message's first line, cut past 40 characters.
    static func short(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return first.count > 40 ? first.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : first
    }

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

    @objc private func openMore() {
        guard let menu = onMore() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: header.more.frame.minX, y: header.more.frame.maxY), in: header)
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
        header.frame = NSRect(x: 0, y: 0, width: width, height: ChatHeader.height)
        let side = width <= ConversationView.narrow ? 12.0 : 24
        let composerHeight = composer.fit(width - 2 * side)
        composer.frame = NSRect(x: side, y: height - composerHeight, width: width - 2 * side, height: composerHeight)
        let body = NSRect(x: 0, y: ChatHeader.height + 1, width: width, height: max(0, height - composerHeight - ChatHeader.height - 1))
        if rows.frame != body { rows.frame = body }
        empty.frame = body
        scrim.frame = bounds
    }
}

/// A new chat before its first message (1d): the harness's chip, where it will work, and one line.
@MainActor
final class EmptyChat: NSView {
    let chip: HarnessChip
    let title = Words.wrapping()
    let line = Words.wrapping()

    init(_ harness: String, workspace: (project: String, name: String), ink: ChatInk, titles: TitleFont) {
        chip = HarnessChip(NewSessionWords.monogram(harness), ink: ink, large: true)
        super.init(frame: .zero)
        title.attributedStringValue = ink.centred("Start a conversation in \(workspace.name)", titles.font(.title2) as NSFont, ink.look.text, line: 1.2)
        line.attributedStringValue = ink.centred(
            "\(harness) works in \(workspace.project)’s files on the runner. Ask it to change, explain or build something.", .systemFont(ofSize: Look.Step.callout.points),
            ink.look.textSecondary, line: 1.5
        )
        for view in [chip, title, line] as [NSView] {
            addSubview(view)
        }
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
        let width = min(520, Double(bounds.width)) - 52, start = (Double(bounds.width) - width) / 2
        let titleHeight = Double(title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 30)
        let lineHeight = Double(line.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 20)
        let total = HarnessChip.large + 14 + titleHeight + 14 + lineHeight
        var y = (Double(bounds.height) - total) / 2
        chip.frame = NSRect(x: (Double(bounds.width) - chip.width) / 2, y: y, width: chip.width, height: HarnessChip.large)
        y += HarnessChip.large + 14
        title.frame = NSRect(x: start, y: y, width: width, height: titleHeight)
        y += titleHeight + 14
        line.frame = NSRect(x: start, y: y, width: width, height: lineHeight)
    }
}
