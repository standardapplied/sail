import SailAPI
import SailChat
import SailDesign
import SailTouch
import SailWorkbench
import UIKit

/// A chat, pushed over the list it was opened from: the conversation as the kit's model has it,
/// the working line under the last row while a turn runs, what the chat says of itself, and at its
/// foot the chat box, riding the keyboard. Its title is the chat's own and opens the workspace's
/// sessions. A request that waits is a card among the rows; answering it, sending, stopping and
/// the mode all go through the kit's conversation. It follows the chat while it is on screen and
/// draws what changed once a layout, however many reads came: the rows come and the rows changed
/// since it last drew, never every row, so a long chat draws as a short one does.
@MainActor
public final class ChatScreen: UIViewController {
    public let conversation: ChatConversation
    public let transcript: Transcript
    public let working: WorkingLine
    public let box: ChatBox
    public let heading: BarTitle
    /// The modes' sheet, while it is up.
    public private(set) weak var modes: PickerSheet?
    /// How many times it drew.
    public private(set) var draws = 0
    /// The time the working line counts to: the clock's, unless a drive gives its own.
    public var now: @MainActor () -> Date = { Date() } {
        didSet { changed() }
    }

    /// The person's words changed: kept for the chat, by whoever opens it again.
    public var onDraft: @MainActor (String) -> Void = { _ in }
    /// The title was tapped: the workspace's sessions.
    public var onSwitch: @MainActor () -> Void = {}
    /// An answer was given, or the chat opened: what lists the sessions asks again.
    public var onActed: @MainActor () -> Void = {}
    /// What the hand feels: a send refused, a card arriving.
    public var feel: @MainActor (UINotificationFeedbackGenerator.FeedbackType) -> Void = { UINotificationFeedbackGenerator().notificationOccurred($0) }

    private let name: String
    private let readers: ChatReaders
    private let type: TouchType
    private var said: [ChatLine: QuietLine] = [:]
    private var sending: [MessageBubble] = []
    private var stale = true
    private var ticker: Timer?
    private var waiting: Set<String>?
    private var refused = 0
    private var over = false

    /// Chat `chat` in `place`, called `name` until it has a title, read through `readers` as
    /// `person`; nil, a new chat its first message opens. The box holds `draft`.
    public init(chat: String?, name: String, place: Place, agent: AgentStart, draft: String = "", person: String, client: @escaping @MainActor () -> SailClient?, readers: ChatReaders, on device: Device, type: TouchType) {
        self.name = name
        self.readers = readers
        self.type = type
        let conversation = ChatConversation(chat: chat, place: place, agent: agent, client: client)
        conversation.person = { person }
        self.conversation = conversation
        let harness = agent.display
        box = ChatBox(type: type)
        box.text = draft
        heading = BarTitle(name, type: type)
        working = WorkingLine(type: type)
        let views = RowViews(type: type) { [conversation] row in
            switch row.kind {
            case let .failed(failed): ChatLine(words: failed.words ?? "", tone: .error)
            case .signedOut: ChatLine(words: ChatWords.signInOnTheMac(harness), tone: .secondary)
            default: ChatWords.line(row.kind, harness: harness, person: conversation.person(), on: device) ?? ChatLine(words: "", tone: .tertiary)
            }
        }
        transcript = Transcript(views: views, type: type)
        super.init(nibName: nil, bundle: nil)
        views.card = { [weak self] request, card in self?.fill(card, with: request) }
        views.retry = { [weak self] row in self?.again(row) }
        conversation.onOpened = { [weak self] _ in
            self?.onActed()
            return true
        }
        title = name
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ChatScreen is made in code")
    }

    /// `request` in `card`, which answers through the conversation: what the person chooses is
    /// the conversation's to keep, so a card made again shows it; a fold opened or a choice made
    /// changes the card's height, which the transcript measures again for its row.
    private func fill(_ card: ChatCard, with request: ChatModel.Request) {
        guard let id = request.id else { return }
        card.onDraft = { [weak self, weak card] edit in
            guard let self else { return }
            edit(&conversation.drafts[id, default: QuestionDraft()])
            card.map { self.resize($0, of: id) }
        }
        card.onDisclose = { [weak self, weak card] in
            guard let self else { return }
            conversation.disclosed.formSymmetricDifference([id])
            card.map { self.resize($0, of: id) }
        }
        card.onPress = { [weak self] decision in self?.press(decision, on: id) }
        show(id, in: card)
    }

    private func show(_ id: String, in card: ChatCard) {
        guard let request = conversation.model.request(id) else { return }
        let eyebrow = ChatWords.asking(request.asked, harness: conversation.agent.display)
        card.show(ChatCard.Content(request, eyebrow: eyebrow, draft: conversation.drafts[id] ?? QuestionDraft(), disclosed: conversation.disclosed.contains(id)))
    }

    private func resize(_ card: ChatCard, of id: String) {
        show(id, in: card)
        conversation.model.held.first { conversation.model.request(at: $0)?.id == id }.map(transcript.remeasure)
    }

    private func press(_ decision: ChatDecision, on id: String) {
        guard let request = conversation.model.request(id) else { return }
        switch conversation.press(decision, on: request) {
        case let .answer(answer)?: Task { [conversation] in await conversation.answer(id, with: answer) }
        case .deny?: deny(id)
        case nil: break
        }
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        view.addSubview(transcript)
        view.addSubview(box)
        transcript.fill(view)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: view.leadingAnchor), box.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            box.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        navigationItem.titleView = heading
        heading.addAction(UIAction { [unowned self] _ in onSwitch() }, for: .touchUpInside)
        box.onDraft = { [unowned self] text in drafted(text) }
        box.onSend = { [unowned self] text in send(text) }
        box.onStop = { [unowned self] in Task { [conversation] in await conversation.stop() } }
        box.onMode = { [unowned self] in showModes() }
        conversation.onChange = { [weak self] in self?.changed() }
        Task { [conversation] in await conversation.readModes() }
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        follow()
    }

    /// Off screen it reads no more; a message on its way still goes.
    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        conversation.rest()
        tick(false)
    }

    /// Reads the chat from the last item it took: on screen, and again when the app is back in
    /// front, where the read under way may have died with the connection.
    public func follow() {
        conversation.follow(readers)
    }

    private func changed() {
        stale = true
        viewIfLoaded?.setNeedsLayout()
    }

    override public func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if stale { draw() }
    }

    /// The conversation ends above the chat box, wherever the keyboard holds it, and a drag from
    /// the conversation into the box begins to put the keyboard away.
    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let room = box.isHidden ? 0 : max(0, view.bounds.maxY - box.frame.minY - view.safeAreaInsets.bottom)
        if transcript.scroll.contentInset.bottom != room {
            transcript.scroll.contentInset.bottom = room
            transcript.scroll.verticalScrollIndicatorInsets.bottom = room
        }
        view.keyboardLayoutGuide.keyboardDismissPadding = box.isHidden ? 0 : box.bounds.height
    }

    private func draw() {
        stale = false
        draws += 1
        showBox()
        let model = conversation.model, turn = conversation.working
        title = model.title ?? name
        heading.words = title ?? name
        sending = model.pending.enumerated().map { index, words in
            sending.indices.contains(index) && sending[index].words == words ? sending[index] : MessageBubble(words, pending: true, type: type)
        }
        var under = sending as [UIView]
        if let turn {
            working.show(words: turn.words, target: turn.target, time: ChatWords.elapsed(since: turn.since, now: now()))
            under.append(working)
        }
        let lines = foot(model)
        said = said.filter { lines.contains($0.key) }
        under += lines.map { line -> UIView in
            let view = said[line] ?? QuietLine(line, type: type)
            said[line] = view
            return view
        }
        transcript.show(model.rows, changed: model.changed, holding: turn?.row, foot: under)
        offerAgain(model)
        conversation.drawn()
        felt(model)
        tick(turn != nil)
    }

    /// The chat box as the conversation has it; the words a refused send gives back are in it
    /// before the conversation's foot says why, so the line names no words the box holds. A chat
    /// that ended keeps no draft.
    private func showBox() {
        let draft = conversation.draft(box.text)
        if draft != box.text {
            box.text = draft
            onDraft(draft)
        }
        let shown = conversation.box
        box.show(shown, mode: conversation.modeControl)
        if shown.ended != nil, !over {
            over = true
            onDraft("")
        }
        modes.map(list)
    }

    /// What Try Again does on failed turn `row`, nil where it is not offered: the kit sends the
    /// message that began the turn again, once however often it is pressed.
    private func again(_ row: ChatModel.Row) -> (@MainActor () -> Void)? {
        guard conversation.retry(row) != nil else { return nil }
        return { [conversation, readers] in Task { await conversation.tryAgain(row, following: readers) } }
    }

    /// Try Again stands under the last failed turn only while the chat would send it again: a
    /// row drawn earlier is told when that changes, and is measured again.
    private func offerAgain(_ model: ChatModel) {
        guard let last = model.rows.lastIndex(where: { if case .failed = $0.kind { true } else { false } }), let line = transcript.view(of: last) as? FailedLine else { return }
        if line.offer(again(model.rows[last])) { transcript.remeasure(last) }
    }

    /// A card that came while the person watched, and a send refused, are felt once each; a card
    /// come or gone, what lists the sessions is told.
    private func felt(_ model: ChatModel) {
        let held = Set(model.held.compactMap { model.request(at: $0)?.id })
        if let waiting, !held.isSubset(of: waiting) { feel(.warning) }
        if let waiting, held != waiting { onActed() }
        if !model.rows.isEmpty { waiting = held }
        let refusals = conversation.notices.filter { $0.tone == .error }.count
        if refusals > refused { feel(.error) }
        refused = refusals
    }

    private func drafted(_ text: String) {
        onDraft(text)
        let before = conversation.notices
        let after = conversation.draft(text)
        if after != text { box.text = after }
        if conversation.notices != before { changed() }
    }

    /// Sends `text`. Words that come back while the chat is shown go into the box, before what
    /// was typed since; once the person has left, the conversation gives them to the chat's draft
    /// itself (``ChatConversation/onLeft``) and none come back here.
    private func send(_ text: String) {
        box.text = ""
        onDraft("")
        Task { [weak self, conversation, readers] in
            let back = await conversation.send(text, following: readers)
            self?.takeBack(back)
        }
    }

    private func takeBack(_ back: String?) {
        guard let back else { return }
        box.text = [back, box.text].filter { !$0.isEmpty }.joined(separator: "\n")
        onDraft(box.text)
    }

    /// Denies request `id` with the box's words, none when it is blank; they come back as a
    /// send's do when the denial was not taken.
    private func deny(_ id: String) {
        let words = ChatConversation.denial(box.text)
        if words != nil {
            box.text = ""
            onDraft("")
        }
        Task { [weak self, conversation] in
            let back = await conversation.deny(id, saying: words)
            self?.takeBack(back)
        }
    }

    /// The modes in a sheet over the chat: each in the person's words with the harness's own, the
    /// one in force checked; while a turn is open none can be chosen, and it says why.
    private func showModes() {
        guard presentedViewController == nil else { return }
        let sheet = PickerSheet(title: ChatWords.mode, type: type)
        sheet.onPick = { [conversation] index in
            guard let pick = conversation.modeControl.pick(index) else { return }
            Task { await conversation.take(pick) }
        }
        list(in: sheet)
        modes = sheet
        TouchSheet.present(sheet, from: self)
    }

    private func list(in sheet: PickerSheet) {
        let control = conversation.modeControl
        let rows = control.rows.map { mode -> TouchRow.Content in
            var row = TouchRow.Content(name: mode.label)
            row.end = mode.detail
            row.endIsCode = true
            row.detail = mode.about
            row.checked = mode.current == true
            return row
        }
        sheet.show(rows, words: [control.why].compactMap { $0 }, offered: control.enabled)
    }

    /// What the chat says of itself under its rows: what was not sent or is reconnecting, each
    /// once; that it is gone, in the server's words; that it has ended.
    private func foot(_ model: ChatModel) -> [ChatLine] {
        let notices = conversation.notices.map { ChatLine(words: $0.words, tone: $0.tone) }
        let gone = model.gone.map { ChatLine(words: $0.message, tone: .error) }
        let ended = model.ended && model.gone == nil ? ChatLine(words: ChatWords.ended, tone: .tertiary) : nil
        return notices + [gone, ended].compactMap { $0 }
    }

    /// The working line's time moves once a second while a turn runs, and at no other time.
    private func tick(_ working: Bool) {
        guard working else {
            ticker?.invalidate()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: Look.Timing.second, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }
}
