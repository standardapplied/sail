import Foundation
@testable import SailChat
import SailDesign
import Testing

@Suite struct ConversationHeightsTests {
    static func row(_ kind: ChatModel.Kind) -> ChatModel.Row {
        ChatModel.Row(id: 1, at: Date(timeIntervalSince1970: 0), kind: kind)
    }

    static func text(_ markdown: String) -> ChatModel.Row {
        row(.text(ChatModel.Text(under: nil, blocks: MessageBlocks(markdown), clipped: false)))
    }

    /// `count` rows 100 tall, `listed` those that read as one list.
    static func column(_ count: Int, listed: Set<Int> = []) -> ConversationHeights {
        var column = ConversationHeights()
        for row in 0 ..< count {
            column.append(100, listed: listed.contains(row))
        }
        column.sum()
        return column
    }

    @Test func aRowIsEstimatedFromItsWordsInTheColumnsWidthAtTheTextsSize() throws {
        let words = String(repeating: "a", count: 96)
        #expect(Self.row(.said(words, attachments: [])).estimate(width: 300) == 3 * 22 + 18, "96 characters at 32 a line of the message's share")
        #expect(Self.row(.said(words, attachments: [])).estimate(width: 300, scale: 2) == 6 * 44 + 18, "twice the size: half the characters a line, each line twice as tall")
        #expect(Self.row(.said("hi", attachments: [])).estimate(width: 0) == 22 + 18, "no width yet: a line of 70")
        func near(_ markdown: String, _ height: Double) -> Bool {
            abs(Self.text(markdown).estimate(width: 300) - height) < 0.001
        }
        #expect(near(words, 3 * 22 + 8))
        #expect(near("# Title\n\nOne.\n\n---\n", 22 + 8 + 22 + 8 + 9 + 8))
        #expect(near("```swift\nlet a = 1\nlet b = 2\n```\n", 2 * 18 + 47 + 8))
        #expect(near("| a | b |\n| - | - |\n| 1 | 2 |\n| 3 | 4 |\n", 24 + 2 * 30 + 8))
        #expect(near("- one\n- two\n\n> said\n", 2 * 22 + 8 + 22 + 8))
        let rows = try ChatRowFormTests.rows("chat-items-listed-needs-you") + (try written().items.reduce(into: ChatModel()) { $0.take([$1], ended: false) }.rows)
        for row in rows {
            switch row.kind.form {
            case .tool: #expect(row.estimate(width: 300) == ConversationMeasure.listedRow && row.estimate(width: 300, scale: 1.5) == 39)
            case .card: #expect(row.estimate(width: 300) == 160)
            case .failed: #expect(row.estimate(width: 300) == 80)
            case .line: #expect(row.estimate(width: 300) == TextStyle.small.lineHeight)
            case .signedOut: #expect(row.estimate(width: 300) == ButtonSize.small.height)
            case .said, .text: #expect(row.estimate(width: 300) > 0)
            }
        }
        #expect(Set(rows.map(\.kind.form)) == [.said, .text, .tool, .card, .failed, .line, .signedOut], "a form is not estimated")
    }

    @Test func rowsStandOneUnderAnotherTheListedOnesAtTheirPitchAndTheHeldOrFoldedTakingNoRoom() {
        var column = Self.column(4, listed: [1, 2])
        #expect(column.tops == [0, 112, 213, 325] && column.height == 425 && column.count == 4)
        #expect(column.gap(after: 0) == ConversationMeasure.gap && column.gap(after: 1) == ConversationMeasure.listedGap && column.gap(after: 3) == ConversationMeasure.gap)
        column.held = 3
        column.sum()
        #expect(column.tops == [0, 112, 213, 313] && column.height == 313, "the held row took room")
        column.held = 0
        column.sum()
        #expect(column.tops == [0, 0, 101, 213] && column.height == 313, "a gap stood over the first row in sight")
        column.held = nil
        column.fold(1, true)
        column.fold(2, true)
        column.sum()
        #expect(column.tops == [0, 100, 100, 112] && column.height == 212 && !column.takesRoom(1) && column.gap(after: 0) == ConversationMeasure.gap, "folded rows took room, or a listed row's pitch reached past them")
        #expect(column.rowsFromTheEnd(covering: 150) == 0 ..< 4, "folded rows covered the screen")
        column.fold(1, false)
        column.sum()
        #expect(column.tops == [0, 112, 212, 224] && column.gap(after: 1) == ConversationMeasure.gap)
        var after = Self.column(3, listed: [1, 2])
        after.fold(1, true)
        after.sum()
        #expect(after.tops == [0, 100, 112], "a row after a folded one stood at the listed pitch from a row that is not listed")
        let empty = ConversationHeights()
        #expect(empty.tops.isEmpty && empty.height == 0 && empty.rows(from: 0, to: 100).isEmpty && empty.anchor(at: 0) == nil && empty.rowsFromTheEnd(covering: 100).isEmpty)
    }

    @Test func aRowIsAnEstimateUntilItIsMeasuredAndAgainOnceItChangesOrTheColumnDoes() {
        var column = Self.column(3)
        #expect((0 ..< 3).allSatisfy { column.unmeasured($0) })
        column.measure(1, as: 40)
        #expect(!column.unmeasured(1) && column[1] == 40 && column.tops == [0, 112, 224], "tops moved before they were summed")
        column.sum()
        #expect(column.tops == [0, 112, 164] && column.height == 264)
        column.forget(1, listed: true)
        column.forget(2, listed: true)
        column.sum()
        #expect(column.unmeasured(1) && column[1] == 40 && column.tops == [0, 112, 153], "a row that changed keeps what it measured as its estimate, and lists as it is now")
        column.measure(0, as: 10)
        column.measure(2, as: 10)
        column.forgetAll()
        #expect((0 ..< 3).allSatisfy { column.unmeasured($0) } && column[0] == 10 && column[2] == 10)
    }

    @Test func theRowsBetweenTwoHeightsAndTheLastThatFillOne() {
        let column = Self.column(2000)
        #expect(column.rows(from: 0, to: 1) == 0 ..< 1 && column.rows(from: -50, to: 0).isEmpty)
        #expect(column.rows(from: 150, to: 400) == 1 ..< 4, "rows 1 to 3 lie between: tops 112, 224, 336")
        #expect(column.rows(from: 113.5, to: 114) == 1 ..< 2 && column.rows(from: 112, to: 113) == 0 ..< 2, "the row over the first whose top is past: it may reach there")
        #expect(column.rows(from: 1_000_000, to: 2_000_000) == 1999 ..< 2000 && column.rows(from: 223_800, to: .infinity) == 1998 ..< 2000)
        #expect(column.rowsFromTheEnd(covering: 220) == 1998 ..< 2000, "the gap under a row fills the height with it")
        #expect(column.rowsFromTheEnd(covering: 300) == 1997 ..< 2000 && column.rowsFromTheEnd(covering: 0) == 2000 ..< 2000 && column.rowsFromTheEnd(covering: .infinity) == 0 ..< 2000)
    }

    @Test func whatThePersonReadsStaysPutWhileTheRowsAboveAreMeasured() throws {
        var column = Self.column(2000)
        let anchor = try #require(column.anchor(at: 112 * 1000 + 30))
        #expect(anchor == ConversationHeights.Anchor(row: 1000, offset: 30))
        #expect(column.anchor(at: -20) == ConversationHeights.Anchor(row: 0, offset: -20) && column.anchor(at: 111) == ConversationHeights.Anchor(row: 0, offset: 111) && column.anchor(at: 112)?.row == 1)
        for row in 900 ..< 1000 {
            column.measure(row, as: 250)
        }
        column.sum()
        let place = try #require(column.place(of: anchor))
        #expect(place == 127_030, "the row read moved down by what the 100 rows above it grew, 150 each: \(place)")
        #expect(Self.column(10).place(of: anchor) == nil, "a row that is gone has no place")
    }
}
