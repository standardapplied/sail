import SailAPI

extension SessionStore {
    /// A screen shows the board of `scope`, a channel's or every channel's: its first page of cards is read unless it is held at a
    /// cursor, and held in place of any other board, what failed of a board let go forgotten with it. It is kept true by the stream
    /// as every piece is, read again after a break as the open channel and thread are (a read of either that answers first holds it,
    /// and the other's failure after that says nothing), and the next page is read by ``moreCards()``.
    public func open(board scope: BoardScope) {
        guard asks else { return }
        if board?.scope != scope {
            letGoBoard()
            board = Board(scope: scope)
        }
        onChange(.board)
        guard board?.at == nil else { return }
        opens[.board(scope), default: 0] += 1
        fetch(
            .board(scope), { [self] () async throws(SailError) in try await readBoard(scope) },
            still: { [self] in board?.scope == scope && board?.at == nil }
        ) { [self] page, at in
            hold(page, of: scope, at: at)
        }
    }

    /// The board of every channel read again from its first page, as when it is opened: a channel the person joined at `cursor`
    /// brings tasks no event told of. A read already on its way that answers from below the newest join is read again once held
    /// (``hold(_:of:at:)``); one that fails is said, and Try again reads it, as a first read is.
    func readEveryChannelAgain(joined cursor: Cursor) {
        guard var held = board, held.scope == .everyChannel else { return }
        held.joinedAt = max(held.joinedAt ?? cursor, cursor)
        board = held
        guard held.at != nil else { return }
        board?.at = nil
        open(board: .everyChannel)
    }

    /// The open board read again from its first page, as the person asks (a pull): its cards stand until the page answers in their
    /// place, as after a break. Nothing is asked while a read of it is on its way, or of a board not held at a cursor.
    public func readBoardAgain() {
        guard let held = board, held.at != nil else { return }
        board?.at = nil
        open(board: held.scope)
    }

    /// A screen shows no board: what was held of it is let go, and what failed of it, so a board opened again says only its own reads.
    public func closeBoard() {
        guard board != nil else { return }
        letGoBoard()
        onChange(.board)
    }

    /// The board held is let go, and what failed of its reads and of its next page's, wherever it goes: what a board opened again
    /// says failed is its own.
    func letGoBoard() {
        board.map { forgetFailures(of: $0.scope) }
        board = nil
    }

    /// The failures of the reads of the board of `scope` and of its next page forgotten.
    private func forgetFailures(of scope: BoardScope) {
        failed[.board(scope)] = nil
        failed[.cards(scope)] = nil
    }

    /// The next page of the open board joins the cards held, when there is one, asked as its own scope (``Scope/cards(_:)``) so a
    /// first page asked meanwhile is not held back by it. As with a channel's next page, the board is then held at the older of its
    /// cursor and the page's, and the events after that are applied again.
    public func moreCards() {
        guard let held = board, let token = held.next, held.at != nil else { return }
        let scope = held.scope
        fetch(
            .cards(scope), page: token, { [client, boardPage] () async throws(SailError) in try await client.read(Self.page(of: scope, before: token, limit: boardPage)) },
            still: { [self] in board?.scope == scope && board?.at != nil && board?.next == token }
        ) { [self] page, at in
            guard var board else { return }
            board.ends(with: page)
            board.learn(page.people)
            for card in page.cards where !board.threads.contains(where: { $0.id == card.thread.id }) && !answered(.card(card.thread.id), after: at) {
                board.place(card.thread)
                board.learn(card, at: at)
            }
            board.at = min(board.at ?? at, at)
            self.board = board
        }
    }

    /// The open board as its screen draws it for the person, nil while none is open or the person is not read.
    public func boardColumns() -> BoardColumns? {
        guard let board, let me else { return nil }
        return board.columns(for: me.person.id)
    }

    func readBoard(_ scope: BoardScope) async throws(SailError) -> (BoardPage, Cursor) {
        try await client.read(Self.page(of: scope, before: nil, limit: boardPage))
    }

    /// The read of a page of the board of `scope`: a channel's board, or the tasks of every channel.
    private static func page(of scope: BoardScope, before: String?, limit: Int) -> Endpoint<BoardPage> {
        switch scope {
        case let .channel(id): .board(channel: id, before: before, limit: limit)
        case .everyChannel: .tasks(before: before, limit: limit)
        }
    }

    /// A read of the board's first page in place of the cards held, but for a card a command answered above it placed (or took off),
    /// which the read does not show yet (the class's rule), and which is held only where the page ends at or after it. What was told of
    /// tasks up to the read is forgotten: the read tells it again, as far as it reaches, and what it does not reach is read alone. A
    /// read of the first page or of a next one that failed before says nothing once it is held.
    func hold(_ page: BoardPage, of scope: BoardScope, at: Cursor) {
        guard var board, board.scope == scope else { return }
        forgetFailures(of: scope)
        let placed = board.threads.filter { answered(.card($0.id), after: at) }
        board.threads = []
        board.ends(with: page)
        board.told = board.told.filter { $0.value.at > at }
        board.failedReads = [:]
        board.learn(page.people)
        for thread in placed { board.place(thread) }
        for card in page.cards where !answered(.card(card.thread.id), after: at) {
            board.place(card.thread)
            board.learn(card, at: at)
        }
        board.at = at
        self.board = board
        if let joined = board.joinedAt, at < joined { readEveryChannelAgain(joined: joined) } else { self.board?.joinedAt = nil }
    }

    /// The people a `task.changed` names, carried in its task beside its fields (WIRE.md 4n).
    private struct TaskPeople: Decodable {
        let people: [Me.Person]?
    }

    /// A `task.changed` or `task.removed`, told alone (WIRE.md section 4), and the people a change names, kept by the board: the task of the thread it names, in each piece that holds
    /// that thread (a list's row, the open thread, the board's card) and is not newer. A card moves to its task's new place, and is let
    /// go when that is past the boundary; a task whose card is not held and whose place is now within the pages read is read alone for
    /// its card; one of a thread held nowhere makes no row, but in a list sorted by what its threads ask of the person
    /// (``keepsActive(_:)``), where a task that now waits on them reads its thread alone to join the list.
    func apply(task change: Change) throws(SailError) -> Changed {
        let told = try change.object(ChannelThread.BoardTask.self)
        let people = change.type == "task.changed" ? try change.object(TaskPeople.self).people : nil
        guard let id = change.threadID, let channel = change.channelID else { return [] }
        let task = change.type == "task.changed" ? told : nil
        var changed: Changed = []
        if let list = threads[channel], list.contains(where: { $0.id == id }), fresh(&listsAt[channel], change.id, .list(id)) {
            threads[channel] = list.map { $0.id == id ? $0.tasked(task) : $0 }
            changed.insert(.threads)
        } else if keepsActive(channel), let me = me?.person.id, task?.waitsOn == me, parents[id] == nil, fresh(&listsAt[channel], change.id) {
            read(row: id, of: channel, adds: true)
        }
        if alter(child: id, at: change.id, { $0.tasked(task) }) { changed.insert(.children) }
        if openThread == id, fresh(&threadAt, change.id, .thread(id)) {
            thread = thread?.tasked(task)
            changed.insert(.thread)
        }
        guard var board, board.scope.covers(channel) else { return changed }
        board.learn(people)
        if let task { board.hear(task, of: id, at: change.id) }
        let held = board.threads.first { $0.id == id }
        var reads = false
        if held != nil || Board.Place(task, of: id).map(board.holds) == true, fresh(&board.at, change.id, .card(id)) {
            if let held { board.place(held.tasked(task)) } else { reads = true }
        }
        self.board = board
        if reads { read(card: id, of: channel) }
        if let task { readUntold(task, in: channel) }
        return changed.union(.board)
    }

    /// A thread as the server tells it now, by an event, a read alone or a command's answer, on the open board: its card in its place,
    /// added when the pages read would list it, or let go when they would not.
    func placeCard(_ thread: ChannelThread, at cursor: Cursor, answer: Bool) {
        guard var board, board.scope.covers(thread.channelID) else { return }
        if let task = thread.task { board.hear(task, of: thread.id, at: cursor) }
        let held = board.threads.first { $0.id == thread.id }
        if held != nil || Board.Place(thread.task, of: thread.id).map(board.holds) == true, fresh(&board.at, cursor, .card(thread.id), answer: answer) {
            board.place(thread.keeping(held, met: me?.person.id))
        }
        self.board = board
        if let task = thread.task { readUntold(task, in: thread.channelID) }
    }

    /// A message heard or posted on a thread whose card the open board holds moves the card's thread as it moves a list's row.
    func moveCard(by message: ChannelMessage, in channel: String, at cursor: Cursor, answer: Bool) {
        guard var board, board.scope.covers(channel), let held = board.threads.first(where: { $0.id == message.threadID }) else { return }
        if fresh(&board.at, cursor, answer: answer) { board.place(held.moved(by: message, reader: me?.person.id, readTo: readTo[channel])) }
        self.board = board
    }

    /// A thread taken away takes its card off the open board.
    func removeCard(_ id: String, in channel: String, at cursor: Cursor) {
        guard var board, board.scope.covers(channel), board.threads.contains(where: { $0.id == id }) else { return }
        if fresh(&board.at, cursor) { board.remove(id) }
        self.board = board
    }

    /// Each task `task` waits for that nothing has told of, read alone (``read(card:of:)``), once the board is held at a cursor: its
    /// read tells of every task its cards wait for.
    private func readUntold(_ task: ChannelThread.BoardTask, in channel: String) {
        guard let board, board.scope.covers(channel), board.at != nil else { return }
        for id in board.untold(task) { read(card: id, of: channel) }
    }

    /// The thread `id` read alone, once at a time, for its task on the open board of `channel`: what it says of whether the task is
    /// done is kept, and its card takes its place on the board as a page of one when the board holds it or the pages read would list
    /// it, unless a command answered above it placed that card, the board then held at the older of its cursor and the read's, and the
    /// events after that applied again (as a list's row read alone is). Its failure is unsaid and counted: a thread whose read fails
    /// ``Board/readsOfAThread`` times is asked no more until the board is read again.
    func read(card id: String, of channel: String) {
        let failed: @MainActor (SailError) -> Void = { [self] _ in
            if board?.scope.covers(channel) == true { board?.failedReads[id, default: 0] += 1 }
        }
        fetch(.card(id), failure: failed, { [client] () async throws(SailError) in try await client.read(.card(id)) }, still: { [self] in
            board?.scope.covers(channel) == true
        }) { [self] read, at in
            let thread = read.thread
            guard var board, let held = board.at, let task = thread.task else { return }
            board.learn(read.people)
            board.hear(task, of: id, at: at)
            let card = board.threads.first { $0.id == id }
            let joins = (card != nil || Board.Place(task, of: id).map(board.holds) == true) && !answered(.card(id), after: at)
            if joins {
                board.place(thread.keeping(card, met: me?.person.id))
                board.at = min(held, at)
            }
            self.board = board
            if joins { readUntold(task, in: channel) }
        }
    }
}
