import Foundation
import SailAPI

/// The threads at work for the person across every channel they see, as the store holds them (WIRE.md section 4x, `GET /v1/running`):
/// a thread whose agent's turn is open, or whose computer of the person's own is starting or running, in the server's order, the
/// newest activity first and two of the same activity by id, the smaller first (comparing the bytes).
///
/// The pages read hold every such thread at or before the place of the last thread of the last page read, `boundary`, and none after
/// it: those come with a later page, so a thread an event places past the boundary is let go, and one it places above it is held
/// from the event alone, which carries the thread whole. Once no page is left there is no boundary, and every thread at work is held.
/// A thread the server tells that is no longer at work (its turn ended, its computer stopped) is let go. It is true at a cursor, as
/// every piece the store holds is, and at none while its first read is on its way or its read again failed.
public struct RunningThreads: Equatable, Sendable {
    /// Where a thread stands: its activity, then its id.
    struct Place: Equatable, Sendable {
        let activity: Int
        let id: String

        init(_ thread: ChannelThread) {
            activity = thread.activity ?? 0
            id = thread.id
        }

        /// Whether this place comes before `other` in the list.
        func precedes(_ other: Place) -> Bool {
            if activity != other.activity { return activity > other.activity }
            return id.utf8.lexicographicallyPrecedes(other.id.utf8)
        }
    }

    /// The threads held, in the server's order.
    public internal(set) var threads: [ChannelThread] = []
    /// The token of the page after those held, as the server gave it; none after the last. A screen that reads the next page as
    /// the person reaches its end keys that read by it.
    public internal(set) var next: String?
    /// The place of the last thread of the last page read, while a page is left after it.
    var boundary: Place?
    var at: Cursor?
    /// The newest cursor at which the person joined a channel: a read from below it misses that channel's threads at work.
    var joinedAt: Cursor?
    /// Threads an event told are at work that stood past the pages read, so were let go: a message that moves one of them up is read
    /// alone to place it. Let go with the next read of the first page, which lists or places each.
    var beyond: Set<String> = []

    public init() {}

    /// Whether the threads are held at a cursor: read, and not failed since.
    public var isRead: Bool {
        at != nil
    }

    /// Whether a page of threads is left to read (``SessionStore/moreRunning()``).
    public var more: Bool {
        next != nil
    }

    /// Whether `thread` is at work for `person`, as the server lists it: an agent's turn open on it, or a computer of theirs starting
    /// or running in it.
    static func atWork(_ thread: ChannelThread, for person: String?) -> Bool {
        if thread.turn != nil { return true }
        guard thread.owner == person else { return false }
        return [.known(.starting), .known(.running)].contains(thread.computer.state)
    }

    /// Whether a thread at `place` is among those the pages read list.
    func holds(_ place: Place) -> Bool {
        boundary.map { !$0.precedes(place) } ?? true
    }

    /// `thread` as told now: in its place while it is at work for `person` and within the pages read; else let go.
    mutating func place(_ thread: ChannelThread, for person: String?) {
        threads.removeAll { $0.id == thread.id }
        beyond.remove(thread.id)
        let place = Place(thread)
        guard Self.atWork(thread, for: person) else { return }
        guard holds(place) else {
            beyond.insert(thread.id)
            return
        }
        threads.insert(thread, at: threads.firstIndex { place.precedes(Place($0)) } ?? threads.count)
    }

    mutating func remove(_ id: String) {
        threads.removeAll { $0.id == id }
        beyond.remove(id)
    }

    /// Every thread of `channel` let go: the person no longer sees it. What was known past the pages read of it goes on its own
    /// thread's read, refused.
    mutating func remove(channel: String) {
        threads.removeAll { $0.channelID == channel }
    }

    /// The page that ends the pages held: what is left after it, and where its last thread stands. A page with none leaves the
    /// boundary as it was while a page is left.
    mutating func ends(with page: ThreadPage) {
        next = page.next
        guard page.next != nil else { return boundary = nil }
        boundary = page.threads.last.map(Place.init) ?? boundary
    }
}
