import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import SailWorkbench
import Testing

/// What the agent asks in a chat and how the person answers it: the cards' words, the answers posted
/// word for word, the outcomes folded from the log, the mode, the / list and Try Again.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ChatAsksTests {
    nonisolated static let ids = (always: "00000000-0000-7000-8000-000000000009", allow: "00000000-0000-7000-8000-000000000010", stamp: "00000000-0000-7000-8000-000000000011")
    nonisolated static let modes = (try? Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: Exchange("workspace-agents-dock").body)))?.offered.first?.chat?.modes

    /// A conversation of chat six over `desk`, signed in as the desk's person, following it.
    static func following(_ desk: any Transport, person: String = "dana") -> (Watched, ChatReaders) {
        let readers = ChatReaders(), calls = client(desk)
        readers.signedIn(calls)
        let agent = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat, chatModes: modes)
        let watched = Watched(ChatConversation(chat: six, place: dock, agent: agent) { calls })
        watched.conversation.person = { person }
        watched.conversation.follow(readers)
        return (watched, readers)
    }

    static func request(_ conversation: ChatConversation, _ seq: Int64) -> ChatModel.Request? {
        conversation.model.rows.firstIndex { $0.id == seq }.flatMap(conversation.model.request(at:))
    }

    static func body(_ data: Data?) -> NSDictionary? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    /// The last call made of `desk` that is not a read.
    static func call(_ desk: ChatDesk) -> HTTPRequest? {
        desk.requests.last { $0.method != .get }
    }

    /// The last call made of `desk` is the golden's request exactly: method, path and body.
    static func posted(_ desk: ChatDesk, as golden: String) throws -> Bool {
        let exchange = try Exchange(golden), sent = try #require(Self.call(desk))
        return sent.method.rawValue == exchange.method && sent.path == exchange.path && body(sent.body) == body(exchange.requestBody)
    }

    /// Each card says it needs the person and what the agent asks, by the call's kind; its detail a
    /// line each; Always Allow's every sentence, whole, only where the harness offers it.
    @Test func eachCardSaysWhatTheAgentAsks() throws {
        var model = ChatModel()
        model.take(try page("chat-items-answered").items, ended: false)
        func asked(_ seq: Int64) throws -> ChatModel.Request.Asked {
            try #require(model.card(seq)).asked
        }
        guard case let .permission(redirect) = try asked(4), case let .permission(always) = try asked(6) else {
            Issue.record("no permissions at 4 and 6")
            return
        }
        #expect(ChatWords.asking(.permission(redirect), harness: "Claude Code") == "Needs you · Claude Code wants to run a command")
        #expect(ChatWords.detail(redirect.detail) == ["printf twice > twice.txt"] && ChatWords.always(redirect) == nil)
        #expect(ChatWords.always(always) == always.always[0].words.joined(separator: " ") && always.always[0].words.count == 3)
        #expect(ChatWords.asking(try asked(12), harness: "Claude Code") == "Needs you · Claude Code has a question")
        #expect(ChatWords.asking(try asked(14), harness: "Claude Code") == "Needs you · Claude Code has a plan")
        #expect(ChatWords.asking(.unreadable, harness: "Claude Code") == "Needs you · Claude Code asks")
        #expect(model.card(4)?.asksOnACard == false && ChatModel.Request(asked: .unreadable).asksOnACard == false)
        let verbs = (ChatToolKind.allCases.map(Open.known) + [.unknown("teleport")]).map(ChatWords.verb)
        #expect(verbs == ["run a command", "edit a file", "read a file", "search", "fetch a page", "use a tool", "use a tool", "use a tool", "use a tool"])
    }

    @Test func aCallsDetailIsALineForEachThingItActsOn() throws {
        func detail(_ json: String) throws -> [String] {
            ChatWords.detail(try JSONDecoder().decode(ChatDetail.self, from: Data(json.utf8)))
        }
        let change = #""everywhere":false,"clipped":false"#
        #expect(try detail(#"{"type":"command","line":"./gradlew test","background":false,"clipped":false}"#) == ["./gradlew test"])
        let edit = #"{"type":"edit","changes":[{"kind":"change","path":"berth.md","before":"a\nb","after":"c",\#(change)},{"kind":"move","from":"old.md","path":"new.md",\#(change)},{"kind":"add",\#(change)},{"kind":"add","path":"empty.md","after":"",\#(change)}]}"#
        #expect(try detail(edit) == ["berth.md  +1 −2", "old.md → new.md  +0 −0", "empty.md  +0 −0"])
        #expect(try detail(#"{"type":"read","path":"berth.md","clipped":false}"#) == ["berth.md"])
        #expect(try detail(#"{"type":"search","what":"Berth","where":"src/test","clipped":false}"#) == ["“Berth” in src/test"])
        #expect(try detail(#"{"type":"fetch","address":"https://example.com","clipped":false}"#) == ["https://example.com"])
        #expect(try detail(#"{"type":"other","name":"tracker","input":"{\"id\":4}","clipped":false}"#) == [#"{"id":4}"#])
        #expect(try detail(#"{"type":"teleport"}"#).isEmpty && (try detail(#"{"type":"command","background":false,"clipped":false}"#)).isEmpty)
    }

    enum Press: Sendable {
        case answer(String, ChatAnswer)
        case words(String)
        case question
    }

    /// Each decision posts the golden's body exactly, untrimmed words and all; the card is sending
    /// until the log answers it, then folds into one row in the person's words.
    @Test(arguments: [
        ("chat-request-allowed", Int64(8), Press.answer(ids.allow, .allow), "Allowed"),
        ("chat-request-allowed-always", 6, .answer(ids.always, .allowAlways), "Always allowed"),
        ("chat-request-denied", 4, .words("use the existing spinner instead"), "Not allowed: use the existing spinner instead"),
        ("chat-question-answered", 12, .question, "Answered: Red, Blue; teal, but only on weekends"),
        ("chat-plan-approved", 14, .answer("00000000-0000-7000-8000-000000000013", .allow), "Approved"),
    ])
    func eachDecisionPostsTheGoldensBodyExactly(golden: String, seq: Int64, press: Press, folded: String) async throws {
        let desk = try ChatDesk("chat-items-answered", through: seq)
        let (watched, readers) = Self.following(desk)
        let conversation = watched.conversation
        await watched.until { Self.request($0, seq) != nil }
        switch press {
        case let .answer(id, answer): #expect(await conversation.answer(id, with: answer))
        case let .words(words): #expect(await conversation.send(words, following: readers) == nil)
        case .question:
            let id = "00000000-0000-7000-8000-000000000012"
            guard case let .question(question)? = Self.request(conversation, seq)?.asked else {
                Issue.record("no question at \(seq)")
                return
            }
            var draft = QuestionDraft()
            draft.choose("Red", in: 0, multiple: true)
            draft.choose("Blue", in: 0, multiple: true)
            draft.choose(nil, in: 1, multiple: false)
            #expect(draft.answer(question) == nil, "Other with no words answered")
            draft.write("teal, but only on weekends", in: 1)
            conversation.drafts[id] = draft
            #expect(await conversation.answer(id, with: try #require(conversation.drafts[id]?.answer(question))))
        }
        #expect(try Self.posted(desk, as: golden))
        await watched.until { Self.request($0, seq)?.closed != nil }
        let request = try #require(Self.request(conversation, seq))
        #expect(ChatWords.folded(request, harness: "Claude Code", person: "dana") == folded && !request.asksOnACard)
        #expect(conversation.model.held.isEmpty)
        conversation.stopFollowing()
    }

    /// While a permission or a plan waits, the composer's words deny it, untrimmed, and its
    /// placeholder says so; a lone question takes them as its own words; two questions, or none
    /// held, and they are a message. One being answered gives the words to the next held.
    @Test func theComposersWordsAnswerWhatWaits() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 10), gate = HoldingDesk(desk, holding: "/requests/\(Self.ids.stamp)")
        try desk.append("permission", to: six)
        let (watched, readers) = Self.following(gate)
        let conversation = watched.conversation
        await watched.until { $0.model.held.count == 2 }
        #expect(conversation.redirect == .deny(Self.ids.stamp) && conversation.composer.verb == .send)
        #expect(conversation.placeholder == "Or tell Claude Code what to do instead")
        let first = Task { await conversation.answer(Self.ids.stamp, with: .allow) }
        await gate.holding()
        #expect(conversation.redirect == .deny("req-2"), "the words went to a request being answered")
        #expect(await conversation.send("  not now,\n ", following: readers) == nil)
        #expect(Self.body(Self.call(desk)?.body) == ["decision": "deny", "message": "  not now,\n "] as NSDictionary)
        gate.release()
        #expect(await first.value)
        conversation.stopFollowing()

        let question = try ChatDesk()
        try question.append("question", to: six)
        let (asking, again) = Self.following(question)
        await asking.until { $0.redirect != nil }
        #expect(asking.conversation.redirect == .own("req-3", question: "Which size?") && asking.conversation.placeholder == "Or answer in your own words")
        #expect(await asking.conversation.send("teal", following: again) == nil)
        #expect(Self.body(Self.call(question)?.body) == ["decision": "answer", "answers": ["Which size?": ["chosen": [String](), "own": "teal"]]] as NSDictionary)
        asking.conversation.stopFollowing()

        let two = try ChatDesk("chat-items-answered", through: 12)
        let (both, _) = Self.following(two)
        await both.until { $0.model.held.count == 1 }
        #expect(both.conversation.redirect == nil && both.conversation.composer.verb == .queue)
        #expect(both.conversation.placeholder == "Ask Claude Code to change, explain or build something in harbor")
        both.conversation.stopFollowing()
    }

    /// An answer refused is said on its card in the server's words and what to do; one answered or
    /// withdrawn elsewhere, or a chat ended, closes the card; Always not offered leaves it open. A
    /// sign-in ended is the welcome's, not the card's; an answer with no one signed in sends nothing.
    @Test(arguments: [
        ("refusal-chat-request-withdrawn", "Claude Code no longer waits for this answer, so it was not sent. Answer what it asks next, or send a message.", true),
        ("refusal-chat-request-answered", "You answered this at 09:00:00 UTC: deny.", true),
        ("refusal-chat-answer-ended", "This chat has ended, so it takes no answer. Open a new chat in workspace berth.", true),
        ("refusal-chat-always-not-offered-redirect", "Sail does not offer always for a command that redirects with > or <: Claude Code asks again for one that writes to a file with >, even with its rule kept; allow it once instead.", false),
    ])
    func aRefusedAnswerIsSaidOnItsCard(golden: String, words: String, closes: Bool) async throws {
        let desk = try ChatDesk("chat-items-answered", through: 10)
        desk.refuse(.answer, as: golden)
        let (watched, _) = Self.following(desk)
        await watched.until { $0.model.held.count == 1 }
        #expect(await watched.conversation.answer(Self.ids.stamp, with: .allowAlways) == false)
        let request = try #require(Self.request(watched.conversation, 10))
        #expect(request.refusal.flatMap(ChatWords.refusal) == words)
        #expect((request.closed == .refused) == closes && request.sending == nil && request.asksOnACard)
        watched.conversation.stopFollowing()
        #expect(ChatWords.refusal(.signIn(.ended)) == nil && ChatWords.refusal(.unreachable("down")) == SailError.unreachable("down").description)
        let calls = client(desk), readers = ChatReaders()
        var signedIn = true
        readers.signedIn(calls)
        let lapsed = Watched(ChatConversation(chat: six, place: dock, agent: claude) { signedIn ? calls : nil })
        lapsed.conversation.follow(readers)
        await lapsed.until { $0.model.held.count == 1 }
        signedIn = false
        #expect(await lapsed.conversation.answer(Self.ids.stamp, with: .allow) == false)
        #expect(Self.request(lapsed.conversation, 10)?.sending == nil, "an answer with no one signed in was shown as sending")
        lapsed.conversation.stopFollowing()
    }

    /// The rows of `items` logged in chat six and read, answered by this Mac at `answer` first.
    static func read(_ items: [(type: String, fields: [String: any Sendable])], answering answer: ChatAnswer? = nil) async throws -> ChatModel {
        let desk = try ChatDesk()
        try desk.append(items[0].type, to: six, items[0].fields)
        var model = ChatModel()
        try await model.read(six, from: desk)
        model.drawn()
        if let answer, let id = model.request(at: 0)?.id { model.answer(id, with: answer) }
        guard items.count > 1 else { return model }
        for item in items.dropFirst() {
            try desk.append(item.type, to: six, item.fields)
        }
        try await model.read(six, from: desk)
        return model
    }

    static func folded(_ items: [(type: String, fields: [String: any Sendable])], answering answer: ChatAnswer? = nil) async throws -> String? {
        let model = try await read(items, answering: answer)
        return model.request(at: 0).map { ChatWords.folded($0, harness: "Claude Code", person: "dana") }
    }

    /// An outcome says who answered when it is not this Mac's answer: the person on another Mac
    /// while the card was drawn, or another person; a log read whole names neither; a plan approved
    /// or kept planning; withdrawn; a turn ended unanswered.
    @Test func anOutcomeSaysWhoAnsweredWhenItWasNotThisMac() async throws {
        let allow: [String: any Sendable] = ["request": "req-2", "decision": "allow"]
        var whole = ChatModel()
        whole.take(try page("chat-items-answered").items, ended: false)
        #expect(whole.card(8).map { ChatWords.folded($0, harness: "Claude Code", person: "dana") } == "Allowed")
        #expect(whole.card(8).map { ChatWords.folded($0, harness: "Claude Code", person: "uday") } == "Allowed · dana")
        #expect(try await Self.folded([("permission", [:]), ("answered", allow)], answering: .allow) == "Allowed")
        #expect(try await Self.folded([("permission", [:]), ("answered", allow)]) == "Allowed · dana on another Mac")
        #expect(try await Self.folded([("permission", [:]), ("answered", allow.merging(["by": "ana"]) { $1 })]) == "Allowed · ana")
        #expect(try await Self.folded([("permission", [:]), ("answered", ["request": "req-2", "decision": "deny"])], answering: .allow) == "Not allowed · dana on another Mac")
        #expect(try await Self.folded([("permission", [:]), ("answered", ["request": "req-2", "decision": "deny"])], answering: .deny(nil)) == "Not allowed")
        #expect(try await Self.folded([("permission", [:]), ("answered", ["request": "req-2", "decision": "shrug"])], answering: .allow) == "Answered · dana on another Mac")
        #expect(try await Self.folded([("plan", [:]), ("answered", ["request": "req-4", "decision": "allow"])], answering: .allow) == "Approved")
        #expect(try await Self.folded([("plan", [:]), ("answered", ["request": "req-4", "decision": "deny", "message": "smaller steps"])], answering: .deny("smaller steps")) == "Kept planning: smaller steps")
        #expect(try await Self.folded([("plan", [:]), ("answered", ["request": "req-4", "decision": "deny"])], answering: .deny(nil)) == "Kept planning")
        #expect(try await Self.folded([("plan", [:]), ("withdrawn", ["id": "req-4"])]) == "Claude Code no longer waits for this")
        #expect(try await Self.folded([("question", [:]), ("turn_ended", [:])]) == "Not answered")
        #expect(try await Self.folded([("question", [:])]) == "Not answered")
    }

    /// A question card's choices: one of a single choice, Other in place of it; several of a
    /// multiple choice, Other among them; the answer once each question has one, own words as
    /// typed, Other with none answering nothing.
    @Test func aQuestionIsAnsweredOnceEachOfItsQuestionsIs() throws {
        var model = ChatModel()
        model.take(try page("chat-items-answered").items, ended: false)
        guard case let .question(question)? = model.card(12)?.asked else {
                Issue.record("no question at 12")
                return
            }
        var draft = QuestionDraft()
        draft.choose("Small", in: 1, multiple: false)
        draft.choose("Large", in: 1, multiple: false)
        #expect(!draft.chose("Small", in: 1) && draft.chose("Large", in: 1) && draft.answer(question) == nil)
        draft.choose("Green", in: 0, multiple: true)
        draft.choose(nil, in: 0, multiple: true)
        draft.write(" plaid ", in: 0)
        #expect(draft.answer(question) == .answer(["Which colors?": .init(chosen: ["Green"], own: " plaid "), "Which size?": .init(chosen: ["Large"])]))
        draft.choose("Green", in: 0, multiple: true)
        draft.choose(nil, in: 0, multiple: true)
        #expect(!draft.chose("Green", in: 0) && !draft.chose(nil, in: 0) && draft.answer(question) == nil && draft.words(in: 0) == " plaid ")
        draft.choose(nil, in: 1, multiple: false)
        draft.choose(nil, in: 0, multiple: true)
        draft.write("  ", in: 1)
        #expect(draft.chose(nil, in: 1) && !draft.chose("Large", in: 1) && draft.answer(question) == nil, "blank own words answered")
        let unnamed = try JSONDecoder().decode(ChatItem.Asked.self, from: Data(#"{"header":"Size","choices":[],"multi_select":false,"clipped":false}"#.utf8))
        let bare = try JSONDecoder().decode(ChatItem.Asked.self, from: Data(#"{"choices":[],"multi_select":false,"clipped":false}"#.utf8))
        #expect(QuestionDraft.key(unnamed) == "Size" && QuestionDraft.key(bare) == "")
    }

    /// The mode menu offers the chat's own modes; a choice puts the chat in it between turns, as
    /// the golden asks, and the log says once it is; mid-turn nothing is asked; a refusal is said
    /// above the composer until the next message.
    @Test func theModeChangesOnlyBetweenTurns() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, readers) = Self.following(desk)
        let conversation = watched.conversation
        #expect(conversation.modes.map(\.label) == ["Asks first", "Edits freely", "Plans first"] && conversation.mode == "default")
        await watched.until { $0.model.last == 19 }
        #expect(conversation.model.mode == "default" && conversation.composer.changesMode)
        await conversation.setMode("plan")
        #expect(try Self.posted(desk, as: "chat-mode-set"))
        await watched.until { $0.mode == "plan" }
        desk.turnOpen(six, true)
        await conversation.setMode("default")
        #expect(conversation.notices == [.refused("Claude Code is working on a turn; change its mode when the turn ends, or stop it first.")])
        try desk.append("text", to: six)
        await watched.until { !$0.composer.changesMode }
        let asked = desk.requests.count
        await conversation.setMode("acceptEdits")
        #expect(desk.requests.count == asked, "the mode was asked for mid-turn")
        _ = await conversation.send("go on", following: readers)
        #expect(conversation.notices.isEmpty)
        conversation.stopFollowing()
        #expect(ChatConversation(chat: six, place: dock, agent: claude) { nil }.modes.isEmpty)
    }

    /// A new chat's mode is chosen before its first message, which opens it in that mode.
    @Test func aNewChatOpensInTheModeChosenBeforeItsFirstMessage() async throws {
        let desk = try ChatDesk(), readers = ChatReaders(), calls = client(desk)
        readers.signedIn(calls)
        let watched = Watched(ChatConversation(chat: nil, place: dock, agent: claude) { calls })
        let conversation = watched.conversation
        #expect(conversation.composer.changesMode && conversation.mode == "default")
        await conversation.setMode("plan")
        #expect(conversation.mode == "plan" && desk.requests.isEmpty)
        #expect(await conversation.send("Plan the berths", following: readers) == nil)
        #expect(Self.body(desk.requests.first?.body) == ["harness": "claude-code", "mode": "plan", "inside": false] as NSDictionary)
        conversation.stopFollowing()
    }

    /// Try Again is offered on the chat's last failure while no turn is open, and sends the message
    /// before it again.
    @Test func tryAgainSendsTheLastMessageAgain() async throws {
        let desk = try ChatDesk()
        for (type, fields) in [("message", ["text": "Fix the berths"]), ("retrying", [:]), ("failed", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try desk.append(type, to: six, fields)
        }
        let (watched, readers) = Self.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.model.last == 4 }
        let failed = try #require(conversation.model.rows.lastIndex { if case .failed = $0.kind { true } else { false } })
        let rows = conversation.model.rows
        #expect(conversation.retry(rows[failed]) == "Fix the berths" && conversation.retry(rows[0]) == nil)
        #expect(await conversation.send("Fix the berths", following: readers) == nil && said(desk) == ["Fix the berths"])
        await watched.until { $0.model.turnOpen }
        #expect(conversation.retry(rows[failed]) == nil)
        conversation.stopFollowing()
    }

    /// "/" lists the session's skills, then its other commands, as the person types; nothing before
    /// the session item; a name chosen goes in place of what was typed, or before the words.
    @Test func slashListsTheSkillsThenTheCommands() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 3)
        let (watched, _) = Self.following(desk)
        #expect(watched.conversation.named("").isEmpty)
        await watched.until { $0.model.session != nil }
        let listed = watched.conversation.named("")
        let session = try #require(watched.conversation.model.session)
        #expect(listed.prefix(session.skills.count).map(\.name) == session.skills && listed.prefix(session.skills.count).allSatisfy(\.skill))
        #expect(listed.dropFirst(session.skills.count).first == ChatCommand(name: "advisor", skill: false))
        #expect(Set(listed.map(\.name)).count == listed.count && listed.count == session.commands.count)
        #expect(watched.conversation.named("REVIEW").map(\.name) == ["code-review", "security-review"])
        watched.conversation.stopFollowing()
        #expect(ChatWords.slash("/co") == "co" && ChatWords.slash("/") == "" && ChatWords.slash("/code-review x") == nil && ChatWords.slash("hi") == nil)
        #expect(ChatWords.naming("code-review", in: "/co") == "/code-review " && ChatWords.naming("simplify", in: "the berths") == "/simplify the berths")
    }

    @Test func aFailedTurnSaysWhatCameOfItsLogin() {
        #expect(ChatWords.login(.refused) == "The login was refused." && ChatWords.login(.undelivered) == "Sail could not hand over the login.")
        #expect(ChatWords.login(.limited(resets: "15:00 UTC")) == "The login is out of quota until 15:00 UTC." && ChatWords.login(.limited(resets: nil)) == "The login is out of quota.")
        #expect(ChatWords.login(.unknown("tired")) == nil && ChatWords.login(nil) == nil)
    }
}
