import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import SailWorkbench
import Testing

func page(_ exchange: Exchange) throws -> ChatPage {
    try Endpoint<ChatPage>.chat(five, after: 0).decode(HTTPResponse(status: exchange.status, body: exchange.body))
}

func page(_ golden: String) throws -> ChatPage {
    try page(Exchange(golden))
}

/// The server's own item of every type, in `chat/items.json`, as one page.
func written() throws -> ChatPage {
    try page(Exchange(method: "GET", path: "/", status: 200, body: Data(Goldens.bytes("chat/items.json"))))
}

/// What the server answers `endpoint` with, as `golden` recorded it: its refusal.
func refusal<Response>(_ endpoint: Endpoint<Response>, _ golden: String) throws -> SailError {
    let exchange = try Exchange(golden)
    guard case let .failure(refusal) = Result(catching: { () throws(SailError) in try endpoint.decode(HTTPResponse(status: exchange.status, body: exchange.body)) }) else {
        throw GoldenError(reason: "\(golden) is no refusal")
    }
    return refusal
}

/// How many times `text` is drawn: as a row, above the composer, or sending.
func drawn(_ model: ChatModel, _ text: String) -> Int {
    model.rows.filter { $0.kind == .said(text, attachments: []) }.count + model.queued.filter { $0.text == text }.count
        + model.sending.filter { $0.text == text }.count
}

/// Everything a view reads of a model.
struct Seen: Equatable {
    let rows: [ChatModel.Row]
    let last: Int64
    let ended: Bool
    let turnOpen: Bool
    let state: ChatState
    let mode: String?
    let title: String?
    let queued: [ChatModel.Queued]
    let held: [Int]
    let composer: Composer
}

extension ChatModel {
    var seen: Seen {
        Seen(rows: rows, last: last, ended: ended, turnOpen: turnOpen, state: state, mode: mode, title: title, queued: queued, held: held, composer: composer)
    }

    func row(_ seq: Int64) -> Int? {
        rows.firstIndex { $0.id == seq }
    }

    func card(_ seq: Int64) -> Request? {
        row(seq).flatMap(request(at:))
    }

    func text(_ row: Int) -> Text? {
        guard case let .text(text) = rows[row].kind else { return nil }
        return text
    }

    func tool(_ seq: Int64) -> Tool? {
        guard let row = row(seq), case let .tool(tool) = rows[row].kind else { return nil }
        return tool
    }

    mutating func read(_ chat: String, from desk: ChatDesk) async throws {
        take(.page(try await client(desk).send(.chat(chat, after: last))))
    }
}

extension String {
    func repeated(_ count: Int) -> String {
        String(repeating: self, count: count)
    }
}

func answered(_ request: ChatModel.Request?) -> ChatItem.Answered? {
    guard case let .answered(answered)? = request?.closed else { return nil }
    return answered
}

@Suite(.timeLimit(.minutes(1))) struct ChatModelTests {
    static func logs() throws -> [[ChatPage]] {
        [try [page("chat-items"), page("chat-items-after"), page("chat-items-ended")], [try page("chat-items-answered")], [try written()]]
    }

    /// Invariant 2: a golden log taken in any chunking, pages read again and overlapping, is the
    /// model of it taken whole.
    @Test(arguments: 0 ..< 3) func everyItemIsTakenOnceInOrderInAnyChunking(log: Int) throws {
        let pages = try Self.logs()[log]
        let items = pages.flatMap(\.items), ended = pages.last?.ended == true
        var whole = ChatModel()
        whole.take(items, ended: ended)
        for seed in UInt64(0) ..< 200 {
            var generator = SeededGenerator(seed: seed), model = ChatModel(), from = 0
            while from < items.count {
                let again = Int.random(in: 0 ... min(from, 3), using: &generator)
                let to = min(items.count, from + Int.random(in: 0 ... 4, using: &generator))
                model.take(items[(from - again) ..< to], ended: false)
                if Bool.random(using: &generator) { model.take(items[(from - again) ..< to], ended: false) }
                from = to
            }
            model.take(items.suffix(2), ended: ended)
            #expect(model.seen == whole.seen, "seed \(seed)")
        }
    }

    /// Invariant 3: the state of each golden log, and of it cut short, is what the server's
    /// listing says of a log like it (`ChatListing.state`).
    @Test func theStateIsTheServersForEachGoldenLog() throws {
        func state(_ pages: [ChatPage], through seq: Int64 = .max) -> ChatState {
            var model = ChatModel()
            for page in pages { model.take(page.items.filter { $0.seq <= seq }, ended: page.ended && seq == .max) }
            return model.state
        }
        let items = try page("chat-items"), after = try page("chat-items-after"), ended = try page("chat-items-ended")
        #expect(state([items], through: 4) == .working)
        #expect(state([items]) == .yourTurn)
        #expect(state([items, after]) == .working)
        #expect(state([items, after, ended]) == .ended)
        let answered = try page("chat-items-answered")
        #expect(state([answered], through: 1) == .idle)
        #expect(state([answered], through: 3) == .working)
        #expect(state([answered], through: 4) == .needsYou)
        #expect(state([answered], through: 5) == .working)
        #expect(state([answered]) == .yourTurn)
        let written = try written()
        #expect(state([written], through: 19) == .needsYou)
        #expect(state([written], through: 23) == .yourTurn)
        #expect(state([written], through: 30) == .working)
        #expect(state([written], through: 31) == .error)
        #expect(state([written]) == .yourTurn, "a signed-out turn needs the person only when its turn ends after it")
    }

    /// Invariant 3 against the server itself: the log of each chat the listing golden names is the
    /// state the listing gives that chat (`ClientGoldensTest.recordChatList`).
    @Test(arguments: ["working", "needs-you", "your-turn", "error", "ended"])
    func eachListedChatsLogIsTheStateTheListingGivesIt(chat: String) throws {
        let log = try Exchange("chat-items-listed-\(chat)")
        let id = try #require(log.path.split(separator: "/").dropFirst(2).first.map(String.init))
        let listing = try Endpoint.sessions(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: try Exchange("workspace-sessions-chats").body))
        let row = try #require(listing.chats.first { $0.name == id })
        var model = ChatModel()
        model.take(.page(try page(log)))
        #expect(Open(model.state) == row.state)
        #expect(model.title == row.title)
    }

    /// The listing's idle chat has no item yet: a model of an empty log is idle and untitled.
    @Test func theListedIdleChatIsAnEmptyLog() throws {
        let listing = try Endpoint.sessions(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: try Exchange("workspace-sessions-chats").body))
        let idle = try #require(listing.chats.first { $0.name == "00000000-0000-7000-8000-000000000021" })
        var model = ChatModel()
        model.take([], ended: false)
        #expect(Open(model.state) == idle.state && idle.state == .known(.idle) && model.title == idle.title)
    }

    /// A turn is an error only when its `turn_ended` follows its `failed`: one cut after it failed
    /// (a restart) is the person's turn, as the server lists it.
    @Test func aFailedTurnCutIsThePersonsTurn() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c")
        try desk.append("failed", to: "c")
        try desk.append("interrupted", to: "c")
        var model = ChatModel()
        try await model.read("c", from: desk)
        #expect(model.state == .yourTurn)
        try desk.append("message", to: "c")
        try desk.append("failed", to: "c")
        try desk.append("turn_ended", to: "c")
        try await model.read("c", from: desk)
        #expect(model.state == .error)
    }

    /// Scenario 3: each card of the answered golden closed as it was: denied with words, allowed
    /// always where offered, allowed, answered, approved, withdrawn; the turn stopped; plan mode.
    @Test func theAnsweredGoldenClosesEachCardAsItWasClosed() throws {
        var model = ChatModel()
        model.take(.page(try page("chat-items-answered")))
        let denied = answered(model.card(4))
        #expect(denied?.decision == .known(.deny) && denied?.message == "use the existing spinner instead" && denied?.by == "dana")
        #expect(answered(model.card(6))?.decision == .known(.allowAlways) && model.card(6)?.offersAlways == true)
        #expect(answered(model.card(8))?.decision == .known(.allow) && model.card(8)?.offersAlways == false)
        #expect(answered(model.card(12))?.answers?.map(\.own) == [nil, "teal, but only on weekends"])
        #expect(answered(model.card(14))?.decision == .known(.allow))
        #expect(model.card(16)?.closed == .withdrawn)
        #expect(model.rows.last?.kind == .note(.stopped))
        #expect(model.held.isEmpty && model.mode == "plan" && model.state == .yourTurn && model.title == "hi")
    }

    /// Scenario 5: another Mac answers the card this one was answering: closed, answered by uday.
    @Test func aRequestAnsweredOnAnotherMacClosesItsCard() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c")
        try desk.append("permission", to: "c")
        var model = ChatModel()
        try await model.read("c", from: desk)
        #expect(model.state == .needsYou && model.composer == Composer(verb: .queue, stop: .stop, changes: false))
        model.answer(at: try #require(model.row(of: "req-2")), with: .allow)
        #expect(model.card(2)?.sending == .allow)
        try desk.append("answered", to: "c", ["request": "req-2", "by": "uday", "decision": "allow"])
        try await model.read("c", from: desk)
        #expect(answered(model.card(2))?.by == "uday" && model.card(2)?.sending == nil)
        #expect(model.held.isEmpty && model.state == .working)
    }

    /// A harness's request ids restart with its process, so two requests may share one: an answer
    /// or a withdrawal by that id reaches the one held, though another was asked by it since.
    @Test func anAnswerOrAWithdrawalByAnIdReachesTheRequestHeld() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c")
        try desk.append("permission", to: "c", ["id": "1", "call": "call_a"])
        try desk.append("permission", to: "c", ["id": "1", "call": "call_b"])
        try desk.append("answered", to: "c", ["request": "1", "decision": "allow"])
        var model = ChatModel()
        try await model.read("c", from: desk)
        let older = try #require(model.row(2))
        #expect(model.card(3)?.closed != nil && model.held == [older] && model.row(of: "1") == older)
        try desk.append("withdrawn", to: "c", ["id": "1"])
        try await model.read("c", from: desk)
        #expect(model.card(2)?.closed == .withdrawn && model.held.isEmpty && model.state == .working)
    }

    /// Scenario 6: an answer the server refuses closes the card in the server's words, which stay
    /// when the item that closed it there arrives.
    @Test(arguments: [
        (16 as Int64, "00000000-0000-7000-8000-000000000014", "refusal-chat-request-withdrawn", "Claude Code no longer waits for this answer, so it was not sent."),
        (4, "00000000-0000-7000-8000-000000000007", "refusal-chat-request-answered", "You answered this at 09:00:00 UTC: deny."),
    ])
    func anAnswerTheServerRefusesKeepsItsWords(seq: Int64, id: String, golden: String, words: String) throws {
        let log = try page("chat-items-answered")
        var model = ChatModel()
        model.take(log.items.prefix(Int(seq)), ended: false)
        #expect(model.state == .needsYou)
        let row = try #require(model.row(of: id))
        model.answer(at: row, with: .allow)
        model.notAnswered(at: row, try refusal(.answer(id, chat: six, with: .allow), golden))
        #expect(model.card(seq)?.sending == nil && model.card(seq)?.closed == .refused)
        #expect(model.card(seq)?.refusal?.description == words)
        #expect(model.held.isEmpty && model.state == .working)
        model.take(log.items.prefix(Int(seq) + 1), ended: false)
        #expect(model.card(seq)?.closed != .refused && model.card(seq)?.closed != nil)
        #expect(model.card(seq)?.refusal?.description == words)
    }

    /// An answer that did not reach the server leaves its card open to answer again, saying why.
    @Test func anAnswerNotDeliveredLeavesItsCardHeld() throws {
        let id = "00000000-0000-7000-8000-000000000011"
        var model = ChatModel()
        model.take(try page("chat-items-answered").items.prefix(10), ended: false)
        let row = try #require(model.row(of: id))
        model.answer(at: row, with: .allow)
        model.notAnswered(at: row, .unreachable("the network went away"))
        #expect(model.card(10)?.sending == nil && model.card(10)?.closed == nil && model.card(10)?.refusal == .unreachable("the network went away"))
        #expect(model.held == [row] && row == model.row(10) && model.state == .needsYou)
        model.answer(at: row, with: .allow)
        #expect(model.card(10)?.sending == .allow && model.card(10)?.refusal == nil)
    }

    /// The same words said on another device never take this Mac's send: if it then fails, its
    /// words and the reason still come back.
    @Test func theSameWordsElsewhereNeverTakeThisMacsSend() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c", ["text": "hi"])
        try desk.append("turn_ended", to: "c")
        var model = ChatModel()
        try await model.read("c", from: desk)
        let send = model.send("yes")
        try desk.append("message", to: "c", ["text": "yes"])
        try await model.read("c", from: desk)
        #expect(drawn(model, "yes") == 1)
        model.notSent(send, .unreachable("the network went away"))
        #expect(model.unsent.map(\.id) == [send] && model.unsent.map(\.text) == ["yes"])
        #expect(model.unsent.map(\.reason) == [.unreachable("the network went away")])
    }

    /// An answer naming no request this app read, while it holds none it could not read, leaves
    /// nothing counted: two unreadable requests held later close only once both are accounted for.
    @Test func aStrayAnswerCountsForNoUnreadableRequestHeldLater() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c")
        try desk.append("answered", to: "c", ["request": "a newer kind's", "by": "uday", "decision": "allow"])
        let first = try desk.append("permission", to: "c", ["id": 1])
        let second = try desk.append("permission", to: "c", ["id": 2])
        var model = ChatModel()
        try await model.read("c", from: desk)
        try desk.append("answered", to: "c", ["request": "the first's", "by": "uday", "decision": "allow"])
        try await model.read("c", from: desk)
        #expect(model.card(first)?.closed == nil && model.card(second)?.closed == nil && model.held.count == 2)
    }

    /// Answers for requests this app could not read close none of them until each is accounted
    /// for, so none closes on another's answer.
    @Test func answersToUnreadableRequestsNeverCloseTheWrongOne() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c")
        let first = try desk.append("permission", to: "c", ["id": 1])
        let second = try desk.append("permission", to: "c", ["id": 2])
        var model = ChatModel()
        try await model.read("c", from: desk)
        try desk.append("answered", to: "c", ["request": "the second's", "by": "uday", "decision": "allow"])
        try await model.read("c", from: desk)
        #expect(model.card(first)?.closed == nil && model.card(second)?.closed == nil && model.held.count == 2)
        try desk.append("withdrawn", to: "c", ["id": "the first's"])
        try await model.read("c", from: desk)
        #expect(model.card(first)?.closed == .ended && model.card(second)?.closed == .ended && model.held.isEmpty)
    }

    /// The tab's title is the server's: its first line with words, blanks and bidi controls one
    /// space, cut on a whole word, or a whole grapheme, within 80 code points (`ChatListingTest`'s
    /// vectors); only the first message titles a chat.
    @Test func theTitleIsTheServersTitle() async throws {
        let eighty = "word ".repeated(15) + "aaaaa", family = "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        let flag = "\u{1F1FA}\u{1F1F8}", zalgo = "e" + String(repeating: "\u{0301}", count: 100)
        let kept = "\u{1F469}\u{200D}\u{1F467} \u{2764}\u{FE0F} e\u{200C}f \u{200F}ok \u{200E}ok \u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        let vectors: [(String, String?)] = [
            ("Why does PierTest time out on CI?", "Why does PierTest time out on CI?"),
            ("Add the new berths\r\nat pier 4\nand more", "Add the new berths"),
            ("Add the new berths\u{2028}at pier 4", "Add the new berths"),
            (eighty, eighty), (eighty + " more", eighty), (eighty + "b more", "word ".repeated(15).trimmingCharacters(in: .whitespaces)),
            (String(repeating: "\u{1D11E}", count: 100), String(repeating: "\u{1D11E}", count: 80)),
            (String(repeating: "a", count: 79) + "\u{1F600}" + String(repeating: "b", count: 10), String(repeating: "a", count: 79) + "\u{1F600}"),
            (" \t\n\r\n\u{A0}\u{2003} ", nil), ("\u{7}\u{1B}\u{0}", nil), ("\u{85}\u{9B} ", nil), ("\u{200B}\u{2060}\u{FEFF}\u{200D}", nil), ("\u{202E}\u{2066}\u{2069}", nil),
            ("\u{200B}\nFix the bug", "Fix the bug"),
            ("\u{202E}upload limit\u{202C}", "upload limit"), ("\u{202E}fix\tthe berths", "fix the berths"),
            ("a\u{202A}b\u{202B}c\u{202C}d\u{202D}e\u{2066}f\u{2067}g\u{2068}h\u{2069}i j", "a b c d e f g h i j"),
            ("\u{2067}" + "word ".repeated(20) + "\u{2069}", "word ".repeated(16).trimmingCharacters(in: .whitespaces)),
            (kept, kept), ("x" + family.repeated(12), "x" + family.repeated(11)), ("x" + flag.repeated(40), "x" + flag.repeated(39)),
            (zalgo, String(String.UnicodeScalarView(zalgo.unicodeScalars.prefix(80)))),
            ("\n".repeated(1030) + "hello", nil), ("\n".repeated(1019) + "hello", "hello"), ("\n".repeated(1020) + "hello", "hell"),
        ]
        for (said, title) in vectors {
            #expect(ChatModel.title(said) == title, "\(said.unicodeScalars.map { String($0.value, radix: 16) })")
        }
        let desk = try ChatDesk()
        try desk.append("message", to: "c", ["text": "\u{200B}"])
        try desk.append("message", to: "c", ["text": "Fix the berths"])
        var model = ChatModel()
        try await model.read("c", from: desk)
        #expect(model.title == nil)
    }

    /// Scenario 7: a message sent while the agent works waits above the composer, drawn once,
    /// until delivered, then sits in the conversation where it went in.
    @Test func aMessageSentWhileWorkingWaitsAboveTheComposerThenMovesIn() async throws {
        let desk = try ChatDesk("chat-items"), client = client(desk)
        var model = ChatModel()
        try desk.append("message", to: five, ["text": "fix it"])
        desk.turnOpen(five, true)
        try await model.read(five, from: desk)
        #expect(model.composer.verb == .queue)
        let send = model.send("and this")
        #expect(model.sending.map(\.queued) == [true] && drawn(model, "and this") == 1)
        model.sent(send, try await client.send(.send("and this", chat: five)))
        #expect(drawn(model, "and this") == 1)
        try await model.read(five, from: desk)
        #expect(model.queued.map(\.text) == ["and this"] && model.sending.isEmpty && drawn(model, "and this") == 1)
        desk.turnOpen(five, false)
        try desk.append("turn_ended", to: five)
        try desk.append("delivered", to: five, ["message": 7])
        try await model.read(five, from: desk)
        #expect(model.queued.isEmpty && model.rows.last?.id == 7 && model.rows.last?.kind == .said("and this", attachments: []))
        #expect(drawn(model, "and this") == 1 && model.state == .working)
    }

    /// Scenario 8: a send whose answer is lost, its item read before or after, is one message; its
    /// words come back with the reason and are said maybe sent, so no Return sends them twice; the
    /// app never sends it again.
    @Test(arguments: [true, false]) func aSendWhoseAnswerIsLostIsOneMessage(itemFirst: Bool) async throws {
        let desk = try ChatDesk("chat-items")
        var model = ChatModel()
        try await model.read(five, from: desk)
        let send = model.send("hi there")
        _ = try await client(desk).send(.send("hi there", chat: five))
        if itemFirst {
            try await model.read(five, from: desk)
            #expect(drawn(model, "hi there") == 1)
            model.notSent(send, .unreachable("the connection broke"))
        } else {
            model.notSent(send, .unreachable("the connection broke"))
            #expect(model.unsent.map(\.maybeSent) == [false])
            try await model.read(five, from: desk)
        }
        #expect(model.unsent == [ChatModel.Unsent(id: send, text: "hi there", attachments: [], reason: .unreachable("the connection broke"), maybeSent: true)])
        #expect(drawn(model, "hi there") == 1)
        #expect(desk.requests.filter { $0.method == .post }.count == 1)
    }

    /// A send that really failed is never said maybe sent by an earlier send of the same words
    /// whose item the reader reads late, whether that send's answer bound it or not.
    @Test(arguments: [true, false]) func anEarlierSendOfTheSameWordsNeverMakesAFailedOneMaybeSent(bound: Bool) async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c", ["text": "hi"])
        try desk.append("turn_ended", to: "c")
        var model = ChatModel()
        try await model.read("c", from: desk)
        let first = model.send("yes")
        let taken = try await client(desk).send(.send("yes", chat: "c"))
        if bound { model.sent(first, taken) }
        let second = model.send("yes")
        model.notSent(second, .unreachable("the network went away"))
        try await model.read("c", from: desk)
        #expect(model.unsent.map(\.maybeSent) == [false])
        #expect(drawn(model, "yes") == 1)
    }

    /// Every send that fails is unsent, in order, with its reason, until the view dismisses it;
    /// each later message of the same words makes maybe sent the first one still listed and not
    /// yet maybe sent.
    @Test func everyFailedSendIsUnsentUntilDismissed() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c", ["text": "hi"])
        try desk.append("turn_ended", to: "c")
        var model = ChatModel()
        try await model.read("c", from: desk)
        let first = model.send("yes"), again = model.send("yes"), tests = model.send("and run the tests")
        model.notSent(first, .unreachable("the network went away"))
        model.notSent(again, .unreachable("the network went away"))
        model.notSent(tests, .unreachable("the server restarted"))
        #expect(model.unsent.map(\.id) == [first, again, tests] && model.sending.isEmpty)
        #expect(model.unsent.map(\.reason) == [.unreachable("the network went away"), .unreachable("the network went away"), .unreachable("the server restarted")])
        model.dismiss(tests)
        try desk.append("message", to: "c", ["text": "and run the tests"])
        try await model.read("c", from: desk)
        #expect(model.unsent.map(\.id) == [first, again] && model.unsent.map(\.maybeSent) == [false, false])
        try desk.append("message", to: "c", ["text": "yes"])
        try await model.read("c", from: desk)
        #expect(model.unsent.map(\.maybeSent) == [true, false])
        try desk.append("message", to: "c", ["text": "yes"])
        try await model.read("c", from: desk)
        #expect(model.unsent.map(\.maybeSent) == [true, true])
        model.dismiss(first)
        model.dismiss(again)
        #expect(model.unsent.isEmpty)
    }

    /// A send's answer names its item: the same words said on another Mac just before are that
    /// Mac's message, and this one's stays sending until its own arrives.
    @Test func aSentMessageIsTheItemOfItsSeq() async throws {
        let desk = try ChatDesk("chat-items"), client = client(desk)
        var model = ChatModel()
        try await model.read(five, from: desk)
        let send = model.send("again")
        try desk.append("message", to: five, ["text": "again"])
        model.sent(send, try await client.send(.send("again", chat: five)))
        model.take(try await client.send(.chat(five, after: 5)).items.prefix(1), ended: false)
        #expect(model.sending.map(\.id) == [send] && drawn(model, "again") == 2)
        try await model.read(five, from: desk)
        #expect(model.sending.isEmpty && model.rows.suffix(2).map(\.id) == [6, 7] && drawn(model, "again") == 2)
    }

    /// A send the server refuses gives its text back for the draft with the server's words, and
    /// is not sent again.
    @Test func aSendRefusedGivesItsTextBackAndIsNeverSentAgain() async throws {
        let desk = try ChatDesk("chat-items")
        var model = ChatModel()
        try await model.read(five, from: desk)
        desk.end(five)
        let send = model.send("more")
        do throws(SailError) {
            _ = try await client(desk).send(.send("more", chat: five))
            Issue.record("an ended chat took a message")
        } catch {
            model.notSent(send, error)
            #expect(model.unsent.map(\.reason.description) == ["This chat has ended, so it takes no message."] && model.unsent.map(\.maybeSent) == [false])
        }
        #expect(drawn(model, "more") == 0 && desk.requests.filter { $0.method == .post }.count == 1)
    }

    /// Invariant 6: Send while no turn is open; Queue and Stop while one is, stopping until it
    /// closes; the mode only between turns; nothing once ended.
    @Test func theComposerFollowsTheTurn() throws {
        let log = try page("chat-items-answered")
        var model = ChatModel()
        #expect(model.composer == Composer(verb: .send, stop: nil, changes: true))
        model.stop()
        #expect(!model.stopping)
        model.take(log.items.prefix(2), ended: false)
        #expect(model.composer == Composer(verb: .queue, stop: .stop, changes: false))
        model.stop()
        #expect(model.composer.stop == .stopping)
        model.notStopping()
        #expect(model.composer.stop == .stop)
        model.stop()
        model.take(log.items.prefix(19), ended: false)
        #expect(model.composer == Composer(verb: .send, stop: nil, changes: true) && !model.stopping)
        model.take([], ended: true)
        #expect(model.composer == Composer(verb: nil, stop: nil, changes: false))
    }

    /// A request this app cannot read can only be stopped; an answer for an id it never read
    /// closes it.
    @Test func onlyStopAnswersARequestThisAppCannotRead() throws {
        let log = try page(Exchange("chat-items-answered").altered(at: ["items", 3, "id"], to: nil))
        var model = ChatModel()
        model.take(log.items.prefix(4), ended: false)
        #expect(model.card(4)?.asked == .unreadable && model.card(4)?.id == nil)
        #expect(model.state == .needsYou && model.composer == Composer(verb: nil, stop: .stop, changes: false))
        model.take(log.items.prefix(5), ended: false)
        #expect(answered(model.card(4))?.decision == .known(.deny))
        #expect(model.card(4).map { ChatWords.folded($0, harness: "Claude Code", person: "dana", on: .mac) } == ChatWords.Folded(asked: ChatWords.unreadable, outcome: "Not allowed: use the existing spinner instead"))
        #expect(model.held.isEmpty && model.composer.verb == .queue)
    }

    /// Invariant 7: the server's own items as rows: messages, text, a row per tool with its
    /// result joined by id, cards, the one-line notes, the error cards; nothing for what is no row.
    @Test func theServersItemsAreTheRowsAViewDraws() throws {
        var model = ChatModel()
        model.take(.page(try written()))
        #expect(model.rows.map(\.id) == [1, 3, 8, 9, 10, 11, 12, 13, 14, 15, 17, 18, 19, 21, 22, 23, 24, 25, 27, 28, 29, 30, 32])
        #expect(model.rows.last?.kind == .signedOut(ChatModel.SignedOut(message: "hi", attachments: ["/home/dev/.sail/drops/0f8fad5b-d9cb-469f-a165-70867728950e/1-shot.png"])), "a signed-out turn names the message it was sent for and what it carried")
        #expect(model.rows[1].kind == .note(.told("Sail restarted, so the turn stopped.")))
        #expect(model.text(2)?.blocks.blocks == [.paragraph("Reading the file.")] && model.text(3)?.under == "toolu_sub")
        #expect(model.tool(10)?.state == .done && model.tool(10)?.done?.output == "BUILD SUCCESSFUL" && model.tool(11)?.state == .running)
        #expect(model.card(19)?.closed == .withdrawn && model.card(17)?.closed == .ended && model.card(18)?.closed == .ended)
        guard case let .note(.retrying(retrying)) = model.rows[13].kind, case .note(.compacted) = model.rows[14].kind,
              case .note(.unreadable) = model.rows[17].kind, case let .failed(failed) = model.rows[21].kind
        else {
            Issue.record("the notes and error cards are not where their items are")
            return
        }
        #expect(retrying.attempt == 1 && failed.words == "The model stopped.")
        #expect(model.rows[15].kind == .note(.stopped) && model.mode == "acceptEdits")
    }

    /// A tool row is said failed by its result; a row the server clipped says so; an item this
    /// app cannot read is one line in its place.
    @Test func aRowSaysWhatItsItemsSay() async throws {
        let desk = try ChatDesk()
        try desk.append("tool", to: "c", ["clipped": true])
        try desk.append("tool_done", to: "c", ["failed": true])
        try desk.append("text", to: "c", ["clipped": true])
        try desk.append("text", to: "c")
        try desk.append("compacted", to: "c", ["tokens_before": "many"])
        var model = ChatModel()
        try await model.read("c", from: desk)
        #expect(model.tool(1)?.state == .failed && model.tool(1)?.call.clipped == true)
        #expect(model.text(1)?.clipped == true && model.rows.count == 3 && model.rows[2].kind == .note(.undecodable))
    }

    /// A sub-agent's items gather under the tool row that started it, its own text and tools joined there.
    @Test func aSubAgentsItemsGatherUnderTheRowThatStartedIt() async throws {
        let desk = try ChatDesk()
        try desk.append("tool", to: "c", ["id": "toolu_task", "kind": "agent", "words": "Look at the tests"])
        try desk.append("text", to: "c", ["under": "toolu_task", "new_paragraph": false])
        try desk.append("text", to: "c", ["under": "toolu_task", "text": "More.", "new_paragraph": true])
        try desk.append("tool", to: "c", ["id": "toolu_inner", "under": "toolu_task"])
        try desk.append("tool_done", to: "c", ["id": "toolu_inner", "under": "toolu_task"])
        try desk.append("text", to: "c")
        try desk.append("tool_done", to: "c", ["id": "toolu_task"])
        var model = ChatModel()
        try await model.read("c", from: desk)
        let task = try #require(model.tool(1))
        #expect(model.rows.map(\.id) == [1, 6] && task.state == .done)
        #expect(task.rows.map(\.id) == [2, 4])
        guard case let .text(said) = task.rows[0].kind, case let .tool(inner) = task.rows[1].kind else {
            Issue.record("the sub-agent's rows are not under its tool")
            return
        }
        #expect(said.blocks.blocks == [.paragraph("Reading the file."), .paragraph("More.")] && inner.state == .done)
    }

    /// One line says the latest retry while retries follow one another.
    @Test func oneLineSaysTheLatestRetry() async throws {
        let desk = try ChatDesk()
        for attempt in 1 ... 3 {
            try desk.append("retrying", to: "c", ["attempt": attempt])
        }
        try desk.append("text", to: "c")
        try desk.append("retrying", to: "c", ["attempt": 1])
        var model = ChatModel()
        try await model.read("c", from: desk)
        let attempts = model.rows.compactMap { row -> Int? in
            guard case let .note(.retrying(retrying)) = row.kind else { return nil }
            return retrying.attempt
        }
        #expect(attempts == [3, 1] && model.rows.map(\.id) == [1, 4, 5])
    }

    /// Scenario 11: 200 text items grow one row's last block: each changes that row alone, and
    /// the blocks before it are kept as they were.
    @Test func twoHundredTextItemsGrowOneBlockAtATime() async throws {
        let desk = try ChatDesk()
        try desk.append("message", to: "c")
        for delta in 0 ..< 200 {
            try desk.append("text", to: "c", ["text": "word \(delta) ", "new_paragraph": delta % 20 == 0 && delta > 0])
        }
        let items = try await client(desk).send(.chat("c", after: 0)).items
        var model = ChatModel()
        model.take(items.prefix(2), ended: false)
        model.drawn()
        var settled = try #require(model.text(1)).blocks.settled, inPlace = true
        for item in items.dropFirst(2) {
            model.take([item], ended: false)
            let blocks = try #require(model.text(1)).blocks
            inPlace = inPlace && model.appended.isEmpty && model.changed == [1] && blocks.settled.starts(with: settled)
            settled = blocks.settled
            model.drawn()
        }
        #expect(inPlace && model.rows.count == 2)
        #expect(try #require(model.text(1)).blocks.blocks.count == 10)
    }

    /// A conversation of 10,000 items: each item appends one row or changes one, so a view draws
    /// only that.
    @Test func aLongConversationChangesOneRowAnItem() async throws {
        let desk = try ChatDesk()
        for call in 0 ..< 2_500 {
            try desk.append("tool", to: "c", ["id": "t\(call)"])
            try desk.append("text", to: "c", ["new_paragraph": false])
            try desk.append("tool_done", to: "c", ["id": "t\(call)"])
            try desk.append("text", to: "c")
        }
        let items = try await client(desk).send(.chat("c", after: 0)).items
        var model = ChatModel(), oneRow = true
        for item in items {
            model.take([item], ended: false)
            oneRow = oneRow && model.appended.count + model.changed.count == 1
            model.drawn()
        }
        #expect(items.count == 10_000 && oneRow && model.rows.count == 5_000)
        #expect(model.tool(9_997)?.state == .done && model.text(4_999)?.blocks.blocks.count == 2)
    }

    /// Invariant 8: the tab shows the chat's state as its mark, by K2's rule, and its title from
    /// the person's first message.
    @Test func theTabIsMarkedAndTitledByTheChat() async throws {
        let desk = try ChatDesk()
        var bench = Workbench()
        let chat = bench.newChat(in: .workspace(project: "harbor", name: "dock"), agent: AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat))
        _ = bench.bind(chat, to: "c")
        _ = bench.newTab(session: "mac-1", place: .thisMac(folder: "/"))
        bench.setWindowKey(true)
        let tab = try #require(bench.tabs.first { $0.layout.leaves.contains(chat) }?.id)
        var model = ChatModel()
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .none && bench.panes[chat]?.label(titled: nil) == "New chat")
        _ = model.send("\n  Fix the berths  \nin berth.md")
        try desk.append("message", to: "c", ["text": "\n  Fix the berths  \nin berth.md"])
        try await model.read("c", from: desk)
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .working && bench.panes[chat]?.label(titled: nil) == "Fix the berths")
        try desk.append("permission", to: "c")
        try await model.read("c", from: desk)
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .needsYou)
        try desk.append("withdrawn", to: "c", ["id": "req-2"])
        try desk.append("turn_ended", to: "c")
        try await model.read("c", from: desk)
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .unseenTurn)
        try desk.append("message", to: "c")
        try desk.append("failed", to: "c")
        try desk.append("turn_ended", to: "c")
        try await model.read("c", from: desk)
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .error && bench.panes[chat]?.label(titled: nil) == "Fix the berths")
        try desk.append("message", to: "c")
        try desk.append("turn_ended", to: "c")
        try await model.read("c", from: desk)
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .unseenTurn)
        desk.end("c")
        try await model.read("c", from: desk)
        bench.show(model, in: chat)
        #expect(bench.mark(of: tab) == .ended)
    }
}
