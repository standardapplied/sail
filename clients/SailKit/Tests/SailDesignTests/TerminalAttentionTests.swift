@testable import SailDesign
import SailVT
import Testing

/// Which terminals want the person, and why: what raises it, what stands over what, what takes it back, and what each says.
@Suite struct TerminalAttentionTests {
    static let start = ContinuousClock.now
    /// A time `seconds` after the tests' start.
    static func at(_ seconds: Double) -> ContinuousClock.Instant {
        start + .seconds(seconds)
    }

    /// Every way a program asks for the person raises it on a terminal they are not looking at, sounding and notifying.
    @Test(arguments: [
        (ScreenEvent.bell, TerminalAttention.Reason.bell), (.notification(title: "Build", body: "done"), .notification(title: "Build", body: "done")),
        (.status(.done, message: "Tests pass"), .done("Tests pass")), (.status(.error, message: ""), .failed("")),
        (.status(.blocked(.question), message: "Which branch?"), .blocked(.question, "Which branch?")), (.status(.blocked(nil), message: ""), .blocked(nil, "")),
    ])
    func eachWayAProgramAsksRaisesIt(_ event: ScreenEvent, _ reason: TerminalAttention.Reason) {
        var attentions = TerminalAttentions()
        let raised = TerminalAttention(reason, since: Self.at(0))
        #expect(attentions.heard(event, of: "a", watched: false, at: Self.at(0)) == .raised(raised, sounds: true, notifies: true))
        #expect(attentions["a"] == raised && attentions.count == 1 && attentions["b"] == nil)
    }

    /// The terminal the person is looking at raises nothing, whatever its program asks.
    @Test(arguments: [ScreenEvent.bell, .notification(title: "", body: "x"), .status(.done, message: ""), .status(.error, message: ""), .status(.blocked(.permission), message: "")])
    func theTerminalLookedAtRaisesNothing(_ event: ScreenEvent) {
        var attentions = TerminalAttentions()
        #expect(attentions.heard(event, of: "a", watched: true, at: Self.at(0)) == .none)
        #expect(attentions.count == 0)
    }

    /// What asks nothing of the person raises nothing: a title, a folder, a name, a shell's mark, a program at work or at rest.
    @Test(arguments: [ScreenEvent.title("x"), .workingDirectory("/"), .program("codex"), .shellMarked, .status(.working, message: ""), .status(.idle, message: ""), .status(.clear, message: "")])
    func whatAsksNothingRaisesNothing(_ event: ScreenEvent) {
        var attentions = TerminalAttentions()
        #expect(attentions.heard(event, of: "a", watched: false, at: Self.at(0)) == .none)
        #expect(attentions.count == 0)
    }

    /// It is kept until the terminal is shown, which clears it once; each terminal keeps its own.
    @Test func itIsKeptUntilTheTerminalIsShown() {
        var attentions = TerminalAttentions()
        _ = attentions.heard(.bell, of: "a", watched: false, at: Self.at(0))
        _ = attentions.heard(.status(.done, message: ""), of: "b", watched: false, at: Self.at(1))
        #expect(attentions.count == 2)
        #expect(attentions.shown("a") && !attentions.shown("a"))
        #expect(attentions["a"] == nil && attentions["b"]?.reason == .done("") && attentions.count == 1)
    }

    /// A stronger reason stands over a weaker one, and a weaker one is not heard: blocked over failed over done over a
    /// notification over a bell, where the two are not both the program's word of its work.
    @Test func aStrongerReasonStandsOverAWeakerOne() {
        var attentions = TerminalAttentions()
        _ = attentions.heard(.bell, of: "a", watched: false, at: Self.at(0))
        #expect(attentions.heard(.notification(title: "", body: "x"), of: "a", watched: false, at: Self.at(10)) == .raised(TerminalAttention(.notification(title: "", body: "x"), since: Self.at(10)), sounds: true, notifies: true))
        #expect(attentions.heard(.bell, of: "a", watched: false, at: Self.at(20)) == .none)
        #expect(attentions.heard(.status(.done, message: ""), of: "a", watched: false, at: Self.at(30)) != .none)
        #expect(attentions.heard(.notification(title: "", body: "y"), of: "a", watched: false, at: Self.at(40)) == .none)
        #expect(attentions["a"] == TerminalAttention(.done(""), since: Self.at(30)))
        #expect(attentions.heard(.status(.blocked(.auth), message: ""), of: "a", watched: false, at: Self.at(50)) != .none)
        #expect(attentions.heard(.bell, of: "a", watched: false, at: Self.at(60)) == .none)
        #expect(attentions["a"]?.reason == .blocked(.auth, ""))
    }

    /// The program's word of its own work is one record: its next report stands over its last, a weaker one too (it asked, was
    /// answered elsewhere, and finished).
    @Test func theProgramsNextReportStandsOverItsLast() {
        var attentions = TerminalAttentions()
        _ = attentions.heard(.status(.blocked(.question), message: ""), of: "a", watched: false, at: Self.at(0))
        #expect(attentions.heard(.status(.done, message: ""), of: "a", watched: false, at: Self.at(10)) == .raised(TerminalAttention(.done(""), since: Self.at(10)), sounds: true, notifies: true))
        #expect(attentions.heard(.status(.error, message: ""), of: "a", watched: false, at: Self.at(20)) != .none)
        #expect(attentions["a"]?.reason == .failed(""))
    }

    /// An equal reason takes the last one's place and its time; within two seconds of the last it makes no sound, and notifies
    /// only where it says something new; after them it sounds again.
    @Test func anEqualReasonRefreshesItAndSoundsOnlyOnceAWhile() {
        var attentions = TerminalAttentions()
        _ = attentions.heard(.bell, of: "a", watched: false, at: Self.at(0))
        #expect(attentions.heard(.bell, of: "a", watched: false, at: Self.at(1)) == .raised(TerminalAttention(.bell, since: Self.at(1)), sounds: false, notifies: false))
        #expect(attentions.heard(.bell, of: "a", watched: false, at: Self.at(2.5)) == .raised(TerminalAttention(.bell, since: Self.at(2.5)), sounds: false, notifies: false), "a bell every second sounded again")
        #expect(attentions.heard(.bell, of: "a", watched: false, at: Self.at(4.5)) == .raised(TerminalAttention(.bell, since: Self.at(4.5)), sounds: true, notifies: true))
        let note = TerminalAttention(.notification(title: "", body: "x"), since: Self.at(5))
        #expect(attentions.heard(.notification(title: "", body: "x"), of: "a", watched: false, at: Self.at(5)) == .raised(note, sounds: false, notifies: true), "a bell and the notification after it sounded twice")
        #expect(attentions.heard(.bell, of: "b", watched: false, at: Self.at(5)) == .raised(TerminalAttention(.bell, since: Self.at(5)), sounds: true, notifies: true), "another terminal's bell was hushed")
    }

    /// A program that finished or failed and then rests at its prompt still wants the person; resting takes back only a block.
    @Test func restingTakesBackABlockAndNeverThatItFinishedOrFailed() {
        var attentions = TerminalAttentions()
        for (terminal, event) in [("blocked", ScreenEvent.status(.blocked(.question), message: "")), ("done", .status(.done, message: "")), ("failed", .status(.error, message: ""))] {
            _ = attentions.heard(event, of: terminal, watched: false, at: Self.at(0))
        }
        #expect(attentions.heard(.status(.idle, message: ""), of: "blocked", watched: false, at: Self.at(1)) == .cleared)
        #expect(attentions.heard(.status(.idle, message: ""), of: "done", watched: false, at: Self.at(1)) == .none)
        #expect(attentions.heard(.status(.idle, message: ""), of: "failed", watched: true, at: Self.at(1)) == .none)
        #expect(attentions.wanting.keys.sorted() == ["done", "failed"])
    }

    /// The program saying it works again or cleared its record takes back what it said of its work, looked at or not; never a
    /// bell or a notification.
    @Test(arguments: [ProgramState.working, .clear])
    func theProgramTakesBackItsOwnWordOnly(_ state: ProgramState) {
        var attentions = TerminalAttentions()
        for (terminal, event) in [("blocked", ScreenEvent.status(.blocked(.question), message: "")), ("done", .status(.done, message: "")), ("failed", .status(.error, message: "")), ("bell", .bell), ("note", .notification(title: "a", body: ""))] {
            _ = attentions.heard(event, of: terminal, watched: false, at: Self.at(0))
        }
        #expect(attentions.heard(.status(state, message: ""), of: "blocked", watched: false, at: Self.at(1)) == .cleared)
        #expect(attentions.heard(.status(state, message: ""), of: "done", watched: true, at: Self.at(1)) == .cleared)
        #expect(attentions.heard(.status(state, message: ""), of: "failed", watched: false, at: Self.at(1)) == .cleared)
        #expect(attentions.heard(.status(state, message: ""), of: "bell", watched: false, at: Self.at(1)) == .none)
        #expect(attentions.heard(.status(state, message: ""), of: "note", watched: false, at: Self.at(1)) == .none)
        #expect(attentions.wanting.keys.sorted() == ["bell", "note"])
    }

    /// A program that asks, takes it back and asks again within two seconds sounds once; shown in between, it sounds again.
    @Test func askingAgainSoonAfterATakeBackMakesNoSecondSound() {
        var attentions = TerminalAttentions()
        let blocked = ScreenEvent.status(.blocked(.question), message: "")
        _ = attentions.heard(blocked, of: "a", watched: false, at: Self.at(0))
        #expect(attentions.heard(.status(.working, message: ""), of: "a", watched: false, at: Self.at(0.5)) == .cleared)
        #expect(attentions.heard(blocked, of: "a", watched: false, at: Self.at(1)) == .raised(TerminalAttention(.blocked(.question, ""), since: Self.at(1)), sounds: false, notifies: true))
        attentions.shown("a")
        #expect(attentions.heard(blocked, of: "a", watched: false, at: Self.at(1.5)) == .raised(TerminalAttention(.blocked(.question, ""), since: Self.at(1.5)), sounds: true, notifies: true))
    }

    /// What a row says of each reason, and what a notification says under the terminal's title.
    @Test(arguments: [
        (TerminalAttention.Reason.bell, "Wants you", "Wants you"), (.notification(title: "Build", body: "done in 3s"), "Build", "Build: done in 3s"),
        (.notification(title: "", body: "Build finished"), "Build finished", "Build finished"), (.notification(title: "Build", body: ""), "Build", "Build"),
        (.notification(title: "", body: ""), "Wants you", "Wants you"), (.notification(title: "A title longer than a row holds", body: ""), "A title longer th…", "A title longer than a row holds"),
        (.done(""), "Finished", "Finished"), (.done("All 212 tests pass"), "Finished", "All 212 tests pass"), (.failed(""), "Failed", "Failed"),
        (.blocked(.question, "Which branch?"), "Asked a question", "Which branch?"), (.blocked(.permission, ""), "Needs permission", "Needs permission"),
        (.blocked(.auth, ""), "Needs sign-in", "Needs sign-in"), (.blocked(nil, ""), "Needs you", "Needs you"),
    ])
    func whatEachReasonSays(_ reason: TerminalAttention.Reason, _ row: String, _ notice: String) {
        let attention = TerminalAttention(reason, since: Self.at(0))
        #expect(attention.said == row && attention.message == notice)
        #expect(attention.said.count <= TerminalAttention.rowWords)
    }

    /// Work that failed leads with the failed glyph; every other reason with the one strong mark, `Needs you`.
    @Test func itsGlyphIsNeedsYouOrFailed() {
        #expect(TerminalAttention(.failed(""), since: Self.at(0)).status == Status(.failed, said: "Failed"))
        for reason in [TerminalAttention.Reason.bell, .notification(title: "", body: ""), .done(""), .blocked(nil, "")] {
            #expect(TerminalAttention(reason, since: Self.at(0)).status == Status(.needsYou, said: "Needs you"))
        }
    }

    /// A program's words are made plain before they are kept: one line, no control or invisible formatting character, single
    /// spaces, cut with an ellipsis.
    @Test func aProgramsWordsAreMadePlain() {
        #expect(TerminalAttention.plain("  Build\n\tdone \u{202e}now\u{200b} ", most: 40) == "Build done now")
        #expect(TerminalAttention.plain("a\u{200D}b\u{200C}c", most: 40) == "a\u{200D}b\u{200C}c", "a joiner was dropped")
        #expect(TerminalAttention.plain("abcdef", most: 4) == "abc…" && TerminalAttention.plain("abcd", most: 4) == "abcd" && TerminalAttention.plain("", most: 4) == "")
        var attentions = TerminalAttentions()
        _ = attentions.heard(.notification(title: "Dep\u{202e}loy", body: String(repeating: "x", count: 400)), of: "a", watched: false, at: Self.at(0))
        guard case let .notification(title, body)? = attentions["a"]?.reason else {
            Issue.record("no notification was kept")
            return
        }
        #expect(title == "Deploy" && body.count == TerminalAttention.noticeWords && body.hasSuffix("…"))
    }

    /// How many want the person, as the rail says it.
    @Test func theCountIsSaidInNumbers() {
        #expect(AttentionWords.want(1) == "1 wants you" && AttentionWords.want(3) == "3 want you")
    }
}
