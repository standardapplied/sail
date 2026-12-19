import AppKit
import QuartzCore
import SailControls
import SailDesign
import SailRenderer
@testable import SailShell
import SailTerminal
import SailTerminalView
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
        words.writerChanged(free: true, yours: false)
        #expect(!words.says, "a keyboard let go of by parking was said out of sight")
        words.shown(elsewhere: false)
        #expect(!words.says, "the keyboard its own unpark takes back was said")
        words.writerChanged(free: false, yours: true)
        #expect(words.says)
        words.hidden(yours: true)
        words.writerChanged(free: true, yours: false)
        words.writerChanged(free: false, yours: false)
        words.shown(elsewhere: true)
        #expect(words.says, "a keyboard another took meanwhile was not said")
        words.hidden(yours: false)
        words.shown(elsewhere: false)
        #expect(words.says, "a keyboard it did not hold was not said")
        words.shown(elsewhere: false)
        words.hidden(yours: false)
        words.hidden(yours: true)
        words.shown(elsewhere: false)
        #expect(words.says, "a second hide changed what it held as it parked")
    }

    /// The hosted runner's flash (17 Dec): a pane shown again before it heard its park's release hears that release, a free
    /// keyboard, after it is shown, and the keyboard given back after that. The release is not said; the give-back settles it. A
    /// keyboard the host never gives back is said once the wait ends; one another device took is said as it comes.
    @Test func aParksReleaseHeardAfterThePaneIsShownAgainIsNotSaid() {
        var words = KeyboardWords()
        words.hidden(yours: true)
        words.shown(elsewhere: false)
        #expect(!words.says && words.awaiting, "a pane shown before its park's release arrived said the keyboard")
        words.writerChanged(free: true, yours: false)
        #expect(!words.says, "the park's release, heard late, was said as No one holds the keyboard")
        words.writerChanged(free: false, yours: true)
        #expect(words.says && !words.awaiting)

        var never = KeyboardWords()
        never.hidden(yours: true)
        never.shown(elsewhere: false)
        never.writerChanged(free: true, yours: false)
        let settled = never.settle(never.waits)
        #expect(settled && never.says, "a keyboard the host never gave back stayed unsaid past the wait")

        var taken = KeyboardWords()
        taken.hidden(yours: true)
        taken.shown(elsewhere: false)
        taken.writerChanged(free: false, yours: false)
        #expect(taken.says, "a keyboard another device took was not said")
    }

    /// The hosted runner's flash (18 Dec): a pane shown, hidden and shown again faster than its host answers. Hidden before the
    /// keyboard its unpark asked for came back, that keyboard is the pane's still: it and the second park's release arrive later,
    /// the release not said, the earlier give-back not taken for the last one, whether they arrive before the pane is shown once
    /// more or after, or every answer after every switch. Someone else taking it meanwhile is said at once.
    @Test func aPaneHiddenAgainBeforeItsKeyboardCameBackStillWaitsForItShownOnceMore() {
        var words = KeyboardWords()
        words.hidden(yours: true)
        words.writerChanged(free: true, yours: false)
        words.shown(elsewhere: false)
        words.hidden(yours: false)
        words.writerChanged(free: false, yours: true)
        words.writerChanged(free: true, yours: false)
        words.shown(elsewhere: false)
        #expect(!words.says && words.awaiting, "a keyboard on its way back as the pane was hidden again was said free once shown")
        words.writerChanged(free: false, yours: true)
        #expect(words.says)

        var late = KeyboardWords()
        late.hidden(yours: true)
        late.writerChanged(free: true, yours: false)
        late.shown(elsewhere: false)
        late.hidden(yours: false)
        late.shown(elsewhere: false)
        late.writerChanged(free: false, yours: true)
        #expect(!late.says, "the keyboard given back for an earlier unpark ended the wait, its park's release still to come")
        late.writerChanged(free: true, yours: false)
        #expect(!late.says, "the second park's release was said as No one holds the keyboard")
        late.writerChanged(free: false, yours: true)
        #expect(late.says)

        var ahead = KeyboardWords()
        ahead.hidden(yours: true)
        ahead.shown(elsewhere: false)
        ahead.hidden(yours: true)
        ahead.shown(elsewhere: false)
        for (free, yours) in [(true, false), (false, true), (true, false)] {
            ahead.writerChanged(free: free, yours: yours)
            #expect(!ahead.says, "an answer to an earlier switch ended the wait")
        }
        ahead.writerChanged(free: false, yours: true)
        #expect(ahead.says)

        var taken = KeyboardWords()
        taken.hidden(yours: true)
        taken.shown(elsewhere: false)
        taken.hidden(yours: true)
        taken.shown(elsewhere: false)
        taken.writerChanged(free: true, yours: false)
        taken.writerChanged(free: false, yours: false)
        #expect(taken.says, "a keyboard someone else took between the switches was not said")
    }

    /// A wait's end settles its own wait only: a pane hidden and shown again since waits anew, and the earlier wait's end, late,
    /// does not cut that short. A new connection owes no release of the last one's, so its keyboard given back ends the wait.
    @Test func anEarlierWaitsEndSettlesNoLaterWait() {
        var words = KeyboardWords()
        words.hidden(yours: true)
        words.shown(elsewhere: false)
        let first = words.waits
        words.hidden(yours: false)
        words.shown(elsewhere: false)
        let early = words.settle(first)
        #expect(!early && !words.says, "an earlier wait's end said the keyboard this wait is for")
        let settled = words.settle(words.waits)
        #expect(settled && words.says)
        let twice = words.settle(words.waits)
        #expect(!twice, "a wait settled twice")

        var again = KeyboardWords()
        again.hidden(yours: true)
        again.shown(elsewhere: false)
        again.attached()
        again.writerChanged(free: false, yours: true)
        #expect(again.says, "a release owed on a connection gone kept the pane waiting")
    }

    /// A first attach's loader, by a test clock: its ground alone for 150 ms, so an attach ready sooner lifts it at once having said
    /// nothing; then `connecting to` its place, and at 3 s what it waits on; the screen shown fades it out over 120 ms, and it says
    /// nothing after, whatever wait ends late.
    @Test func theLoaderSaysNothingFor150MsThenWhereItConnectsThenWhatItWaitsOnAt3s() {
        var loader = AttachLoader(to: "acme · try")
        var clock = 0.0
        #expect(loader.lines.isEmpty && !loader.said && loader.nextWait == 0.15, "the loader said something before its delay")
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

        var fast = AttachLoader(to: nil)
        #expect(fast.reveal() == .atOnce && !fast.said && fast.lines.isEmpty, "an attach ready within 150 ms did not lift the cover at once")
        var mac = AttachLoader(to: nil)
        mac.waited()
        #expect(mac.lines == ["connecting to this Mac's terminals"] && mac.reveal() == .fade(0.12))
    }

    /// The loader's dots, as its specimen types them: one more every 200 ms, all three until 1000 ms, none for the last 200, again
    /// every 1.2 s; the moments Core Animation steps them at are the same.
    @Test func theDotsAreTypedOneEvery200MsAndClearedEveryPulse() {
        let typed = stride(from: 0.0, to: 2.4, by: 0.1).map { TypedDots.typed(at: $0) }
        #expect(typed == [0, 0, 1, 1, 2, 2, 3, 3, 3, 3, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 3, 3, 0, 0])
        #expect(TypedDots.steps.map(\.typed) == [0, 1, 2, 3, 0] && TypedDots.steps.map { ($0.at * 1200).rounded() } == [0, 200, 400, 600, 1000])
    }

    /// The reconnecting card types its dots after its words, its mark gone, saying and offering what it did; out of a window, or
    /// with motion reduced, the dots stand typed and nothing moves; stood down, every loop stops.
    @Test func theReconnectingCardTypesItsDotsAfterItsWordsAndStandsStillWhenMotionIsReduced() {
        let card = Card(look: .light, motion: Motion(reduced: true))
        card.show("Reconnecting to acme · try", typing: true, button: "Reconnect now")
        #expect(card.shown == "Reconnecting to acme · try" && card.offers == ["Reconnect now"] && !card.working)
        #expect(card.said.string == "Reconnecting to acme · try..." && card.typingDots == (true, false), "the card's dots were not held after its words, or moved")
        card.show("Reconnecting to this Mac's terminals", working: true)
        #expect(card.typingDots == (false, false) && card.working && card.said.string == "Reconnecting to this Mac's terminals")

        let dots = (0 ..< TypedDots.count).map { _ in CALayer() }, cursor = CALayer()
        TypedDots.run(dots, cursor: cursor, cell: 9, on: true)
        #expect((dots + [cursor]).allSatisfy(TypedDots.running))
        let typing = (dots + [cursor]).flatMap { layer in (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) as? CAKeyframeAnimation } }
        #expect(typing.count == TypedDots.count + 1 && typing.allSatisfy { $0.calculationMode == .discrete && $0.keyTimes?.count == ($0.values?.count ?? 0) + 1 }, "a discrete step had as many values as key times")
        TypedDots.run(dots, cursor: cursor, cell: 9, on: false)
        #expect(!(dots + [cursor]).contains(where: TypedDots.running), "a loop ran on with the loader gone or motion reduced")
    }

    /// A pane's two washes apart in meaning: the lost one (reconnecting) is never hit, so a click reaches what is under it; the
    /// split one, given its terminal, takes the click that focuses it. Each says whether it washes from the moment it is told.
    @Test func theLostWashIsNeverHitAndTheSplitWashTakesTheFocusingClick() throws {
        let lost = GroundWash(frame: NSRect(x: 0, y: 0, width: 100, height: 100)), split = GroundWash(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let terminal = try TerminalView(fonts: try TerminalFonts(directory: LookTests.fonts))
        split.terminal = terminal
        lost.show(true, fading: false)
        split.show(true, fading: false)
        #expect(lost.washing && split.washing && lost.hitTest(NSPoint(x: 50, y: 50)) == nil)
        #expect(split.hitTest(NSPoint(x: 50, y: 50)) === split, "the split wash let the focusing click through")
        lost.show(false, fading: false)
        #expect(!lost.washing && lost.isHidden)
    }
}
