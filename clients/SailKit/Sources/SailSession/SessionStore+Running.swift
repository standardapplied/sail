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

    /// A read of the first page in place of the head of the threads held (``RunningThreads/merge(_:at:keeping:for:)``: the pages read
    /// past it stay), but for a thread a command answered above it placed, which the read does not show yet (the class's rule). A read
    /// of the first page or of a next one that failed before says nothing once it is held. A join of a channel told above the read asks
    /// it once more; one at or below it is done.
    func hold(running page: ThreadPage, at: Cursor) {
        guard var running = runningThreads else { return }
        (failed[.running], failed[.runningPage]) = (nil, nil)
        let placed = running.threads.filter { answered(.running($0.id), after: at) }
        let read = ThreadPage(threads: page.threads.filter { !answered(.running($0.id), after: at) }, next: page.next)
        running.merge(read, at: at, keeping: placed, for: me?.person.id)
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
    /// added where the pages read would list it, let go once it is no longer at work; one at work past the pages read is kept apart,
    /// so a message that moves it up places it.
    func placeRunning(_ thread: ChannelThread, at cursor: Cursor, answer: Bool) {
        guard var running = runningThreads else { return }
        let held = running.threads.first { $0.id == thread.id }
        let known = held != nil || running.beyond[thread.id] != nil || RunningThreads.atWork(thread, for: me?.person.id)
        if known, fresh(&running.at, cursor, .running(thread.id), answer: answer) {
            running.place(thread.keeping(held, met: me?.person.id), for: me?.person.id)
        }
        runningThreads = running
    }

    /// A message heard or posted moves its thread's activity as the server moves it: a thread held moves to its new place; one known
    /// to be at work past the pages read (kept apart, or a row of its channel's list held with its turn open) that the message moves
    /// above them joins at its place. No request: the message does not carry its thread, but what is known of it does.
    func moveRunning(by message: ChannelMessage, in channel: String, at cursor: Cursor, answer: Bool) {
        guard var running = runningThreads else { return }
        let person = me?.person.id
        let listed = threads[channel]?.first { $0.id == message.threadID && RunningThreads.atWork($0, for: person) }
        guard let known = running.threads.first(where: { $0.id == message.threadID }) ?? running.beyond[message.threadID] ?? listed else { return }
        if fresh(&running.at, cursor, answer: answer) { running.place(known.moved(by: message, reader: person, readTo: readTo[channel]), for: person) }
        runningThreads = running
    }

    /// A thread's computer as a `computer.changed` tells it, which is sent to everyone who reads the thread, whoever's the computer
    /// is: a thread held takes it, and is let go once neither a turn nor a computer of the person's is at work on it. One not held is
    /// not read for it: a computer of the person's own that starts moves their count (`counts.changed`), which reads the first page
    /// again where it differs from what is held (``apply(counts:)``).
    func computeRunning(_ computer: ChannelThread.Computer, of id: String, at cursor: Cursor) {
        guard var running = runningThreads, let held = running.threads.first(where: { $0.id == id }) ?? running.beyond[id] else { return }
        if fresh(&running.at, cursor, .running(id)) { running.place(held.computed(computer), for: me?.person.id) }
        runningThreads = running
    }

    /// A thread taken away is at work no more.
    func removeRunning(_ id: String, at cursor: Cursor) {
        guard var running = runningThreads, running.threads.contains(where: { $0.id == id }) || running.beyond[id] != nil else { return }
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
    /// and their open tasks, a change of kind `counts`, which no list of the person's channels redraws for. A count of what is at work
    /// that differs from the threads held once every page is read says something no event of the list told (a computer of theirs
    /// started, whose `computer.changed` is not read for): the first page is read again, one read at a time, merged with what is held.
    func apply(counts change: Change) throws(SailError) -> Changed {
        let told = try change.object(Counts.self)
        guard let me, runningAt.map({ change.id > $0 }) ?? true else { return [] }
        runningAt = change.id
        self.me = me.running(told.running, tasksOpen: told.tasksOpen, runningTurns: told.runningTurns, unreadThreads: told.unreadThreads)
        if let running = runningThreads, running.at != nil, !running.more, running.threads.count != told.running, !asking.contains(Asked(scope: .running)) {
            readRunningFirstPage()
        }
        return .counts
    }

    /// What a `counts.changed` carries.
    private struct Counts: Decodable {
        let running: Int
        let runningTurns: Int?
        let tasksOpen: Int
        let unreadThreads: Int?

        private enum CodingKeys: String, CodingKey {
            case running
            case runningTurns = "running_turns"
            case tasksOpen = "tasks_open"
            case unreadThreads = "unread_threads"
        }
    }
}
