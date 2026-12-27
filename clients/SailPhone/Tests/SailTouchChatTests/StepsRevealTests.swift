import SailDesign
import SailSession
import SwiftUI
import Testing
@testable import SailTouchChat

/// Opening an agent's steps scrolls so they are in view: not at all where the whole fold is in view; its foot to the view's foot where
/// it fits; its first line to the view's top where it is taller than the view, or starts above it.
struct StepsRevealTests {
    private let view = 100.0 ... 700.0

    @Test func aFoldInViewMovesNothing() {
        #expect(StepsReveal.anchor(fold: 200 ... 500, visible: view) == nil)
        #expect(StepsReveal.anchor(fold: 100 ... 700, visible: view) == nil, "edge to edge is in view")
    }

    @Test func aFoldThatRunsPastTheFootAndFitsComesUpToTheFoot() {
        #expect(StepsReveal.anchor(fold: 600 ... 900, visible: view) == .bottom)
    }

    @Test func aFoldTallerThanTheViewKeepsItsFirstLineAtTheTop() {
        #expect(StepsReveal.anchor(fold: 600 ... 1_400, visible: view) == .top)
        #expect(StepsReveal.anchor(fold: 50 ... 300, visible: view) == .top, "one whose first line is above the view brings it down")
    }

    private func fold(_ id: String, open: Bool, read: Bool) -> ThreadLine {
        let lines = read ? [MessageFacts.Step("Read", target: "a.swift")] : []
        return ThreadLine(key: .message(id), facts: .message(.steps(MessageFacts.Steps(count: 3, worked: 18, open: open, lines: lines))))
    }

    /// Steps the person opened whose read answers late: nothing until they are read, then ready.
    @Test func stepsThatArriveLateAreRevealedOnceRead() {
        var ask = StepsRevealAsk()
        ask.tapped(.message("a"), wasOpen: false)
        #expect(!ask.ready(fold("a", open: true, read: false)), "open, its steps still being read")
        #expect(ask.ready(fold("a", open: true, read: true)))
        ask.revealed()
        #expect(!ask.ready(fold("a", open: true, read: true)), "revealed once")
    }

    /// The person scrolls while the steps are read: they went themselves, so nothing moves them after.
    @Test func aScrollOfThePersonsMeanwhileLetsTheRevealGo() {
        var ask = StepsRevealAsk()
        ask.tapped(.message("a"), wasOpen: false)
        ask.scrolledByPerson()
        #expect(!ask.ready(fold("a", open: true, read: true)))
    }

    /// A thread read again, or a page of older lines, brings a fold open that was opened before: not the person's tap now, so no
    /// scroll; closing the fold asked lets it go too.
    @Test func aFoldFoundOpenOrClosedAgainIsNotRevealed() {
        var ask = StepsRevealAsk()
        #expect(!ask.ready(fold("old", open: true, read: true)), "re-read with a fold opened earlier")
        ask.tapped(.message("a"), wasOpen: false)
        #expect(!ask.ready(fold("old", open: true, read: true)), "another fold than the one asked")
        ask.tapped(.message("a"), wasOpen: true)
        #expect(ask.pending == nil && !ask.ready(fold("a", open: true, read: true)))
    }
}
