import Foundation
import SailAPI
import SailDesign
@testable import SailPanels
import Testing

/// What an inbox item's row offers, with no window and no store: Mark done where it may be, Reopen where it was, its snoozes in a
/// group apart, nothing while a write of it is under way.
@MainActor
@Suite struct InboxActsTests {
    static func item(_ kind: InboxKind?, done: Bool = false, snoozes: [Snooze] = Snooze.allCases, pending: Bool = false) -> InboxRowFacts {
        let line = InboxLine(kind: kind, thread: "Ship it", text: "Ready?", channel: "app", snoozed: nil, time: "2 min")
        return InboxRowFacts(id: "i1", channel: "c1", thread: "t1", kind: kind, line: line, done: done, snoozes: snoozes, pending: pending)
    }

    @Test func anOpenMentionIsMarkedDoneOrSnoozed() {
        let item = Self.item(.mention)
        #expect(item.acts == [.done] + Snooze.allCases.map(InboxAct.snooze))
        #expect(item.menu.map { $0 == .separator ? "|" : $0.choice?.id ?? "" } == ["done", "|"] + Snooze.allCases.map { "snooze.\($0)" })
    }

    @Test func anAgentsAskIsAnsweredInItsThreadNotMarkedDone() {
        #expect(Self.item(.ask).acts == Snooze.allCases.map(InboxAct.snooze))
    }

    @Test func aDoneItemIsReopenedAndAPendingOneOffersNothing() {
        #expect(Self.item(.mention, done: true, snoozes: []).acts == [.reopen])
        #expect(Self.item(.mention, pending: true).acts.isEmpty && Self.item(.mention, pending: true).menu.isEmpty)
        #expect(Self.item(.mention, pending: true).offeredActs == Self.item(.mention).acts, "a row holding its buttons through a write lost them")
    }

    @Test func itsSecondLineLeadsWithItsChannel() {
        #expect(Self.item(.mention).line.place == "# app · Ready?")
    }
}
