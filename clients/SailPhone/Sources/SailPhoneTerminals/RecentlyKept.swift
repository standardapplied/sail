/// Items kept by key, the most recently used first, at most `cap` of them: one used past the cap lets the least recent go that may
/// go, never one that `keeps` (the one shown); `letGo` is told each one let go, `forget` only drops it. The Mac keeps its Cloud panes
/// the same way (`CloudPanes` over its own `RecentlyKept`); the phone holds sessions, not panes.
@MainActor
final class RecentlyKept<Key: Hashable, Item: AnyObject> {
    let cap: Int
    private let keeps: @MainActor (Item) -> Bool
    private let letGo: @MainActor (Key, Item) -> Void
    /// The keys, the most recently used first.
    private(set) var order: [Key] = []
    private var items: [Key: Item] = [:]

    init(cap: Int, keeps: @escaping @MainActor (Item) -> Bool, letGo: @escaping @MainActor (Key, Item) -> Void) {
        self.cap = cap
        self.keeps = keeps
        self.letGo = letGo
    }

    subscript(key: Key) -> Item? {
        items[key]
    }

    var all: [(key: Key, item: Item)] {
        order.compactMap { key in items[key].map { (key, $0) } }
    }

    /// `item` used now under `key`: kept, the most recent; then the least recent past the cap let go, as many as may go.
    func use(_ key: Key, _ item: Item) {
        items[key] = item
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
        var count = order.count
        for (other, held) in all.reversed() where count > cap && other != key && items[other] === held && !keeps(held) {
            forget(other)
            letGo(other, held)
            count -= 1
        }
    }

    /// `key` dropped with nothing let go: its owner ended it.
    @discardableResult
    func forget(_ key: Key) -> Item? {
        order.removeAll { $0 == key }
        return items.removeValue(forKey: key)
    }

    /// Every item that may go let go: memory is short, or the app was left.
    func relieve() {
        for (key, item) in all where items[key] === item && !keeps(item) {
            forget(key)
            letGo(key, item)
        }
    }

    /// Every item dropped, nothing let go, for its owner to end.
    func removeAll() -> [(key: Key, item: Item)] {
        defer { (order, items) = ([], [:]) }
        return all
    }
}
