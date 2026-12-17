import SailDesign
import Testing

/// The loading rules (DESIGN-SYSTEM.md section 3.6, Loading) on a test clock: nothing before 150 ms, a skeleton until 3 s, then
/// one line saying what it waits on; content ends every stage, fading in only where a loader showed; the pulse, its stagger and
/// Reduce Motion; and skeleton rows on the grid of the rows they stand for.
@Suite struct LoadingTests {
    @Test func theTokens() {
        #expect(Look.Timing.skeletonDelay == 0.15 && Look.Timing.slowSaid == 3 && Look.Timing.pulse == 1.2 && Look.Timing.stagger == 0.2)
        #expect(Look.Ease.breathe == (x1: 0.45, y1: 0, x2: 0.55, y2: 1))
        #expect(SkeletonMeasure.bar == 10 && SkeletonMeasure.radius == 4 && SkeletonMeasure.most == 5 && SkeletonMeasure.low == 0.45)
    }

    @Test func nothingShowsBefore150ms() {
        for waited in [0, 0.05, 0.1, 0.149] {
            #expect(Loading.stage(waited: waited) == .quiet)
        }
        #expect(abs((Loading.next(waited: 0.05) ?? 0) - 0.1) < 1e-9)
    }

    @Test func aSkeletonFrom150msThenWordsFrom3s() {
        #expect(Loading.stage(waited: 0.15) == .skeleton && Loading.stage(waited: 2.999) == .skeleton)
        #expect(Loading.stage(waited: 3) == .slow && Loading.stage(waited: 60) == .slow)
        #expect(Loading.next(waited: 1) == 2 && Loading.next(waited: 3) == nil)
    }

    @Test func contentCancelsEveryStage() {
        var fast = LoadingWait(began: 10)
        #expect(fast.stage(at: 10.1) == .quiet)
        fast.end(at: 10.1)
        #expect(fast.stage(at: 10.1) == nil && fast.stage(at: 10.2) == nil && fast.stage(at: 14) == nil)
        #expect(!fast.shown(by: 20) && fast.arrival == nil, "a fast answer shows no skeleton, ever, and arrives at once")

        var held = LoadingWait(began: 10)
        #expect(held.stage(at: 10.2) == .skeleton && held.stage(at: 13.5) == .slow && held.shown(by: 10.2))
        held.end(at: 13.5)
        held.end(at: 20)
        #expect(held.ended == 13.5 && held.stage(at: 13.6) == nil && held.arrival == Look.Timing.fade, "a shown loader cross-fades over fast, no least time")
    }

    @Test func thePulseStaggersAndStandsStillReduced() {
        #expect(Loading.pulse(elapsed: 0, row: 0) == 1 && Loading.pulse(elapsed: 0.1, row: 1) == 1, "each row starts a stagger after the one above")
        #expect(abs(Loading.pulse(elapsed: Look.Timing.pulse / 2, row: 0) - SkeletonMeasure.low) < 1e-6, "down to 45% at the half")
        #expect(abs(Loading.pulse(elapsed: Look.Timing.pulse, row: 0) - 1) < 1e-6 && abs(Loading.pulse(elapsed: 0.2 + Look.Timing.pulse / 2, row: 1) - 0.45) < 1e-6)
        let quarter = Loading.pulse(elapsed: Look.Timing.pulse / 4, row: 0)
        #expect(abs(quarter - (1 + SkeletonMeasure.low) / 2) < 1e-6, "breathe is symmetric")
        #expect(Loading.pulses(shown: true, reduced: false) && !Loading.pulses(shown: true, reduced: true) && !Loading.pulses(shown: false, reduced: false))
        #expect(Loading.eased(0, Look.Ease.breathe) < 0.001 && abs(Loading.eased(0.5, Look.Ease.breathe) - 0.5) < 1e-6 && Loading.eased(1, Look.Ease.breathe) > 0.999)
        #expect(Loading.eased(0.25, Look.Ease.mechanical) > 0.75, "the mechanical curve is nearly there by a quarter")
    }

    @Test func rowsStandOnTheirRowsGrid() {
        let thread = SkeletonMeasure.bars(.list(level: 1, glyph: true), index: 0)
        let words = ListRowMeasure.tileInset + ListRowMeasure.contentInset + ListRowMeasure.level + ListRowMeasure.glyph + ListRowMeasure.glyphGap
        #expect(thread.map(\.shape) == [.disc, .bar] && thread[1].x == words && thread[1].y == (ListRowMeasure.oneLine - 10) / 2)
        #expect(SkeletonMeasure.height(.list(level: 1, glyph: true)) == ListRowMeasure.oneLine && SkeletonMeasure.height(.twoLine) == ListRowMeasure.twoLine)
        #expect(SkeletonMeasure.height(.page(glyph: true)) == RowStyle.list.height)
        let widths = (0 ..< 3).map { SkeletonMeasure.bars(.list(level: 1, glyph: true), index: $0)[1].width }
        #expect(Set(widths).count == 3, "titles of different lengths")
        #expect(SkeletonMeasure.rows(Array(repeating: .twoLine, count: 9)).count == 5)
        let messages: [SkeletonRow] = [.message(lines: 2), .message(lines: 3)]
        #expect(SkeletonMeasure.height(of: messages) == SkeletonMeasure.height(messages[0]) + ConversationMeasure.gap + SkeletonMeasure.height(messages[1]))
        #expect(SkeletonMeasure.bars(.subHead, index: 0)[0].x == ListRowMeasure.tileInset + ListRowMeasure.contentInset)
    }

    @Test func barsKeepToTheirRoom() {
        let bar = SkeletonMeasure.bars(.list(level: 0, glyph: true), index: 2)[1]
        #expect(bar.width(in: 400) == bar.width && bar.width(in: 100) == 100 - bar.x - SkeletonMeasure.endInset && bar.width(in: 10) == 0)
        let part = SkeletonMeasure.bars(.message(lines: 1), index: 0)[2]
        #expect(part.fraction && part.width(in: 600) == ((600 - part.x) * part.width).rounded())
        let end = SkeletonMeasure.bars(.page(glyph: false), index: 0).last
        #expect(end?.trailing == true && end?.width(in: 500) == SkeletonMeasure.pageEnd)
    }
}
