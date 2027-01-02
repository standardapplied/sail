import Foundation
import SailAPI
import SailDesign

/// A thread's sub-threads as Home's side panel lists them under its row: their rows, newest made first, nil until they are read;
/// whether more are left to read; and the failure of the last read of them.
public struct ThreadChildren: Equatable, Sendable {
    public let rows: [ThreadRowFacts]?
    public let more: Bool
    public let failed: SailError?

    public init(rows: [ThreadRowFacts]?, more: Bool = false, failed: SailError? = nil) {
        self.rows = rows
        self.more = more
        self.failed = failed
    }
}

extension SessionStore {
    /// The sub-threads held of thread `id`, as rows; their times are said as of `now`.
    public func childRows(of id: String, now: Date) -> ThreadChildren {
        let rows = children[id].map { threads in threads.map { row(of: $0, now: now) } }
        return ThreadChildren(rows: rows, more: childrenNext[id] != nil, failed: failed[.children(id)])
    }

    /// `thread`'s row in a list of threads: a channel's, or a thread's sub-threads, where it also carries its agent's mark and,
    /// marked done, says so by its glyph while nothing else is under way. `members`, its channel's by id, asks for its last line
    /// (``ThreadRowFacts/last``) too; none for a list that does not draw it.
    public func row(of thread: ChannelThread, now: Date, members: [String: Member]? = nil) -> ThreadRowFacts {
        let named = { [self] (member: String) in name(of: member, in: thread.channelID) ?? Self.someone }
        let state = state(of: thread, named: named), child = thread.parentThreadID != nil
        let listed = TwoLineRow.thread(thread, author: author(of: thread), words: preview(thread.last.text, in: thread.channelID), state: state, now: now)
        let row = child ? TwoLineRow(title: listed.title, time: listed.time, detail: listed.detail, new: listed.new, status: status(ofChild: thread, state), keepsGlyphSlot: true) : listed
        let write = threadDoneWrites[thread.id]
        let done = write.map { $0.failed == nil ? $0.done : thread.done == true } ?? (thread.done == true)
        return ThreadRowFacts(
            key: .thread(thread.id), row: row, done: done, marking: outcome(ofDone: thread.id), children: thread.childrenCount ?? 0,
            agent: child ? ProgramMark.of(agent: thread.agent?.id) : nil, lead: lead(of: thread, state), routine: thread.routine, at: thread.last.seq > 0 ? thread.last.at : nil,
            last: members.flatMap { lastLine(of: thread, members: $0) }
        )
    }

    /// What `thread` asks of the person now, its row's lead alone (no preview read, no line made): for a list that only marks the
    /// threads at work or that need the person.
    public func lead(of thread: ChannelThread) -> ThreadRowFacts.Lead? {
        let named = { [self] (member: String) in name(of: member, in: thread.channelID) ?? Self.someone }
        return lead(of: thread, state(of: thread, named: named))
    }

    /// Who wrote `thread`'s newest message, as a row names them: as its channel's members do, else the person themselves or a harness
    /// by its name; nil where nobody names them yet (a channel whose members are not read, as Home lists threads across channels), so
    /// the row says the words alone and never "Someone".
    private func author(of thread: ChannelThread) -> String? {
        guard thread.last.seq > 0 else { return nil }
        let author = thread.last.author
        return name(of: author, in: thread.channelID) ?? (author == me?.person.id ? me?.person.name : nil) ?? Self.harness(author)
    }

    /// What `thread`, in `state`, asks of the person now: needs them, by the agent its ask names (else the one agent it has), with
    /// what it asks where it asks the person; or working, by its turn's agent, with the step it is on.
    private func lead(of thread: ChannelThread, _ state: ThreadState) -> ThreadRowFacts.Lead? {
        let named = { [self] (member: String) in name(of: member, in: thread.channelID) }
        switch state {
        case .needsYou:
            guard let ask = thread.ask else { return .needsYou(by: nil) }
            let only = thread.agents.map { $0.count == 1 ? $0.first : nil } ?? thread.agent
            let by = ask.by.flatMap { named($0) ?? Self.harness($0) } ?? only.flatMap { named($0.id) ?? Self.harness($0.id) }
            return .needsYou(by: by, asks: ask.to == me?.person.id ? ask.summary : nil)
        case .working: return .working(by: thread.turn.flatMap { named($0.agent) ?? Self.harness($0.agent) }, doing: thread.turn?.doing)
        case .quiet, .waiting, .paused, .done: return nil
        }
    }

    /// A harness by the name a person reads, where the members held do not name it (a channel whose members are not read, as Home
    /// lists threads at work across every channel); nil for an agent of another kind, which only its channel names.
    static func harness(_ id: String) -> String? {
        Member.Harness(rawValue: id).map { _ in EnvironmentWords.agent(id) }
    }

    /// The glyph a sub-thread leads with: its state's or its task's, as any thread's (``Status/init(_:stage:)``); else, marked
    /// done, the done glyph: a piece of work handed off says when it is finished.
    private func status(ofChild thread: ChannelThread, _ state: ThreadState) -> Status? {
        Status(state, stage: thread.task?.known) ?? (thread.done == true ? Status(.done) : nil)
    }

    /// The thread `id` as the store holds it anywhere: the open one, a row of its channel's list, or a sub-thread held.
    public func held(thread id: String) -> ChannelThread? {
        if let thread, thread.id == id { return thread }
        for list in threads.values {
            if let found = list.first(where: { $0.id == id }) { return found }
        }
        return parents[id].flatMap { children[$0]?.first { $0.id == id } }
    }

    /// `lines` with each run of notes of sub-threads started, one after another, as one block where the first stood
    /// (``SpawnFacts``): a row for each sub-thread held, as it stands now, and for one whose read has not answered, or may be on a
    /// page not read, as its note names it; a note whose sub-thread no page holds, which is not the person's to see, or whose
    /// read failed, stays the quiet line it was, after the block.
    func spawnBlocks(in lines: [ThreadLine], me: String?, now: Date) -> [ThreadLine] {
        guard let parent = openThread else { return lines }
        let noted = Dictionary(messages.compactMap { message in message.spawned.map { (message.id, $0) } }, uniquingKeysWith: { first, _ in first })
        guard !noted.isEmpty else { return lines }
        let held = children[parent] ?? []
        let unread = failed[.children(parent)] == nil && (childrenAt[parent] == nil || childrenNext[parent] != nil)
        var blocked: [ThreadLine] = [], rows: [SpawnFacts.Row] = [], quiet: [ThreadLine] = [], first: String?
        func close() {
            if let first, !rows.isEmpty {
                let running = rows.filter { $0.status?.glyph == .working }.count
                blocked.append(ThreadLine(key: .spawned(first), facts: .spawned(SpawnFacts(rows: rows, running: running))))
            }
            blocked += quiet
            (rows, quiet, first) = ([], [], nil)
        }
        for line in lines {
            guard case let .message(id) = line.key, let spawned = noted[id] else {
                close()
                blocked.append(line)
                continue
            }
            if let child = held.first(where: { $0.id == spawned.thread }) {
                rows.append(spawnRow(child, me: me, now: now))
            } else if unread {
                rows.append(SpawnFacts.Row(id: spawned.thread, title: ThreadWords.title(spawned.title), agent: ProgramMark.of(agent: spawned.agent), pending: true))
            } else {
                quiet.append(line)
                continue
            }
            first = first ?? id
        }
        close()
        return blocked
    }

    /// A sub-thread's row in the block: what it is doing in a few words, the time its turn has been open while one is; Take over
    /// for its owner while its agent's turn is open and the store asks the server.
    private func spawnRow(_ child: ChannelThread, me: String?, now: Date) -> SpawnFacts.Row {
        let state = state(of: child) { [self] in name(of: $0, in: child.channelID) ?? Self.someone }
        let status = status(ofChild: child, state)
        let worked = state == .working ? child.turn.map { now.timeIntervalSince($0.since) } : nil
        let said = worked.map(SubThreadWords.working(for:)) ?? status?.said ?? ""
        return SpawnFacts.Row(
            id: child.id, title: ThreadWords.title(child.title), status: status, agent: ProgramMark.of(agent: child.agent?.id), said: said,
            takesOver: asks && child.owner == me && child.turn != nil, span: worked.map(Ago.span)
        )
    }
}

/// The thread a sub-thread was started from, as its header names it before its title: its id, and its title where the store
/// holds it (a row of its channel's list, or a sub-thread held).
public struct ThreadParent: Equatable, Sendable {
    public let id: String
    public let title: String?

    public init(id: String, title: String?) {
        self.id = id
        self.title = title
    }
}

extension SessionStore {
    /// The thread the open thread was started from; nil where it is a thread of its channel's own list.
    public var openParent: ThreadParent? {
        thread?.parentThreadID.map { id in ThreadParent(id: id, title: held(thread: id).map { ThreadWords.title($0.title) }) }
    }
}
