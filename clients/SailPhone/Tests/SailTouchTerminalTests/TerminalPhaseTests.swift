import SailTerminal
@testable import SailTouchTerminal
import Testing

struct TerminalPhaseTests {
    @Test func aSessionsPhaseIsWhatAPersonReads() {
        #expect(TerminalPhase(.connecting) == .connecting)
        #expect(TerminalPhase(.attached) == .live)
        #expect(TerminalPhase(.reconnecting(attempt: 3)) == .reconnecting)
        #expect(TerminalPhase(.parked(reason: "no route to the runner")) == .failed("No route to the runner."))
        #expect(TerminalPhase(.parked(reason: "")) == .failed("The terminal could not be reached."))
        #expect(TerminalPhase(.ended(.ended("the shell exited"))) == .ended("The session ended: the shell exited."))
        #expect(TerminalPhase(.ended(.hostRestarted)) == .ended("The host restarted, which ends every session it held."))
        #expect(TerminalPhase(.detached) == .ended("This terminal was closed on this phone."))
    }

    @Test func onlyALiveOrRecoveringTerminalTakesKeys() {
        #expect([TerminalPhase.connecting, .live, .reconnecting].allSatisfy { $0.takesKeys })
        #expect(![TerminalPhase.ended("x"), .failed("x")].contains { $0.takesKeys })
    }

    @Test func aLiveTerminalSaysNothingAndAWrongOneSaysWhyAndCanBeTriedAgain() {
        #expect(TerminalPhase.live.line == nil)
        #expect(TerminalPhase.connecting.line == "Connecting…" && !TerminalPhase.connecting.isWrong && !TerminalPhase.connecting.canRetry)
        #expect(TerminalPhase.reconnecting.line == "Connection lost. Reconnecting…" && !TerminalPhase.reconnecting.canRetry)
        #expect(TerminalPhase.failed("No route.").line == "No route." && TerminalPhase.failed("No route.").isWrong && TerminalPhase.failed("No route.").canRetry)
        #expect(TerminalPhase.ended("Over.").isWrong && TerminalPhase.ended("Over.").canRetry)
    }
}
