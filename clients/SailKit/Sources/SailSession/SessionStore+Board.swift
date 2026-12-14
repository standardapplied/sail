import SailAPI

extension SessionStore {
    /// A screen shows `channel`'s board: its first page of cards is read unless it is held at a cursor, and held in place of any other
    /// channel's, what failed of a board let go forgotten with it. It is kept true by the stream as every piece is, read again after a break as the open channel and thread are
    /// (a read of either that answers first holds it, and the other's failure after that says nothing), and the next page is read
    /// by ``moreCards()``.
    public func open(board channel: String) {
        guard asks else { return }
        if board?.channel != channel {
            letGoBoard()
            board = Board(channel: channel)
        }
        onChange(.board)
        guard board?.at == nil else { return }
        opens[.board(channel), default: 0] += 1
        fetch(
            .board(channel), { [self] () async throws(SailError) in try await readBoard(channel) },
            still: { [self] in board?.channel == channel && board?.at == nil }
        ) { [self] page, at in
            hold(page, of: channel, at: at)
        }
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
        board.map { forgetFailures(of: $0.channel) }
        board = nil
    }

    /// The failures of the reads of `channel`'s board and of its next page forgotten.
    private func forgetFailures(of channel: String) {
        failed[.board(channel)] = nil
        failed[.cards(channel)] = nil
    }

    /// The next page of the open board joins the cards held, when there is one, asked as its own scope (``Scope/cards(_:)``) so a
    /// first page asked meanwhile is not held back by it. As with a channel's next page, the board is then held at the older of its
    /// cursor and the page's, and the events after that are applied again.
    public func moreCards() {
        guard let held = board, let token = held.next, held.at != nil else { return }
        let channel = held.channel
        fetch(
            .cards(channel), page: token, { [client, boardPage] () async throws(SailError) in try await client.read(.board(channel: channel, before: token, limit: boardPage)) },
            still: { [self] in board?.channel == channel && board?.at != nil && board?.next == token }
        ) { [self] page, at in
            guard var board else { return }
            board.ends(with: page)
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

    func readBoard(_ channel: String) async throws(SailError) -> (BoardPage, Cursor) {
        try await client.read(.board(channel: channel, limit: boardPage))
    }

    /// A read of the board's first page in place of the cards held, but for a card a command answered above it placed (or took off),
    /// which the read does not show yet (the class's rule), and which is held only where the page ends at or after it. What was told of
    /// tasks up to the read is forgotten: the read tells it again, as far as it reaches, and what it does not reach is read alone. A
    /// read of the first page or of a next one that failed before says nothing once it is held.
    func hold(_ page: BoardPage, of channel: String, at: Cursor) {
        guard var board, board.channel == channel else { return }
        forgetFailures(of: channel)
        let placed = board.threads.filter { answered(.card($0.id), after: at) }
        board.threads = []
        board.ends(with: page)
        board.told = board.told.filter { $0.value.at > at }
        board.failedReads = [:]
        for thread in placed { board.place(thread) }
        for card in page.cards where !answered(.card(card.thread.id), after: at) {
            board.place(card.thread)
            board.learn(card, at: at)
        }
        board.at = at
        self.board = board
    }

    /// A `task.changed` or `task.removed`, told alone (WIRE.md section 4): the task of the thread it names, in each piece that holds
    /// that thread (a list's row, the open thread, the board's card) and is not newer. A card moves to its task's new place, and is let
    /// go when that is past the boundary; a task whose card is not held and whose place is now within the pages read is read alone for
    /// its card; one of a thread held nowhere makes no row.
    func apply(task change: Change) throws(SailError) -> Changed {
        let told = try change.object(ChannelThread.BoardTask.self)
        guard let id = change.threadID, let channel = change.channelID else { return [] }
        let task = change.type == "task.changed" ? told : nil
        var changed: Changed = []
        if let list = threads[channel], list.contains(where: { $0.id == id }), fresh(&listsAt[channel], change.id, .list(id)) {
            threads[channel] = list.map { $0.id == id ? $0.tasked(task) : $0 }
            changed.insert(.threads)
        }
        if openThread == id, fresh(&threadAt, change.id, .thread(id)) {
            thread = thread?.tasked(task)
            changed.insert(.thread)
        }
        guard var board, board.channel == channel else { return changed }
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
        guard var board, board.channel == thread.channelID else { return }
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
        guard var board, board.channel == channel, let held = board.threads.first(where: { $0.id == message.threadID }) else { return }
        if fresh(&board.at, cursor, answer: answer) { board.place(held.moved(by: message, reader: me?.person.id, readTo: readTo[channel])) }
        self.board = board
    }

    /// A thread taken away takes its card off the open board.
    func removeCard(_ id: String, in channel: String, at cursor: Cursor) {
        guard var board, board.channel == channel, board.threads.contains(where: { $0.id == id }) else { return }
        if fresh(&board.at, cursor) { board.remove(id) }
        self.board = board
    }

    /// Each task `task` waits for that nothing has told of, read alone (``read(card:of:)``), once the board is held at a cursor: its
    /// read tells of every task its cards wait for.
    private func readUntold(_ task: ChannelThread.BoardTask, in channel: String) {
        guard let board, board.channel == channel, board.at != nil else { return }
        for id in board.untold(task) { read(card: id, of: channel) }
    }

    /// The thread `id` read alone, once at a time, for its task on the open board of `channel`: what it says of whether the task is
    /// done is kept, and its card takes its place on the board as a page of one when the board holds it or the pages read would list
    /// it, unless a command answered above it placed that card, the board then held at the older of its cursor and the read's, and the
    /// events after that applied again (as a list's row read alone is). Its failure is unsaid and counted: a thread whose read fails
    /// ``Board/readsOfAThread`` times is asked no more until the board is read again.
    func read(card id: String, of channel: String) {
        let failed: @MainActor (SailError) -> Void = { [self] _ in
            if board?.channel == channel { board?.failedReads[id, default: 0] += 1 }
        }
        fetch(.card(id), failure: failed, { [client] () async throws(SailError) in try await client.read(.thread(id)) }, still: { [self] in
            board?.channel == channel
        }) { [self] thread, at in
            guard var board, let held = board.at, let task = thread.task else { return }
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
