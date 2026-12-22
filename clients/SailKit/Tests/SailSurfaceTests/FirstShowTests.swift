import SailDesign
import SailSurface
import SailTerminal
import SailTerminalWire
import Testing

/// When a terminal's screen first shows after its first attach, one decision for the Mac's pane and the phone's screen: the replay and
/// the redraw waited for, each fallback, and the gate that sleeps the waits and asks for the frame.
@MainActor @Suite struct FirstShowTests {
    /// A pane's screen first shows after its first attach once the host said who holds the keyboard (after the replay, the size
    /// taken); where this client took it, once the redraw that asks for reaches the screen, or its wait ends; an end shows what
    /// there is; and nothing before shows it, nor hides it again after. Each shows with the next frame drawn, not as decided.
    @Test func aPanesScreenFirstShowsOnceItsReplayAndRedrawAreDone() {
        var gate = FirstShow()
        #expect(gate.heard(.phase(.connecting), outputs: 0) == .none && gate.heard(.phase(.attached), outputs: 0) == .wait(Look.Timing.firstShown, .settled))
        #expect(gate.heard(.replay(safe: true), outputs: 0) == .none && gate.heard(.resized(TerminalSize(columns: 56, rows: 24)), outputs: 0) == .none)
        #expect(gate.output(through: 2) == .none && !gate.drawn() && !gate.shown, "the replay's output or its frame showed the screen")
        #expect(gate.heard(.writerChanged("ada", yours: true), outputs: 3) == .wait(Look.Timing.redraw, .redraw) && !gate.shown)
        #expect(gate.output(through: 3) == .none && !gate.drawn(), "a replay output told late, or its frame, showed the screen")
        #expect(gate.output(through: 4) == .show && !gate.shown && gate.drawn() && gate.shown)
        #expect(gate.heard(.phase(.reconnecting(attempt: 1)), outputs: 0) == .none && gate.output(through: 9) == .none && gate.waited(.redraw, outputs: 9) == .none && !gate.drawn() && gate.shown)

        var watching = FirstShow()
        #expect(watching.heard(.writerChanged("grace", yours: false), outputs: 0) == .show && watching.drawn() && watching.shown)
        var quiet = FirstShow()
        #expect(quiet.heard(.writerChanged("ada", yours: true), outputs: 3) == .wait(Look.Timing.redraw, .redraw) && quiet.waited(.settled, outputs: 3) == .none && quiet.waited(.redraw, outputs: 3) == .show)
        #expect(quiet.drawn() && quiet.shown)
        var ended = FirstShow()
        #expect(ended.heard(.phase(.ended(.closed)), outputs: 0) == .show && ended.drawn() && ended.shown)
        var unsaid = FirstShow()
        #expect(unsaid.heard(.phase(.attached), outputs: 0) == .wait(Look.Timing.firstShown, .settled) && unsaid.waited(.settled, outputs: 4) == .wait(Look.Timing.firstShown, .settled) && unsaid.waited(.settled, outputs: 4) == .show && unsaid.waited(.settled, outputs: 4) == .none)
        #expect(unsaid.drawn() && unsaid.shown)
    }

    /// The drive's failure on a hosted runner: the replay drawn, the keyboard taken, and the redraw reaching the screen's model a
    /// frame before the view drew it. The redraw decides the show, but the frame drawn then is still the replay's, so the screen
    /// stays covered until the next frame is drawn; nothing in between (the redraw's wait ending, a late output, another event)
    /// shows it sooner or decides it again.
    @Test func aScreenDecidedShownShowsOnlyWithTheNextFrameDrawn() {
        var gate = FirstShow()
        _ = gate.heard(.phase(.attached), outputs: 0)
        _ = gate.heard(.replay(safe: true), outputs: 0)
        for replayed in 1 ... 6 {
            #expect(gate.output(through: replayed) == .none && !gate.drawn(), "replay output \(replayed) or its frame showed the screen")
        }
        #expect(gate.waited(.settled, outputs: 6) == .wait(Look.Timing.firstShown, .settled), "a replay still arriving settled")
        #expect(gate.heard(.writerChanged("ada", yours: true), outputs: 6) == .wait(Look.Timing.redraw, .redraw))
        #expect(gate.output(through: 7) == .show)
        #expect(!gate.shown, "the screen showed as the redraw reached its model, before a frame of it was drawn")
        #expect(gate.waited(.redraw, outputs: 7) == .none && gate.waited(.settled, outputs: 7) == .none && gate.output(through: 8) == .none)
        #expect(gate.heard(.writerChanged("ada", yours: true), outputs: 8) == .none && gate.heard(.phase(.ended(.closed)), outputs: 8) == .none && !gate.shown)
        #expect(gate.drawn() && gate.shown)
        #expect(!gate.drawn() && gate.shown, "a later frame showed it again")

        var late = FirstShow()
        _ = late.heard(.phase(.attached), outputs: 0)
        #expect(late.heard(.writerChanged("ada", yours: true), outputs: 6) == .wait(Look.Timing.redraw, .redraw))
        #expect(late.waited(.redraw, outputs: 6) == .show && !late.shown && late.output(through: 7) == .none && late.drawn() && late.shown)
    }

    /// A session's counters and the waits a gate asked for, held by the test: nothing sleeps for real.
    @MainActor private final class Session {
        var outputs = 0
        var frames = 0
        private var waits: [(seconds: Double, resume: CheckedContinuation<Void, Never>)] = []

        func gate() -> FirstShowGate {
            FirstShowGate(outputs: { self.outputs }, wantsFrame: { self.frames += 1 }, wait: { duration in
                await withCheckedContinuation { self.waits.append((Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18, $0)) }
            })
        }

        /// How many waits are asked for and not yet over, once the tasks that ask have run.
        func pending() async -> [Double] {
            for _ in 0 ..< 20 { await Task.yield() }
            return waits.map(\.seconds)
        }

        /// Ends every wait asked for so far, and lets what follows run.
        func elapse() async {
            let over = waits
            waits = []
            over.forEach { $0.resume.resume() }
            for _ in 0 ..< 20 { await Task.yield() }
        }
    }

    /// The replay arrives and the keyboard is taken: the screen shows only after the redraw, and only with a frame drawn after it.
    @Test func aGateShowsTheScreenOnlyWithTheFrameAfterTheRedraw() async {
        let session = Session(), gate = session.gate()
        gate.begin()
        gate.heard(.phase(.attached))
        #expect(await session.pending() == [Look.Timing.firstShown])
        session.outputs = 5
        gate.heard(.replay(safe: true))
        gate.heard(.writerChanged("ada", yours: true))
        #expect(await session.pending() == [Look.Timing.firstShown, Look.Timing.redraw])
        #expect(!gate.drawn() && !gate.shown && session.frames == 0, "a frame of the replay showed the screen")
        session.outputs = 6
        gate.output()
        #expect(session.frames == 1 && !gate.shown, "the redraw asks for a frame, it is not the frame")
        #expect(gate.drawn() && gate.shown && !gate.drawn())
    }

    /// A program that never redraws shows its screen once the redraw's wait is over; a host that never says who holds the keyboard,
    /// once the session was quiet for the settle wait; and a replay still arriving makes it wait again.
    @Test func aGateFallsBackWhereTheProgramOrTheHostSaysNothing() async {
        let quiet = Session(), redrawless = quiet.gate()
        redrawless.begin()
        redrawless.heard(.phase(.attached))
        redrawless.heard(.writerChanged("ada", yours: true))
        _ = await quiet.pending()
        await quiet.elapse()
        #expect(quiet.frames == 1 && redrawless.drawn() && redrawless.shown, "the redraw never came")

        let silent = Session(), unsaid = silent.gate()
        unsaid.begin()
        unsaid.heard(.phase(.attached))
        silent.outputs = 3
        _ = await silent.pending()
        await silent.elapse()
        #expect(silent.frames == 0 && !unsaid.shown, "output arrived during the wait: it waits on")
        #expect(await silent.pending() == [Look.Timing.firstShown])
        await silent.elapse()
        #expect(silent.frames == 1 && unsaid.drawn() && unsaid.shown)
    }

    /// A session that ends while covered shows what it has; one that drops while covered keeps the cover until its replay is in,
    /// and a wait of an earlier attach does nothing after the gate began again.
    @Test func aGateShowsAnEndAndKeepsTheCoverThroughADrop() async {
        let ended = Session(), over = ended.gate()
        over.begin()
        over.heard(.phase(.ended(.closed)))
        #expect(ended.frames == 1 && over.drawn() && over.shown)

        let dropped = Session(), lost = dropped.gate()
        lost.begin()
        lost.heard(.phase(.attached))
        lost.heard(.phase(.reconnecting(attempt: 1)))
        #expect(dropped.frames == 0 && !lost.drawn() && !lost.shown)
        lost.heard(.phase(.attached))
        _ = await dropped.pending()
        lost.begin()
        await dropped.elapse()
        #expect(dropped.frames == 0 && !lost.shown, "an earlier attach's wait showed the screen")
    }

    /// Once shown, nothing covers it again: a reconnect's replay, its keyboard, an end.
    @Test func aShownGateStaysShown() async {
        let session = Session(), gate = session.gate()
        gate.begin()
        gate.heard(.writerChanged("grace", yours: false))
        #expect(gate.drawn() && gate.shown)
        gate.heard(.phase(.reconnecting(attempt: 1)))
        gate.heard(.phase(.attached))
        gate.heard(.writerChanged("ada", yours: true))
        session.outputs = 9
        gate.output()
        #expect(await session.pending().isEmpty && session.frames == 1 && !gate.drawn() && gate.shown)
    }
}
