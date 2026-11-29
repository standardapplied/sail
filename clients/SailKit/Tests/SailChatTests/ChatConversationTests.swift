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

/// A desk that holds the first call to a path ending in `suffix` until let go, and counts the
/// calls to such a path that reached it.
final class Gate: Transport, Sendable {
    private struct State {
        var arrived = 0
        var held: CheckedContinuation<Void, Never>?
        var watcher: CheckedContinuation<Void, Never>?
    }

    private let desk: ChatDesk
    private let suffix: String
    private let state = Mutex(State())

    init(_ desk: ChatDesk, holding suffix: String) {
        self.desk = desk
        self.suffix = suffix
    }

    var arrived: Int {
        state.withLock { $0.arrived }
    }

    /// Returns once the first such call is held.
    func holding() async {
        await withCheckedContinuation { (watching: CheckedContinuation<Void, Never>) in
            let now = state.withLock { state in
                if state.held == nil { state.watcher = watching }
                return state.held != nil
            }
            if now { watching.resume() }
        }
    }

    func release() {
        state.withLock { state in
            defer { state.held = nil }
            return state.held
        }?.resume()
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        if request.path.hasSuffix(suffix) {
            await withCheckedContinuation { (holding: CheckedContinuation<Void, Never>) in
                let (held, watcher) = state.withLock { state -> (Bool, CheckedContinuation<Void, Never>?) in
                    state.arrived += 1
                    guard state.arrived == 1 else { return (false, nil) }
                    state.held = holding
                    defer { state.watcher = nil }
                    return (true, state.watcher)
                }
                if held { watcher?.resume() } else { holding.resume() }
            }
        }
        return try await desk.send(request)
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
        #expect(watched.conversation.model.rows.map(\.kind) == [.said("Which tests cover the berths?")])
        #expect(watched.conversation.model.title == "Which tests cover the berths?")
        #expect(posts(desk, ending: "/chats") == 1 && posts(desk, ending: "/messages") == 1)
        #expect(afters(desk).first == 0)
        _ = await watched.conversation.send("And the piers?", following: readers)
        #expect(posts(desk, ending: "/chats") == 1, "a second message opened the chat again")
        watched.conversation.stopFollowing()
    }

    /// A refused open says the server's words above the composer and keeps the text; nothing is
    /// sent, and the next send opens it then.
    @Test func aRefusedOpenKeepsTheTextAndSendsNothing() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        desk.refuse(.open, as: "refusal-workspace-stopped")
        let watched = Watched(conversation(desk, readers: readers))
        let back = await watched.conversation.send("Fix the berths", following: readers)
        #expect(back == "Fix the berths")
        #expect(watched.conversation.chat == nil && posts(desk, ending: "/messages") == 0)
        let body = try JSONSerialization.jsonObject(with: try Exchange("refusal-workspace-stopped").body) as? [String: Any]
        let message = try #require((body?["error"] as? [String: Any])?["message"] as? String)
        #expect(watched.conversation.notices == [.refused(message)])
        #expect(await watched.conversation.send("Fix the berths", following: readers) == nil)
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
        #expect(await watched.conversation.send("Fix the berths", following: readers) == nil)
        #expect(watched.conversation.notices.isEmpty && watched.conversation.draft("") == "")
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

    /// A pane gone before its chat opened (its tab closed, a sign-out) binds nothing and sends nothing.
    @Test func aPaneGoneBeforeTheOpenSendsNothing() async throws {
        let desk = try ChatDesk(), readers = ChatReaders()
        let watched = Watched(conversation(desk, readers: readers))
        watched.conversation.onOpened = { _ in false }
        _ = await watched.conversation.send("Fix the berths", following: readers)
        #expect(watched.conversation.chat == nil && posts(desk, ending: "/messages") == 0)
        #expect(readers.following.isEmpty)
        #expect(posts(desk, ending: ":end") == 1, "the chat the server opened for a pane gone is left running")
    }

    /// Two messages sent within one round trip reach the chat in the order sent: the second waits
    /// for the first's answer, its send returning at once.
    @Test func messagesReachTheChatInTheOrderSent() async throws {
        let desk = try ChatDesk("chat-items"), gate = Gate(desk, holding: "/messages"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers))
        let first = Task { await watched.conversation.send("Fix the berths", following: readers) }
        await gate.holding()
        #expect(await watched.conversation.send("And the piers", following: readers) == nil)
        #expect(gate.arrived == 1, "the second message was posted while the first was")
        gate.release()
        #expect(await first.value == nil)
        let said = desk.requests.filter { $0.path.hasSuffix("/messages") }.compactMap { request in
            request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["text"] as? String
        }
        #expect(said == ["Fix the berths", "And the piers"])
        #expect(watched.conversation.model.unsent.isEmpty)
    }

    /// A second close while the end is asked waits for that answer: one `:end`.
    @Test func aSecondCloseWhileEndingAsksNothingMore() async throws {
        let desk = try ChatDesk("chat-items"), gate = Gate(desk, holding: ":end"), readers = ChatReaders()
        let watched = Watched(conversation(gate, chat: five, readers: readers))
        let first = Task { await watched.conversation.end() }
        await gate.holding()
        let second = Task { await watched.conversation.end() }
        gate.release()
        let (one, two) = (await first.value, await second.value)
        #expect(one == nil && two == nil)
        #expect(posts(desk, ending: ":end") == 1)
    }

    /// The composer says New session's words for the mode while the chat is in that mode, none
    /// while another is in force, and the words again once the chat is back in it.
    @Test func theModeIsSaidInNewSessionsWordsWhileTheChatIsInIt() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders(), calls = client(desk)
        readers.signedIn(calls)
        let agent = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat, modeLabel: "Asks first")
        let watched = Watched(ChatConversation(chat: five, place: dock, agent: agent) { calls })
        #expect(watched.conversation.modeWords == "Asks first")
        watched.conversation.follow(readers)
        try desk.append("mode_changed", to: five, ["mode": "plan"])
        await watched.until { $0.model.mode == "plan" }
        #expect(watched.conversation.modeWords == nil)
        try desk.append("mode_changed", to: five, ["mode": "default"])
        await watched.until { $0.model.mode == "default" }
        #expect(watched.conversation.modeWords == "Asks first")
        watched.conversation.stopFollowing()
    }

    /// An answer lost on its way back, the message taken after all: one message and one line
    /// saying it may have been sent; its words, put back while it seemed refused, leave the draft
    /// as the log says it, and words typed over them stay.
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
        #expect(watched.conversation.model.rows.filter { $0.kind == .said("Fix the berths") }.count == 1)
        #expect(posts(desk, ending: "/messages") == 1)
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
        try desk.append("permission", to: chat)
        await watched.until { $0.stateWord == "Needs you" }
        #expect(watched.conversation.working == nil, "a turn waiting on the person says it is working")
        try desk.append("withdrawn", to: chat, ["id": "req-2"])
        await watched.until { $0.working?.words == "Working" }
        try desk.append("turn_ended", to: chat)
        await watched.until { $0.working == nil }
        #expect(watched.conversation.stateWord == "Your turn")
        watched.conversation.stopFollowing()
    }
}
