import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// A channel's board in the Channels section (``BoardView``), live from the app's ``SessionStore``: the board the store holds open
/// (``SessionStore/open(board:)``) as its columns, Needs you first while any task waits on the person, then Ready, In progress, In
/// review and Done, each in the store's order. A card under Needs you says its stage where a card says its claim, and a ready card
/// that waits for tasks not done says how many. What each card's menu offers is what the server takes from the person
/// (``TaskOffer``), dropping and taking off withheld while a task held on the board and not yet done waits for it; a choice is sent
/// as the store sends it, the card dimmed while it is under way and its failure said under it. Columns the pages read may not reach
/// whole say no count; the one they end in (Ready while none is held) asks for the next page as the person scrolls its end into
/// sight or presses Show More, never by itself, while the last such read has not failed; a failed read is said and asked again by
/// Try Again. Clicking a card opens its thread (``onOpen``).
@MainActor
package final class BoardPane: NSView {
    /// How many times the board was drawn from the store: what a test holds a change's reach to.
    package private(set) var draws = 0

    var store: SessionStore?
    /// The channel whose board it shows; nil, none.
    var channel: String?
    /// A card clicked: its thread is opened.
    var onOpen: @MainActor (String) -> Void = { _ in }

    var look: Look {
        didSet { board.look = look }
    }

    package let board: BoardView

    init(look: Look, titleFont: TitleFont) {
        self.look = look
        board = BoardView(look: look, titleFont: titleFont)
        super.init(frame: .zero)
        addSubview(board)
        board.onOpen = { [weak self] id in self?.onOpen(id) }
        board.onOffer = { [weak self] id, offer in
            self?.store?.act(offer, on: id)
        }
        board.onAgain = { [weak self] id in self?.store?.retry(task: id) }
        board.onDiscard = { [weak self] id in self?.store?.discard(task: id) }
        board.onMore = { [weak self] in self?.more() }
        board.onTryAgain = { [weak self] in self?.tryAgain() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The board shown again from the store.
    func show() {
        draws += 1
        board.show(shows, chosen: store?.openThread)
    }

    /// The next page asked, unless the last read of one failed: Try Again asks that.
    private func more() {
        guard let store, let channel, store.failed[.cards(channel)] == nil else { return }
        store.moreCards()
    }

    private func tryAgain() {
        guard let store, let channel else { return }
        store.retry(store.failed[.board(channel)] == nil ? .cards(channel) : .board(channel))
    }

    /// What the board shows of the store now.
    package var shows: BoardShows {
        let titles = BoardColumns.order.map(Status.init)
        guard let store, let channel, let held = store.board, held.channel == channel, let columns = store.boardColumns(), let me = store.me?.person.id else {
            return .reading(titles)
        }
        let failed = store.failed[.board(channel)] ?? store.failed[.cards(channel)]
        let cards = columns.needsYou + columns.stages.flatMap(\.cards)
        if cards.isEmpty, !held.isRead { return failed.map(BoardShows.failed) ?? .reading(titles) }
        if cards.isEmpty, !held.more { return .empty }
        let said = Said(store: store, channel: channel, me: me, cards: cards)
        let last = cards.compactMap { card in BoardColumns.order.firstIndex { card.thread.task?.stage == .known($0) } }.max() ?? 0
        var shown = columns.stages.enumerated().map { index, column in
            BoardColumnFacts(
                id: column.stage.rawValue, title: column.stage.said, glyph: StatusGlyph(column.stage), tiles: column.cards.map { said.tile($0, needsYou: false) }, more: held.more && index >= last,
                asks: held.more && index == last
            )
        }
        if !columns.needsYou.isEmpty {
            shown.insert(BoardColumnFacts(id: BoardWords.needsYou, title: BoardWords.needsYou, glyph: .waitsOnYou, tiles: columns.needsYou.map { said.tile($0, needsYou: true) }, more: held.more), at: 0)
        }
        return .columns(shown, failed: failed)
    }

    /// How the cards of a board say themselves to the person: who is named what in the channel, and which tasks a task held and
    /// not yet done waits for.
    @MainActor
    private struct Said {
        let store: SessionStore
        let channel: String
        let me: String
        let waitedOn: Set<String>

        init(store: SessionStore, channel: String, me: String, cards: [SailAPI.BoardCard]) {
            self.store = store
            self.channel = channel
            self.me = me
            waitedOn = Set(cards.compactMap(\.thread.task).filter { ![.known(.done), .known(.dropped)].contains($0.stage) }.flatMap(\.waitsFor))
        }

        func named(_ id: String) -> String {
            store.name(of: id, in: channel) ?? SessionStore.someone
        }

        /// `card`'s tile: under Needs you, its stage before its claim; a ready card that waits, how many it waits for.
        func tile(_ card: SailAPI.BoardCard, needsYou: Bool) -> BoardTileFacts {
            let thread = card.thread, task = thread.task, claimant = task?.claimant.map(named)
            let claim = if needsYou, case let .known(stage)? = task?.stage {
                BoardWords.staged(stage, claimant: claimant)
            } else if task?.stage == .known(.ready), !card.blockedBy.isEmpty {
                BoardWords.waitsFor(card.blockedBy.count)
            } else {
                claimant
            }
            let facts = BoardCardFacts(title: thread.title, claimant: claim, state: store.state(of: thread, named: named))
            let offers = TaskOffer.offered(task, me: me, blocked: !card.blockedBy.isEmpty, waitedOn: waitedOn.contains(thread.id))
            let outcome = store.outcome(ofTask: thread.id)
            return BoardTileFacts(id: thread.id, card: facts, offers: offers, pending: outcome == .underWay, outcome: outcome.flatMap(WriteOutcome.init))
        }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        board.frame = bounds
    }
}

extension WriteOutcome {
    /// A write's outcome as a card, a thread or an inbox row says it: one that failed, refused or not known; nil, under way or none.
    init?(_ outcome: CommandOutcome) {
        switch outcome {
        case let .refused(words): self = .refused(words)
        case .unconfirmed: self = .unconfirmed
        case .underWay, .made: return nil
        }
    }
}

extension SessionStore {
    /// What `offer` asks of thread `id`'s task, sent as the store sends a write of a task.
    func act(_ offer: TaskOffer, on id: String) {
        switch offer {
        case .addToBoard: change(task: id, TaskChange())
        case .claim: claim(task: id)
        case .moveToReview: change(task: id, TaskChange(stage: .inReview))
        case .moveToDone: change(task: id, TaskChange(stage: .done))
        case .release: release(task: id)
        case .takeOver: takeOver(task: id)
        case .sendBack, .reopen: change(task: id, TaskChange(stage: .ready))
        case .drop: change(task: id, TaskChange(stage: .dropped))
        case .takeOff: takeOff(task: id)
        }
    }

    /// The word a write of thread `id`'s task under way is said with; nil while none is.
    func busy(task id: String) -> String? {
        guard let write = taskWrites[id], write.failed == nil else { return nil }
        let offer: TaskOffer = switch write.kind {
        case let .change(change):
            switch change.stage {
            case nil: .addToBoard
            case .inReview?: .moveToReview
            case .done?: .moveToDone
            case .dropped?: .drop
            case .ready?, .inProgress?: .sendBack
            }
        case .takeOff: .takeOff
        case let .claim(_, takeOver): takeOver ? .takeOver : .claim
        case .release: .release
        }
        return offer.busy
    }
}
