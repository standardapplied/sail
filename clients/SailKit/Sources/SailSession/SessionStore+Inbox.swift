import SailAPI

extension SessionStore {
    /// A screen shows the person's inbox: its first page of items is read unless it is held at a cursor. It is kept true by the stream
    /// as every piece is, read again after a break as the open board is (a read of either that answers first holds it, and the
    /// other's failure after that says nothing), and the next page is read by ``moreInbox()``. No thread is read for it: each item
    /// names its thread and channel, which the app opens as any other.
    public func openInbox() {
        guard asks else { return }
        if inbox == nil { inbox = Inbox() }
        onChange(.inbox)
        guard inbox?.at == nil else { return }
        opens[.inbox, default: 0] += 1
        fetch(.inbox, { [self] () async throws(SailError) in try await readInbox() }, still: { [self] in inbox != nil && inbox?.at == nil }) {
            [self] page, at in
            hold(page, at: at)
        }
    }

    /// A screen shows no inbox: what was held of it is let go, and what failed of it, so an inbox opened again says only its own reads.
    /// The count of open items stays, kept true by the stream.
    public func closeInbox() {
        guard inbox != nil else { return }
        letGoInbox()
        onChange(.inbox)
    }

    /// The inbox held is let go, and what failed of its reads and of its next page's, wherever it goes: what an inbox opened again
    /// says failed is its own.
    func letGoInbox() {
        (failed[.inbox], failed[.inboxPage]) = (nil, nil)
        inbox = nil
    }

    /// The next page of the open inbox joins the items held, when there is one, asked as its own scope (``Scope/inboxPage``) so a first
    /// page asked meanwhile is not held back by it. As with the board's next page, the inbox is then held at the older of its cursor and
    /// the page's, and the events after that are applied again.
    public func moreInbox() {
        guard let held = inbox, let token = held.next, held.at != nil else { return }
        fetch(
            .inboxPage, page: token, { [client] () async throws(SailError) in try await client.read(.inbox(before: token, limit: Self.page)) },
            still: { [self] in inbox?.at != nil && inbox?.next == token }
        ) { [self] page, at in
            guard var inbox else { return }
            inbox.ends(with: page)
            for item in page.items where !inbox.items.contains(where: { $0.id == item.id }) && !answered(.item(item.id), after: at) {
                inbox.place(item)
            }
            inbox.at = min(inbox.at ?? at, at)
            self.inbox = inbox
            count(page.inboxOpen, at: at)
        }
    }

    /// The open inbox as its screen draws it, each write of an item on its way shown as it will be once the server takes it
    /// (``Inbox/shown(with:)``); nil while none is open.
    public func inboxItems() -> [InboxItem]? {
        inbox?.shown(with: inboxWrites)
    }

    func readInbox() async throws(SailError) -> (InboxPage, Cursor) {
        try await client.read(.inbox(limit: Self.page))
    }

    /// A read of the inbox's first page in place of the items held, but for an item a command answered above it placed (or took out),
    /// which the read does not show yet (the class's rule), and which is held only where the page ends at or after it. A read of the
    /// first page or of a next one that failed before says nothing once it is held.
    func hold(_ page: InboxPage, at: Cursor) {
        guard var inbox else { return }
        (failed[.inbox], failed[.inboxPage]) = (nil, nil)
        let placed = inbox.items.filter { answered(.item($0.id), after: at) }
        inbox.items = []
        inbox.ends(with: page)
        for item in placed { inbox.place(item) }
        for item in page.items where !answered(.item(item.id), after: at) { inbox.place(item) }
        inbox.at = at
        self.inbox = inbox
        count(page.inboxOpen, at: at)
    }

    /// An `inbox.added`, `inbox.changed` or `inbox.removed`, told to the person alone (WIRE.md section 4h): the count of open items it
    /// carries, and, in the open inbox, the item in its place, let go when that is past the boundary, or taken out. An item the inbox
    /// does not hold that an event places within the pages read is held from the event alone, which carries it whole.
    func apply(inbox change: Change) throws(SailError) -> Changed {
        if change.type == "inbox.removed" {
            let gone = try change.object(InboxItem.Gone.self)
            count(gone.inboxOpen, at: change.id)
            guard var inbox else { return .inbox }
            if fresh(&inbox.at, change.id, .item(gone.id)) { inbox.remove(gone.id) }
            self.inbox = inbox
        } else {
            let told = try change.object(InboxItem.Counted.self)
            count(told.inboxOpen, at: change.id)
            guard var inbox else { return .inbox }
            if fresh(&inbox.at, change.id, .item(told.item.id)) {
                if told.item.state == .known(.done) {
                    inbox.remove(told.item.id)
                } else {
                    inbox.place(told.item)
                }
            }
            self.inbox = inbox
        }
        return .inbox
    }

    /// The item a write's answer at `at` tells as it now is, placed in the open inbox as a command's answer is (the class's rule). One
    /// it lets go, past the pages read, keeps no floor, as a piece the answer did not reach keeps none: a next page read before the
    /// answer does not list it, and its own event, applied again to that page, places it.
    func place(_ item: InboxItem, at: Cursor) {
        guard var inbox else { return }
        if fresh(&inbox.at, at, .item(item.id), answer: true) {
            inbox.place(item)
            if !inbox.items.contains(where: { $0.id == item.id }) { answeredAt[.item(item.id)] = nil }
        }
        self.inbox = inbox
    }

    /// The item `id` taken out of the open inbox by a write's answer at `at`, as a command's answer is (the class's rule); at no cursor,
    /// for a `:done` refused as not in the inbox, which says it is gone but not since when, and whose `inbox.removed` the stream tells.
    func takeOut(_ id: String, at: Cursor?) {
        guard var inbox else { return }
        if let at {
            if fresh(&inbox.at, at, .item(id), answer: true) { inbox.remove(id) }
        } else {
            inbox.remove(id)
        }
        self.inbox = inbox
    }

    /// The person's count of open items as an answer or an event at `at` tells it, unless one told later is held: each count is true at
    /// its own cursor, and a read of the person taken before it does not take it back.
    func count(_ open: Int, at: Cursor) {
        guard let me, inboxOpenAt.map({ at > $0 }) ?? true else { return }
        inboxOpenAt = at
        self.me = me.counting(open)
    }
}
