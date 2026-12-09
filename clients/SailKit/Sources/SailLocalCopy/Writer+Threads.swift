#if HAS_SQLITE
import Foundation
import SailAPI

extension Writer {
    /// A page of `channel`'s threads, newest activity first, read at `cursor`. A page some of whose
    /// threads are refused (out of date) puts the others and says nothing of the list: it is not known
    /// to reach where it says. The newest page
    /// (`token` nil) is the truth of the top of the list for what was held at or before `cursor`:
    /// such a thread it lacks, that sorts among it or below it when it is the last page, is gone.
    /// A thread held at a later cursor is left. A later page is taken only when it is the one the
    /// list asked for, `token`, which the list gave as its `next`. A page of a channel not held is
    /// not kept, nor is a thread removed at or after `cursor`.
    @discardableResult
    public func put(_ page: ThreadPage, in channel: String, after token: String?, at cursor: Cursor) throws -> Bool {
        guard let list = try database.first(SQL.channelLists, [.text(channel)], { ListState($0) }),
              token == nil || (list.held && list.next == token)
        else { return false }
        var threads: [ChannelThread] = []
        for thread in page.threads where thread.channelID == channel {
            guard try !refused(thread: thread.id, channel: channel, at: cursor) else { continue }
            threads.append(thread)
            try database.run(SQL.putThread, thread.binds(at: cursor, person: person))
        }
        try applyHeard()
        let staleList = (token == nil && list.held && cursor.value < list.cursor) || cursor.value < list.listsAfter
        let heardAbove = try token == nil && database.first(SQL.heardAbove, [.text(channel), Bind(cursor)], { _ in true }) != nil
        let placedAll = threads.count == page.threads.filter { $0.channelID == channel }.count
        let stale = try staleList || heardAbove || !placedAll || refused(channel: channel, at: cursor)
        let oldest = threads.map { (rank: $0.activity ?? -1, at: $0.last.at.timeIntervalSince1970, id: $0.id) }.min { ($0.rank, $0.at, $0.id) < ($1.rank, $1.at, $1.id) }
        if token == nil, !stale { try dropGone(in: channel, keeping: page.threads.map(\.id), through: page.next == nil ? .end : oldest.map { .row($0) } ?? .none, at: cursor) }
        if !stale {
            if token == nil { try database.run(SQL.forgetWantedIn, [.text(channel), Bind(cursor)]) }
            let floor = page.next == nil ? nil : oldest ?? list.floor
            let kept = token == nil ? cursor.value : min(list.cursor, cursor.value)
            try database.run(
                SQL.setThreadList, [.text(channel), .int(kept), Bind(page.next), floor.map { .real($0.at) } ?? .null, Bind(floor?.id), Bind(floor?.rank)]
            )
        }
        touched(.threads(channel: channel))
        return true
    }

    /// How far down the list a page is the truth: to its end, to the oldest row it carries, or
    /// nowhere, when every row of it was refused.
    private enum Reach {
        case end
        case row((rank: Int, at: Double, id: String))
        case none
    }

    private func dropGone(in channel: String, keeping ids: [String], through reach: Reach, at cursor: Cursor) throws {
        let gone: [String]
        switch reach {
        case .none: return
        case .end: gone = try database.rows(SQL.absentThreads, [.text(channel), Self.json(ids), Bind(cursor)]) { $0.text(0) }
        case let .row(oldest):
            gone = try database.rows(SQL.staleThreads, [.text(channel), .real(oldest.at), .text(oldest.id), Self.json(ids), Bind(cursor), .int(oldest.rank)]) { $0.text(0) }
        }
        for thread in gone {
            try database.run(SQL.failInThread, [.text(thread), .text(Self.goneWords)])
            try dropThread(thread)
            try bury(.thread, thread, in: channel, at: cursor)
        }
    }

    /// A thread as the person's own request or a personal event answers it, with their `last_read_seq`:
    /// it makes a row whether or not the thread is held. See ``putShared(_:at:as:)`` for the others.
    /// WIRE.md section 4: a shared change of a thread the copy does not hold makes no row and leaves no
    /// trace, since a change to a thread never seen is no news to show and the thread is read when it
    /// is needed; only a `thread.added`, a personal object or a read of the thread makes a row.
    public func put(_ thread: ChannelThread, at cursor: Cursor) throws {
        try store(thread, at: cursor, perPerson: true, added: true)
    }

    /// What a thread of an event sent to everyone is: a `thread.added`, which makes a row, or a
    /// `thread.changed`, which does not make one for a thread not held.
    public enum Shared: Sendable {
        case added, changed
    }

    /// A thread carried by an event sent to everyone, so with no `last_read_seq` of the person's.
    public func putShared(_ thread: ChannelThread, at cursor: Cursor, as event: Shared) throws {
        try store(thread, at: cursor, perPerson: false, added: event == .added)
    }

    private func store(_ thread: ChannelThread, at cursor: Cursor, perPerson: Bool, added: Bool) throws {
        if !perPerson, !added, try database.first(SQL.threadChannel, [.text(thread.id)], { $0.text(0) }) == nil { return }
        guard try !refused(thread: thread.id, channel: thread.channelID, at: cursor) else { return }
        let first = !perPerson && added && thread.last.seq == 1
        try database.run(SQL.putThread, thread.binds(at: cursor, perPerson: perPerson, person: person, newest: first ? Cursor(cursor.value + 1) : cursor))
        if perPerson, thread.isUnread { try database.run(SQL.channelUnread, [.text(thread.channelID), Bind(cursor)]) }
        try applyHeard()
        touched(.thread(thread.id))
        touched(.threads(channel: thread.channelID))
    }

    /// The thread and its messages are gone, as a `thread.removed` says, and what was read before
    /// `cursor` cannot bring it back. A message unsent in it is marked so.
    public func removeThread(_ id: String, at cursor: Cursor) throws {
        let held = try database.first(SQL.threadChannel, [.text(id)]) { (channel: $0.text(0), cursor: $0.int(1)) }
        if let held, held.cursor > cursor.value { return }
        try database.run(SQL.failInThread, [.text(id), .text(Self.goneWords)])
        try database.run(SQL.forgetOwedThread, [.text(id)])
        try dropThread(id)
        try bury(.thread, id, in: held?.channel ?? "", at: cursor)
        touched(.thread(id))
        touched(.pending(thread: id))
        held.map { touched(.threads(channel: $0.channel)) }
    }

    func dropThread(_ id: String) throws {
        try database.run(SQL.clearMessages, [.text(id)])
        try database.run(SQL.dropThread, [.text(id)])
        try database.run(SQL.forgetWantedThread, [.text(id)])
        try database.run(SQL.forgetHeardThread, [.text(id)])
        touched(.messages(thread: id))
    }

    /// The person has read the thread through `seq`. A mark never moves back.
    public func readThread(_ id: String, through seq: Int, at cursor: Cursor) throws {
        try database.run(SQL.readThread, [.text(id), .int(seq), Bind(cursor)])
        if try database.changed == 0 { try hear(id, nil, moved: false, readThrough: seq, at: cursor) }
        touched(.thread(id))
    }

    /// The person has read the channel as of `cursor`: it is no longer unread, and every thread of
    /// it whose newest message is true at that cursor or before is read through it. A message that
    /// came after was not read.
    ///
    /// With `inclusive` the person read what was told at `cursor` too: a read of their own, up to the cursor they held.
    public func readChannel(_ id: String, at cursor: Cursor, inclusive: Bool = false) throws {
        let including = Bind(inclusive ? 1 : 0)
        try database.run(SQL.readChannel, [.text(id), Bind(cursor), including])
        if try database.changed == 0 { try bury(.channelRead, id, in: "", at: cursor) }
        try database.run(SQL.readChannelThreads, [.text(id), Bind(cursor), including])
        touched(.channels)
        touched(.threads(channel: id))
    }

    /// Drop what a `reset` of the stream says may no longer be true, and refuse what was read
    /// before the reset's `cursor`. A thread reset also makes its channel's list unknown: the thread may
    /// belong in it, held or not.
    public func reset(_ scope: LocalCopy.Scope, at cursor: Cursor) throws {
        switch scope {
        case .all:
            for statement in SQL.wipe { try database.run(statement) }
            try database.run(SQL.putGone, [.text(Gone.everything.rawValue), .text(""), .text(""), Bind(cursor)])
            touched(.everything)
        case let .channel(id):
            for thread in try database.rows(SQL.threadsInChannel, [.text(id)], { $0.text(0) }) { try dropThread(thread) }
            try database.run(SQL.clearMembers, [.text(id)])
            try database.run(SQL.forgetMembers, [.text(id)])
            try database.run(SQL.forgetThreadList, [.text(id), Bind(cursor)])
            try database.run(SQL.forgetWantedIn, [.text(id), .int(.max)])
            try database.run(SQL.clearGoneIn, [.text(id)])
            try bury(.channelReset, id, in: "", at: cursor)
            touched(.threads(channel: id))
            touched(.members(channel: id))
        case let .thread(id, channel):
            try dropThread(id)
            try bury(.threadReset, id, in: channel, at: cursor)
            try database.run(SQL.forgetThreadLists, [.text(channel), Bind(cursor)])
            try database.run(SQL.forgetWantedThread, [.text(id)])
            touched(.thread(id))
            touched(.threads(channel: channel))
        }
    }
}

struct ListState {
    let held: Bool
    let cursor: Int
    let next: String?
    let floor: (rank: Int, at: Double, id: String)?
    let listsAfter: Int

    init(_ row: Row) {
        held = row.bool(0)
        cursor = row.int(1)
        next = row.optionalText(2)
        floor = row.optionalText(4).map { (row.optionalInt(5) ?? -1, row.real(3), $0) }
        listsAfter = row.int(6)
    }
}
#endif
