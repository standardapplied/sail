#if HAS_SQLITE
import Foundation
import SailAPI

extension Writer {
    /// Whether a removal or a reset says what was read at `cursor` is out of date: this thread or
    /// channel was removed at or after it, or this thread, channel or everything was reset after it.
    func refused(thread: String? = nil, channel: String? = nil, at cursor: Cursor) throws -> Bool {
        try database.first(SQL.refused, [Bind(thread), Bind(channel), Bind(cursor)]) { _ in true } ?? false
    }

    /// Remember that `id` was removed, or its scope reset, at `cursor`. Only the newest
    /// ``LocalCopy/tombstoneLimit`` of a family (threads, channels) are kept; the cursor the oldest
    /// forgotten reached is kept, and refuses a read below it of what is not held. A read at it is
    /// taken: a thing removed at a cursor is not in a read made at it.
    func bury(_ kind: Gone, _ id: String, in scope: String, at cursor: Cursor) throws {
        try database.run(SQL.putGone, [.text(kind.rawValue), .text(id), .text(scope), Bind(cursor)])
        guard let family = kind.family else { return }
        let kinds = Self.json(family.kinds.map(\.rawValue))
        guard let cut = try database.first(SQL.pruneCut, [kinds, .int(tombstoneLimit)], { $0.int(0) }) else { return }
        try database.run(SQL.pruneGone, [kinds, .int(cut)])
        try database.run(SQL.putGone, [.text(family.forgotten.rawValue), .text(""), .text(""), .int(cut)])
    }

    /// What was heard of a thread that is not held: its newest line, whether the message moved it,
    /// and what the person read of it. It is laid on the row when one comes, however old the read
    /// that brings it. Only the newest ``LocalCopy/tombstoneLimit`` are kept, and what was dropped
    /// leaves a mark that refuses an older read of what is not held.
    func hear(_ thread: String, _ message: ChannelMessage?, in channel: String? = nil, moved: Bool, readThrough: Int = 0, at cursor: Cursor) throws {
        if let message {
            let preview = Self.preview(of: message.text) ?? ""
            try database.run(SQL.hear, [.text(thread), Bind(cursor), .int(message.seq), .text(message.author), .text(preview), Bind(message.at), Bind(moved), .text(channel ?? "")])
        } else {
            try database.run(SQL.hearRead, [.text(thread), Bind(cursor), .int(readThrough)])
        }
        guard let cut = try database.first(SQL.pruneHeardCut, [.int(tombstoneLimit)], { $0.int(0) }) else { return }
        for channel in try database.rows(SQL.heardChannelsThrough, [.int(cut)], { $0.text(0) }) {
            try database.run(SQL.forgetThreadList, [.text(channel), .int(cut)])
            touched(.threads(channel: channel))
        }
        try database.run(SQL.pruneHeard, [.int(cut)])
        try database.run(SQL.putGone, [.text(Gone.threadsForgotten.rawValue), .text(""), .text(""), .int(cut)])
    }

    /// Lay on the held rows what was heard of them before they came.
    func applyHeard() throws {
        try database.run(SQL.applyHeard, [.text(person ?? "")])
        try database.run(SQL.forgetHeard)
        try database.run(SQL.forgetWanted)
    }

    /// A message was added to a thread not held, of a channel whose list is held: the thread is the
    /// newest of the list and the list does not have it. The list stays shown; the thread is
    /// remembered as wanted and told once, for the screen to read it. Only the newest
    /// ``LocalCopy/tombstoneLimit`` are kept, and a channel that lost one has its list forgotten.
    func want(_ thread: String, in channel: String, at cursor: Cursor) throws {
        guard try database.first(SQL.channelListHeld, [.text(channel)], { _ in true }) != nil,
              try !refused(thread: thread, channel: channel, at: cursor),
              try database.first(SQL.isWanted, [.text(thread)], { _ in true }) == nil
        else { return }
        try database.run(SQL.putWanted, [.text(thread), .text(channel), Bind(cursor)])
        touched(.threadWanted(channel: channel, thread: thread))
        try pruneWanted()
    }

    private func pruneWanted() throws {
        guard let cut = try database.first(SQL.pruneWantedCut, [.int(tombstoneLimit)], { $0.int(0) }) else { return }
        try database.run(SQL.pruneWanted, [.int(cut)])
    }
}

/// The kinds of what a removal or a reset leaves behind.
enum Gone: String {
    case thread = "thread-gone"
    case channel = "channel-gone"
    case threadReset = "thread"
    case channelReset = "channel"
    case channelRead = "channel-read"
    case everything = "all"
    case threadsForgotten = "thread-forgotten"
    case channelsForgotten = "channel-forgotten"

    struct Family {
        let kinds: [Gone]
        let forgotten: Gone
    }

    var family: Family? {
        switch self {
        case .thread, .threadReset: Family(kinds: [.thread, .threadReset], forgotten: .threadsForgotten)
        case .channel, .channelReset, .channelRead: Family(kinds: [.channel, .channelReset, .channelRead], forgotten: .channelsForgotten)
        case .everything, .threadsForgotten, .channelsForgotten: nil
        }
    }
}
#endif
