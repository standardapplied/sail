import Foundation
@testable import SailTerminal
import Testing

/// This Mac's splits as Terminals lists them: each terminal its own row, a split's rows together in its reading order, the row
/// chosen its split's focused terminal, a closed terminal's sibling taking its room and the focus going to the most recent, what
/// is kept restoring only live sessions, and which split commands act on what shows.
@Suite struct SplitViewsTests {
    static let room = SplitsTests.room
    static let least = SplitsTests.least

    static func split(_ splits: inout SplitViews, _ session: String, _ axis: SplitLayout.Axis, _ adding: String) throws {
        let made = splits.split(session, axis, adding: adding, in: room, minimum: least, scale: 2)
        try #require(made)
    }

    @Test func aSplitsRowsSitTogetherInReadingOrderWhereItsEarliestIs() throws {
        var splits = SplitViews()
        try Self.split(&splits, "b", .sideBySide, "d")
        try Self.split(&splits, "b", .stacked, "e")
        #expect(splits.view(holding: "b")?.sessions == ["b", "e", "d"])
        #expect(splits.ordered(["a", "b", "c", "d", "e"]) == ["a", "b", "e", "d", "c"])
        #expect(splits.ordered(["d", "a", "b", "c", "e"]) == ["b", "e", "d", "a", "c"])
        #expect(splits.ordered(["a", "c"]) == ["a", "c"])
        #expect(splits.view(holding: "e")?.focused == "e" && splits.view(holding: "a") == nil)
    }

    @Test func aSplitTooSmallOrOfASessionSplitAlreadyChangesNothing() throws {
        var splits = SplitViews()
        try Self.split(&splits, "a", .sideBySide, "b")
        let before = splits
        let small = splits.split("a", .sideBySide, adding: "c", in: SplitLayout.Size(width: 300, height: 600), minimum: Self.least, scale: 2)
        let twice = splits.split("c", .sideBySide, adding: "b", in: Self.room, minimum: Self.least, scale: 2)
        #expect(!small && !twice && splits == before)
        try Self.split(&splits, "c", .stacked, "d")
        #expect(splits.views.count == 2 && splits.view(holding: "d")?.sessions == ["c", "d"])
    }

    @Test func closingGivesTheRoomToTheSiblingAndTheFocusToTheMostRecent() throws {
        var splits = SplitViews()
        try Self.split(&splits, "a", .sideBySide, "b")
        try Self.split(&splits, "b", .stacked, "c")
        splits.focus("a")
        #expect(splits.close("a") == "c")
        #expect(splits.view(holding: "b")?.sessions == ["b", "c"] && splits.view(holding: "c")?.focused == "c")
        #expect(splits.close("b") == "c")
        #expect(splits.isEmpty && splits.view(holding: "c") == nil)
        #expect(splits.close("z") == nil)
    }

    @Test func aChangeReachesOnlyTheSplitHoldingTheSession() throws {
        var splits = SplitViews()
        try Self.split(&splits, "a", .sideBySide, "b")
        let zoomed = splits.change("b") { $0.toggleZoom() }
        #expect(zoomed && splits.view(holding: "a")?.zoomed == "b")
        let none = splits.change("z") { $0.toggleZoom() }
        #expect(!none)
        splits.focus("a")
        #expect(splits.view(holding: "a")?.zoomed == nil && splits.view(holding: "a")?.focused == "a")
    }

    @Test func whatIsKeptRestoresOnlyLiveSessionsAndNoSplitOfOne() throws {
        var splits = SplitViews()
        try Self.split(&splits, "a", .sideBySide, "b")
        try Self.split(&splits, "c", .stacked, "d")
        let kept = splits.kept
        let again = try JSONDecoder().decode([SplitView.Kept].self, from: JSONEncoder().encode(kept))
        #expect(SplitViews.restored(again, live: ["a", "b", "c", "d"]) == splits)
        let fewer = SplitViews.restored(again, live: ["a", "b", "c"])
        #expect(fewer.views.count == 1 && fewer.view(holding: "a")?.sessions == ["a", "b"] && fewer.view(holding: "c") == nil)
    }

    @Test func eachSplitCommandSaysWhyItIsOff() {
        for command in SplitCommand.allCases {
            #expect(command.off(.cloud) == SplitCommand.cloudReason)
            #expect(command.off(.none) == SplitCommand.noneReason)
            #expect(command.off(.mac(panes: 2)) == nil)
        }
        #expect(SplitCommand.split.off(.mac(panes: 1)) == nil)
        for command in SplitCommand.allCases where command != .split {
            #expect(command.off(.mac(panes: 1)) == SplitCommand.aloneReason)
        }
        let zoomed = SplitCommand.allCases.map { $0.off(.mac(panes: 2, zoomed: true)) }
        #expect(zoomed == [nil, nil, nil, SplitCommand.zoomedReason, SplitCommand.zoomedReason])
    }
}
