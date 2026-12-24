import SailDesign
import Testing

/// The drawing mark's one cycle, the numbers the Mac's Core Animation keyframes and the iPhone's drawing both take: over 1.8 s
/// the sigma drawn by 45 %, held whole to 70 %, then leaving; the line flaring to full at 45 % and back; each step eased in and out.
@Suite struct BrandCycleTests {
    static func close(_ one: BrandCycle.Frame, _ other: BrandCycle.Frame) -> Bool {
        [(one.strokeStart, other.strokeStart), (one.strokeEnd, other.strokeEnd), (one.sigmaOpacity, other.sigmaOpacity), (one.lineOpacity, other.lineOpacity)]
            .allSatisfy { abs($0.0 - $0.1) < 1e-6 }
    }

    @Test func theNumbers() {
        #expect(Look.Timing.draw == 1.8 && BrandCycle.sigmaTimes == [0, 0.45, 0.7, 1] && BrandCycle.lineTimes == [0, 0.45, 1])
        #expect(BrandCycle.strokeEnd == [0, 1, 1, 1] && BrandCycle.strokeStart == [0, 0, 0, 1] && BrandCycle.sigmaOpacity == [0.35, 1, 1, 0.35])
        #expect(BrandCycle.lineOpacity == [0.2, 1, 0.2] && BrandCycle.ease == (x1: 0.42, y1: 0, x2: 0.58, y2: 1))
    }

    @Test func itStartsEmptyIsWholeAtItsPeakAndLeaves() {
        #expect(Self.close(BrandCycle.frame(at: 0), BrandCycle.Frame(strokeStart: 0, strokeEnd: 0, sigmaOpacity: 0.35, lineOpacity: 0.2)))
        #expect(Self.close(BrandCycle.frame(at: 0.45), BrandCycle.whole))
        let holding = BrandCycle.frame(at: 0.6)
        #expect(holding.strokeStart == 0 && holding.strokeEnd == 1 && holding.sigmaOpacity == 1 && holding.lineOpacity < 0.99)
        let leaving = BrandCycle.frame(at: 0.85)
        #expect(leaving.strokeStart > 0.01 && leaving.strokeStart < 0.99 && leaving.strokeEnd == 1 && leaving.sigmaOpacity < 0.99)
    }

    @Test func eachStepEasesInAndOut() {
        let quarter = BrandCycle.frame(at: 0.45 / 4).strokeEnd, half = BrandCycle.frame(at: 0.45 / 2).strokeEnd
        #expect(quarter < 0.25 && abs(half - 0.5) < 1e-6, "the sigma draws at \(quarter) a quarter in, \(half) half way")
    }

    @Test func itRepeatsBySeconds() {
        #expect(Self.close(BrandCycle.frame(at: 1), BrandCycle.frame(at: 0)) && Self.close(BrandCycle.frame(at: 2.25), BrandCycle.frame(at: 0.25)))
        #expect(Self.close(BrandCycle.frame(after: 1.8 * 0.45), BrandCycle.whole) && Self.close(BrandCycle.frame(after: 1.8 * 1.25), BrandCycle.frame(at: 0.25)))
    }
}
