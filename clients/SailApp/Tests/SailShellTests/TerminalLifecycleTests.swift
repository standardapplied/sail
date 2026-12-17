import SailDesign
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Testing

/// A terminal's life in its pane, as decisions with no view: when its screen first shows after its first attach, and whether it
/// says who holds its keyboard as it is parked and shown again.
@MainActor @Suite struct TerminalLifecycleTests {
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

    /// Out of sight nothing is said of the keyboard; seen again, a keyboard it held and let go of by parking is said only once the
    /// host says who holds it, so its own unpark says nothing; one it did not hold, or one the host already gave elsewhere, is said.
    @Test func theKeyboardIsSaidOnlyOnceSeenAndSettled() {
        var words = KeyboardWords()
        #expect(words.says)
        words.hidden(yours: true)
        #expect(!words.says && words.parked)
        words.writerChanged()
        #expect(!words.says, "a keyboard let go of by parking was said out of sight")
        words.shown(free: true)
        #expect(!words.says, "the keyboard its own unpark takes back was said")
        words.writerChanged()
        #expect(words.says)
        words.hidden(yours: true)
        words.shown(free: false)
        #expect(words.says, "a keyboard another took meanwhile was not said")
        words.hidden(yours: false)
        words.shown(free: true)
        #expect(words.says, "a keyboard it did not hold was not said")
        words.shown(free: true)
        words.hidden(yours: false)
        words.hidden(yours: true)
        words.shown(free: true)
        #expect(words.says, "a second hide changed what it held as it parked")
    }
}
