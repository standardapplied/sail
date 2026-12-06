import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import SailWorkbench
import Synchronization
import Testing

/// A desk whose answers to the next sends are lost on the way back, as a dropped connection loses
/// them after the server took the message.
final class LosesAnswers: Transport, Sendable {
    private let desk: ChatDesk
    private let losing = Mutex(0)

    init(_ desk: ChatDesk) {
        self.desk = desk
    }

    func lose(_ count: Int) {
        losing.withLock { $0 = count }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let answer = try await desk.send(request)
        let lost = request.path.hasSuffix("/messages") && losing.withLock { losing in
            defer { losing = max(0, losing - 1) }
            return losing > 0
        }
        if lost { throw .unreachable("the connection dropped") }
        return answer
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}

/// A conversation as a test watches it: every change it tells, awaited until what the test needs
/// holds, or the suite's time limit ends the wait.
@MainActor final class Watched {
    let conversation: ChatConversation
    private let changes: AsyncStream<Void>

    init(_ conversation: ChatConversation) {
        self.conversation = conversation
        let (stream, into) = AsyncStream.makeStream(of: Void.self)
        conversation.onChange = { into.yield() }
        changes = stream
    }

    func until(_ holds: @MainActor (ChatConversation) -> Bool) async {
        var told = changes.makeAsyncIterator()
        while !holds(conversation), await told.next() != nil {}
    }
}

let dock = Place.workspace(project: "harbor", name: "dock")
let claude = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat)

@MainActor func conversation(_ transport: any Transport, chat: String? = nil, readers: ChatReaders) -> ChatConversation {
    let client = client(transport)
    readers.signedIn(client)
    return ChatConversation(chat: chat, place: dock, agent: claude) { client }
}

/// The words of every message posted to `desk`, refused or taken, in order.
func said(_ desk: ChatDesk) -> [String] {
    desk.requests.filter { $0.path.hasSuffix("/messages") }.compactMap { request in
        request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["text"] as? String
    }
}

func posts(_ desk: ChatDesk, ending suffix: String) -> Int {
    desk.requests.filter { $0.method == .post && $0.path.hasSuffix(suffix) }.count
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct ChatConversationTests {
    /// Scenario 1 and invariant 5: a new chat's first message opens the chat once, binds it,
    /// follows it from the start and then sends; the message comes back as the person's row and
    /// titles the chat.
    @Test func aNewChatsFirstMessageOpensTheChatOnceThenSends() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        let watched = Watched(conversation(desk, readers: readers))
        var bound: [String] = []
        watched.conversation.onOpened = { chat in
            bound.append(chat)
            return true
        }
        #expect(watched.conversation.composer.verb == .send && watched.conversation.stateWord == nil)
        let back = await watched.conversation.send("Which tests cover the berths?", following: readers)
        #expect(back == nil)
        let chat = try #require(watched.conversation.chat)
        #expect(bound == [chat] && desk.chats == [chat])
        await watched.until { $0.model.title != nil }
        #expect(watched.conversation.model.rows.map(\.kind) == [.said("Which tests cover the berths?", attachments: [])])
        #expect(watched.conversation.model.title == "Which tests cover the berths?")
        #expect(posts(desk, ending: "/chats") == 1 && posts(desk, ending: "/messages") == 1)
        #expect(afters(desk).first == 0)
        _ = await watched.conversation.send("And the piers?", following: readers)
        #expect(posts(desk, ending: "/chats") == 1, "a second message opened the chat again")
        watched.conversation.stopFollowing()
    }

    /// A refused open keeps the text unsent, for the draft, and says the server's words above the
    /// composer; nothing is sent, and the next send opens it then.
    @Test func aRefusedOpenKeepsTheTextAndSendsNothing() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        desk.refuse(.open, as: "refusal-workspace-stopped")
        let watched = Watched(conversation(desk, readers: readers))
        #expect(await watched.conversation.send("Fix the berths", following: readers) == nil, "the words went back to a pane a sign-out may have removed")
        #expect(watched.conversation.chat == nil && posts(desk, ending: "/messages") == 0)
        let body = try JSONSerialization.jsonObject(with: try Exchange("refusal-workspace-stopped").body) as? [String: Any]
        let message = try #require((body?["error"] as? [String: Any])?["message"] as? String)
        #expect(watched.conversation.draft("") == "Fix the berths")
        #expect(watched.conversation.notices == [.refused(message)])
        #expect(try await pressed(watched.conversation, "Fix the berths", following: readers) == ["", ""])
        #expect(watched.conversation.notices.isEmpty && posts(desk, ending: "/messages") == 1)
        watched.conversation.stopFollowing()
    }

    /// A send refused once the chat is open puts the text back into an empty draft and says the
    /// server's words; the next send lets it go and opens nothing, so nothing is opened or sent twice.
    @Test func aRefusedSendKeepsTheChatAndTheText() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        desk.refuse(.send, as: "refusal-chat-ended")
        let watched = Watched(conversation(desk, readers: readers))
        #expect(await watched.conversation.send("Fix the berths", following: readers) == nil)
        #expect(watched.conversation.chat != nil && watched.conversation.model.sending.isEmpty)
        let reason = try #require(watched.conversation.model.unsent.first?.reason.description)
        #expect(watched.conversation.draft("") == "Fix the berths")
        #expect(watched.conversation.notices == [.refused(reason)])
        #expect(try await pressed(watched.conversation, "Fix the berths", following: readers) == ["", ""])
        #expect(watched.conversation.notices.isEmpty)
        #expect(posts(desk, ending: "/chats") == 1 && posts(desk, ending: "/messages") == 2)
        watched.conversation.stopFollowing()
    }

    /// Words typed since a send was refused are never overwritten: the refused message keeps its
    /// line with its own words; words put back and then edited away let the message go.
    @Test func aRefusedSendNeverOverwritesWordsTypedSince() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        desk.refuse(.send, as: "refusal-chat-ended")
        let watched = Watched(conversation(desk, readers: readers))
        _ = await watched.conversation.send("Fix the berths", following: readers)
        let reason = try #require(watched.conversation.model.unsent.first?.reason.description)
        #expect(watched.conversation.draft("And the piers") == "And the piers")
        #expect(watched.conversation.notices == [.notSent(text: "Fix the berths", reason: reason)])
        #expect(watched.conversation.draft("") == "", "a message offered once came back later")
        let again = Watched(conversation(desk, readers: readers))
        desk.refuse(.send, as: "refusal-chat-ended")
        _ = await again.conversation.send("Fix the berths", following: readers)
        #expect(again.conversation.draft("") == "Fix the berths")
        #expect(again.conversation.draft("Fix the") == "Fix the" && again.conversation.model.unsent.isEmpty && again.conversation.notices.isEmpty)
        watched.conversation.stopFollowing()
        again.conversation.stopFollowing()
    }

    /// A pane gone before its chat opened (its tab closed, a sign-out) binds nothing and sends
    /// nothing; the words are kept unsent, for the pane a sign-in brings back.
    @Test func aPaneGoneBeforeTheOpenSendsNothing() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        let watched = Watched(conversation(desk, readers: readers))
        watched.conversation.onOpened = { _ in false }
        #expect(await watched.conversation.send("Fix the berths", following: readers) == nil, "the words went back to the pane gone")
        #expect(watched.conversation.chat == nil && posts(desk, ending: "/messages") == 0)
        #expect(readers.following.isEmpty)
        #expect(posts(desk, ending: ":end") == 1, "the chat the server opened for a pane gone is left running")
        #expect(watched.conversation.draft("") == "Fix the berths" && watched.conversation.notices == [.refused(Self.signInEnded)], "the pane brought back says \(watched.conversation.notices)")
    }

    /// Two messages sent within one round trip reach the chat in the order sent: the second waits
    /// for the first's answer, its send returning at once.
    @Test func messagesReachTheChatInTheOrderSent() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: "/messages"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers))
        let first = Task { await watched.conversation.send("Fix the berths", following: readers) }
        await gate.holding()
        #expect(await watched.conversation.send("And the piers", following: readers) == nil)
        #expect(gate.arrived == 1, "the second message was posted while the first was")
        gate.release()
        #expect(await first.value == nil)
        #expect(said(desk) == ["Fix the berths", "And the piers"])
        #expect(watched.conversation.model.unsent.isEmpty)
    }

    /// "Fix the berths" refused with two messages queued behind it, each sent as the pane sends:
    /// the field emptied, then the words sent. The first's words are back in the field.
    func refusedWithTwoQueued(_ desk: ChatDesk, _ gate: HoldingDesk, _ readers: ChatReaders) async throws -> (Watched, reason: String) {
        let watched = Watched(conversation(gate, chat: five, readers: readers))
        desk.refuse(.send, as: "refusal-chat-ended")
        #expect(watched.conversation.draft("") == "")
        let first = Task { await watched.conversation.send("Fix the berths", following: readers) }
        await gate.holding()
        for queued in ["And the piers", "And every crane"] {
            #expect(watched.conversation.draft("") == "")
            #expect(await watched.conversation.send(queued, following: readers) == nil)
        }
        gate.release()
        _ = await first.value
        #expect(said(desk) == ["Fix the berths"], "a message queued behind a failed one was sent")
        let reason = try #require(watched.conversation.model.unsent.first?.reason.description)
        #expect(watched.conversation.model.unsent.map(\.text) == ["Fix the berths", "And the piers", "And every crane"] && watched.conversation.model.sending.isEmpty)
        #expect(watched.conversation.draft("") == "Fix the berths")
        #expect(watched.conversation.notices == [.refused(reason), .notSent(text: "And the piers", reason: reason), .notSent(text: "And every crane", reason: reason)])
        return (watched, reason)
    }

    /// Sends `text` as the pane does, the field emptied first: what the field then holds, and
    /// what it holds once the send is done.
    func pressed(_ conversation: ChatConversation, _ text: String, following readers: ChatReaders) async throws -> [String] {
        let emptied = conversation.draft("")
        try #require(await conversation.send(text, following: readers) == nil)
        return [emptied, conversation.draft(emptied)]
    }

    /// A send that fails takes the messages queued behind it back unsent, in the order sent, so
    /// none reaches the chat ahead of it: the first's words come back to the field, and each one
    /// behind it as the one before is sent; none is lost, sent twice or out of order.
    @Test func aFailedSendTakesTheMessagesQueuedBehindItBack() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: "/messages"), readers = ChatReaders()
        let (watched, reason) = try await refusedWithTwoQueued(desk, gate, readers)
        let conversation = watched.conversation
        #expect(try await pressed(conversation, "Fix the berths", following: readers) == ["And the piers", "And the piers"], "the message queued behind the failed one was lost")
        #expect(conversation.notices == [.refused(reason), .notSent(text: "And every crane", reason: reason)], "the message put back lost its line: \(conversation.notices)")
        #expect(try await pressed(conversation, "And the piers", following: readers) == ["And every crane", "And every crane"], "the second message queued behind the failed one was lost")
        #expect(try await pressed(conversation, "And every crane", following: readers) == ["", ""])
        #expect(said(desk) == ["Fix the berths", "Fix the berths", "And the piers", "And every crane"])
        #expect(conversation.model.unsent.isEmpty && conversation.notices.isEmpty)
    }

    /// The failed send's words edited and sent: the messages queued behind it still come back
    /// one by one, in order.
    @Test func theFailedSendsWordsEditedStillBringTheQueueBack() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: "/messages"), readers = ChatReaders()
        let (watched, reason) = try await refusedWithTwoQueued(desk, gate, readers)
        let conversation = watched.conversation
        #expect(conversation.draft("Fix the berths on pier 3") == "Fix the berths on pier 3")
        #expect(conversation.notices == [.notSent(text: "And the piers", reason: reason), .notSent(text: "And every crane", reason: reason)])
        #expect(try await pressed(conversation, "Fix the berths on pier 3", following: readers) == ["And the piers", "And the piers"], "the messages queued behind the edited one were lost")
        #expect(try await pressed(conversation, "And the piers", following: readers) == ["And every crane", "And every crane"])
        #expect(try await pressed(conversation, "And every crane", following: readers) == ["", ""])
        #expect(said(desk) == ["Fix the berths", "Fix the berths on pier 3", "And the piers", "And every crane"])
        #expect(conversation.model.unsent.isEmpty && conversation.notices.isEmpty)
    }

    /// Lines passed over for words typed while the send failed go at the next send: none stays
    /// above the composer for good.
    @Test func linesPassedOverGoAtTheNextSend() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: "/messages"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers))
        let conversation = watched.conversation
        desk.refuse(.send, as: "refusal-chat-ended")
        let first = Task { await conversation.send("Fix the berths", following: readers) }
        await gate.holding()
        #expect(try await pressed(conversation, "And the piers", following: readers) == ["", ""])
        #expect(conversation.draft("Typed meanwhile") == "Typed meanwhile")
        gate.release()
        _ = await first.value
        #expect(conversation.draft("Typed meanwhile") == "Typed meanwhile")
        #expect(conversation.model.unsent.map(\.text) == ["Fix the berths", "And the piers"] && conversation.notices.count == 2)
        #expect(try await pressed(conversation, "Typed meanwhile", following: readers) == ["", ""])
        #expect(conversation.notices.isEmpty && conversation.model.unsent.isEmpty, "lines passed over stayed: \(conversation.notices)")
        #expect(said(desk) == ["Fix the berths", "Typed meanwhile"])
    }

    /// A message queued is posted as whoever is signed in when its turn to go comes, and not at all
    /// once no one is or the pane is gone: it is unsent, for a reason still true once signed in again.
    @Test func aQueuedMessageGoesNoFurtherThanTheSignInOrThePane() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders()
        for leaving in ["signs out", "closes"] {
            let gate = HoldingDesk(desk, holding: "/messages"), calls = client(gate)
            var signedIn: SailClient? = calls
            let watched = Watched(ChatConversation(chat: five, place: dock, agent: claude) { signedIn })
            let before = said(desk).count
            let first = Task { await watched.conversation.send("Fix the berths", following: readers) }
            await gate.holding()
            _ = await watched.conversation.send("And the piers", following: readers)
            if leaving == "signs out" { signedIn = nil } else { watched.conversation.stopFollowing() }
            gate.release()
            _ = await first.value
            #expect(said(desk).dropFirst(before) == ["Fix the berths"], "the queued message was posted after the person \(leaving)")
            #expect(watched.conversation.model.unsent.map(\.text) == ["And the piers"] && watched.conversation.model.sending.map(\.text) == ["Fix the berths"], "\(leaving)")
            #expect(watched.conversation.model.unsent.map(\.reason.description) == [Self.signInEnded], "\(leaving)")
        }
    }

    static let signInEnded = "Your sign-in ended before it was sent."

    /// Send pressed with no one signed in keeps its words as unsent, for the draft once signed in
    /// again; nothing is posted, and an end asked meanwhile says no one is signed in. Blank words
    /// are no message: they stay in the draft.
    @Test func aSendWithNoOneSignedInKeepsItsWordsForTheSignIn() async throws {
        let desk = try ChatDesk("chat-items")
        var signedIn: SailClient?
        let watched = Watched(ChatConversation(chat: five, place: dock, agent: claude) { signedIn })
        #expect(await watched.conversation.send(" \n", following: ChatReaders()) == " \n" && watched.conversation.model.unsent.isEmpty)
        #expect(await watched.conversation.send("Fix the berths", following: ChatReaders()) == nil, "the words went back to a pane the sign-out removed")
        #expect(watched.conversation.notices == [.notSent(text: "Fix the berths", reason: Self.signInEnded)])
        #expect(await watched.conversation.end() == .signIn(.signedOut))
        signedIn = client(desk)
        #expect(watched.conversation.draft("") == "Fix the berths")
        #expect(watched.conversation.notices == [.refused(Self.signInEnded)] && desk.requests.isEmpty)
    }

    /// Each state the chat is in says its word in the header; an idle chat says none, nor one whose
    /// turn ended, waiting on the person who is looking at it.
    @Test(arguments: ChatState.allCases) func eachStateIsSaidInTheHeader(state: ChatState) async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        let logged: [ChatState: [String]] = [.working: ["message"], .needsYou: ["message", "permission"], .yourTurn: ["message", "turn_ended"], .error: ["message", "failed", "turn_ended"], .ended: ["message"]]
        for type in logged[state] ?? [] {
            try desk.append(type, to: "c")
        }
        if state == .ended { desk.end("c") }
        let watched = Watched(conversation(desk, chat: "c", readers: readers))
        watched.conversation.follow(readers)
        await watched.until { $0.model.state == state }
        let words: [ChatState: String] = [.working: "Working", .needsYou: "Needs you", .error: "Error", .ended: "Ended"]
        #expect(watched.conversation.stateWord == words[state])
        watched.conversation.stopFollowing()
    }

    /// A second message while the first opens the new chat opens nothing and gets its words back;
    /// the composer offers no send meanwhile, and a new chat follows nothing until it is open.
    @Test func aSecondSendWhileTheChatOpensGetsItsWordsBack() async throws {
        let desk = try ChatDesk(), gate = HoldingDesk(desk, holding: "/chats"), readers = ChatReaders()
        let watched = Watched(conversation(gate, readers: readers))
        watched.conversation.follow(readers)
        #expect(readers.following.isEmpty, "a new chat followed a chat before it opened")
        let first = Task { await watched.conversation.send("Fix the berths", following: readers) }
        await gate.holding()
        #expect(watched.conversation.composer.verb == nil, "the composer offers a send while the chat opens")
        #expect(await watched.conversation.send("And the piers", following: readers) == "And the piers")
        gate.release()
        #expect(await first.value == nil)
        #expect(posts(desk, ending: "/chats") == 1 && said(desk) == ["Fix the berths"])
        watched.conversation.stopFollowing()
    }

    /// A conversation let go is not kept by its reader: the next read finds it gone, and the
    /// reader stops there.
    @Test func aConversationLetGoIsNotKeptByItsReader() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders()
        var held: ChatConversation? = conversation(desk, chat: five, readers: readers)
        held?.follow(readers)
        await desk.holding(1)
        weak var gone = held
        held = nil
        #expect(gone == nil, "its reader keeps a conversation let go")
        try desk.append("text", to: five)
        while !readers.following.isEmpty, !Task.isCancelled {
            await Task.yield()
        }
        #expect(readers.following.isEmpty, "the reader of a conversation let go reads on")
    }

    /// A second close while the end is asked waits for that answer: one `:end`.
    @Test func aSecondCloseWhileEndingAsksNothingMore() async throws {
        let desk = try ChatDesk("chat-items"), gate = HoldingDesk(desk, holding: ":end"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers))
        let first = Task { await watched.conversation.end() }
        await gate.holding()
        let second = Task { await watched.conversation.end() }
        gate.release()
        let (one, two) = (await first.value, await second.value)
        #expect(one == nil && two == nil)
        #expect(posts(desk, ending: ":end") == 1)
    }

    /// An answer lost on its way back, the message taken after all: one message and one line
    /// saying it may have been sent, until the next send; its words, put back while it seemed
    /// refused, leave the draft as the log says it, and words typed over them stay.
    @Test func aSendWhoseAnswerIsLostIsOneMessageAndOneLine() async throws {
        let desk = try ChatDesk("chat-items"), lossy = LosesAnswers(desk), readers = ChatReaders()
        let watched = Watched(conversation(lossy, chat: five, readers: readers))
        lossy.lose(1)
        _ = await watched.conversation.send("Fix the berths", following: readers)
        #expect(watched.conversation.draft("") == "Fix the berths")
        watched.conversation.follow(readers)
        await watched.until { $0.model.unsent.first?.maybeSent == true }
        #expect(watched.conversation.draft("Fix the berths") == "")
        guard case .maybeSent? = watched.conversation.notices.first else {
            Issue.record("the maybe is not said: \(watched.conversation.notices)")
            return
        }
        #expect(watched.conversation.model.rows.filter { $0.kind == .said("Fix the berths", attachments: []) }.count == 1)
        #expect(posts(desk, ending: "/messages") == 1)
        #expect(try await pressed(watched.conversation, "And the piers", following: readers) == ["", ""])
        #expect(watched.conversation.notices.isEmpty, "the maybe stayed past the next send")
        watched.conversation.stopFollowing()
    }

    /// Scenario 5: Stop is asked once while a turn is open; Stopping until the turn closes; a
    /// server that says the turn is not stopping, or a failed call, leaves Stop again.
    @Test func stopAsksOnceAndStopsUntilTheTurnCloses() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders()
        let watched = Watched(conversation(desk, chat: five, readers: readers))
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        await watched.conversation.stop()
        #expect(posts(desk, ending: ":interrupt") == 0, "Stop between turns asked the server")
        desk.turnOpen(five, true)
        try desk.append("message", to: five, ["text": "Run the tests"])
        await watched.until { $0.composer.stop == .stop }
        await watched.conversation.stop()
        #expect(watched.conversation.composer.stop == .stopping && posts(desk, ending: ":interrupt") == 1)
        try desk.append("interrupted", to: five)
        try desk.append("turn_ended", to: five)
        await watched.until { $0.composer.stop == nil }
        #expect(watched.conversation.model.rows.last?.kind == .note(.stopped) && watched.conversation.composer.verb == .send)
        try desk.append("text", to: five)
        await watched.until { $0.composer.stop == .stop }
        desk.turnOpen(five, false)
        await watched.conversation.stop()
        #expect(watched.conversation.composer.stop == .stop, "a turn the server says is not stopping still says Stopping")
        desk.turnOpen(five, true)
        desk.refuse(.interrupt, as: "refusal-chat-ended")
        await watched.conversation.stop()
        #expect(watched.conversation.composer.stop == .stop && posts(desk, ending: ":interrupt") == 3, "a Stop refused still says Stopping")
        watched.conversation.stopFollowing()
    }

    /// Invariant 8: ending asks first only mid-turn; it posts `:end`, and one the server does not
    /// confirm says why; a chat gone there counts as ended; a new chat ends with no call.
    @Test func endingPostsEndAndAsksOnlyMidTurn() async throws {
        let desk = try ChatDesk("chat-items"), flaky = Flaky(desk), readers = ChatReaders()
        readers.signedIn(client(desk))
        let calls = client(flaky)
        let watched = Watched(ChatConversation(chat: five, place: dock, agent: claude) { calls })
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        #expect(!watched.conversation.asksBeforeEnding)
        try desk.append("text", to: five)
        await watched.until { $0.model.turnOpen }
        #expect(watched.conversation.asksBeforeEnding)
        flaky.fail(1)
        #expect(await watched.conversation.end() == .unreachable("the network went away"))
        #expect(await watched.conversation.end() == nil && posts(desk, ending: ":end") == 1)
        await watched.until { $0.model.ended }
        #expect(!watched.conversation.asksBeforeEnding && watched.conversation.composer.verb == nil)
        #expect(await watched.conversation.end() == nil && posts(desk, ending: ":end") == 1, "a chat ended was asked to end again")
        desk.erase(five)
        let gone = ChatConversation(chat: five, place: dock, agent: claude) { calls }
        #expect(await gone.end() == nil && posts(desk, ending: ":end") == 2, "a chat gone on the server is not ended")
        let fresh = conversation(desk, readers: readers)
        #expect(await fresh.end() == nil && posts(desk, ending: ":end") == 2)
    }

    /// Invariant 9: a read that fails says Reconnecting until the next answer; a chat erased says
    /// the server's words and offers no composer.
    @Test func aFailedReadSaysReconnectingAndAGoneChatSaysTheServersWords() async throws {
        let desk = try ChatDesk("chat-items"), waits = Waits(), readers = ChatReaders(pause: waits.pause)
        let watched = Watched(conversation(desk, chat: five, readers: readers))
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        await desk.holding(1)
        desk.restart()
        await watched.until { !$0.notices.isEmpty }
        guard case .reconnecting? = watched.conversation.notices.first else {
            Issue.record("not reconnecting")
            return
        }
        await desk.holding(1)
        desk.boundPasses()
        await watched.until { $0.notices.isEmpty }
        await desk.holding(1)
        desk.erase(five)
        await watched.until { $0.model.gone != nil }
        #expect(watched.conversation.model.gone?.code == .known(.notFound) && watched.conversation.composer.verb == nil)
    }

    /// Back in front, the session confirmed again: every reader is made anew and the conversation
    /// follows again, as the phone's shell has it do, at once and after. What was written while
    /// the app was away comes once, after what was there.
    @Test func followingAgainOnceTheReadersAreMadeAnewTakesEachItemOnce() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders(), client = client(desk)
        readers.signedIn(client)
        let watched = Watched(ChatConversation(chat: five, place: dock, agent: claude) { client })
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        await desk.holding(1)
        let before = watched.conversation.model.rows.map(\.id)
        watched.conversation.follow(readers)
        readers.signedIn(client)
        let seq = try desk.append("text", to: five, ["text": "Written while the app was away."])
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == seq }
        let after = watched.conversation.model.rows.map(\.id)
        let written = watched.conversation.model.rows.flatMap { row -> [MessageBlocks.Block] in
            if case let .text(text) = row.kind { text.blocks.blocks } else { [] }
        }
        #expect(Set(after).count == after.count && after.starts(with: before), "\(after), were \(before)")
        #expect(written.filter { $0 == .paragraph("Written while the app was away.") }.count == 1, "\(written)")
        watched.conversation.stopFollowing()
    }

    /// The working line names the open step in its words, else Working; none between turns.
    @Test func theWorkingLineNamesTheOpenStep() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        let watched = Watched(conversation(desk, readers: readers))
        #expect(watched.conversation.working == nil)
        _ = await watched.conversation.send("Run the tests", following: readers)
        let chat = try #require(watched.conversation.chat)
        await watched.until { $0.model.turnOpen }
        #expect(watched.conversation.working?.words == "Working" && watched.conversation.stateWord == "Working")
        try desk.append("tool", to: chat, ["words": "Run ./gradlew test", "id": "t1"])
        await watched.until { $0.working?.words != "Working" }
        #expect(watched.conversation.working?.words == "Run ./gradlew test" && watched.conversation.working?.target == "./gradlew test")
        #expect(watched.conversation.working?.row == watched.conversation.model.rows.count - 1, "the working line does not speak for the open call's row")
        try desk.append("tool_done", to: chat, ["id": "t1"])
        await watched.until { $0.working?.words == "Working" }
        try desk.append("tool", to: chat, CommandCall.heredoc.fields(id: "t2"))
        await watched.until { $0.working?.words != "Working" }
        #expect(watched.conversation.working?.words == "python - <<'PY'…" && watched.conversation.working?.target == "", "the open step spans lines, or its shell's line says it again")
        try desk.append("tool_done", to: chat, ["id": "t2"])
        await watched.until { $0.working?.words == "Working" }
        try desk.append("permission", to: chat)
        await watched.until { $0.stateWord == "Needs you" }
        #expect(watched.conversation.working == nil, "a turn waiting on the person says it is working")
        try desk.append("withdrawn", to: chat, ["id": "req-2"])
        await watched.until { $0.working?.words == "Working" }
        try desk.append("turn_ended", to: chat)
        await watched.until { $0.working == nil }
        #expect(watched.conversation.model.state == .yourTurn && watched.conversation.stateWord == nil)
        watched.conversation.stopFollowing()
    }

    /// A turn the agent started by itself says Working since its first row, or since now before it
    /// has one; drawn, nothing is left to draw.
    @Test func aTurnWithoutAMessageWorksSinceItsFirstRow() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        _ = try desk.append("self_started", to: "c")
        let watched = Watched(conversation(desk, chat: "c", readers: readers))
        let before = Date()
        watched.conversation.follow(readers)
        await watched.until { $0.model.turnOpen }
        let working = try #require(watched.conversation.working)
        #expect(working.words == "Working" && working.row == nil && working.since >= before)
        _ = try desk.append("text", to: "c")
        await watched.until { !$0.model.rows.isEmpty }
        #expect(watched.conversation.working?.since == watched.conversation.model.rows.last?.at)
        watched.conversation.drawn()
        #expect(watched.conversation.model.appended.isEmpty)
        watched.conversation.stopFollowing()
    }
}
