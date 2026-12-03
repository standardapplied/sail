import SailAPI
import SailDesign
import Testing

@Suite struct RunStateOfTests {
    @Test(arguments: [
        (WorkspaceState.running, RunState.running), (.stopped, .stopped), (.frozen, .paused), (.notCreated, .notCreated), (.incomplete, .incomplete), (.error, .error),
    ])
    func aWorkspacesStateIsShownByItsOwnWord(state: WorkspaceState, shown: RunState) {
        #expect(RunState.of(.known(state), busy: nil) == shown)
    }

    @Test func whatIsUnderWayOnItIsSaidBeforeItsStateAndAStateNotKnownIsUnknown() {
        #expect(RunState.of(.known(.running), busy: .stop) == .stopping)
        #expect(RunState.of(.known(.stopped), busy: .delete(force: false)) == .deleting)
        #expect(RunState.of(.unknown("melting"), busy: nil) == .unknown)
    }

    @Test func onlyAStateThatIsNotRunningIsSaid() {
        #expect(RunState.running.said == nil)
        #expect(RunState.stopped.said == "Stopped")
    }
}
