#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

extension Heard {
    /// The one place a change becomes a call of the store (WIRE.md section 4): a thread tells a
    /// personal event from a shared one by whether `last_read_seq` is there, a channel by `unread`.
    func store(in writer: Writer, at cursor: Cursor) throws {
        switch self {
        case let .channelAdded(channel): try writer.put(channel, at: cursor)
        case let .channelChanged(channel): try writer.putShared(channel, at: cursor)
        case let .channelRead(channel, mark): try Self.read(channel, upTo: mark, in: writer, at: cursor)
        case let .channelRemoved(id): try writer.removeChannel(id, at: cursor)
        case let .member(member): try writer.put(member, at: cursor)
        case let .threadAdded(thread): try Self.put(thread, as: .added, in: writer, at: cursor)
        case let .threadChanged(thread): try Self.put(thread, as: .changed, in: writer, at: cursor)
        case let .threadRead(thread):
            try Self.put(thread, as: .changed, in: writer, at: cursor)
            try thread.channel.map { try writer.setUnread(channel: $0.id, to: $0.unread, at: cursor) }
        case let .threadRemoved(id, _, channel):
            try writer.removeThread(id, at: cursor)
            try channel.map { try writer.setUnread(channel: $0.id, to: $0.unread, at: cursor) }
        case let .messageAdded(message, channel): try writer.messageAdded(message, in: channel, at: cursor)
        case let .messageChanged(message, channel): try writer.messageChanged(message, in: channel, at: cursor)
        case .untold, .unknown: break
        }
    }

    /// The person's own read of a channel: everything told up to the cursor their mark stands at is read; then `unread: false` says
    /// the whole channel is read as of the event, and `unread: true` is its own value.
    private static func read(_ channel: Channel, upTo mark: Int, in writer: Writer, at cursor: Cursor) throws {
        try writer.readChannel(channel.id, at: Cursor(mark), inclusive: true)
        if channel.unread == false { try writer.readChannel(channel.id, at: cursor) } else { try writer.put(channel, at: cursor) }
    }

    private static func put(_ thread: ChannelThread, as event: Writer.Shared, in writer: Writer, at cursor: Cursor) throws {
        if thread.lastReadSeq == nil {
            try writer.putShared(thread, at: cursor, as: event)
        } else {
            try writer.put(thread, at: cursor)
        }
    }

    /// A thread that a shared removal takes out of a channel: nobody's own value is in it, so when the thread was unread in a
    /// channel shown unread, or is not held and the channel is shown unread, the channel's value is read again.
    @MainActor
    func unsaysUnread(of copy: LocalCopy) -> Bool {
        guard case let .threadRemoved(id, channelID, nil) = self, copy.channel(channelID)?.value.unread == true else { return false }
        guard let held = copy.thread(id)?.value, let read = held.lastReadSeq else { return true }
        return read < held.last.seq
    }

    /// The thread the change is about, when it is about one.
    var thread: String? {
        switch self {
        case let .threadAdded(thread), let .threadChanged(thread), let .threadRead(thread): thread.id
        case let .messageAdded(message, _), let .messageChanged(message, _): message.threadID
        case let .threadRemoved(id, _, _): id
        case .channelAdded, .channelChanged, .channelRead, .channelRemoved, .member, .untold, .unknown: nil
        }
    }

    /// The message an event adds.
    var messageAdded: ChannelMessage? {
        if case let .messageAdded(message, _) = self { message } else { nil }
    }

    /// The channel an event removes.
    var channelRemoved: String? {
        if case let .channelRemoved(id) = self { id } else { nil }
    }

    /// The channel an event adds, or adds again after it was removed.
    var channelAdded: String? {
        if case let .channelAdded(channel) = self { channel.id } else { nil }
    }

    /// A thread added with the person's own mark is one they have just been added to: what it held
    /// before is read with the thread, never replayed.
    var joinedThread: String? {
        if case let .threadAdded(thread) = self, thread.lastReadSeq != nil { thread.id } else { nil }
    }
}
#endif
