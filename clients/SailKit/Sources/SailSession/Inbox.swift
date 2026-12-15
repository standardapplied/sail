import Foundation
import SailAPI

/// The person's inbox as the store holds it: its items in the server's order, every open item before every snoozed one, in each the
/// latest `at` first, and two at the same millisecond by id, greatest first (comparing the bytes); an item of a state this app does not
/// know is held nowhere. Every item is placed by its own state and `at`, so one snoozed moves at once among the snoozed, and one open
/// again (its snooze ended, a mention replaced by a later one) to its place among the open.
///
/// The pages read hold every item at or before the place of the last item of the last page read, `boundary`, and none after it: those
/// come with a later page, so an item an event places past the boundary is let go and one it places above it is held. Once no page is
/// left there is no boundary, and the inbox holds every item of the person's. It is true at a cursor, as every piece the store holds
/// is, and at none while its first read is on its way or its read again failed. The count of open items is the person's
/// (`Me.inboxOpen`), kept true whether the inbox is open or not.
public struct Inbox: Equatable, Sendable {
    /// Where an item stands in the inbox: open or snoozed, its `at` to the millisecond, its id.
    struct Place: Equatable, Sendable {
        let open: Bool
        let at: Int64
        let id: String

        /// The place of `item`; none for a done item or an item of a state this app does not know.
        init?(_ item: InboxItem) {
            guard case let .known(state) = item.state, state != .done else { return nil }
            open = state == .open
            at = Int64((item.at.timeIntervalSince1970 * 1000).rounded())
            id = item.id
        }

        /// Whether this place comes before `other` in the inbox.
        func precedes(_ other: Place) -> Bool {
            if open != other.open { return open }
            if at != other.at { return at > other.at }
            return other.id.utf8.lexicographicallyPrecedes(id.utf8)
        }
    }

    /// The items held, in the inbox's order.
    public internal(set) var items: [InboxItem] = []
    /// The token of the page after those held, as the server gave it; none after the last.
    var next: String?
    /// The place of the last item of the last page read, while a page is left after it.
    var boundary: Place?
    var at: Cursor?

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

    /// `item` in its place: let go when its state is one this app does not know, or when its place is past the boundary.
    mutating func place(_ item: InboxItem) {
        items.removeAll { $0.id == item.id }
        guard let place = Place(item), holds(place) else { return }
        items.insert(item, at: items.firstIndex { other in Place(other).map { place.precedes($0) } ?? true } ?? items.count)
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
        boundary = page.items.lazy.reversed().compactMap(Place.init).first ?? boundary
    }

    /// The items as a screen draws them while `writes` are on their way, each shown as it will be once the server takes it: an item
    /// being marked done left out, one being snoozed in its place among the snoozed, or let go when that is past the pages read. A
    /// write that failed shows its item as the server last told it.
    func shown(with writes: [String: InboxWrite]) -> [InboxItem] {
        var shown = self
        for write in writes.values where write.failed == nil {
            guard let item = items.first(where: { $0.id == write.item }) else { continue }
            switch write.kind {
            case .done: shown.remove(item.id)
            case let .snooze(until): shown.place(item.snoozed(until))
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
            state: .known(.snoozed), snoozedUntil: until, threadTitle: threadTitle, unread: unread
        )
    }
}
