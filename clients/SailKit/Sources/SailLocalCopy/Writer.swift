#if HAS_SQLITE
import Foundation
import SailAPI

/// What one write of the copy does, inside its transaction: the calls the stream's `change` and
/// `reset` are applied with, and those of a page read. It is dead once the write ends.
///
/// Every stored fact keeps the cursor it is true at, and what a call may change is decided by
/// that cursor alone: a row's fields by the row's, a thread's `last` by its own (the greater
/// `seq` wins), a read mark only rises, a list read removes only rows it is newer than, and a
/// removal or a reset refuses what was read before it.
public final class Writer {
    let tombstoneLimit: Int
    private var live: Database?
    var person: String?
    private(set) var changes: [LocalCopy.Change] = []

    var database: Database {
        get throws {
            guard let live else { throw LocalCopyError.closed }
            return live
        }
    }

    init(database: Database, person: String?, tombstoneLimit: Int) {
        live = database
        self.person = person
        self.tombstoneLimit = tombstoneLimit
    }

    func end() {
        live = nil
    }

    func touched(_ change: LocalCopy.Change) {
        if !changes.contains(change) { changes.append(change) }
    }

    func noteOpenings(threads: [String: Date], channels: [String: Date]) throws {
        for (id, at) in threads { try database.run(SQL.openThread, [.text(id), Bind(at)]) }
        for (id, at) in channels { try database.run(SQL.openChannel, [.text(id), Bind(at)]) }
    }

    func meta(_ key: String) throws -> String? {
        try database.first(SQL.getMeta, [.text(key)]) { $0.text(0) }
    }

    func setMeta(_ key: String, _ value: String) throws {
        try database.run(SQL.setMeta, [.text(key), .text(value)])
    }

    static func json(_ ids: [String]) -> Bind {
        .text(Stored.json(ids))
    }

    /// The person and their channels, true at `cursor`. Another server, or another person on this
    /// one, empties the copy first: nothing of one is ever shown to the other. The person's own
    /// fields are taken only if the read is the newest; each channel is taken by its own cursor, and
    /// one the read lacks is gone only if it was held at or before `cursor`.
    public func put(_ me: Me, at cursor: Cursor) throws {
        if try isForeign(me) {
            try dropEverything()
            touched(.everything)
        }
        guard try !refused(at: cursor) else { return }
        if try cursor.value >= (meta(Meta.cursor).flatMap(Int.init) ?? 0) {
            try setMeta(Meta.server, me.server.id)
            try setMeta(Meta.person, me.person.id)
            try setMeta(Meta.personName, me.person.name)
            try setMeta(Meta.inbox, String(me.inboxOpen))
            try setMeta(Meta.cursor, String(cursor.value))
        }
        person = me.person.id
        for (position, channel) in me.channels.enumerated() where try !refused(channel: channel.id, at: cursor) {
            try database.run(SQL.putChannel, channel.binds(position: position, at: cursor))
        }
        let absent = try database.rows(SQL.absentChannels, [Self.json(me.channels.map(\.id)), Bind(cursor)]) { $0.text(0) }
        for gone in absent { try removeChannel(gone, at: cursor) }
        touched(.channels)
    }

    private func isForeign(_ me: Me) throws -> Bool {
        let (server, person) = try (meta(Meta.server), meta(Meta.person))
        return (server.map { $0 != me.server.id } ?? false) || (person.map { $0 != me.person.id } ?? false)
    }

    private func dropEverything() throws {
        for statement in SQL.wipeAll { try database.run(statement) }
        person = nil
    }

    /// One channel, as a `channel.added` or `channel.changed` carries it. A change sent to everyone
    /// carries no `unread` of the person's: with `perPerson` false the held one is kept.
    public func put(_ channel: Channel, at cursor: Cursor) throws {
        try store(channel, at: cursor, perPerson: true)
    }

    /// A channel carried by an event sent to everyone (a `channel.changed` that is not a read), with
    /// no `unread` of the person's: the held one is kept.
    public func putShared(_ channel: Channel, at cursor: Cursor) throws {
        try store(channel, at: cursor, perPerson: false)
    }

    private func store(_ channel: Channel, at cursor: Cursor, perPerson: Bool) throws {
        guard try !refused(channel: channel.id, at: cursor) else { return }
        let held = try database.first(SQL.channelPosition, [.text(channel.id)]) { $0.int(0) }
        let position = try held ?? database.first(SQL.nextPosition) { $0.int(0) } ?? 0
        try database.run(SQL.putChannel, channel.binds(position: position, at: cursor, perPerson: perPerson))
        touched(.channels)
    }

    /// The channel's `unread` is `unread`, as it is after something true at `cursor`: a read of a thread, or the removal of one,
    /// that no channel read tells. A value known at a later cursor stays.
    public func setUnread(channel id: String, to unread: Bool, at cursor: Cursor) throws {
        try database.run(SQL.setUnread, [.text(id), Bind(unread), Bind(cursor)])
        touched(.channels)
    }

    /// The channel and everything held under it is gone, as a `channel.removed` says, and what
    /// was read before `cursor` cannot bring it back. Messages unsent in it are marked so.
    public func removeChannel(_ id: String, at cursor: Cursor) throws {
        try database.run(SQL.failInChannel, [.text(id), .text(Self.goneWords)])
        try database.run(SQL.forgetOwedChannel, [.text(id)])
        for thread in try database.rows(SQL.threadsInChannel, [.text(id)], { $0.text(0) }) {
            try dropThread(thread)
            try bury(.thread, thread, in: id, at: cursor)
            touched(.pending(thread: thread))
        }
        try database.run(SQL.clearMembers, [.text(id)])
        try database.run(SQL.forgetWantedIn, [.text(id), .int(.max)])
        try database.run(SQL.dropChannel, [.text(id)])
        try bury(.channel, id, in: "", at: cursor)
        touched(.channels)
        touched(.threads(channel: id))
        touched(.members(channel: id))
    }

    static let goneWords = "This thread is gone."

    /// A channel's members, all of them, those who left included, read at `cursor`. A member held
    /// at a later cursor stays as it is, and one the list lacks goes only if it was held at or
    /// before `cursor`. Kept only for a channel held.
    @discardableResult
    public func put(_ list: MemberList, in channel: String, at cursor: Cursor) throws -> Bool {
        guard try database.first(SQL.membersHeld, [.text(channel)], { $0.int(0) }) != nil, try !refused(channel: channel, at: cursor)
        else { return false }
        let members = list.members.filter { $0.channelID == channel }
        for member in members { try database.run(SQL.putMember, member.binds(at: cursor)) }
        try database.run(SQL.absentMembers, [.text(channel), Bind(cursor), Self.json(members.map(\.id))])
        try database.run(SQL.setMembers, [.text(channel), Bind(cursor)])
        touched(.members(channel: channel))
        return true
    }

    /// One member, as a `member.added` or `member.changed` carries it.
    public func put(_ member: Member, at cursor: Cursor) throws {
        guard try !refused(channel: member.channelID, at: cursor) else { return }
        try database.run(SQL.putMember, member.binds(at: cursor))
        try database.run(SQL.raiseMembers, [.text(member.channelID), Bind(cursor)])
        touched(.members(channel: member.channelID))
    }
}
#endif
