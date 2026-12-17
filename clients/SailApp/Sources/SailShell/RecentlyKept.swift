/// Items kept by key, the most recently used first, at most `cap` of them: one used past the cap lets the least recent go that
/// may go, never one that `keeps` (shown, or holding what would be lost); `letGo` is told each one let go, `forget` only drops
/// it. Each owner of kept things (``CloudPanes``, ``CloudFiles``) holds one and says what keeping means for what it holds.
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

    /// Every item kept, the most recently used first.
    var all: [(key: Key, item: Item)] {
        order.compactMap { key in items[key].map { (key, $0) } }
    }

    /// `item` used now under `key`: kept, the most recent; then the least recent past the cap let go, as many as may go, never
    /// `item` itself, which its user is about to place.
    func use(_ key: Key, _ item: Item) {
        items[key] = item
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
        trim(sparing: key)
    }

    /// `key` dropped with nothing let go: its owner ended it.
    @discardableResult
    func forget(_ key: Key) -> Item? {
        order.removeAll { $0 == key }
        return items.removeValue(forKey: key)
    }

    /// Every item that may go let go: memory is short.
    func relieve() {
        for (key, item) in all where items[key] === item && !keeps(item) {
            forget(key)
            letGo(key, item)
        }
    }

    /// Every item dropped, with nothing let go, for its owner to end.
    func removeAll() -> [(key: Key, item: Item)] {
        defer { (order, items) = ([], [:]) }
        return all
    }

    private func trim(sparing used: Key) {
        var count = order.count
        for (key, item) in all.reversed() where count > cap && key != used && items[key] === item && !keeps(item) {
            forget(key)
            letGo(key, item)
            count -= 1
        }
    }
}
