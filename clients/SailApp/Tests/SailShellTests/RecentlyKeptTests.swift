@testable import SailShell
import Testing

/// What an owner of kept things keeps: at most its cap, the most recently used first; past the cap the least recent that may go
/// is let go, never one it must keep; a memory warning lets every one go that may; forgetting or removing lets none go.
@MainActor
struct RecentlyKeptTests {
    @MainActor final class Thing {
        var keeps = false
    }

    @MainActor final class Kept {
        var letGo: [String] = []
        lazy var kept = RecentlyKept<String, Thing>(cap: 2, keeps: { $0.keeps }) { [unowned self] key, _ in letGo.append(key) }
    }

    @Test func pastItsCapTheLeastRecentThatMayGoIsLetGo() {
        let owner = Kept(), a = Thing(), b = Thing(), c = Thing()
        owner.kept.use("a", a)
        owner.kept.use("b", b)
        owner.kept.use("a", a)
        #expect(owner.kept.order == ["a", "b"] && owner.letGo.isEmpty)
        owner.kept.use("c", c)
        #expect(owner.kept.order == ["c", "a"] && owner.letGo == ["b"] && owner.kept["b"] == nil)
        a.keeps = true
        owner.kept.use("b", b)
        #expect(owner.kept.order == ["b", "a"])
        #expect(owner.letGo == ["b", "c"] && owner.kept["a"] === a, "a thing it must keep was let go: \(owner.letGo)")
    }

    @Test func aMemoryWarningLetsGoEveryThingThatMayGoAndForgettingLetsNoneGo() {
        let owner = Kept(), a = Thing(), b = Thing()
        a.keeps = true
        owner.kept.use("a", a)
        owner.kept.use("b", b)
        owner.kept.relieve()
        #expect(owner.kept.order == ["a"] && owner.letGo == ["b"])
        #expect(owner.kept.forget("a") === a && owner.letGo == ["b"] && owner.kept.order.isEmpty)
        owner.kept.use("b", b)
        #expect(owner.kept.removeAll().map(\.key) == ["b"] && owner.letGo == ["b"] && owner.kept.order.isEmpty)
    }

    /// The thing just used is never let go by its own use, though every other one must be kept: its user is about to place it.
    @Test func theThingJustUsedIsNeverLetGoByItsOwnUse() {
        let owner = Kept(), a = Thing(), b = Thing(), c = Thing()
        a.keeps = true
        b.keeps = true
        owner.kept.use("a", a)
        owner.kept.use("b", b)
        owner.kept.use("c", c)
        #expect(owner.kept.order == ["c", "b", "a"] && owner.letGo.isEmpty, "the thing just used was let go: \(owner.letGo)")
        a.keeps = false
        owner.kept.use("c", c)
        #expect(owner.kept.order == ["c", "b"] && owner.letGo == ["a"])
    }
}
