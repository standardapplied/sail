import Foundation
import SailAPI
import SailChat
import SailDesign
@testable import SailPanels
import Testing

/// What a row of an agent's ask offers to answer it with: the words its card gives the buttons, only where the choices are few and
/// short, and nothing while a write of the item is under way.
@MainActor
@Suite struct InboxAnswersTests {
    private func options(_ names: [String]) -> [Open<ChatDecision>] {
        names.map { Open<ChatDecision>(rawValue: $0) }
    }

    private func row(_ kind: InboxKind?, _ names: [String]?, pending: Bool = false) -> InboxRowFacts {
        let line = InboxLine(kind: kind, thread: "Stamp release", text: "Write the date", channel: "app", snoozed: nil, time: "2 min")
        return InboxRowFacts(
            id: "i1", channel: "c1", thread: "t1", kind: kind, line: line, snoozes: Snooze.allCases, pending: pending,
            answers: InboxAnswer.offered(kind: kind, options: names.map(options))
        )
    }

    @Test func anApprovalOffersTheWordsOfItsCard() {
        let answers = row(.approval, ["allow", "deny"]).answers
        #expect(answers.map(\.title) == [ChatWords.allow, ChatWords.dontAllow])
        #expect(answers.map(\.answer) == [.allow, .deny(nil)])
        #expect(answers.map(\.id) == ["allow", "deny"])
        #expect(row(.ask, ["allow", "allow_always", "deny"]).answers.map(\.title) == [ChatWords.allow, ChatWords.alwaysAllow, ChatWords.dontAllow])
    }

    @Test(arguments: [["allow"], ["answer"], ["allow", "answer"], ["allow", "maybe"], ["allow", "allow_always", "deny", "answer"]])
    func choicesThatAreNotFewAndPlainAreAnsweredInTheThread(_ names: [String]) {
        #expect(row(.approval, names).answers.isEmpty)
    }

    @Test func onlyAnAskOrAnApprovalWithChoicesIsAnswered() {
        #expect(row(.mention, ["allow", "deny"]).answers.isEmpty)
        #expect(row(.review, ["allow", "deny"]).answers.isEmpty)
        #expect(row(.approval, nil).answers.isEmpty)
        #expect(row(nil, ["allow", "deny"]).answers.isEmpty)
    }

    /// Under way, no answer is offered, yet the row still holds them, for a row that keeps its buttons in place through the write.
    @Test func aRowWithAWriteUnderWayOffersNoAnswer() {
        #expect(row(.approval, ["allow", "deny"], pending: true).answers.isEmpty)
        #expect(row(.approval, ["allow", "deny"], pending: true).offeredAnswers.map(\.decision) == [.allow, .deny])
        #expect(row(.approval, ["allow", "deny"]).offeredAnswers == row(.approval, ["allow", "deny"]).answers)
    }

    @Test func answersDoNotJoinTheActsTheMacShows() {
        #expect(row(.approval, ["allow", "deny"]).acts == Snooze.allCases.map(InboxAct.snooze))
    }

    @Test func theModelDoesNothingForAnAnswerTheRowDoesNotOffer() {
        let panel = InboxPanelModel()
        panel.show(.items([row(.approval, ["allow", "deny"])], more: false, failed: nil), count: 1)
        panel.answer("answer", on: "i1")
        panel.answer("allow", on: "nobody")
        #expect(panel.shows == .items([row(.approval, ["allow", "deny"])], more: false, failed: nil))
    }
}
