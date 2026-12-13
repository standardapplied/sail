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

    /// Only a thread's owner gets its terminal and its files, beside the conversation; everyone else its conversation alone, and
    /// so nothing to open beside it. Before the thread has a computer, the header says why each does nothing.
    @Test func onlyTheOwnerGetsTheTerminalAndTheFiles() {
        #expect(ThreadPart.offered(owner: true) == [.conversation, .terminal, .files])
        #expect(ThreadPart.offered(owner: false) == [.conversation])
        #expect(ThreadPart.allCases.map(\.said) == ["Conversation", "Terminal", "Files"])
        #expect(ThreadHeaderFacts(title: "t", parts: ThreadPart.offered(owner: true)).beside == [.terminal, .files])
        #expect(ThreadHeaderFacts(title: "t", parts: ThreadPart.offered(owner: false)).beside.isEmpty)
        #expect(ThreadWords.noComputer(.terminal) == "Terminal: no computer yet" && ThreadWords.noComputer(.files) == "Files: no computer yet")
        #expect(ThreadPartsOff.noComputer.said(.files) == "Files: no computer yet")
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
        for facts: MessageFacts in [.said(by: grace, at: "10:42", text: "a", grouped: false), .mine(text: "a", sending: .sent), .new, .line("a"), .steps(.init(count: 1, worked: 1))] {
            #expect(MessageRowMeasure.above(facts) == ConversationMeasure.gap, "\(facts)")
        }
        #expect(MessageFacts.Sending.pending.dimmed && MessageFacts.Sending.failed("no").dimmed && !MessageFacts.Sending.sent.dimmed)
        #expect(MessageFacts.Sending.unconfirmed.dimmed && MessageFacts.Sending.unconfirmed.why == "Not known whether it was sent.")
        #expect(MessageFacts.Sending.failed("no").why == "no" && MessageFacts.Sending.pending.why == nil && MessageFacts.Sending.sent.why == nil)
    }

    /// The header's measures are the channel's header's, its glyph the status glyph's side, its lock a button's mark and its
    /// buttons small.
    @Test func theHeadersMeasuresAreTheChannelHeaders() {
        #expect(ThreadHeaderMeasure.height == Look.Size.bar && ThreadHeaderMeasure.leading == ChannelHeaderMeasure.leading && ThreadHeaderMeasure.trailing == ChannelHeaderMeasure.trailing)
        #expect(ThreadHeaderMeasure.titleLeast == ChannelHeaderMeasure.nameLeast && ThreadHeaderMeasure.lock == ButtonSize.mark && ThreadHeaderMeasure.control == ButtonSize.small)
        #expect(ThreadHeaderMeasure.glyph == StatusGlyph.side && ThreadHeaderMeasure.title == ChannelHeaderMeasure.title)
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
