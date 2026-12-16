import Foundation
import SailControls
import SailDesign
@testable import SailShell
import Testing

/// What Tasks' header and Configure's side panel say, with no window and no store.
@MainActor
@Suite struct TasksSummaryTests {
    static func tile(_ id: String, channel: String) -> BoardTileFacts {
        BoardTileFacts(id: id, card: BoardCardFacts(title: id, claimant: nil, state: .quiet), offers: [], channel: .init(id: channel, name: channel))
    }

    /// Once every column is read whole the header counts the cards and the channels they are of; before, it says nothing.
    @Test func theHeaderCountsCardsAcrossChannelsOnceAllAreRead() {
        let model = TasksModel()
        #expect(model.summary.isEmpty)
        let whole = [BoardColumnFacts(id: "a", title: "Ready", tiles: [Self.tile("1", channel: "c1"), Self.tile("2", channel: "c2")]),
                     BoardColumnFacts(id: "b", title: "Done", tiles: [Self.tile("3", channel: "c1")])]
        model.show(.columns(whole, failed: nil))
        #expect(model.summary == BoardWords.across(3, channels: 2) && BoardWords.across(1, channels: 1) != BoardWords.across(1, channels: 2))
        model.show(.columns(whole + [BoardColumnFacts(id: "c", title: "Later", tiles: [], more: true)], failed: nil))
        #expect(model.summary.isEmpty, "a column not read whole leaves the count unsaid")
    }

    /// Each page of Configure's side panel has its own icon.
    @Test func eachConfigurePageHasItsOwnIcon() {
        #expect(Set(ConfigurePage.allCases.map { "\($0.icon)" }).count == ConfigurePage.allCases.count)
    }
}
