#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

extension SailSync {
    /// A screen shows the channel: what the copy lacks of it is read, what it holds is painted at
    /// once and kept true by the stream.
    public func open(channel id: String) {
        open.channels.insert(id)
        copy.pinned.channels.insert(id)
        copy.opened(channel: id, at: now())
        read(.openingChannel(id))
    }

    public func close(channel id: String) {
        open.channels.remove(id)
        copy.pinned.channels.remove(id)
    }

    /// A screen shows the thread. A thread held, current and read before is painted with no request.
    public func open(thread id: String) {
        open.threads.insert(id)
        copy.pinned.threads.insert(id)
        copy.opened(thread: id, at: now())
        read(.openingThread(id))
    }

    public func close(thread id: String) {
        open.threads.remove(id)
        for channel in open.leftWith.keys { open.leftWith[channel]?.remove(id) }
        copy.pinned.threads.remove(id)
    }

    /// A screen shows the row of a thread whose read state of the person's is not known yet (it was
    /// first met in an event sent to everyone): it is read, once.
    public func show(thread id: String) {
        guard copy.thread(id) != nil, !copy.readIsKnown(thread: id) else { return }
        read(.thread(id))
    }

    /// The page of messages before the oldest held, unless the start of the thread is held.
    public func olderMessages(in thread: String) {
        guard let held = copy.held(in: thread)?.value, !held.reachedStart else { return }
        read(.messages(thread: thread, before: held.lo))
    }

    /// The page of threads after the oldest held, unless the last page was read.
    public func olderThreads(in channel: String) {
        guard let next = copy.threads(in: channel)?.next else { return }
        read(.threads(channel: channel, before: next))
    }
}
#endif
