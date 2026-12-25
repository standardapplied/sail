import Foundation
import SailAPI

/// The person's inbox as the store holds it, one of its lists (``InboxList``): its items in the server's order. The active list holds
/// every open item before every snoozed one, in each the latest `at` first, and two at the same millisecond by id, greatest first
/// (comparing the bytes); the done list holds the items marked done, the latest `done_at` first, then by id the same way. An item of a
/// state this app does not know is held nowhere, and an item of the other list's state is not held in this one. Every item is placed
/// by its own state and time, so one snoozed moves at once among the snoozed, one open again (its snooze ended, a mention replaced by
/// a later one) to its place among the open, one marked done out of the active list and into the done list, and one reopened back.
///
/// The pages read hold every item at or before the place of the last item of the last page read, `boundary`, and none after it: those
/// come with a later page, so an item an event places past the boundary is let go and one it places above it is held. Once no page is
/// left there is no boundary, and the inbox holds every item of the person's. It is true at a cursor, as every piece the store holds
/// is, and at none while its first read is on its way or its read again failed. The count of open items is the person's
/// (`Me.inboxOpen`), kept true whether the inbox is open or not.
public struct Inbox: Equatable, Sendable {
    /// Where an item stands in its list: open or snoozed, its `at` (in the done list, its `done_at`) to the millisecond, its id.
    struct Place: Equatable, Sendable {
        let open: Bool
        let at: Int64
        let id: String

        /// The place of `item` in `list`; none for an item of the other list's state or of a state this app does not know.
        init?(_ item: InboxItem, in list: InboxList) {
            guard case let .known(state) = item.state, (state == .done) == (list == .done) else { return nil }
            let at = list == .done ? item.doneAt ?? item.at : item.at
            open = state != .snoozed
            self.at = Int64((at.timeIntervalSince1970 * 1000).rounded())
            id = item.id
        }

        /// Whether this place comes before `other` in the inbox.
        func precedes(_ other: Place) -> Bool {
            if open != other.open { return open }
            if at != other.at { return at > other.at }
            return other.id.utf8.lexicographicallyPrecedes(id.utf8)
        }
    }

    /// Which of the person's items it holds.
    public let list: InboxList
    /// The items held, in the inbox's order.
    public internal(set) var items: [InboxItem] = []
    /// The token of the page after those held, as the server gave it; none after the last.
    var next: String?
    /// The place of the last item of the last page read, while a page is left after it.
    var boundary: Place?
    var at: Cursor?

    init(list: InboxList) {
        self.list = list
    }

    /// Whether the items are held at a cursor: read, and not failed since.
    public var isRead: Bool {
        at != nil
    }

    /// Whether a page of items is left to read (``SessionStore/moreInbox()``).
    public var more: Bool {
        next != nil
    }

    /// Whether an item at `place` is among those the pages read list: at or before the boundary, or anywhere once none is left.
    func holds(_ place: Place) -> Bool {
        boundary.map { !$0.precedes(place) } ?? true
    }

    /// `item` in its place: let go when its state is not this list's, or when its place is past the boundary.
    mutating func place(_ item: InboxItem) {
        items.removeAll { $0.id == item.id }
        guard let place = Place(item, in: list), holds(place) else { return }
        items.insert(item, at: items.firstIndex { other in Place(other, in: list).map { place.precedes($0) } ?? true } ?? items.count)
    }

    /// Whether `item`'s state is this list's: one held nowhere else, whose absence here is no more than the pages read reach.
    func belongs(_ item: InboxItem) -> Bool {
        Place(item, in: list) != nil
    }

    mutating func remove(_ id: String) {
        items.removeAll { $0.id == id }
    }

    /// The page that ends the pages held: what is left after it, and where the last of its items this app can place stands. A page
    /// with none it can place leaves the boundary as it was: it is never taken away while a page is left, which would hold items past
    /// the pages read.
    mutating func ends(with page: InboxPage) {
        next = page.next
        guard page.next != nil else { return boundary = nil }
        let list = list
        boundary = page.items.lazy.reversed().compactMap { Place($0, in: list) }.first ?? boundary
    }

    /// The items as a screen draws them while `writes` are on their way, each shown as it will be once the server takes it: an item
    /// being marked done or reopened left out of the list it leaves, one being snoozed in its place among the snoozed, or let go when
    /// that is past the pages read. An item being answered or resumed stays where it is until the server's own event takes it out. A
    /// write that failed shows its item as the server last told it.
    func shown(with writes: [String: InboxWrite]) -> [InboxItem] {
        var shown = self
        for write in writes.values where write.failed == nil {
            guard let item = items.first(where: { $0.id == write.item }) else { continue }
            switch write.kind {
            case .done, .reopen: shown.remove(item.id)
            case let .snooze(until): shown.place(item.snoozed(until))
            case .answer, .resume: break
            }
        }
        return shown.items
    }
}

extension InboxItem {
    /// This item snoozed until `until`, as the server will answer a snooze of it.
    func snoozed(_ until: Until) -> InboxItem {
        InboxItem(
            id: id, kind: kind, threadID: threadID, channelID: channelID, message: message, text: text, options: options, at: at,
            state: .known(.snoozed), snoozedUntil: until, threadTitle: threadTitle, unread: unread, approval: approval, paused: paused,
            by: by, summary: summary
        )
    }
}
