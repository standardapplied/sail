import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
@testable import SailTouchTerminal
import Testing

/// What the phone's screen says of a terminal's life is what the Mac's pane says: the shared words (``TerminalLife``), the same
/// loader (``AttachLoader``), and the lost connection quiet until its 150 ms has passed.
@MainActor
struct TerminalLifeScreenTests {
    private struct Missing: Error {}

    private func screen(link: (any TerminalLink)?, _ phase: TerminalLife) -> TerminalScreen {
        TerminalScreen(title: "dock", place: "harbor · dock", link: link, phase: phase, fonts: .failure(Missing()))
    }

    @Test func eachStateShowsTheSharedCardInTheComputersName() throws {
        let link = try RecordingLink()
        let lives: [TerminalLife] = [
            .parked("the runner does not answer"), .ended(.hostRestarted), .ended(.ended("the shell exited")), .ended(.protocolViolation("x")), .failed("the server did not answer"),
        ]
        for life in lives {
            #expect(screen(link: link, life).card == life.card(in: "harbor · dock"), "\(life)")
            #expect(screen(link: link, life).card != nil)
        }
    }

    @Test func aFirstAttachShowsTheLoaderAndNoCard() throws {
        let link = try RecordingLink()
        #expect(screen(link: nil, .live).shown.loads && screen(link: nil, .live).card == nil)
        #expect(screen(link: link, .connecting).shown.loads && screen(link: link, .connecting).card == nil)
        #expect(!screen(link: link, .live).shown.loads)
    }

    @Test func aLostConnectionSaysNothingUntilItsQuietTimeHasPassed() throws {
        let link = try RecordingLink()
        let lost = screen(link: link, .reconnecting)
        #expect(lost.shown.washes && lost.shown.quiet == Look.Timing.skeletonDelay && lost.card == nil)
        #expect(TerminalLife.reconnecting.card(in: "harbor · dock")?.said == "Reconnecting to harbor · dock" && TerminalLife.reconnecting.card(in: "harbor · dock")?.typing == true)
    }

    @Test func aFailureOffersTheOwnersWayToTryAgainAndASessionClosedOnPurposeSaysNothing() throws {
        let link = try RecordingLink()
        #expect(screen(link: nil, .failed("x")).card?.offer?.title == "Try again")
        #expect(screen(link: link, .closed).card == nil && !TerminalLife.closed.takesKeys)
    }
}
