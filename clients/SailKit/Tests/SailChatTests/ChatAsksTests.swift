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
    /// A chat New session did not open here (adopted, opened elsewhere) offers the modes its
    /// workspace's agents read lists for its harness, read until the server answers (none included);
    /// a read that fails leaves none, is said, and the next read tries again; a chat New session
    /// opened keeps what it offered and reads none.
    @Test func aChatNotOpenedHereTakesItsModesFromItsWorkspacesAgents() async throws {
        let desk = try ChatDesk("chat-items"), calls = client(desk)
        let reads = { desk.requests.filter { $0.path.hasSuffix("/agents") }.count }
        let adopted = ChatConversation(chat: six, place: dock, agent: AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat)) { calls }
        desk.agents(as: "refusal-not-found-workspace")
        await adopted.readModes()
        #expect(adopted.modes.isEmpty && reads() == 1 && adopted.modesUnread, "a failed read went unsaid")
        desk.agents(as: "workspace-agents-dock")
        await adopted.readModes()
        #expect(adopted.modes == Self.modes && !adopted.modes.isEmpty && !adopted.modesUnread, "\(adopted.modes)")
        await adopted.readModes()
        #expect(reads() == 2, "the modes were read again once known")
        let none = ChatConversation(chat: six, place: dock, agent: AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat)) { calls }
        desk.agents(as: "workspace-agents-quay")
        await none.readModes()
        await none.readModes()
        #expect(none.modes.isEmpty && !none.modesUnread && reads() == 3, "an answer listing no modes was read again")
        let (opened, _) = Self.following(desk)
        await opened.conversation.readModes()
        #expect(reads() == 3 && opened.conversation.modes == Self.modes, "a chat New session opened read its modes again")
        opened.conversation.stopFollowing()
    }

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
        #expect(model.card(4)?.asksOnACard == false && ChatModel.Request(asked: .unreadable).asksOnACard == false)
        #expect(ChatWords.unreadableAsking == "Needs you · A request this app cannot read")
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
        ("chat-request-allowed", Int64(8), Press.answer(ids.allow, .allow), "Create probe-c.txt via xargs touch · Allowed"),
        ("chat-request-allowed-always", 6, .answer(ids.always, .allowAlways), "Create empty always.txt file · Always allowed"),
        ("chat-request-denied", 4, .words("use the existing spinner instead"), "Write twice to twice.txt via printf · Not allowed: use the existing spinner instead"),
        ("chat-question-answered", 12, .question, "Colors: Red, Blue · Size: teal, but only on weekends"),
        ("chat-plan-approved", 14, .answer("00000000-0000-7000-8000-000000000013", .allow), "Plan approved"),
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
            #expect(draft.answer(question.questions) == nil, "Other with no words answered")
            draft.write("teal, but only on weekends", in: 1, multiple: false)
            conversation.drafts[id] = draft
            #expect(await conversation.answer(id, with: try #require(conversation.drafts[id]?.answer(question.questions))))
        }
        #expect(try Self.posted(desk, as: golden))
        await watched.until { Self.request($0, seq)?.closed != nil }
        let request = try #require(Self.request(conversation, seq))
        #expect(ChatWords.folded(request, harness: "Claude Code", person: "dana", on: .mac).line == folded && !request.asksOnACard)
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
        #expect(Self.body(Self.call(question)?.body) == ["decision": "answer", "answers": ["Which size?": ["own": "teal"]]] as NSDictionary)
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
        if let answer { model.answer(at: 0, with: answer) }
        guard items.count > 1 else { return model }
        for item in items.dropFirst() {
            try desk.append(item.type, to: six, item.fields)
        }
        try await model.read(six, from: desk)
        return model
    }

    static func folded(
        _ items: [(type: String, fields: [String: any Sendable])], answering answer: ChatAnswer? = nil, on device: Device = .mac
    ) async throws -> String? {
        let model = try await read(items, answering: answer)
        return model.request(at: 0).map { ChatWords.folded($0, harness: "Claude Code", person: "dana", on: device).line }
    }

    /// An outcome says what was asked in its own words and who answered when it is not this Mac's
    /// answer: the person on another Mac while the card was drawn, or another person; a log read
    /// whole names neither; a question's answers by its headers; a plan approved or kept planning;
    /// withdrawn; a turn ended unanswered.
    @Test func anOutcomeSaysWhoAnsweredWhenItWasNotThisMac() async throws {
        let allow: [String: any Sendable] = ["request": "req-2", "decision": "allow"]
        var whole = ChatModel()
        whole.take(try page("chat-items-answered").items, ended: false)
        #expect(whole.card(8).map { ChatWords.folded($0, harness: "Claude Code", person: "dana", on: .mac).line } == "Create probe-c.txt via xargs touch · Allowed")
        #expect(whole.card(8).map { ChatWords.folded($0, harness: "Claude Code", person: "uday", on: .mac) } == ChatWords.Folded(asked: "Create probe-c.txt via xargs touch", outcome: "Allowed · dana"))
        #expect(whole.card(12).map { ChatWords.folded($0, harness: "Claude Code", person: "uday", on: .mac) } == ChatWords.Folded(asked: "Colors: Red, Blue · Size: teal, but only on weekends", outcome: "dana"))
        #expect(try await Self.folded([("permission", [:]), ("answered", allow)], answering: .allow) == "Run the tests · Allowed")
        #expect(try await Self.folded([("permission", [:]), ("answered", allow)]) == "Run the tests · Allowed · dana on another Mac")
        #expect(try await Self.folded([("permission", [:]), ("answered", allow)], on: .iPhone(.faceID)) == "Run the tests · Allowed · dana on another device")
        #expect(try await Self.folded([("permission", [:]), ("answered", allow.merging(["by": "ana"]) { $1 })]) == "Run the tests · Allowed · ana")
        #expect(try await Self.folded([("permission", [:]), ("answered", ["request": "req-2", "decision": "deny"])], answering: .allow) == "Run the tests · Not allowed · dana on another Mac")
        #expect(try await Self.folded([("permission", [:]), ("answered", ["request": "req-2", "decision": "deny"])], answering: .deny(nil)) == "Run the tests · Not allowed")
        #expect(try await Self.folded([("permission", [:]), ("answered", ["request": "req-2", "decision": "shrug"])], answering: .allow) == "Run the tests · Answered · dana on another Mac")
        #expect(try await Self.folded([("permission", [:]), ("withdrawn", ["id": "req-2"])]) == "Run the tests · Claude Code no longer waits for this")
        #expect(try await Self.folded([("plan", [:]), ("answered", ["request": "req-4", "decision": "allow"])], answering: .allow) == "Plan approved")
        #expect(try await Self.folded([("plan", [:]), ("answered", ["request": "req-4", "decision": "deny", "message": "smaller steps"])], answering: .deny("smaller steps")) == "Kept planning: smaller steps")
        #expect(try await Self.folded([("plan", [:]), ("answered", ["request": "req-4", "decision": "deny"])], answering: .deny(nil)) == "Kept planning")
        #expect(try await Self.folded([("plan", [:]), ("withdrawn", ["id": "req-4"])]) == "Plan · Claude Code no longer waits for this")
        #expect(try await Self.folded([("question", [:]), ("answered", ["request": "req-3", "decision": "answer", "answers": [["question": "Which size?", "chosen": ["Large"]] as [String: any Sendable]]])]) == "Which size?: Large · dana on another Mac")
        #expect(try await Self.folded([("question", [:]), ("turn_ended", [:])]) == "Which size? · Not answered")
        #expect(try await Self.folded([("question", [:])]) == "Which size? · Not answered")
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
        var model = ChatModel()
        model.take(try page("chat-items-answered").items, ended: false)
        guard case let .question(question)? = model.card(12)?.asked else {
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

    /// The mode menu offers the chat's own modes; a choice puts the chat in it between turns, as
    /// the golden asks, and the log says once it is; mid-turn nothing is asked; a refusal is said
    /// above the composer until the next message.
    @Test func theModeChangesOnlyBetweenTurns() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, readers) = Self.following(desk)
        let conversation = watched.conversation
        #expect(conversation.modes.map(\.label) == ["Asks first", "Edits freely", "Plans first"] && conversation.mode == "default")
        await watched.until { $0.model.last == 19 }
        #expect(conversation.model.mode == "default" && conversation.composer.changes)
        await conversation.setMode("plan")
        #expect(try Self.posted(desk, as: "chat-mode-set"))
        await watched.until { $0.mode == "plan" }
        desk.turnOpen(six, true)
        await conversation.setMode("default")
        #expect(conversation.notices == [.refused("Claude Code is working on a turn; change its mode when the turn ends, or stop it first.")])
        try desk.append("text", to: six)
        await watched.until { !$0.composer.changes }
        let asked = desk.requests.count
        await conversation.setMode("acceptEdits")
        #expect(desk.requests.count == asked, "the mode was asked for mid-turn")
        _ = await conversation.send("go on", following: readers)
        #expect(conversation.notices.isEmpty)
        conversation.stopFollowing()
        #expect(ChatConversation(chat: six, place: dock, agent: claude) { nil }.modes.isEmpty)
    }

    /// The model control lists what the chat's harness listed; a choice is asked between turns, as
    /// the golden asks, is in force at once, and is the person's, remembered, once the log says
    /// the chat is on it; the next message goes as any; one the harness refuses is said under the
    /// box, the one before staying in force and remembered; one the server refuses is said there
    /// too; mid-turn nothing is asked.
    @Test func theModelChangesBetweenTurnsAndARefusalIsSaidUnderTheBox() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, readers) = Self.following(desk)
        let conversation = watched.conversation
        var kept: [ModelMemory] = []
        conversation.remembered = { kept.last ?? ModelMemory() }
        conversation.remember = { kept.append($0) }
        await watched.until { $0.model.last == 19 }
        #expect(!conversation.modelControl.shows, "a chat whose harness listed no models shows a model control")
        try desk.append("models", to: six)
        await watched.until { $0.model.last == 20 }
        #expect(conversation.modelControl.rows.map(\.label) == ["Swift 2", "deep"] && conversation.modelControl.why == nil)
        #expect(kept.map(\.listed) == [conversation.models] && kept.last?.choice == nil)
        let golden = try Exchange("chat-model-set"), named = try #require(Self.body(golden.requestBody)?["model"] as? String)
        await conversation.setModel(named)
        let put = try #require(Self.call(desk))
        #expect(put.method.rawValue == golden.method && put.path == golden.path.replacingOccurrences(of: "00000000-0000-7000-8000-000000000025", with: six))
        #expect(Self.body(put.body) == Self.body(golden.requestBody))
        await conversation.setModel("swift")
        await watched.until { $0.modelInForce == "swift" }
        #expect(conversation.modelControl.title == "Swift 2" && kept.last?.choice == nil, "a model asked for is remembered before the chat is on it")
        try desk.append("model_changed", to: six, ["model": "swift"])
        await watched.until { $0.model.modelChosen == "swift" }
        #expect(kept.last?.choice == "swift")
        #expect(await conversation.send("go on", following: readers) == nil)
        #expect(said(desk) == ["go on"] && Self.call(desk)?.path.hasSuffix("/messages") == true)
        try desk.append("turn_ended", to: six)
        await watched.until { !$0.model.turnOpen && $0.composer.changes }
        await conversation.setModel("deep")
        await watched.until { $0.modelInForce == "deep" }
        let refused = "Model 'deep' not found"
        try desk.append("refused", to: six, ["id": "model-\(conversation.model.last)", "words": refused])
        await watched.until { $0.model.modelRefused != nil }
        #expect(conversation.notices == [.refused(refused)] && conversation.modelControl.title == "Swift 2")
        try desk.append("model_changed", to: six, ["model": "deep"])
        await watched.until { $0.model.modelChosen == "deep" }
        #expect(kept.last?.choice == "swift", "a model another chose, or one refused here, is remembered as this person's")
        desk.refuse(.model, as: "refusal-chat-model-not-listed")
        await conversation.setModel("swift")
        #expect(conversation.notices == [.refused("model is the name of one of the models this chat lists.")])
        try desk.append("text", to: six)
        await watched.until { !$0.composer.changes }
        let asked = desk.requests.count
        await conversation.setModel("swift")
        #expect(desk.requests.count == asked && conversation.modelControl.why == ChatWords.modeWaits, "the model was asked for mid-turn")
        conversation.stopFollowing()
    }

    /// A new chat lists the models the app remembers its harness listing for the person and opens
    /// on their last choice, or on the one chosen before its first message, which is then theirs;
    /// with nothing remembered it names no model.
    @Test func aNewChatOpensOnTheModelRememberedOrChosenBeforeItsFirstMessage() async throws {
        let listed = [ChatItem.Model(name: "swift", label: "Swift 2"), ChatItem.Model(name: "deep", label: "deep")]
        var memory = ModelMemory(listed: listed)
        memory.choose("deep")
        func opened(choosing model: String?) async throws -> (NSDictionary?, ChatConversation) {
            let desk = try ChatDesk(), readers = ChatReaders(), calls = client(desk)
            readers.signedIn(calls)
            let conversation = ChatConversation(chat: nil, place: dock, agent: claude) { calls }
            conversation.remembered = { memory }
            #expect(conversation.modelControl.rows.map(\.label) == ["Swift 2", "deep"] && conversation.modelControl.title == "deep")
            if let model { await conversation.setModel(model) }
            #expect(desk.requests.isEmpty)
            try #require(await conversation.send("Plan the berths", following: readers) == nil)
            conversation.stopFollowing()
            return (Self.body(desk.requests.first?.body), conversation)
        }
        let (remembered, kept) = try await opened(choosing: nil)
        #expect(remembered == ["harness": "claude-code", "mode": "default", "model": "deep", "inside": false] as NSDictionary)
        #expect(kept.modelInForce == "deep", "the model a chat opened on went from its control before its log said it")
        let (chosen, other) = try await opened(choosing: "swift")
        #expect(chosen == ["harness": "claude-code", "mode": "default", "model": "swift", "inside": false] as NSDictionary)
        #expect(other.modelControl.title == "Swift 2")
        memory.list([listed[0]])
        #expect(memory.choice == nil && memory.chosen == "deep", "a choice the harness no longer lists is opened on")
    }

    /// A new chat's mode is chosen before its first message, which opens it in that mode.
    @Test func aNewChatOpensInTheModeChosenBeforeItsFirstMessage() async throws {
        let desk = try ChatDesk(), readers = ChatReaders(), calls = client(desk)
        readers.signedIn(calls)
        let watched = Watched(ChatConversation(chat: nil, place: dock, agent: claude) { calls })
        let conversation = watched.conversation
        #expect(conversation.composer.changes && conversation.mode == "default")
        await conversation.setMode("plan")
        #expect(conversation.mode == "plan" && desk.requests.isEmpty)
        #expect(await conversation.send("Plan the berths", following: readers) == nil)
        #expect(Self.body(desk.requests.first?.body) == ["harness": "claude-code", "mode": "plan", "inside": false] as NSDictionary)
        conversation.stopFollowing()
    }

    /// Try Again is offered while the chat's last turn failed, on that failure, and sends the message
    /// that began it again; not once a later turn ended well, nor for a turn the agent began itself.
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
        try desk.append("text", to: six)
        try desk.append("turn_ended", to: six)
        await watched.until { !$0.model.turnOpen }
        #expect(conversation.model.state == .yourTurn && conversation.retry(rows[failed]) == nil, "Try Again stayed on a failure a later turn passed")
        conversation.stopFollowing()
        let started = try ChatDesk()
        for (type, fields) in [("message", ["text": "Fix the berths"]), ("turn_ended", [:]), ("self_started", [:]), ("failed", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try started.append(type, to: six, fields)
        }
        let (itself, _) = Self.following(started)
        await itself.until { $0.model.last == 5 }
        let row = try #require(itself.conversation.model.rows.last)
        #expect(itself.conversation.model.state == .error && itself.conversation.retry(row) == nil, "Try Again sends a message that did not begin the failed turn")
        for (type, fields) in [("message", ["text": "Fix the piers"]), ("failed", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try started.append(type, to: six, fields)
        }
        await itself.until { $0.model.last == 8 }
        #expect(itself.conversation.retry(try #require(itself.conversation.model.rows.last)) == "Fix the piers", "a turn the person began after one the agent began offers no Try Again")
        itself.conversation.stopFollowing()
    }

    /// Try Again pressed again while its message is being sent offers nothing: the turn runs once.
    @Test func tryAgainOffersNothingWhileItsMessageIsSent() async throws {
        let desk = try ChatDesk(), gate = HoldingDesk(desk, holding: "/messages")
        for (type, fields) in [("message", ["text": "Fix the berths"]), ("failed", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try desk.append(type, to: six, fields)
        }
        let (watched, readers) = Self.following(gate)
        let conversation = watched.conversation
        await watched.until { $0.model.last == 3 }
        let row = try #require(conversation.model.rows.last), text = try #require(conversation.retry(row))
        let first = Task { await conversation.send(text, following: readers) }
        await gate.holding()
        #expect(conversation.retry(row) == nil, "Try Again was offered while its message was being sent")
        gate.release()
        _ = await first.value
        #expect(gate.arrived == 1)
        conversation.stopFollowing()
    }

    /// Several labels and Other's words go as the person's own words, the labels first, as the
    /// harness reads several choices: an answer cannot carry labels and own words together.
    @Test func aMultipleChoiceWithOtherSendsTheLabelsInTheOwnWords() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 12)
        let (watched, _) = Self.following(desk)
        let conversation = watched.conversation, id = "00000000-0000-7000-8000-000000000012"
        await watched.until { Self.request($0, 12) != nil }
        guard case let .question(question)? = Self.request(conversation, 12)?.asked else {
            Issue.record("no question at 12")
            return
        }
        var draft = QuestionDraft()
        draft.choose("Red", in: 0, multiple: true)
        draft.write("teal", in: 0, multiple: true)
        draft.choose("Large", in: 1, multiple: false)
        #expect(await conversation.answer(id, with: try #require(draft.answer(question.questions))))
        #expect(Self.body(Self.call(desk)?.body) == ["decision": "answer", "answers": ["Which colors?": ["own": "Red, teal"], "Which size?": ["chosen": ["Large"]]]] as NSDictionary)
        await watched.until { Self.request($0, 12)?.closed != nil }
        #expect(Self.request(conversation, 12).map { ChatWords.folded($0, harness: "Claude Code", person: "dana", on: .mac).line } == "Colors: Red, teal · Size: Large")
        conversation.stopFollowing()
    }

    /// A request being answered, or answered, takes no second answer, in the pane's order: the
    /// second press comes before the card is drawn again; the first answer folds as this Mac's.
    @Test func aRequestBeingAnsweredTakesNoSecondAnswer() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 8), gate = HoldingDesk(desk, holding: "/requests/\(Self.ids.allow)")
        let (watched, _) = Self.following(gate)
        let conversation = watched.conversation
        await watched.until { $0.model.held.count == 1 }
        let first = Task { await conversation.answer(Self.ids.allow, with: .allow) }
        await gate.holding()
        #expect(await conversation.answer(Self.ids.allow, with: .deny(nil)) == false)
        #expect(gate.arrived == 1, "a second answer was sent while the first was")
        gate.release()
        #expect(await first.value)
        await watched.until { Self.request($0, 8)?.closed != nil }
        #expect(Self.request(conversation, 8).map { ChatWords.folded($0, harness: "Claude Code", person: "dana", on: .mac).line } == "Create probe-c.txt via xargs touch · Allowed")
        #expect(await conversation.answer(Self.ids.allow, with: .allow) == false && gate.arrived == 1, "an answered request was answered again")
        conversation.stopFollowing()
    }

    /// An answer refused after its request closed and the harness asked another by the same id, its
    /// ids restarting with its process, is said on the request it was sent for: the one asked since
    /// stays open and refused nothing.
    @Test func anAnswerRefusedLateIsSaidOnTheRequestItWasSentFor() async throws {
        let desk = try ChatDesk(), gate = HoldingDesk(desk, holding: "/requests/1")
        try desk.append("message", to: six)
        try desk.append("permission", to: six, ["id": "1", "call": "call_a"])
        let (watched, _) = Self.following(gate)
        let conversation = watched.conversation
        await watched.until { $0.model.held.count == 1 }
        let pressed = Task { await conversation.answer("1", with: .allow) }
        await gate.holding()
        let meanwhile: [(String, [String: any Sendable])] = [("answered", ["request": "1", "decision": "allow", "by": "uday"]), ("turn_ended", [:]), ("message", ["text": "again"]), ("permission", ["id": "1", "call": "call_b"])]
        for (type, fields) in meanwhile {
            try desk.append(type, to: six, fields)
        }
        await watched.until { $0.model.last == 6 && $0.model.held.count == 1 }
        desk.refuse(.answer, as: "refusal-chat-request-answered")
        gate.release()
        #expect(await pressed.value == false)
        let asked = try #require(Self.request(conversation, 6))
        #expect(asked.closed == nil && asked.refusal == nil && asked.sending == nil, "the request asked since took the refusal: \(asked)")
        #expect(Self.request(conversation, 2)?.refusal != nil && conversation.model.held.count == 1)
        conversation.stopFollowing()
    }

    /// What the person chose or opened on a card is not that of a later one its harness asked by
    /// the same id.
    @Test func aRequestAskedByAnEarlierOnesIdStartsWithNothingChosenOrOpened() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: six)
        try desk.append("question", to: six, ["id": "1"])
        let (watched, _) = Self.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.model.held.count == 1 }
        conversation.drafts["1", default: QuestionDraft()].write("teal", in: 0, multiple: false)
        conversation.disclosed.insert("1")
        let again: [(String, [String: any Sendable])] = [("withdrawn", ["id": "1"]), ("turn_ended", [:]), ("message", ["text": "again"]), ("question", ["id": "1"])]
        for (type, fields) in again {
            try desk.append(type, to: six, fields)
        }
        await watched.until { $0.model.last == 6 && $0.model.held.count == 1 }
        #expect(conversation.drafts["1"] == nil && !conversation.disclosed.contains("1"))
        conversation.stopFollowing()
    }

    /// The composer's words go to the oldest request held that takes them: past a question of two
    /// questions to the permission after it.
    @Test func theComposersWordsPassAQuestionThatTakesNone() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 12)
        try desk.append("permission", to: six)
        let (watched, _) = Self.following(desk)
        await watched.until { $0.model.held.count == 2 }
        #expect(watched.conversation.redirect == .deny("req-2") && watched.conversation.composer.verb == .send)
        watched.conversation.stopFollowing()
    }

    /// A mode the harness refuses is not the mode in force: the menu goes back to the one before;
    /// a refusal of another request, or after the harness took the mode, changes nothing.
    @Test func aModeTheHarnessRefusesGoesBackToTheOneBefore() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, _) = Self.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.model.last == 19 }
        await conversation.setMode("plan")
        await watched.until { $0.mode == "plan" }
        let refused = "That mode is not one this chat has."
        try desk.append("refused", to: six, ["id": "mode-\(conversation.model.last)", "words": refused])
        await watched.until { $0.model.last == 21 }
        #expect(conversation.mode == "default", "the menu says a mode the harness refused")
        await conversation.setMode("acceptEdits")
        await watched.until { $0.mode == "acceptEdits" }
        let asked = conversation.model.last
        try desk.append("refused", to: six, ["id": "another", "words": refused])
        try desk.append("mode_changed", to: six, ["mode": "acceptEdits"])
        try desk.append("refused", to: six, ["id": "mode-\(asked)", "words": refused])
        await watched.until { $0.model.last == asked + 3 }
        #expect(conversation.mode == "acceptEdits")
        conversation.stopFollowing()
    }

    /// The models a harness lists are the chat's to choose from; one asked for is in force at once
    /// and stays through a turn that names the model it stands for; one the harness refuses goes
    /// back to the one before, in the harness's words and with no row, until a message is said; a
    /// turn that ran on another model says that one.
    @Test func aModelAskedForIsInForceUntilTheHarnessRefusesItInItsWords() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, _) = Self.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.model.last == 19 }
        #expect(conversation.model.models.isEmpty, "a chat whose harness listed no models has none to choose")
        try desk.append("models", to: six)
        try desk.append("model_set", to: six, ["model": "swift", "request": "m-1"])
        await watched.until { $0.model.last == 21 }
        #expect(conversation.model.models.map(\.name) == ["swift", "deep"] && conversation.model.model == "swift")
        try desk.append("model_changed", to: six, ["model": "swift"])
        try desk.append("session", to: six, ["model": "swift-2"])
        try desk.append("model_set", to: six, ["model": "deep", "request": "m-2"])
        await watched.until { $0.model.last == 24 }
        #expect(conversation.model.model == "deep" && conversation.model.modelRefused == nil)
        let rows = conversation.model.rows.count, refused = "Model 'deep' not found"
        try desk.append("refused", to: six, ["id": "m-2", "words": refused])
        await watched.until { $0.model.last == 25 }
        #expect(conversation.model.model == "swift", "a turn on the model the choice stands for keeps the choice")
        #expect(conversation.model.modelRefused == refused && conversation.model.rows.count == rows)
        try desk.append("message", to: six)
        try desk.append("session", to: six, ["model": "other"])
        await watched.until { $0.model.last == 27 }
        #expect(conversation.model.modelRefused == nil && conversation.model.model == "other")
        conversation.stopFollowing()
    }

    /// Two changes of mode asked one after the other, both refused, leave the mode in force before
    /// them; the later refused first, the same.
    @Test(arguments: [false, true]) func twoRefusedModesGoBackToTheModeInForce(laterFirst: Bool) async throws {
        let desk = try ChatDesk("chat-items-answered", through: 19)
        let (watched, _) = Self.following(desk)
        let conversation = watched.conversation
        await watched.until { $0.model.last == 19 }
        await conversation.setMode("plan")
        await conversation.setMode("acceptEdits")
        await watched.until { $0.model.last == 21 && $0.mode == "acceptEdits" }
        for id in laterFirst ? ["mode-21", "mode-20"] : ["mode-20", "mode-21"] {
            try desk.append("refused", to: six, ["id": id, "words": "That mode is not one this chat has."])
        }
        await watched.until { $0.model.last == 23 }
        #expect(conversation.mode == "default", "both changes were refused, and the menu says \(conversation.mode)")
        conversation.stopFollowing()
    }

    /// "/" and a command the session lists that is no skill is never sent: the box keeps it and
    /// says so. A skill, a name the session does not list and "/" apart from its name are words.
    @Test func aCommandThatIsNoSkillIsNotSent() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 3)
        let (watched, readers) = Self.following(desk)
        let conversation = watched.conversation
        #expect(await conversation.send("/clear", following: readers) == nil && said(desk) == ["/clear"], "nothing is known of a session not yet read")
        await watched.until { $0.model.session != nil }
        for typed in ["/clear", "/model opus-5.5", "/clear\nnow"] {
            #expect(await conversation.send(typed, following: readers) == typed)
            let name = typed.dropFirst().prefix { !$0.isWhitespace }
            #expect(conversation.notices == [.refused("/\(name) is not available in a chat.")])
        }
        #expect(said(desk) == ["/clear"])
        let words = ["/code-review the berths", "/nosuchthing", "/ clear", "/clearly", "say /clear"]
        for typed in words {
            #expect(await conversation.send(typed, following: readers) == nil)
        }
        #expect(said(desk) == ["/clear"] + words && conversation.notices.isEmpty)
        conversation.stopFollowing()
    }

    /// Always Allow is offered exactly where the card has its words.
    @Test func alwaysIsOfferedOnlyWithWords() throws {
        let permission = try JSONDecoder().decode(ChatItem.Permission.self, from: Data(#"{"id":"p","call":"c","kind":"command","words":"Run","detail":{"type":"teleport"},"always":[{"words":[]}],"clipped":false}"#.utf8))
        #expect(!ChatModel.Request(asked: .permission(permission)).offersAlways && ChatWords.always(permission) == nil)
    }

    /// "/" lists the session's skills as the person types, and none of its other commands; nothing
    /// before the session item.
    @Test func slashListsOnlyTheSkills() async throws {
        let desk = try ChatDesk("chat-items-answered", through: 3)
        let (watched, _) = Self.following(desk)
        #expect(watched.conversation.named("").isEmpty)
        await watched.until { $0.model.session != nil }
        let session = try #require(watched.conversation.model.session)
        #expect(session.commands.contains("clear") && !session.skills.contains("clear"))
        #expect(watched.conversation.named("") == session.skills && watched.conversation.named("clear").isEmpty)
        #expect(watched.conversation.named("REVIEW") == ["code-review"])
        watched.conversation.stopFollowing()
        #expect(ChatWords.slash("/co") == "co" && ChatWords.slash("/") == "" && ChatWords.slash("/code-review x") == nil && ChatWords.slash("hi") == nil)
    }

    @Test func aFailedTurnSaysWhatCameOfItsLogin() {
        #expect(ChatWords.login(.refused) == "The login was refused." && ChatWords.login(.undelivered) == "Sail could not hand over the login.")
        #expect(ChatWords.login(.limited(resets: "15:00 UTC")) == "The login is out of quota until 15:00 UTC." && ChatWords.login(.limited(resets: nil)) == "The login is out of quota.")
        #expect(ChatWords.login(.unknown("tired")) == nil && ChatWords.login(nil) == nil)
    }
}
