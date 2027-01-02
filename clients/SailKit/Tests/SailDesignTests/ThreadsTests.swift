import Foundation
import SailAPI
import SailDesign
import Testing

/// A thread's words, parts and rows' facts, as its header and its conversation read them.
@Suite struct ThreadsTests {
    /// An agent's folded work says how long it worked in the units an age is said in (``Ago/span(_:)``)
    /// and how many steps it took, one step said as one.
    @Test func foldedWorkSaysHowLongAndHowManySteps() {
        #expect(ThreadWords.worked(steps: 14, seconds: 372) == "Worked for 6 min, 14 steps")
        #expect(ThreadWords.worked(steps: 1, seconds: 39.9) == "Worked for 39 s, 1 step")
        #expect(ThreadWords.worked(steps: 3, seconds: 3600) == "Worked for 1 h, 3 steps")
        #expect(ThreadWords.worked(steps: 3, seconds: 3780) == "Worked for 1 h, 3 steps")
        #expect(ThreadWords.worked(steps: 3, seconds: 200_000) == "Worked for 2 d, 3 steps")
        #expect(ThreadWords.worked(steps: 2, seconds: -4) == "Worked for 0 s, 2 steps")
        #expect(MessageFacts.Steps(count: 14, worked: 372).said == "Worked for 6 min, 14 steps")
    }

    /// A title is said without the Markdown marks the server leaves in one it made from a message's first line; a character that
    /// marks nothing stays, a title that is only marks is said as written, and one with no words is untitled.
    @Test(arguments: [
        ("**Morning briefing (Dec 30):** Nothing urgent", "Morning briefing (Dec 30): Nothing urgent"), ("Fix the *flaky* upload _test_", "Fix the flaky upload test"),
        ("Run `swift test` twice", "Run swift test twice"), ("Read [the plan](https://example.com/plan) first", "Read the plan first"),
        ("~~old~~ new plan", "old new plan"), ("2*3 is six", "2*3 is six"), ("2 * 3 * 4 = 24", "2 * 3 * 4 = 24"), ("Lint *.swift and *.json", "Lint *.swift and *.json"), ("snake_case_name", "snake_case_name"),
        ("**Unclosed briefing", "**Unclosed briefing"), ("***", "***"), ("**", "**"), ("` `", "` `"), ("[](https://example.com)", "[](https://example.com)"),
        ("Fix the flaky upload test", "Fix the flaky upload test"), ("", "Untitled thread"), ("  \n", "Untitled thread"),
    ])
    func aTitleIsSaidWithoutItsMarkdownMarks(title: String, said: String) {
        #expect(ThreadWords.title(title) == said)
    }

    /// A session in a thread's computer is said by the harness it runs, by the kit's name for it (an unknown one by its id), or as
    /// a shell, and how long ago it was opened, as a list's row says an age; never by its name.
    @Test func aSessionIsSaidByItsHarnessOrAsAShellAndItsAge() {
        let opened = Date(timeIntervalSince1970: 1_796_626_088.014)
        func session(_ harness: String?) -> ThreadSession {
            ThreadSession(
                name: "app-90ee3572", opener: "udaychandra", attached: 0, createdAt: opened, command: ["claude", "--permission-mode", "bypassPermissions"],
                agent: harness.map { RunnerAgent(harness: $0, display: "Claude Code", mode: "bypassPermissions", login: "inside") }
            )
        }
        #expect(ThreadWords.session(session("claude-code"), now: opened.addingTimeInterval(3 * 3600 + 59)) == "Claude Code · 3 h")
        #expect(ThreadWords.session(session("antigravity"), now: opened.addingTimeInterval(125)) == "Antigravity · 2 min")
        #expect(ThreadWords.session(session("aider"), now: opened.addingTimeInterval(2 * 86_400)) == "aider · 2 d")
        #expect(ThreadWords.session(session(nil), now: opened.addingTimeInterval(0.5)) == "Shell · now")
        #expect(ThreadWords.session(session(nil), now: opened.addingTimeInterval(-30)) == "Shell · now")
        #expect(ThreadWords.session(session("claude-code")) == "Claude Code" && ThreadWords.session(session(nil)) == "Shell")
    }

    /// A session its owner titled is said by its title, what it runs said apart.
    @Test func aTitledSessionIsSaidByItsTitle() {
        let titled = ThreadSession(name: "app-shell", opener: "sam", attached: 0, createdAt: .distantPast, command: ["bash", "-l"], title: "API server")
        #expect(ThreadWords.session(titled) == "API server" && ThreadWords.runs(titled) == "Shell")
    }

    /// How an ask was answered, in one sentence of who and what: the chat card's words, a plan's its
    /// own, a denial's words after it, a question's answers by their questions in order.
    @Test func anAnsweredAskIsOneSentence() {
        #expect(ThreadWords.answered(by: "Ada", .known(.allow), plan: false) == "Ada allowed it.")
        #expect(ThreadWords.answered(by: "Ada", .known(.allowAlways), plan: false) == "Ada always allowed it.")
        #expect(ThreadWords.answered(by: "Ada", .known(.deny), plan: false, message: "use the staging bucket") == "Ada did not allow it: use the staging bucket.")
        #expect(ThreadWords.answered(by: "Ada", .known(.allow), plan: true) == "Ada approved the plan.")
        #expect(ThreadWords.answered(by: "Ada", .known(.deny), plan: true) == "Ada kept it planning.")
        let answers = JSONValue.object(["Region?": .object(["chosen": .array([.string("eu-west-1")])]), "Name?": .object(["own": .string("assets")])])
        #expect(ThreadWords.answered(by: "Ada", .known(.answer), plan: false, answers: answers) == "Ada answered: assets · eu-west-1.")
        #expect(ThreadWords.answered(by: "Ada", .unknown("later"), plan: false) == "Ada answered.")
    }

    /// Only a thread's owner gets its terminal and its files, as drawers beside the conversation; everyone else its conversation
    /// alone, and so no drawer. While Sail no longer asks the server, the band says why each does nothing; a thread with no computer
    /// yet opens them (its drawer offers Start sandbox), so that is no reason. Each drawer drags within its own width; the
    /// conversation within none.
    @Test func onlyTheOwnerGetsTheTerminalAndTheFiles() {
        #expect(ThreadPart.offered(owner: true) == [.conversation, .terminal, .files])
        #expect(ThreadPart.offered(owner: false) == [.conversation])
        #expect(ThreadPart.allCases.map(\.said) == ["Conversation", "Terminal", "Files"])
        #expect(ThreadHeaderFacts(title: "t", parts: ThreadPart.offered(owner: true)).drawers == [.terminal, .files])
        #expect(ThreadHeaderFacts(title: "t", parts: ThreadPart.offered(owner: false)).drawers.isEmpty)
        #expect(ThreadPart.conversation.drawer == nil && ThreadPart.files.drawer == ThreadDrawers.files && ThreadPart.terminal.drawer == ThreadDrawers.terminal)
        #expect(ThreadPartsOff.notConnected(ChannelConnection.signedOut.said).said(.terminal) == "Terminal: signed out")
        #expect(ThreadPartsOff.notConnected(ChannelConnection.needsUpdate.said).said(.files) == "Files: update Sail")
        #expect(ThreadPartsOff.notConnected(nil).said(.terminal) == "Terminal: not connected")
    }

    /// A message under one of its author's stands a block's gap under it; every other row a row's
    /// gap; the person's own message is dimmed until the server has it.
    @Test func aGroupedMessageStandsNearerAndAPendingOneIsDimmed() {
        let grace = MessageFacts.Author("Grace")
        #expect(MessageRowMeasure.above(.said(by: grace, at: "10:42", text: "a", grouped: true)) == ConversationMeasure.blockGap)
        #expect(MessageRowMeasure.above(.speaking(by: "Claude", text: "a", grouped: true)) == ConversationMeasure.blockGap)
        #expect(MessageRowMeasure.above(.mine(by: "Ada", at: "10:43", text: "a", sending: .sent, grouped: true)) == ConversationMeasure.blockGap)
        for facts: MessageFacts in [.said(by: grace, at: "10:42", text: "a", grouped: false), .mine(by: "Ada", at: "10:43", text: "a", sending: .sent, grouped: false), .new, .line("a"), .steps(.init(count: 1, worked: 1))] {
            #expect(MessageRowMeasure.above(facts) == ConversationMeasure.gap, "\(facts)")
        }
        #expect(MessageFacts.Sending.pending.dimmed && MessageFacts.Sending.failed("no").dimmed && !MessageFacts.Sending.sent.dimmed)
        #expect(MessageFacts.Sending.unconfirmed.dimmed && MessageFacts.Sending.unconfirmed.why == "Not known whether it was sent.")
        #expect(MessageFacts.Sending.failed("no").why == "no" && MessageFacts.Sending.pending.why == nil && MessageFacts.Sending.sent.why == nil)
    }

    /// The header line's measures are the channel's header's bar and edges, its words small, its glyph the status glyph's side, its
    /// lock a button's mark; a drawer's header's buttons are small, its name the label style strong.
    @Test func theHeadersMeasuresAreTheChannelHeaders() {
        #expect(ThreadHeaderMeasure.height == Look.Size.bar && ThreadHeaderMeasure.leading == ChannelHeaderMeasure.leading && ThreadHeaderMeasure.trailing == ChannelHeaderMeasure.trailing)
        #expect(ThreadHeaderMeasure.words == .small && ThreadHeaderMeasure.lock == ButtonSize.mark && ThreadHeaderMeasure.control == ButtonSize.small)
        #expect(ThreadHeaderMeasure.glyph == StatusGlyph.side && ThreadHeaderMeasure.name == TextStyle<TextFace.Sans>.label.weighted(.semibold))
    }

    /// The lock's every straight line is on an odd number of sevenths of six units, so a 14 pt mark
    /// draws it on a pixel's middle at one pixel a point and on whole pixels at two.
    @Test func theLocksStraightLinesAreCrispAtAMarksSize() {
        let unit = 6.0 / 7
        for stroke in LineIcon.lock.strokes {
            guard case let .lines(points, _) = stroke else { continue }
            for (one, two) in zip(points, points.dropFirst()) {
                let along = one.x == two.x ? one.x : one.y
                #expect(one.x == two.x || one.y == two.y, "\(one) to \(two) is not straight")
                let steps = (along / unit).rounded()
                #expect(abs(along / unit - steps) < 1e-9 && Int(steps) % 2 == 1, "\(along) is \(along / unit) sevenths")
            }
        }
        #expect(!LineIcon.lock.mirrors)
    }
}
