#if HAS_SQLITE
import Foundation
import SailAPI

extension LocalCopy {
    /// The person and their channels, with the cursor they are true at; nil before the first.
    public func me() -> Held<Me>? {
        read(nil) {
            let meta = Dictionary(uniqueKeysWithValues: try database.rows(SQL.allMeta) { ($0.text(0), $0.text(1)) })
            guard let server = meta[Meta.server], let person = meta[Meta.person], let name = meta[Meta.personName],
                  let inbox = meta[Meta.inbox].flatMap(Int.init), let cursor = meta[Meta.cursor].flatMap(Int.init)
            else { return nil }
            let channels = try database.rows(SQL.channels) { Channel($0) }
            let me = Me(person: .init(id: person, name: name), server: .init(id: server), channels: channels, inboxOpen: inbox)
            return Held(me, at: Cursor(cursor))
        }
    }

    public func channel(_ id: String) -> Held<Channel>? {
        read(nil) { try database.first(SQL.channel, [.text(id)]) { Held(Channel($0), at: Cursor($0.int(4))) } }
    }

    /// The members of a channel, nil unless they were read whole.
    public func members(of channel: String) -> Held<[Member]>? {
        read(nil) {
            guard let cursor = try database.first(SQL.membersHeld, [.text(channel)], { $0.bool(0) ? Cursor($0.int(1)) : nil }) ?? nil
            else { return nil }
            return Held(try database.rows(SQL.members, [.text(channel)]) { Member($0) }, at: cursor)
        }
    }

    /// The newest `limit` threads of the channel as held, nil unless its list was read.
    public func threads(in channel: String, limit: Int = LocalCopy.page * 2) -> ThreadList? {
        read(nil) {
            guard let list = try database.first(SQL.channelLists, [.text(channel)], { ListState($0) }), list.held else { return nil }
            let floor = list.floor ?? (-1, -.greatestFiniteMagnitude, "")
            let threads = try database.rows(SQL.threadsOfChannel, [.text(channel), .real(floor.at), .text(floor.id), .int(limit), .int(floor.rank)]) {
                ChannelThread($0)
            }
            return ThreadList(threads: threads, next: list.next, cursor: Cursor(list.cursor))
        }
    }

    /// The threads that belong above the held list of the channel and are not in it, newest first:
    /// each was heard of in a `message.added` and is not yet read from the server.
    public func wantedThreads(in channel: String) -> [String] {
        read([]) { try database.rows(SQL.wantedIn, [.text(channel)]) { $0.text(0) } }
    }

    public func thread(_ id: String) -> Held<ChannelThread>? {
        read(nil) { try database.first(SQL.thread, [.text(id)]) { Held(ChannelThread($0), at: Cursor($0.int(16))) } }
    }

    /// Up to `limit` held messages of the thread, the newest below `seq` when it is given, oldest
    /// first. One indexed range read of the thread's own key. Fewer than asked, with the first not
    /// `seq` 1, means the rest is not held and is read from the server by `before_seq`.
    public func messages(in thread: String, before seq: Int? = nil, limit: Int = LocalCopy.page) -> [ChannelMessage] {
        read([]) {
            try database.rows(SQL.newestMessages, [.text(thread), .int(seq ?? .max), .int(limit)]) { ChannelMessage($0) }.reversed()
        }
    }

    /// The threads the copy holds with an agent's turn open, as the last thing it was told of them.
    public func threadsWithOpenTurn() -> [String] {
        read([]) { try database.rows(SQL.turnThreads) { $0.text(0) } }
    }

    /// Whether the person's own read state of the thread is known: a thread first met in a change
    /// sent to everyone has none, and is not shown unread until a read of their own fills it.
    public func readIsKnown(thread id: String) -> Bool {
        read(false) { try database.first(SQL.readKnown, [.text(id)]) { $0.bool(0) } ?? false }
    }

    /// The range of the thread's messages held and the cursor it is true at; nil when none is.
    public func held(in thread: String) -> Held<HeldRange>? {
        read(nil) {
            try database.first(SQL.heldRange, [.text(thread)]) { row in
                HeldState(row).range.flatMap { range in row.optionalInt(2).map { Held(range, at: Cursor($0)) } }
            } ?? nil
        }
    }

    /// The messages the person sent in the thread that the server has not confirmed, in the order
    /// they were sent.
    public func pending(in thread: String) -> [PendingMessage] {
        read([]) { try database.rows(SQL.pending, [.text(thread)]) { PendingMessage($0) } }
    }

    /// Every message the person sent that the server has not confirmed and that is not marked not
    /// sent, in the order they were sent: what a session that ended unsent still owes the server.
    public func unsent() -> [PendingMessage] {
        read([]) { try database.rows(SQL.unsent) { PendingMessage($0) } }
    }

    /// The earliest cursor anything held is true at: where the stream is opened after.
    public func earliestCursor() -> Cursor? {
        read(nil) { try database.first(SQL.earliest) { $0.optionalInt(0).map(Cursor.init) } ?? nil }
    }

    /// The reads the person made that the server has not answered, in a fixed order.
    public func owed() -> [Owed] {
        read([]) {
            try database.rows(SQL.owedAll) { row in
                row.text(0) == "thread" ? Owed.thread(row.text(1), through: row.int(2)) : Owed.channel(row.text(1), upTo: row.int(2))
            }
        }
    }

    /// What the file holds: its pages in use, as the ceiling is measured.
    public func usedBytes() -> Int {
        read(0) { try database.first(SQL.used) { $0.int(0) } ?? 0 }
    }

    private func read<Value>(_ miss: Value, _ body: () throws -> Value) -> Value {
        do {
            return try body()
        } catch {
            failed(error)
            return miss
        }
    }
}
#endif
