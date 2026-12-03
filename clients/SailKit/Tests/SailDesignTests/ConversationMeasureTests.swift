import SailDesign
import Testing

@Suite struct ConversationMeasureTests {
    @Test func aNarrowPaneKeepsTheNarrowMarginsAndAWideOneTheReadingMeasureCentred() {
        #expect(ChatColumn(pane: 390) == ChatColumn(pane: 390) && ChatColumn(pane: 390).start == 16 && ChatColumn(pane: 390).width == 358)
        #expect(ChatColumn(pane: 480).start == 16 && ChatColumn(pane: 481).start == 24)
        #expect(ChatColumn(pane: 1200).width == ChatColumn.most && ChatColumn(pane: 1200).start == 220)
        #expect(ChatColumn(pane: 20).width == 0 && ChatColumn(pane: 20).start == 10)
    }

    @Test func aPersonsMessageTakesItsShareOfTheColumnAndListedRowsSitCloserThanTheRest() {
        #expect(ConversationMeasure.saidShare == 0.8 && ConversationMeasure.saidPadding.x == 12 && ConversationMeasure.saidPadding.y == 9)
        #expect(ConversationMeasure.listedGap < ConversationMeasure.gap && ConversationMeasure.blockGap < ConversationMeasure.gap)
        #expect(ConversationMeasure.bodyLine == 1.6 && ConversationMeasure.saidLine == 1.55 && ConversationMeasure.codeLine == 1.6 && ConversationMeasure.quietLine == 1.5)
    }
}
