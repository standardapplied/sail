import SailAPI
import SailControls
import SailDesign
import SailPanels
import SailSession

/// What a board shows of the store, the one source both of its views read: a channel's (``BoardPane``) and every channel's, the
/// Tasks destination's (``TasksModel``). Its columns, their order and their words are the store's (``BoardColumns``): Needs you
/// first while any task waits on the person, then Ready, In progress, In review and Done, each in the board's order. A card under
/// Needs you says its stage where a card says its claim, and a ready card that waits for tasks not done says how many. What each
/// card's menu offers is what the server takes from the person (``TaskOffer``), dropping and taking off withheld while a task held
/// on the board and not yet done waits for it. Columns the pages read may not reach whole say no count; the one they end in (Ready
/// while none is held) asks for the next page. On the board of every channel each card names its channel.
@MainActor
enum BoardFacts {
    /// The board of `scope` (none: no board) as `store` holds it now: being read; its columns, and why a later read failed; empty;
    /// or why its first read failed.
    static func shows(of store: SessionStore?, _ scope: BoardScope?) -> BoardShows {
        let titles = BoardColumns.order.map(Status.init)
        guard let store, let scope, let held = store.board, held.scope == scope, let columns = store.boardColumns(), let me = store.me else {
            return .reading(titles)
        }
        let failed = store.failed[.board(scope)] ?? store.failed[.cards(scope)]
        let cards = columns.needsYou + columns.stages.flatMap(\.cards)
        if cards.isEmpty, !held.isRead { return failed.map(BoardShows.failed) ?? .reading(titles) }
        if cards.isEmpty, !held.more { return .empty }
        let said = Said(store: store, board: held, me: me, cards: cards, channels: scope == .everyChannel ? Dictionary(me.channels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) : nil)
        let last = cards.compactMap { card in BoardColumns.order.firstIndex { card.thread.task?.stage == .known($0) } }.max() ?? 0
        var shown = columns.stages.enumerated().map { index, column in
            BoardColumnFacts(
                id: column.stage.rawValue, title: column.stage.said, glyph: StatusGlyph(column.stage), tiles: column.cards.map { said.tile($0, needsYou: false) },
                more: held.more && index >= last, asks: held.more && index == last
            )
        }
        if !columns.needsYou.isEmpty {
            shown.insert(BoardColumnFacts(id: BoardWords.needsYou, title: BoardWords.needsYou, glyph: .waitsOnYou, tiles: columns.needsYou.map { said.tile($0, needsYou: true) }, more: held.more), at: 0)
        }
        return .columns(shown, failed: failed)
    }

    /// How the cards of a board say themselves to the person: who is named what (on a channel's board by its members, on the board
    /// of every channel by the people its pages and events name), which tasks a task held and not yet done waits for, and, on the
    /// board of every channel, each channel's name.
    @MainActor
    private struct Said {
        let store: SessionStore
        let board: Board
        let me: String
        let waitedOn: Set<String>
        let channels: [String: String]?

        init(store: SessionStore, board: Board, me: Me, cards: [SailAPI.BoardCard], channels: [String: String]?) {
            self.store = store
            self.board = board
            self.me = me.person.id
            self.channels = channels
            waitedOn = Set(cards.compactMap(\.thread.task).filter { ![.known(.done), .known(.dropped)].contains($0.stage) }.flatMap(\.waitsFor))
        }

        /// `card`'s tile: under Needs you, its stage before its claim; a ready card that waits, how many it waits for.
        func tile(_ card: SailAPI.BoardCard, needsYou: Bool) -> BoardTileFacts {
            let thread = card.thread, task = thread.task
            let named = { (id: String) in (channels == nil ? store.name(of: id, in: thread.channelID) : board.name(of: id)) ?? SessionStore.someone }
            let claimant = task?.claimant.map(named)
            let claim = if needsYou, case let .known(stage)? = task?.stage {
                BoardWords.staged(stage, claimant: claimant)
            } else if task?.stage == .known(.ready), !card.blockedBy.isEmpty {
                BoardWords.waitsFor(card.blockedBy.count)
            } else {
                claimant
            }
            let facts = BoardCardFacts(title: ThreadWords.title(thread.title), claimant: claim, state: store.state(of: thread, named: named))
            let offers = TaskOffer.offered(task, me: me, blocked: !card.blockedBy.isEmpty, waitedOn: waitedOn.contains(thread.id))
            let outcome = store.outcome(ofTask: thread.id)
            let channel = channels.map { BoardTileFacts.Channel(id: thread.channelID, name: $0[thread.channelID] ?? InboxWords.someChannel) }
            return BoardTileFacts(id: thread.id, card: facts, offers: offers, pending: outcome == .underWay, outcome: outcome.flatMap(WriteOutcome.init), channel: channel)
        }
    }
}

extension SessionStore {
    /// The next page of the board of `scope` asked, unless the last read of one failed: Try again asks that.
    func moreCards(of scope: BoardScope) {
        guard board?.scope == scope, failed[.cards(scope)] == nil else { return }
        moreCards()
    }

    /// Try again on the board of `scope`: its first page asked again where that failed, else its next.
    func retry(board scope: BoardScope) {
        retry(failed[.board(scope)] == nil ? .cards(scope) : .board(scope))
    }
}
