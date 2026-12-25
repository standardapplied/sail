import SailAPI

extension SessionStore {
    /// A screen shows `list` of the person's inbox: its first page of items is read unless it is held at a cursor, held in place of the
    /// other list, what failed of that let go with it. It is kept true by the stream as every piece is, read again after a break as
    /// the open board is (a read of either that answers first holds it, and the other's failure after that says nothing), and the
    /// next page is read by ``moreInbox()``. No thread is read for it: each item names its thread and channel, which the app opens as
    /// any other.
    public func openInbox(_ list: InboxList = .active) {
        guard asks else { return }
        if inbox?.list != list {
            letGoInbox()
            inbox = Inbox(list: list)
        }
        onChange(.inbox)
        guard inbox?.at == nil else { return }
        if list == .active, let held = needing, held.at != nil {
            inbox = held
            return
        }
        opens[.inbox(list), default: 0] += 1
        fetch(.inbox(list), { [self] () async throws(SailError) in try await readInbox(list) }, still: { [self] in inbox?.list == list && inbox?.at == nil }) {
            [self] page, at in
            hold(page, of: list, at: at)
        }
    }

    /// Pull to refresh: `list`'s first page read from the server whatever is held, in place of it once it lands, and in place of what
    /// needs the person too where `list` is the active one and Home holds it (one read for both); what is held shows as it was
    /// meanwhile. `done` is told once, as the read lands or fails; nothing is asked while the store does not ask, and `done` waits.
    public func refreshInbox(_ list: InboxList, done: @escaping @MainActor () -> Void) {
        guard asks else { return }
        if inbox?.list != list {
            letGoInbox()
            inbox = Inbox(list: list)
        }
        let failed: @MainActor (SailError) -> Void = { [self] error in
            if inbox?.list == list, inbox?.at == nil {
                self.failed[.inbox(list)] = error
                onChange(.inbox)
            }
            done()
        }
        fetch(nil, failure: failed, { [self] () async throws(SailError) in try await readInbox(list) }, still: { true }) { [self] page, at in
            hold(page, of: list, at: at)
            if list == .active, needing != nil { hold(needing: page, at: at) }
            done()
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
        if let list = inbox?.list { (failed[.inbox(list)], failed[.inboxPage(list)]) = (nil, nil) }
        inbox = nil
    }

    /// The next page of the open inbox joins the items held, when there is one, asked as its own scope (``Scope/inboxPage``) so a first
    /// page asked meanwhile is not held back by it. As with the board's next page, the inbox is then held at the older of its cursor and
    /// the page's, and the events after that are applied again.
    public func moreInbox() {
        guard let held = inbox, let token = held.next, held.at != nil else { return }
        let list = held.list
        fetch(
            .inboxPage(list), page: token, { [client] () async throws(SailError) in try await client.read(.inbox(list, before: token, limit: Self.page)) },
            still: { [self] in inbox?.list == list && inbox?.at != nil && inbox?.next == token }
        ) { [self] page, at in
            guard var inbox, inbox.list == list else { return }
            inbox.ends(with: page)
            for item in page.items where !inbox.items.contains(where: { $0.id == item.id }) && !answered(.item(item.id), after: at) {
                inbox.place(item)
            }
            inbox.at = min(inbox.at ?? at, at)
            self.inbox = inbox
            count(page.inboxOpen, needsYou: page.inboxNeedsYou, at: at)
        }
    }

    /// The open inbox as its screen draws it, each write of an item on its way shown as it will be once the server takes it
    /// (``Inbox/shown(with:)``); nil while none is open.
    public func inboxItems() -> [InboxItem]? {
        inbox?.shown(with: inboxWrites)
    }

    func readInbox(_ list: InboxList) async throws(SailError) -> (InboxPage, Cursor) {
        try await client.read(.inbox(list, limit: Self.page))
    }

    /// A read of the inbox's first page in place of the items held, but for an item a command answered above it placed (or took out),
    /// which the read does not show yet (the class's rule), and which is held only where the page ends at or after it. A read of the
    /// first page or of a next one that failed before says nothing once it is held.
    func hold(_ page: InboxPage, of list: InboxList, at: Cursor) {
        guard let inbox, inbox.list == list else { return }
        (failed[.inbox(list)], failed[.inboxPage(list)]) = (nil, nil)
        self.inbox = reading(page, into: inbox, at: at)
        count(page.inboxOpen, needsYou: page.inboxNeedsYou, at: at)
    }

    /// An `inbox.added`, `inbox.changed` or `inbox.removed`, told to the person alone (WIRE.md section 4h): the count of open items it
    /// carries, and, in the open inbox, the item in its place, let go when that is past the boundary or its state is the other list's
    /// (an item marked done leaves the active list by its `inbox.changed`, and joins the done list), or taken out. An item the inbox
    /// does not hold that an event places within the pages read is held from the event alone, which carries it whole. What needs
    /// the person, as Home holds it (``needing``), takes the event alike.
    func apply(inbox change: Change) throws(SailError) -> Changed {
        if change.type == "inbox.removed" {
            let gone = try change.object(InboxItem.Gone.self)
            count(gone.inboxOpen, needsYou: gone.inboxNeedsYou, at: change.id)
            inbox = Self.applying(removal: gone.id, at: change.id, to: inbox, fresh: { fresh(&$0, $1, $2) })
            needing = Self.applying(removal: gone.id, at: change.id, to: needing, fresh: { fresh(&$0, $1, $2) })
        } else {
            let told = try change.object(InboxItem.Counted.self)
            count(told.inboxOpen, needsYou: told.inboxNeedsYou, at: change.id)
            inbox = Self.applying(told.item, at: change.id, to: inbox, fresh: { fresh(&$0, $1, $2) })
            needing = Self.applying(told.item, at: change.id, to: needing, fresh: { fresh(&$0, $1, $2) })
        }
        return .inbox
    }

    /// `held` with the item `id` taken out by an event at `cursor` that is news to it.
    private static func applying(
        removal id: String, at cursor: Cursor, to held: Inbox?, fresh: (inout Cursor?, Cursor, Placed) -> Bool
    ) -> Inbox? {
        guard var inbox = held else { return nil }
        if fresh(&inbox.at, cursor, .item(id)) { inbox.remove(id) }
        return inbox
    }

    /// `held` with `item` placed by an event at `cursor` that is news to it.
    private static func applying(_ item: InboxItem, at cursor: Cursor, to held: Inbox?, fresh: (inout Cursor?, Cursor, Placed) -> Bool) -> Inbox? {
        guard var inbox = held else { return nil }
        if fresh(&inbox.at, cursor, .item(item.id)) { inbox.place(item) }
        return inbox
    }

    /// The item a write's answer at `at` tells as it now is, placed in the open inbox as a command's answer is (the class's rule): one
    /// of the other list's state taken out of this one. One of this list it lets go, past the pages read, keeps no floor, as a piece
    /// the answer did not reach keeps none: a next page read before the answer does not list it, and its own event, applied again to
    /// that page, places it. What needs the person, as Home holds it (``needing``), takes the answer alike, and the floor stays while
    /// either holds the item.
    func place(_ item: InboxItem, at: Cursor) {
        let floor = answeredAt[.item(item.id)]
        var told = false, kept = false
        for piece in [\SessionStore.inbox, \SessionStore.needing] {
            guard var held = self[keyPath: piece] else { continue }
            answeredAt[.item(item.id)] = floor
            if fresh(&held.at, at, .item(item.id), answer: true) {
                held.place(item)
                told = true
                kept = kept || !held.belongs(item) || held.items.contains { $0.id == item.id }
            }
            self[keyPath: piece] = held
        }
        if told { answeredAt[.item(item.id)] = kept ? at : nil }
    }

    /// The item `id` taken out of the open inbox at no cursor, for a `:done` refused as not in the inbox, which says it is gone but not
    /// since when, and whose `inbox.removed` the stream tells.
    func takeOut(_ id: String) {
        inbox?.remove(id)
        needing?.remove(id)
    }

    /// The person's counts as an answer or an event at `at` tells it, unless one told later is held: each count is true at
    /// its own cursor, and a read of the person taken before it does not take it back.
    func count(_ open: Int, needsYou: Int? = nil, badge: Int? = nil, at: Cursor) {
        guard let me, inboxOpenAt.map({ at > $0 }) ?? true else { return }
        inboxOpenAt = at
        self.me = me.counting(open, needsYou: needsYou, badge: badge)
    }

    /// A `badge.changed`, told to the person alone (WIRE.md section 4zd): what needs them in the inbox and the icon's count, held at the
    /// event's cursor like the counts of open items (one cursor serves, as the server tells them together).
    func apply(badge change: Change) throws(SailError) -> Changed {
        let told = try change.object(BadgeChange.self)
        if let open = me?.inboxOpen { count(open, needsYou: told.inboxNeedsYou, badge: told.badgeCount, at: change.id) }
        return .me
    }
}
