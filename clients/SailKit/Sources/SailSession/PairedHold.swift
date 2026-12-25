/// A screen's hold of something the store keeps for it (an artifact, its bytes, a thread's list), taken while the screen shows and
/// wants it and given back as either ends: exactly one give for each take, whatever order appearing, disappearing and the wanted
/// value change in. A screen tells it when it appears and disappears and what it wants; the store's take and give are its two
/// closures.
@MainActor
public final class PairedHold<Key: Equatable> {
    private let take: @MainActor (Key) -> Void
    private let give: @MainActor (Key) -> Void
    private var shown = false
    private var wanted: Key?
    /// What is held now.
    public private(set) var held: Key?

    public init(take: @escaping @MainActor (Key) -> Void, give: @escaping @MainActor (Key) -> Void) {
        self.take = take
        self.give = give
    }

    public func appear() {
        shown = true
        settle()
    }

    public func disappear() {
        shown = false
        settle()
    }

    /// What the screen wants held now; nil for nothing.
    public func want(_ key: Key?) {
        wanted = key
        settle()
    }

    private func settle() {
        let target = shown ? wanted : nil
        guard target != held else { return }
        if let held { give(held) }
        held = target
        if let target { take(target) }
    }
}
