import SailAPI
import SailSurface
import SailTerminal
import SailVT
import Testing

/// What a runner's terminal says of its connection, the same on the Mac and on the phone, and the
/// two decisions both views share: the grid a view asks for and whether a frame is owed.
@Suite struct RunnerLineTests {
    @Test func aConnectionUnderWayIsSaidQuietlyAndOnlyAWaitOffersReconnectNow() {
        #expect(RunnerLine.of(.connecting, in: "harbor · dock") == RunnerLine(said: "Connecting to harbor · dock on the runner", warns: false, reconnects: false))
        #expect(RunnerLine.of(.reconnecting(attempt: 2), in: "harbor · dock") == RunnerLine(said: "Reconnecting to harbor · dock…", warns: false, reconnects: true))
        #expect(RunnerLine.of(.parked(reason: "the runner does not answer"), in: "dock") == RunnerLine(said: "The runner does not answer.", warns: true, reconnects: true))
        #expect(RunnerLine.reconnecting(to: nil) == "Reconnecting to the runner…" && RunnerLine.reconnectingWords(to: "harbor · dock") == "Reconnecting to harbor · dock")
    }

    @Test func attachedDetachedAndClosedSayNothing() {
        for phase in [SessionPhase.attached, .detached, .ended(.closed)] {
            #expect(RunnerLine.of(phase, in: "dock") == nil)
        }
    }

    @Test func anEndIsSaidAsAWarningInTheHostsWordsAndOffersNothing() {
        #expect(RunnerLine.of(.ended(.hostRestarted), in: "dock") == RunnerLine(said: RunnerLine.restarted, warns: true, reconnects: false))
        #expect(RunnerLine.of(.ended(.ended("the workspace stopped")), in: "dock") == RunnerLine(said: "The workspace stopped.", warns: true, reconnects: false))
        let broke = RunnerLine.of(.ended(.protocolViolation("a frame out of order")), in: "dock")
        #expect(broke == RunnerLine(said: "The terminal host broke the protocol: a frame out of order.", warns: true, reconnects: false))
    }

    @Test func aViewAsksForTheGridThatFitsAndNeverMoreThanASessionTakes() throws {
        let metrics = try CellMetrics(font: FontMetrics(advance: 8, ascent: 12, descent: 4, leading: 0, underlineOffset: 2, underlineThickness: 1, xHeight: 6), scale: 1)
        let fitted = metrics.grid(fitting: PixelSize(width: 800, height: 600))
        #expect(metrics.sessionGrid(fitting: PixelSize(width: 800, height: 600)) == fitted)
        #expect(metrics.sessionGrid(fitting: PixelSize(width: 1_000_000, height: 1_000_000)) == TerminalSession.largestGrid)
    }

    @Test func aFrameIsOwedWhenItsCellsCursorColoursOrSizeAreNotTheLastOnes() throws {
        let screen = try Screen(size: GridSize(columns: 20, rows: 4), scrollbackBytes: 1 << 16, palette: .dark)
        let first = try screen.frame()
        #expect(first.isChanged(since: nil))
        let same = try screen.frame()
        #expect(!same.isChanged(since: first))
        _ = screen.feed(Array("a".utf8))
        #expect(try screen.frame().isChanged(since: same))
        _ = try screen.resize(GridSize(columns: 10, rows: 4))
        #expect(try screen.frame().isChanged(since: same))
        var moved = same
        moved.changed = .nothing
        moved.cursor.visible.toggle()
        #expect(moved.isChanged(since: same))
    }
}
