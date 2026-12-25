import Foundation
import SailAPI

extension SessionStore {
    /// A screen shows the threads at work across every channel (Home): their first page is read unless it is held at a cursor. Once
    /// read they stay held, kept true by the stream as every piece is (an agent's turn opening or ending is a `thread.changed`), and
    /// read again after a break, so a screen shown again paints from them with no request first; the next page is read by
    /// ``moreRunning()``.
    public func watchRunning() {
        guard asks else { return }
        if runningThreads == nil { runningThreads = RunningThreads() }
        guard runningThreads?.at == nil else { return }
        opens[.running, default: 0] += 1
        fetch(.running, { [self] () async throws(SailError) in try await readRunning() }, still: { [self] in runningThreads != nil && runningThreads?.at == nil }) {
            [self] page, at in
            hold(running: page, at: at)
        }
    }

    /// The next page of the threads at work joins those held, when there is one, asked as its own scope (``Scope/runningPage``), the
    /// list then held at the older of its cursor and the page's, and the events after that applied again.
    public func moreRunning() {
        guard let held = runningThreads, let token = held.next, held.at != nil else { return }
        fetch(
            .runningPage, page: token, { [client] () async throws(SailError) in try await client.read(.running(before: token, limit: Self.page)) },
            still: { [self] in runningThreads?.at != nil && runningThreads?.next == token }
        ) { [self] page, at in
            guard var running = runningThreads else { return }
            running.ends(with: page)
            for thread in page.threads where !running.threads.contains(where: { $0.id == thread.id }) && !answered(.running(thread.id), after: at) {
                running.place(thread, for: me?.person.id)
            }
            running.at = min(running.at ?? at, at)
            runningThreads = running
        }
    }

    func readRunning() async throws(SailError) -> (ThreadPage, Cursor) {
        try await client.read(.running(limit: Self.page))
    }

    /// A read of the first page in place of the threads held, but for a thread a command answered above it placed, which the read does
    /// not show yet (the class's rule). A read of the first page or of a next one that failed before says nothing once it is held.
    func hold(running page: ThreadPage, at: Cursor) {
        guard var running = runningThreads else { return }
        (failed[.running], failed[.runningPage]) = (nil, nil)
        let placed = running.threads.filter { answered(.running($0.id), after: at) }
        running.threads = []
        running.ends(with: page)
        for thread in placed { running.place(thread, for: me?.person.id) }
        for thread in page.threads where !answered(.running(thread.id), after: at) { running.place(thread, for: me?.person.id) }
        running.at = at
        runningThreads = running
        if let joined = running.joinedAt, at < joined { readRunningAgain(joined: joined) }
    }

    /// The threads at work read again from their first page: a channel the person joined at `cursor` brings threads no event told
    /// of. A read already on its way that answers from below the newest join is read again once held.
    func readRunningAgain(joined cursor: Cursor) {
        guard var held = runningThreads else { return }
        held.joinedAt = max(held.joinedAt ?? cursor, cursor)
        runningThreads = held
        guard held.at != nil else { return }
        runningThreads?.at = nil
        watchRunning()
    }

    /// A thread as the server tells it now, by an event, a read alone or a command's answer: in its place among the threads at work,
    /// added where the pages read would list it, or let go once it is no longer at work.
    func placeRunning(_ thread: ChannelThread, at cursor: Cursor, answer: Bool) {
        guard var running = runningThreads else { return }
        let held = running.threads.first { $0.id == thread.id }
        let joins = held != nil || (RunningThreads.atWork(thread, for: me?.person.id) && running.holds(RunningThreads.Place(thread)))
        if joins, fresh(&running.at, cursor, .running(thread.id), answer: answer) {
            running.place(thread.keeping(held, met: me?.person.id), for: me?.person.id)
        }
        runningThreads = running
    }

    /// A thread taken away is at work no more.
    func removeRunning(_ id: String, at cursor: Cursor) {
        guard var running = runningThreads, running.threads.contains(where: { $0.id == id }) else { return }
        if fresh(&running.at, cursor) { running.remove(id) }
        runningThreads = running
    }

    // MARK: What needs the person

    /// A screen lists what needs the person across every channel (Home): the active inbox's first page is held for it, apart from
    /// the inbox the Inbox shows, which may be another list. It is read unless it is held at a cursor; where the Inbox holds the active
    /// list at a cursor already, that is taken as it stands, with no request. Once read it stays held, kept true by the inbox's events
    /// as the open inbox is, and read again after a break.
    public func watchNeeding() {
        guard asks else { return }
        if needing == nil { needing = Inbox(list: .active) }
        guard needing?.at == nil else { return }
        if let open = inbox, open.list == .active, open.at != nil {
            needing = open
            failed[.needing] = nil
            onChange(.inbox)
            return
        }
        opens[.needing, default: 0] += 1
        fetch(.needing, { [self] () async throws(SailError) in try await readInbox(.active) }, still: { [self] in needing != nil && needing?.at == nil }) {
            [self] page, at in
            hold(needing: page, at: at)
        }
    }

    /// A read of the active inbox's first page in place of what needs the person, as the open inbox's is held (``hold(_:of:at:)``).
    func hold(needing page: InboxPage, at: Cursor) {
        guard let held = needing else { return }
        failed[.needing] = nil
        needing = reading(page, into: held, at: at)
        count(page.inboxOpen, needsYou: page.inboxNeedsYou, at: at)
    }

    /// `held` in place of what was, as a read of its first page at `at` gives it: but for an item a command answered above the read
    /// placed (or took out), which the read does not show yet, held where the page ends at or after it.
    func reading(_ page: InboxPage, into held: Inbox, at: Cursor) -> Inbox {
        var inbox = held
        let placed = inbox.items.filter { answered(.item($0.id), after: at) }
        inbox.items = []
        inbox.ends(with: page)
        for item in placed { inbox.place(item) }
        for item in page.items where !answered(.item(item.id), after: at) { inbox.place(item) }
        inbox.at = at
        return inbox
    }
}
