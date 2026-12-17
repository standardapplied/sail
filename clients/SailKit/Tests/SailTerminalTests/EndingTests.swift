import SailTerminal
import SailTerminalWire
import Testing

/// When a session's end closes its terminal, the one rule this Mac's terminals and Cloud sessions follow: its program ended by
/// itself (any code, or its status lost across a host handoff), not a shell that could not start; never an end the person did not
/// cause and can act on.
@Suite struct EndingTests {
    @Test func aProgramThatEndsByItselfClosesItsTerminal() {
        let lived = Duration.seconds(5)
        #expect(Ending.closes(.ended("exited(0)"), lived: lived) && Ending.closes(.ended("exited(3)"), lived: lived))
        #expect(Ending.closes(.ended("exited(-1)"), lived: lived) && Ending.closes(.ended(Ending.statusLost), lived: .zero))
        #expect(Ending.closes(.ended("exited(0)"), lived: .zero), "a program that exited 0 at once was kept")
    }

    @Test func aShellThatCannotStartIsSaidNotClosed() {
        #expect(!Ending.closes(.ended("exited(127)"), lived: .seconds(1)))
        #expect(Ending.closes(.ended("exited(127)"), lived: Ending.quickFailure))
    }

    @Test func anEndThePersonDidNotCauseKeepsItsTerminal() {
        let lived = Duration.seconds(60)
        for end: SessionEnd in [
            .hostRestarted, .closed, .ended("workspace stopped"), .ended("io-error: gone"), .ended("exited"), .ended("exited(x)"),
            .protocolViolation("bad"), .refused(HostRefusal(message: "No session.", remedy: [])),
        ] {
            #expect(!Ending.closes(end, lived: lived), "\(end) closed its terminal")
        }
    }
}
