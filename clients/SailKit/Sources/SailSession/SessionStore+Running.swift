import Foundation
import SailAPI

extension SessionStore {
    /// A screen shows the threads at work across every channel (Home): their first page is read unless it is held at a cursor. Once
    /// read they stay held, kept true by the stream as every piece is (an agent's turn opening or ending is a `thread.changed`, a
    /// message moves a thread's activity, a computer starts or stops), and read again after a break, so a screen shown again paints
    /// from them with no request first; the next page is read by ``moreRunning()``.
    ///
    /// What is held is always the head of the server's own list, in its order (the newest activity first, then by id): each event is
    /// applied as the server would order it, a thread that comes to work above the last thread of the pages read joins at its place,
    /// and one below it is left to its page (``RunningThreads``).
    public func watchRunning() {
        guard asks else { return }
        if runningThreads == nil { runningThreads = RunningThreads() }
        guard runningThreads?.at == nil else { return }
        readRunningFirstPage()
    }

    /// The first page read, in place of what is held when it lands; what is held stays shown meanwhile.
    private func readRunningFirstPage() {
        opens[.running, default: 0] += 1
        fetch(.running, { [self] () async throws(SailError) in try await readRunning() }, still: { [self] in runningThreads != nil }) { [self] page, at in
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
    /// not show yet (the class's rule). A read of the first page or of a next one that failed before says nothing once it is held. A
    /// join of a channel told above the read asks it once more; one at or below it is done.
    func hold(running page: ThreadPage, at: Cursor) {
        guard var running = runningThreads else { return }
        (failed[.running], failed[.runningPage]) = (nil, nil)
        let placed = running.threads.filter { answered(.running($0.id), after: at) }
        running.threads = []
        running.beyond = []
        running.ends(with: page)
        for thread in placed { running.place(thread, for: me?.person.id) }
        for thread in page.threads where !answered(.running(thread.id), after: at) { running.place(thread, for: me?.person.id) }
        running.at = at
        let again = running.joinedAt.map { at < $0 } == true
        if !again { running.joinedAt = nil }
        runningThreads = running
        if again { readRunningFirstPage() }
    }

    /// The threads at work read again from their first page: a channel the person joined at `cursor` brings threads no event told
    /// of. What is held stays shown, and kept true, until the read lands; a read already on its way that answers from below the
    /// newest join is read again once held.
    func readRunningAgain(joined cursor: Cursor) {
        guard var held = runningThreads else { return }
        held.joinedAt = max(held.joinedAt ?? cursor, cursor)
        runningThreads = held
        guard held.at != nil else { return }
        readRunningFirstPage()
    }

    /// A thread as the server tells it now, by an event, a read alone or a command's answer: in its place among the threads at work,
    /// added where the pages read would list it, let go once it is no longer at work; one at work past the pages read is remembered,
    /// so a message that moves it up reads it alone.
    func placeRunning(_ thread: ChannelThread, at cursor: Cursor, answer: Bool) {
        guard var running = runningThreads else { return }
        let held = running.threads.first { $0.id == thread.id }
        let known = held != nil || running.beyond.contains(thread.id) || RunningThreads.atWork(thread, for: me?.person.id)
        if known, fresh(&running.at, cursor, .running(thread.id), answer: answer) {
            running.place(thread.keeping(held, met: me?.person.id), for: me?.person.id)
        }
        runningThreads = running
    }

    /// A message heard or posted moves its thread's activity as the server moves it: a thread held moves to its new place; one known
    /// to be at work past the pages read that the message moves above them is read alone to join them (the message does not carry
    /// the thread).
    func moveRunning(by message: ChannelMessage, in channel: String, at cursor: Cursor, answer: Bool) {
        guard var running = runningThreads else { return }
        if let held = running.threads.first(where: { $0.id == message.threadID }) {
            if fresh(&running.at, cursor, answer: answer) { running.place(held.moved(by: message, reader: me?.person.id, readTo: readTo[channel]), for: me?.person.id) }
            runningThreads = running
        } else if running.beyond.contains(message.threadID), let boundary = running.boundary, message.event > boundary.activity, !answer {
            readRunning(row: message.threadID)
        }
    }

    /// A thread's computer as a `computer.changed` tells it: a thread held takes it (and is let go once neither a turn nor a computer
    /// of the person's is at work on it); a computer of the person's starting or running on a thread not held reads the thread alone,
    /// which the event does not carry, to place it.
    func computeRunning(_ computer: ChannelThread.Computer, of id: String, at cursor: Cursor) {
        guard var running = runningThreads else { return }
        if let held = running.threads.first(where: { $0.id == id }) {
            if fresh(&running.at, cursor, .running(id)) { running.place(held.computed(computer), for: me?.person.id) }
            runningThreads = running
        } else if [.known(.starting), .known(.running)].contains(computer.state), running.at.map({ cursor > $0 }) ?? false {
            readRunning(row: id)
        }
    }

    /// The thread `id` read alone, once at a time and its failure unsaid, and placed among the threads at work as a page of one: held
    /// where the pages read list it, the list then held at the older of its cursor and the read's, the events after that applied
    /// again. One refused is gone for the person, and no longer known past the pages read.
    func readRunning(row id: String) {
        let refused: @MainActor (SailError) -> Void = { [self] error in
            if case .refused = error { runningThreads?.beyond.remove(id) }
        }
        fetch(.runningRow(id), failure: refused, { [client] () async throws(SailError) in try await client.read(.thread(id)) }, still: { [self] in
            runningThreads?.at != nil
        }) { [self] read, at in
            guard var running = runningThreads, let held = running.at, !answered(.running(id), after: at) else { return }
            running.place(read.keeping(running.threads.first { $0.id == id }, met: me?.person.id), for: me?.person.id)
            running.at = min(held, at)
            runningThreads = running
        }
    }

    /// A thread taken away is at work no more.
    func removeRunning(_ id: String, at cursor: Cursor) {
        guard var running = runningThreads, running.threads.contains(where: { $0.id == id }) || running.beyond.contains(id) else { return }
        if fresh(&running.at, cursor) { running.remove(id) }
        runningThreads = running
    }

    /// A channel gone from the person's channels (left, removed, archived): its threads at work go, by the event's own cursor, as the
    /// board's cards do; an event heard while a read is on its way is applied again to its answer.
    func removeRunning(channel id: String, at cursor: Cursor) {
        guard var running = runningThreads, running.at.map({ cursor > $0 }) ?? true else { return }
        running.remove(channel: id)
        runningThreads = running
    }

    /// The person's counts as a `counts.changed` tells them (WIRE.md 4x, K5e), unless they were told later: what is at work for them
    /// and their open tasks. A count of what is at work that differs from the threads held once every page is read says an event was
    /// missed (the server keeps the two the same), and the first page is read again, once for each count told.
    func apply(counts change: Change) throws(SailError) -> Changed {
        let told = try change.object(Counts.self)
        guard let me, runningAt.map({ change.id > $0 }) ?? true else { return [] }
        runningAt = change.id
        self.me = me.running(told.running, tasksOpen: told.tasksOpen)
        if let running = runningThreads, running.at != nil, !running.more, running.threads.count != told.running, !asking.contains(Asked(scope: .running)) {
            readRunningFirstPage()
        }
        return [.me, .running]
    }

    /// What a `counts.changed` carries.
    private struct Counts: Decodable {
        let running: Int
        let tasksOpen: Int

        private enum CodingKeys: String, CodingKey {
            case running
            case tasksOpen = "tasks_open"
        }
    }

    // MARK: What needs the person

    /// A screen lists what needs the person across every channel (Home): the active inbox's first page is held for it, apart from
    /// the inbox the Inbox shows, which may be another list. It is read unless it is held at a cursor; where the Inbox holds the active
    /// list at a cursor already, that is taken as it stands, with no request (and the Inbox opened on its active list takes this one
    /// alike, ``openInbox(_:)``). Once read it stays held, kept true by the inbox's events as the open inbox is, read again after a
    /// break (in one read with the Inbox's, when it holds the active list), and its next page is read by ``moreNeeding()``.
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

    /// The next page of what needs the person joins the items held, as the open inbox's next page does (``moreInbox()``).
    public func moreNeeding() {
        guard let held = needing, let token = held.next, held.at != nil else { return }
        fetch(
            .needingPage, page: token, { [client] () async throws(SailError) in try await client.read(.inbox(.active, before: token, limit: Self.page)) },
            still: { [self] in needing?.at != nil && needing?.next == token }
        ) { [self] page, at in
            guard var needing else { return }
            needing.ends(with: page)
            for item in page.items where !needing.items.contains(where: { $0.id == item.id }) && !answered(.item(item.id), after: at) {
                needing.place(item)
            }
            needing.at = min(needing.at ?? at, at)
            self.needing = needing
            count(page.inboxOpen, needsYou: page.inboxNeedsYou, at: at)
        }
    }

    /// A read of the active inbox's first page in place of what needs the person, as the open inbox's is held (``hold(_:of:at:)``).
    func hold(needing page: InboxPage, at: Cursor) {
        guard let held = needing else { return }
        (failed[.needing], failed[.needingPage]) = (nil, nil)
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
