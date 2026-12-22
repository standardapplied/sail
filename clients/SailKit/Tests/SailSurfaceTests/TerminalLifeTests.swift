import SailAPI
import SailDesign
import SailSurface
import SailTerminal
import Testing

/// What a terminal says of its connection, one decision for the Mac's pane and the phone's screen: each state, its words, what it
/// offers, and the 150 ms a lost connection stays quiet.
@Suite struct TerminalLifeTests {
    private let label = "harbor · dock"

    @Test func aSessionsPhaseIsTheLifeItShows() {
        #expect(TerminalLife(.connecting) == .connecting && TerminalLife(.attached) == .live)
        #expect(TerminalLife(.reconnecting(attempt: 3)) == .reconnecting && TerminalLife(.parked(reason: "no route")) == .parked("no route"))
        #expect(TerminalLife(.detached) == .closed && TerminalLife(.ended(.closed)) == .closed)
        #expect(TerminalLife(.ended(.hostRestarted)) == .ended(.hostRestarted))
    }

    @Test func aFirstAttachIsTheLoadersAndSaysNoCard() {
        #expect(TerminalLife.connecting.loads && !TerminalLife.live.loads && !TerminalLife.reconnecting.loads)
        #expect(TerminalLife.connecting.card(in: label) == nil && TerminalLife.live.card(in: label) == nil && TerminalLife.closed.card(in: label) == nil)
    }

    @Test func aLostConnectionWashesTheScreenAndStaysQuietFor150Ms() {
        let life = TerminalLife.reconnecting
        #expect(life.washes && life.quiet == Look.Timing.skeletonDelay && life.quiet == 0.15)
        #expect(!TerminalLife.live.washes && TerminalLife.parked("x").quiet == 0 && TerminalLife.live.quiet == 0)
        #expect(life.card(in: label) == TerminalLife.Card(said: "Reconnecting to harbor · dock", tone: .info, typing: true, offer: .reconnectNow))
        #expect(life.card(in: label)?.offer?.title == "Reconnect now")
    }

    @Test func aParkedConnectionSaysWhyAndOffersReconnectNow() {
        let card = TerminalLife.parked("the runner does not answer").card(in: label)
        #expect(card == TerminalLife.Card(said: "The runner does not answer.", tone: .warning, typing: false, offer: .reconnectNow))
        #expect(TerminalLife.parked("").card(in: label)?.said == "The terminal could not be reached.")
    }

    @Test func anEndIsSaidInTheHostsWordsAndOffersOpenAgainOnlyWhereANewTicketCanHelp() {
        #expect(TerminalLife.ended(.hostRestarted).card(in: label) == TerminalLife.Card(said: RunnerLine.restarted, tone: .warning, typing: false, offer: .openAgain))
        #expect(TerminalLife.ended(.ended("the shell exited")).card(in: label)?.offer?.title == "Open again")
        #expect(TerminalLife.ended(.ended("the shell exited")).card(in: label)?.said == "The shell exited.")
        let broke = TerminalLife.ended(.protocolViolation("a frame out of order")).card(in: label)
        #expect(broke?.said == "The terminal host broke the protocol: a frame out of order." && broke?.offer == nil)
    }

    @Test func aFailureToOpenSaysWhyAndOffersTryAgain() {
        let card = TerminalLife.failed("the server did not answer").card(in: label)
        #expect(card == TerminalLife.Card(said: "The server did not answer.", tone: .warning, typing: false, offer: .tryAgain))
        #expect(card?.offer?.title == "Try again")
    }

    @Test func onlyAConnectionUnderWayTakesKeys() {
        #expect([TerminalLife.connecting, .live, .reconnecting].allSatisfy { $0.takesKeys })
        #expect(![TerminalLife.parked("x"), .ended(.hostRestarted), .closed, .failed("x")].contains { $0.takesKeys })
    }
}
