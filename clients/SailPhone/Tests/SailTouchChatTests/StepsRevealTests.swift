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

    @Test func onlyOpenStepsAreCounted() {
        let open = ThreadLine(key: .message("a"), facts: .message(.steps(MessageFacts.Steps(count: 3, worked: 18, open: true))))
        let shut = ThreadLine(key: .message("b"), facts: .message(.steps(MessageFacts.Steps(count: 2, worked: 4))))
        #expect(StepsReveal.open(in: [open, shut]) == [.message("a")])
    }
}
