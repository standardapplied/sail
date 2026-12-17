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
    /// there is; and nothing before shows it, nor hides it again after.
    @Test func aPanesScreenFirstShowsOnceItsReplayAndRedrawAreDone() {
        var gate = FirstShow()
        #expect(gate.heard(.phase(.connecting), outputs: 0) == .none && gate.heard(.phase(.attached), outputs: 0) == .wait(Look.Timing.firstShown, .settled))
        #expect(gate.heard(.replay(safe: true), outputs: 0) == .none && gate.heard(.resized(TerminalSize(columns: 56, rows: 24)), outputs: 0) == .none)
        #expect(gate.output(through: 2) == .none && !gate.shown, "the replay's output showed the screen")
        #expect(gate.heard(.writerChanged("ada", yours: true), outputs: 3) == .wait(Look.Timing.redraw, .redraw) && !gate.shown)
        #expect(gate.output(through: 3) == .none, "a replay output told late showed the screen")
        #expect(gate.output(through: 4) == .show && gate.shown)
        #expect(gate.heard(.phase(.reconnecting(attempt: 1)), outputs: 0) == .none && gate.output(through: 9) == .none && gate.waited(.redraw, outputs: 9) == .none && gate.shown)

        var watching = FirstShow()
        #expect(watching.heard(.writerChanged("grace", yours: false), outputs: 0) == .show)
        var quiet = FirstShow()
        #expect(quiet.heard(.writerChanged("ada", yours: true), outputs: 3) == .wait(Look.Timing.redraw, .redraw) && quiet.waited(.settled, outputs: 3) == .none && quiet.waited(.redraw, outputs: 3) == .show)
        var ended = FirstShow()
        #expect(ended.heard(.phase(.ended(.closed)), outputs: 0) == .show)
        var unsaid = FirstShow()
        #expect(unsaid.heard(.phase(.attached), outputs: 0) == .wait(Look.Timing.firstShown, .settled) && unsaid.waited(.settled, outputs: 4) == .wait(Look.Timing.firstShown, .settled) && unsaid.waited(.settled, outputs: 4) == .show && unsaid.waited(.settled, outputs: 4) == .none)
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
