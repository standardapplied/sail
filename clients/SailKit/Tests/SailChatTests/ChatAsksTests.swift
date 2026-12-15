import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

/// What the agent asks in a thread and the words around it: the cards' words, a refusal said on its card and a question's answer
/// drafted.
@Suite struct ChatAsksTests {
    /// Each card says what the agent asks, by the call's kind.
    @Test func eachCardSaysWhatTheAgentAsks() throws {
        let answered = try page("chat-items-answered")
        guard case let .permission(redirect) = try body(answered, 4), case .permission = try body(answered, 6) else {
            Issue.record("no permissions at 4 and 6")
            return
        }
        guard case .question = try body(answered, 12), case .plan = try body(answered, 14) else {
            Issue.record("no question at 12 and plan at 14")
            return
        }
        #expect(ChatWords.wants(.permission, kind: redirect.kind) == "wants to run a command")
        #expect(ChatWords.wants(.question, kind: nil) == "has a question" && ChatWords.wants(.plan, kind: nil) == "has a plan")
        #expect(ChatWords.wants(.permission, kind: nil) == "wants to use a tool")
        let verbs = (ChatToolKind.allCases.map(Open.known) + [.unknown("teleport")]).map(ChatWords.verb)
        #expect(verbs == ["run a command", "edit a file", "read a file", "search", "fetch a page", "use a tool", "use a tool", "use a tool", "use a tool"])
    }

    /// An answer refused is said on its card in the server's words and what to do. A sign-in ended
    /// is the welcome's, not the card's; any other failure says itself.
    @Test(arguments: [
        ("refusal-chat-request-withdrawn", "Claude Code no longer waits for this answer, so it was not sent. Answer what it asks next, or send a message."),
        ("refusal-chat-request-answered", "You answered this at 09:00:00 UTC: deny."),
        ("refusal-chat-answer-ended", "This chat has ended, so it takes no answer. Open a new chat in workspace berth."),
        ("refusal-chat-always-not-offered-redirect", "Sail does not offer always for a command that redirects with > or <: Claude Code asks again for one that writes to a file with >, even with its rule kept; allow it once instead."),
    ])
    func aRefusedAnswerIsSaidInTheServersWords(golden: String, words: String) throws {
        let exchange = try Exchange(golden)
        let refusal = SailJSON.refusal(HTTPResponse(status: exchange.status, body: exchange.body), route: exchange.path)
        guard case .refused = refusal else {
            Issue.record("\(golden) is no refusal")
            return
        }
        #expect(ChatWords.refusal(refusal) == words)
        #expect(ChatWords.refusal(.signIn(.ended)) == nil && ChatWords.refusal(.unreachable("down")) == SailError.unreachable("down").description)
    }

    /// Two questions worded the same cannot both be answered, as an answer names each question by
    /// its words: the draft answers nothing and the card says why.
    @Test func twoQuestionsWordedTheSameAreNotAnswered() {
        let one = ChatItem.Asked(question: "Which region?", choices: [.init(label: "eu-west-1")]), other = ChatItem.Asked(question: "Which bucket?", choices: [.init(label: "eu-west-1")])
        var draft = QuestionDraft()
        draft.choose("eu-west-1", in: 0, multiple: false)
        draft.choose("eu-west-1", in: 1, multiple: false)
        #expect(!QuestionDraft.repeats([one, other]) && draft.answer([one, other]) != nil)
        #expect(QuestionDraft.repeats([one, one]) && draft.answer([one, one]) == nil, "one answer of two questions worded the same was sent")
        #expect(ChatWords.repeatedQuestions == "Sail can’t send an answer to this: two of its questions are worded the same.")
    }

    /// A question card's choices: one of a single choice, Other in place of it; several of a
    /// multiple choice, Other among them; the answer once each question has one, own words as
    /// typed, Other with none answering nothing.
    @Test func aQuestionIsAnsweredOnceEachOfItsQuestionsIs() throws {
        guard case let .question(question) = try body(page("chat-items-answered"), 12) else {
            Issue.record("no question at 12")
            return
        }
        var draft = QuestionDraft()
        draft.choose("Small", in: 1, multiple: false)
        draft.choose("Large", in: 1, multiple: false)
        #expect(!draft.chose("Small", in: 1) && draft.chose("Large", in: 1) && draft.answer(question.questions) == nil)
        draft.choose("Green", in: 0, multiple: true)
        draft.write(" plaid ", in: 0, multiple: true)
        #expect(draft.answer(question.questions) == .answer(["Which colors?": .own("Green,  plaid "), "Which size?": .chosen(["Large"])]), "labels and own words, which the server refuses together")
        draft.choose("Green", in: 0, multiple: true)
        draft.choose(nil, in: 0, multiple: true)
        #expect(!draft.chose("Green", in: 0) && !draft.chose(nil, in: 0) && draft.answer(question.questions) == nil && draft.words(in: 0) == " plaid ")
        draft.choose(nil, in: 1, multiple: false)
        draft.choose(nil, in: 0, multiple: true)
        draft.write("  ", in: 1, multiple: false)
        #expect(draft.chose(nil, in: 1) && !draft.chose("Large", in: 1) && draft.answer(question.questions) == nil, "blank own words answered")
        draft.write("teal", in: 1, multiple: false)
        draft.write("teal, on weekends", in: 1, multiple: false)
        draft.write("x", in: 0, multiple: true)
        #expect(draft.chose(nil, in: 0), "typing under a chosen Other took it away")
        draft.write("xy", in: 0, multiple: true)
        #expect(draft.chose(nil, in: 1) && draft.chose(nil, in: 0) && draft.words(in: 1) == "teal, on weekends", "typing under Other did not keep Other chosen")
        draft.choose("Red", in: 0, multiple: true)
        draft.write("", in: 0, multiple: true)
        #expect(!draft.chose(nil, in: 0) && draft.answer(question.questions) == .answer(["Which colors?": .chosen(["Red"]), "Which size?": .own("teal, on weekends")]), "Other's words erased kept Other chosen with nothing to say")
        draft.write("", in: 1, multiple: false)
        #expect(draft.chose(nil, in: 1), "erasing a single choice's Other took away its one choice")
        draft.write("teal", in: 1, multiple: false)
        draft.choose("Large", in: 1, multiple: false)
        draft.write("", in: 1, multiple: false)
        #expect(draft.chose("Large", in: 1) && !draft.chose(nil, in: 1) && draft.answer(question.questions) == .answer(["Which colors?": .chosen(["Red"]), "Which size?": .chosen(["Large"])]), "erasing Other's stale words took away the choice made since")
        let unnamed = try JSONDecoder().decode(ChatItem.Asked.self, from: Data(#"{"header":"Size","choices":[],"multi_select":false,"clipped":false}"#.utf8))
        let bare = try JSONDecoder().decode(ChatItem.Asked.self, from: Data(#"{"choices":[],"multi_select":false,"clipped":false}"#.utf8))
        #expect(QuestionDraft.key(unnamed) == "Size" && QuestionDraft.key(bare) == "")
    }
}
