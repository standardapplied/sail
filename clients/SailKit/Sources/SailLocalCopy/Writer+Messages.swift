#if HAS_SQLITE
import Foundation
import SailAPI

extension Writer {
    /// A page of `thread`'s messages, in either order. What is held of a thread is one range, as
    /// ``HeldRange/merge(_:into:)`` says: a page that touches it extends it, a newer one that does
    /// not replaces it, an older one that does not is not kept. A page with a hole is refused, and
    /// so is one for a thread not held. The page's `last_read_seq` is the person's own mark, true at the page's cursor: it raises the thread's, whatever else the page does. The messages the person sent that the page carries are
    /// no longer pending, held thread or not, and the thread's newest line moves on if the page is
    /// past it.
    @discardableResult
    public func put(_ page: MessagePage, in thread: String, at cursor: Cursor) throws -> Bool {
        let kept = try take(page.messages, in: thread, at: cursor, event: nil, channel: nil)
        if try !refused(thread: thread, at: cursor) { try readThread(thread, through: page.lastReadSeq, at: cursor) }
        return kept
    }

    /// `event` is nil for a page read, and for a message of the stream says whether it was added: a
    /// new message moves the thread to its event's `id`, which is the thread's `activity`.
    private func take(_ all: [ChannelMessage], in thread: String, at cursor: Cursor, event added: Bool?, channel eventChannel: String?) throws -> Bool {
        let lone = added != nil
        let messages = all.filter { $0.threadID == thread }
        guard !messages.isEmpty else { return false }
        guard let incoming = HeldRange(seqs: messages.map(\.seq)) else { throw LocalCopyError.pageHasHole(thread: thread) }
        try confirm(messages)
        guard let channel = try database.first(SQL.threadChannel, [.text(thread)], { $0.text(0) }),
              let held = try database.first(SQL.heldRange, [.text(thread)], { HeldState($0) })
        else {
            if lone, let message = messages.first {
                try hear(thread, message, in: eventChannel, moved: added == true, at: cursor)
                if added == true, let eventChannel { try want(thread, in: eventChannel, at: cursor) }
            }
            return false
        }
        if !lone, cursor.value < (held.range == nil ? max(held.heard, held.rowCursor) : held.heard) { return false }
        if lone, held.range == nil {
            try database.run(SQL.hearMessage, [.text(thread), Bind(cursor)])
            try advanceLast(thread, to: messages.first, at: cursor, moves: added == true, reaches: added != false)
            touched(.thread(thread))
            touched(.threads(channel: channel))
            return true
        }
        switch HeldRange.merge(incoming, into: held.range) {
        case .ignored:
            if lone { try database.run(SQL.hearMessage, [.text(thread), Bind(cursor)]) }
            return false
        case let .extended(merged):
            let whole = held.range.map(incoming.covers) ?? true
            try setRange(thread, merged, cursor: whole ? cursor.value : min(held.cursor ?? cursor.value, cursor.value))
        case let .replaced(merged):
            try database.run(SQL.clearMessages, [.text(thread)])
            try setRange(thread, merged, cursor: cursor.value)
        }
        for message in messages { try database.run(SQL.putMessage, message.binds(at: cursor)) }
        try advanceLast(thread, to: messages.max { $0.seq < $1.seq }, at: cursor, moves: added == true, reaches: added != false)
        touched(.messages(thread: thread))
        touched(.thread(thread))
        touched(.threads(channel: channel))
        return true
    }

    /// A `message.added` of `channel` (the event names it). A message of another's makes its channel unread unless the channel was read after it. A new message
    /// raises the thread's `activity` to the event's cursor, never lowers it, and leaves the person's
    /// read mark where it is unless they wrote it. Of a thread whose messages are not held it moves
    /// the thread's newest line and nothing more: a lone message is no page of the thread. Of a
    /// thread not held at all it is remembered, and laid on the row when one comes.
    @discardableResult
    public func messageAdded(_ message: ChannelMessage, in channel: String, at cursor: Cursor) throws -> Bool {
        if message.author != person {
            try database.run(SQL.channelUnread, [.text(channel), Bind(cursor)])
            touched(.channels)
        }
        return try take([message], in: message.threadID, at: cursor, event: true, channel: channel)
    }

    /// A `message.changed`: an ask answered, folded steps that grew. It moves nothing of the thread
    /// but the words of its newest line.
    @discardableResult
    public func messageChanged(_ message: ChannelMessage, in channel: String, at cursor: Cursor) throws -> Bool {
        try take([message], in: message.threadID, at: cursor, event: false, channel: channel)
    }

    private func setRange(_ thread: String, _ range: HeldRange, cursor: Int) throws {
        try database.run(SQL.setRange, [.text(thread), .int(range.lo), .int(range.hi), .int(cursor)])
    }

    private func advanceLast(_ thread: String, to newest: ChannelMessage?, at cursor: Cursor, moves: Bool, reaches: Bool) throws {
        guard let newest else { return }
        let preview = Self.preview(of: newest.text)
        try database.run(
            SQL.advanceLast,
            [.text(thread), .int(newest.seq), .text(newest.author), Bind(preview), Bind(newest.at), Bind(newest.author == person), Bind(cursor), Bind(moves), Bind(reaches)]
        )
    }

    private func confirm(_ messages: [ChannelMessage]) throws {
        for message in messages where message.author == person {
            guard let clientID = message.clientID else { continue }
            try database.run(SQL.confirm, [.text(clientID.rawValue), .text(message.threadID)])
            if try database.changed > 0 { touched(.pending(thread: message.threadID)) }
        }
    }

    /// A thread's `last.text` is a preview: the first 280 characters of the message.
    static let previewLength = 280

    static func preview(of text: String?) -> String? {
        text.map { String(String.UnicodeScalarView($0.unicodeScalars.prefix(previewLength))) }
    }
}

struct HeldState {
    let range: HeldRange?
    let cursor: Int?
    let heard: Int
    let rowCursor: Int

    init(_ row: Row) {
        range = row.optionalInt(0).flatMap { lo in row.optionalInt(1).map { HeldRange(lo: lo, hi: $0) } }
        cursor = row.optionalInt(2)
        heard = row.int(3)
        rowCursor = row.int(4)
    }
}
#endif
