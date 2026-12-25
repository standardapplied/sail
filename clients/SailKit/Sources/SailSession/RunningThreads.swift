import Foundation
import SailAPI

/// The threads at work for the person across every channel they see, as the store holds them (WIRE.md section 4x, `GET /v1/running`):
/// a thread whose agent's turn is open, or whose computer of the person's own is starting or running, in the server's order, the
/// newest activity first and two of the same activity by id, the smaller first (comparing the bytes).
///
/// The pages read hold every such thread at or before the place of the last thread of the last page read, `boundary`, and none after
/// it: those come with a later page, so a thread an event places past the boundary is kept apart (``beyond``), as the event told it,
/// and one it places above it is held from the event alone, which carries the thread whole. Once no page is left there is no
/// boundary, and every thread at work is held. A thread the server tells that is no longer at work (its turn ended, its computer
/// stopped) is let go. It is true at a cursor, as every piece the store holds is, and at none while its first read is on its way or
/// its read again failed.
///
/// What is guaranteed while pages are left: every thread the pages read listed, every thread an event since told of, and every
/// thread a message lifts above the boundary that the store knows is at work (kept apart, or a row of a channel's list held with
/// its turn open) stand in their places. A thread on a later page that no event has told of and no held list shows, lifted by a
/// message, is not known to be at work until the next read of the first page (WIRE.md 4x: a message does not carry its thread's
/// turn).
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
    /// Threads an event told are at work that stood past the pages read, as it told them: a message that moves one of them above the
    /// boundary places it, with no request. Each goes when an event tells it is no longer at work, or a page lists it.
    var beyond: [String: ChannelThread] = [:]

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
        beyond[thread.id] = nil
        let place = Place(thread)
        guard Self.atWork(thread, for: person) else { return }
        guard holds(place) else {
            beyond[thread.id] = thread
            return
        }
        threads.insert(thread, at: threads.firstIndex { place.precedes(Place($0)) } ?? threads.count)
    }

    mutating func remove(_ id: String) {
        threads.removeAll { $0.id == id }
        beyond[id] = nil
    }

    /// Every thread of `channel` let go, held or kept apart: the person no longer sees it.
    mutating func remove(channel: String) {
        threads.removeAll { $0.channelID == channel }
        beyond = beyond.filter { $0.value.channelID != channel }
    }

    /// The first page read again, at `at`, in place of the head of what is held: the page is the server's word for the threads up to
    /// its last; what the pages read before held past it stays, with their boundary and their next page, so a person far down the
    /// list keeps their place. A thread the page lists that was kept apart is held at its place.
    mutating func merge(_ page: ThreadPage, at: Cursor, keeping placed: [ChannelThread], for person: String?) {
        let before = self
        threads = []
        ends(with: page)
        for thread in placed { place(thread, for: person) }
        for thread in page.threads where !placed.contains(where: { $0.id == thread.id }) { place(thread, for: person) }
        if let edge = boundary, before.at != nil, before.boundary.map({ edge.precedes($0) }) ?? true {
            for thread in before.threads where edge.precedes(Place(thread)) && !threads.contains(where: { $0.id == thread.id }) {
                threads.append(thread)
            }
            (next, boundary) = (before.next, before.boundary)
        }
        beyond = before.beyond.filter { id, _ in !threads.contains { $0.id == id } }.filter { holds(Place($0.value)) == false }
        self.at = at
    }

    /// The page that ends the pages held: what is left after it, and where its last thread stands. A page with none leaves the
    /// boundary as it was while a page is left.
    mutating func ends(with page: ThreadPage) {
        next = page.next
        guard page.next != nil else { return boundary = nil }
        boundary = page.threads.last.map(Place.init) ?? boundary
    }
}
