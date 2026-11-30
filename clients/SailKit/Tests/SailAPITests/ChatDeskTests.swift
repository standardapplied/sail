import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// The fake chat server later slices test against answers as the server's goldens do: a read with
/// items after its seq at once, else held until one is appended (answered once) or its bound
/// passes; an item appended as the server writes its type; a message with its seq, queued while
/// the test says a turn is open; an end, a restart, an ended sign-in and a chat gone, each to every
/// read it holds.
@Suite(.timeLimit(.minutes(1))) struct ChatDeskTests {
    static func client(_ desk: ChatDesk, told: Told = Told()) -> SailClient {
        SailClient(transport: desk, token: "tok") { told.tell() }
    }

    @Test func aReadWithLaterItemsIsAnsweredAtOnceAsTheServerAnswers() async throws {
        let desk = try ChatDesk("chat-items")
        let page = try await Self.client(desk).send(.chat(fifthChat, after: 0))
        #expect(page == (try Endpoint<ChatPage>.chat(fifthChat, after: 0).decode(response(try Exchange("chat-items")))))
        #expect(try await Self.client(desk).send(.chat(fifthChat, after: 3)).items.map(\.seq) == [4, 5])
    }

    @Test func aHeldReadIsAnsweredWithTheItemAppendedOnce() async throws {
        let desk = try ChatDesk("chat-items")
        let client = Self.client(desk)
        let read = Task { try await client.send(.chat(fifthChat, after: 5)) }
        await desk.holding(1)
        let seq = try desk.append("text", to: fifthChat, ["text": "Reading it."])
        let page = try await read.awaited
        #expect(seq == 6 && page.items.map(\.seq) == [6] && !page.ended)
        #expect(page.items.first?.body == .text(.init(under: nil, text: "Reading it.", newParagraph: true, clipped: false)))
        try desk.append("text", to: fifthChat, ["text": " More.", "new_paragraph": false])
        #expect(desk.held == 0)
        #expect(try await client.send(.chat(fifthChat, after: 6)).items.map(\.seq) == [7])
    }

    /// Every item appended is the server's own of its type with what the test gives in place of its
    /// fields, so a field the server adds reaches every test that appends; a type it writes none of
    /// is no item.
    @Test func anAppendedItemIsTheServersOwnOfItsTypeWithTheFieldsGiven() async throws {
        let desk = try ChatDesk("chat-items")
        let written = try ChatTests.every().items
        guard case let .permission(asked) = written.first(where: { if case .permission = $0.body { true } else { false } })?.body else {
            Issue.record("the server writes no permission")
            return
        }
        try desk.append("permission", to: fifthChat, ["words": "Run the build", "agent": "agent-2"])
        let page = try await Self.client(desk).send(.chat(fifthChat, after: 5))
        try #require(page.items.map(\.seq) == [6])
        #expect(page.items[0].at.milliseconds == Goldens.pinnedMilliseconds)
        #expect(page.items[0].body == .permission(.init(
            id: asked.id, call: asked.call, agent: "agent-2", kind: asked.kind, words: "Run the build", reason: asked.reason,
            detail: asked.detail, always: asked.always, clipped: asked.clipped
        )))
        #expect(throws: GoldenError.self) { try desk.append("drydock", to: fifthChat) }
    }

    @Test func messagesAreTakenWithTheirSeqQueuedWhileTheTestSaysATurnIsOpen() async throws {
        let desk = try ChatDesk("chat-items")
        let client = Self.client(desk)
        let again = try await client.send(.send("again", chat: fifthChat))
        desk.turnOpen(fifthChat, true)
        let queued = try await client.send(.send("and this", chat: fifthChat))
        #expect(again == (try Endpoint<ChatSent>.send("again", chat: fifthChat).decode(response(try Exchange("chat-message-again")))))
        #expect(queued == (try Endpoint<ChatSent>.send("and this", chat: fifthChat).decode(response(try Exchange("chat-message-queued")))))
        let golden = try Endpoint<ChatPage>.chat(fifthChat, after: 5).decode(response(try Exchange("chat-items-after")))
        #expect(try await client.send(.chat(fifthChat, after: 5)).items.map(\.body) == Array(golden.items.prefix(2).map(\.body)))
        desk.turnOpen(fifthChat, false)
        var later: [Bool] = []
        for text in ["one", "two"] {
            later.append(try await client.send(.send(text, chat: fifthChat)).queued)
        }
        #expect(later == [false, false], "a message opened a turn the test never opened")
    }

    @Test func aHeldReadIsAnsweredEmptyWhenItsBoundPasses() async throws {
        let desk = try ChatDesk("chat-items")
        let read = Task { [client = Self.client(desk)] in try await client.send(.chat(fifthChat, after: 5)) }
        await desk.holding(1)
        desk.boundPasses()
        let page = try await read.awaited
        #expect(page.items.isEmpty && !page.ended)
    }

    @Test func aRestartDropsEveryHeldReadAndKeepsTheChat() async throws {
        let desk = try ChatDesk("chat-items")
        let client = Self.client(desk)
        let reads = (0 ..< 2).map { _ in Task { try await client.send(.chat(fifthChat, after: 5)) } }
        await desk.holding(2)
        desk.restart()
        for read in reads {
            await #expect(throws: SailError.unreachable("the chat server restarted")) { try await read.awaited }
        }
        #expect(try await client.send(.chat(fifthChat, after: 0)).items.count == 5)
    }

    @Test func anEndAnswersTheHeldReadAsEndedAndTakesNoMessage() async throws {
        let desk = try ChatDesk("chat-items")
        let client = Self.client(desk)
        let read = Task { try await client.send(.chat(fifthChat, after: 5)) }
        await desk.holding(1)
        _ = try await client.send(.endChat(fifthChat))
        let page = try await read.awaited
        #expect(page.ended && page.items.isEmpty)
        let refused = Refusal(code: .known(.conflict), message: "This chat has ended, so it takes no message.", action: "Open a new chat in workspace berth.")
        await #expect(throws: SailError.refused(refused)) { try await client.send(.send("more", chat: fifthChat)) }
        #expect(try await client.send(.chat(fifthChat, after: 0)).ended)
        #expect(try await Self.client(try ChatDesk("chat-items-ended")).send(.chat(fifthChat, after: 0)).ended)
    }

    @Test func anEndedSignInAnswersTheHeldReadAndEveryCallAfter() async throws {
        let desk = try ChatDesk("chat-items")
        let told = Told()
        let client = Self.client(desk, told: told)
        let read = Task { try await client.send(.chat(fifthChat, after: 5)) }
        await desk.holding(1)
        desk.signOut()
        await #expect(throws: SailError.signIn(.ended)) { try await read.awaited }
        await #expect(throws: SailError.signIn(.ended)) { try await client.send(.send("hi", chat: fifthChat)) }
        #expect(told.count == 2)
    }

    @Test func aChatGoneIsNotFoundToTheHeldReadAndAfter() async throws {
        let desk = try ChatDesk("chat-items")
        let client = Self.client(desk)
        let read = Task { try await client.send(.chat(fifthChat, after: 5)) }
        await desk.holding(1)
        desk.erase(fifthChat)
        let recorded = #expect(throws: SailError.self) {
            try Endpoint<ChatPage>.chat(fifthChat, after: 0).decode(response(try Exchange("refusal-chat-not-found")))
        }
        let gone = try #require(recorded)
        await #expect(throws: gone) { try await read.awaited }
        await #expect(throws: gone) { try await client.send(.chat(fifthChat, after: 0)) }
    }

    /// It opens a chat of a session of its own, and says a turn is stopping only while the test
    /// holds one open; a call refused once is refused once.
    @Test func itOpensAChatStopsATurnAndRefusesACallOnce() async throws {
        let desk = try ChatDesk(), client = Self.client(desk)
        let agent = ChatAgent(harness: "claude-code", mode: "default", inside: false)
        let opened = try await client.send(try .openChat(agent, workspace: "dock", project: "harbor"))
        #expect(desk.chats == [opened.session])
        #expect(try await !client.send(.interrupt(chat: opened.session)).stopping)
        desk.turnOpen(opened.session, true)
        #expect(try await client.send(.interrupt(chat: opened.session)).stopping)
        let queued = try await client.send(.send("Use too large", chat: opened.session))
        #expect(queued.queued && desk.queued(in: opened.session) == [queued.seq])
        desk.refuse(.open, as: "refusal-workspace-stopped")
        await #expect(throws: SailError.self) { try await client.send(try .openChat(agent, workspace: "dock", project: "harbor")) }
        #expect(try await client.send(try .openChat(agent, workspace: "dock", project: "harbor")).session != opened.session)
    }

    /// A holding desk loses no release that comes before the call: the call passes; and a call it
    /// holds ends once its task is cancelled, as a test's time limit cancels it.
    @Test func aHoldingDeskKeepsAnEarlyReleaseAndLetsACancelledCallGo() async throws {
        let agent = ChatAgent(harness: "claude-code", mode: "default", inside: false)
        let early = HoldingDesk(try ChatDesk(), holding: "/chats"), late = HoldingDesk(try ChatDesk(), holding: "/chats")
        early.release()
        let first = try await SailClient(transport: early, token: "tok") {}.send(try .openChat(agent, workspace: "dock", project: "harbor"))
        #expect(!first.session.isEmpty && early.arrived == 1)
        let calls = SailClient(transport: late, token: "tok") {}
        let held = Task { try await calls.send(try .openChat(agent, workspace: "dock", project: "harbor")) }
        await late.holding()
        held.cancel()
        _ = await held.result
        #expect(late.arrived == 1)
    }

    /// Given a clock, it stamps every item it logs with it, the goldens' own included, as a live
    /// server stamps them; without one, the goldens' time stands.
    @Test func aClockStampsEveryItemItLogs() async throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000.25)
        let stamped = try ChatDesk("chat-items", now: { at }), plain = try ChatDesk("chat-items")
        try stamped.append("text", to: fifthChat)
        let page = try await Self.client(stamped).send(.chat(fifthChat, after: 0))
        #expect(!page.items.isEmpty && page.items.allSatisfy { $0.at == at }, "\(page.items.map(\.at))")
        let kept = try await Self.client(plain).send(.chat(fifthChat, after: 0))
        #expect(kept.items.allSatisfy { $0.at != at })
    }

    @Test func aCancelledReadLetsGoAndARouteItDoesNotServeIsUnreachable() async throws {
        let desk = try ChatDesk("chat-items")
        let client = Self.client(desk)
        let read = Task { try await client.send(.chat(fifthChat, after: 5)) }
        await desk.holding(1)
        read.cancel()
        await #expect(throws: SailError.unreachable("the read was cancelled")) { try await read.awaited }
        #expect(desk.held == 0)
        await #expect(throws: SailError.self) { try await client.send(.sessions(workspace: "dock", project: "harbor")) }
        #expect(desk.requests.map(\.route).last == "GET /v1/projects/harbor/workspaces/dock/sessions")
    }
}
