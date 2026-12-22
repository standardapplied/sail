import SailDesign
import Testing

/// The terminal loader's rules (DESIGN-SYSTEM.md section 3.3, First attach), shared by the Mac's cover and the phone's: nothing
/// but the ground for 150 ms, where it connects, then what it waits on at 3 s; the dots typed one every 200 ms.
@Suite struct TerminalLoaderTests {
    @Test func saysNothingFor150MsThenWhereItConnectsThenWhatItWaitsOnAt3s() {
        var loader = AttachLoader(to: "acme · try")
        var clock = 0.0
        #expect(loader.lines.isEmpty && !loader.said && loader.nextWait == 0.15)
        clock += loader.nextWait ?? 0
        loader.waited()
        #expect(clock == Look.Timing.skeletonDelay && loader.lines == ["connecting to acme · try"] && loader.said)
        clock += loader.nextWait ?? 0
        loader.waited()
        #expect(clock == Look.Timing.slowSaid && loader.lines == ["connecting to acme · try", "still waiting for acme · try to answer"] && loader.nextWait == nil)
        loader.waited()
        #expect(loader.stage == .slow, "a third wait said something more")
        #expect(loader.reveal() == .fade(Look.Timing.fade) && loader.lines.isEmpty && loader.stage == .gone)
        loader.waited()
        #expect(loader.lines.isEmpty && loader.nextWait == nil, "a wait ending after the screen showed said something")
    }

    @Test func aScreenReadyWithin150MsLiftsTheCoverAtOnce() {
        var fast = AttachLoader(to: nil)
        #expect(fast.reveal() == .atOnce && !fast.said && fast.lines.isEmpty)
        var mac = AttachLoader(to: nil)
        mac.waited()
        #expect(mac.lines == ["connecting to this Mac's terminals"] && mac.reveal() == .fade(0.12))
    }

    @Test func theDotsAreTypedOneEvery200MsAndClearedEveryPulse() {
        let typed = stride(from: 0.0, to: 2.4, by: 0.1).map { TypedDots.typed(at: $0) }
        #expect(typed == [0, 0, 1, 1, 2, 2, 3, 3, 3, 3, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 3, 3, 0, 0])
        #expect(TypedDots.steps.map(\.typed) == [0, 1, 2, 3, 0] && TypedDots.steps.map { ($0.at * 1200).rounded() } == [0, 200, 400, 600, 1000])
    }
}
