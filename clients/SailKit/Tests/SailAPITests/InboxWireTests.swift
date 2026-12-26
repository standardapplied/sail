import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000026"
private let (mentionThread, waitsThread) = ("00000000-0000-7000-8000-000000000027", "00000000-0000-7000-8000-000000000029")
private let (mention, waits) = ("00000000-0000-7000-8000-000000000028", "00000000-0000-7000-8000-000000000030")
/// The approval Claude Code asks of Sam, recorded with the agent's turns.
private let approval = "00000000-0000-7000-8000-000000000017"
private let instant = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")) ?? .distantPast
private let tomorrow = (try? Date.ISO8601FormatStyle().parse("2026-11-12T09:00:00Z")) ?? .distantPast

private func served(_ name: String) throws -> SailClient {
    SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
}

private let waitsOnBob = InboxItem(
    id: waits, kind: .known(.waits), threadID: waitsThread, channelID: channel, text: "Waits on you: Review the copy", at: instant, state: .known(.open),
    threadTitle: "Review the copy", unread: true
)
private let mentionOfBob = InboxItem(
    id: mention, kind: .known(.mention), threadID: mentionThread, channelID: channel, message: "\(mentionThread).2", text: "Bob, the inbox is ready to try.",
    at: instant, state: .known(.open), threadTitle: "Ship the inbox", unread: true
)

/// The inbox as the server records it (its `InboxWireGoldens`), each answer and frame read to the value it holds.
@Suite struct InboxWireTests {
    @Test func aPageOfTheInboxIsItsItemsInTheInboxsOrderWithTheOpenCount() async throws {
        let (page, at) = try await served("inbox").read(.inbox())
        #expect(page == InboxPage(items: [waitsOnBob, mentionOfBob], inboxOpen: 2, inboxNeedsYou: 2) && at == Cursor(15))
    }

    @Test func aPageNamesThePageAfterItAndTheNextIsAskedByIt() async throws {
        let first = try await served("inbox-first-page").send(.inbox(limit: 1))
        #expect(first.items == [waitsOnBob] && first.inboxOpen == 2)
        let next = try #require(first.next)
        let after = try await served("inbox-next-page").send(.inbox(before: next, limit: 1))
        #expect(after == InboxPage(items: [mentionOfBob], inboxOpen: 2, inboxNeedsYou: 2))
    }

    /// An approval names the ask it is about and carries its decisions; a question's ask and a task's wait carry none.
    @Test func anApprovalCarriesTheAsksDecisions() async throws {
        let approval = try #require(try await served("inbox-approval").send(.inbox()).items.first)
        #expect(approval.kind == .known(.approval) && approval.options == [.known(.allow), .known(.deny)])
        #expect(approval.message == "00000000-0000-7000-8000-000000000014.2" && approval.threadID == "00000000-0000-7000-8000-000000000014")
        #expect(approval.by == "claude-code" && approval.summary == "Write current date into stamp.txt")
        #expect(waitsOnBob.options == nil && waitsOnBob.message == nil)
    }

    @Test func homeAndInboxQEndpointsMatchRecordedGoldens() async throws {
        let needsYou = try Exchange("inbox-needs-you", in: "wire-next")
        let needsYouPage = try await SailClient(transport: RecordedServer([needsYou]), token: "tok").send(.inboxNeedsYou())
        #expect(needsYouPage.inboxNeedsYou == 1 && needsYouPage.inboxOpen == 2)
        #expect(needsYouPage.items.map(\.id) == ["00000000-0000-7000-8000-000000000139"] && needsYouPage.items.first?.kind == .known(.mention))

        let runningTurns = try Exchange("running-turns-paged", in: "wire-next")
        let turnsPage = try await SailClient(transport: RecordedServer([runningTurns]), token: "tok").send(.runningTurns(limit: 1))
        #expect(turnsPage.threads.map(\.id) == ["00000000-0000-7000-8000-000000000137"])
        #expect(turnsPage.threads.first?.turn?.agent == "claude-code" && turnsPage.next != nil)

        let allActive = try Exchange("threads-all-active", in: "wire-next")
        let activePage = try await SailClient(transport: RecordedServer([allActive]), token: "tok").send(.allThreads(filter: "active", limit: 1))
        #expect(activePage.threads.map(\.id) == ["00000000-0000-7000-8000-000000000137"])
        #expect(activePage.next != nil)

        let unread = try Exchange("threads-unread", in: "wire-next")
        let (unreadPage, unreadAt) = try await SailClient(transport: RecordedServer([unread]), token: "tok").read(.allThreads(filter: "unread"))
        #expect(unreadPage.threads.map(\.id) == ["00000000-0000-7000-8000-000000000173", "00000000-0000-7000-8000-000000000172"])
        #expect(unreadPage.threads.map(\.visibility) == [.known(.restricted), .known(.channel)])
        #expect(unreadPage.threads.allSatisfy(\.isUnread) && unreadPage.next == nil && unreadAt > Cursor(0))

        let unreadEmpty = try Exchange("threads-unread-empty", in: "wire-next")
        let (emptyPage, emptyAt) = try await SailClient(transport: RecordedServer([unreadEmpty]), token: "tok").read(.allThreads(filter: "unread"))
        #expect(emptyPage.threads.isEmpty && emptyPage.next == nil && emptyAt > unreadAt)
    }

    @Test func aSnoozeIsUntilAnInstantOrTheNextReplyAndAnswersTheItemWithTheOpenCount() async throws {
        let request = try Endpoint.snooze(item: mention, until: .instant(tomorrow)).request
        #expect(request.path == "/v1/inbox/\(mention):snooze" && request.body == Data(#"{"until":"2026-11-12T09:00:00.000Z"}"#.utf8))
        let (snoozed, at) = try await served("inbox-snoozed").read(try .snooze(item: mention, until: .instant(tomorrow)))
        #expect(snoozed.inboxOpen == 1 && snoozed.inboxNeedsYou == 1 && at == Cursor(16))
        #expect(snoozed.item.state == .known(.snoozed) && snoozed.item.snoozedUntil == .instant(tomorrow) && snoozed.item.text == mentionOfBob.text)
        #expect(try Endpoint.snooze(item: waits, until: .nextReply).request.body == Data(#"{"until":"next_reply"}"#.utf8))
        let (replied, then) = try await served("inbox-snoozed-next-reply").read(try .snooze(item: waits, until: .nextReply))
        #expect(replied == .init(item: waitsOnBob.snoozed(.nextReply), inboxOpen: 0, inboxNeedsYou: 0) && then == Cursor(17))
    }

    @Test func doneSendsNoBodyAndAnswersTheDoneItemWithTheOpenCount() async throws {
        let request = Endpoint.done(item: mention).request
        #expect(request.method == .post && request.path == "/v1/inbox/\(mention):done" && request.body == nil)
        let (done, at) = try await served("inbox-done").read(.done(item: mention))
        #expect(done == InboxItem.Counted(item: mentionOfBob.done(at: instant), inboxOpen: 1, inboxNeedsYou: 1) && at == Cursor(20))
    }

    /// The items done are read as a list of their own, the latest done first, each saying when it was done; one reopened answers it
    /// open again, with the open count after it, and sends no body.
    @Test func theItemsDoneAreReadApartAndOneReopenedIsOpenAgain() async throws {
        #expect(Endpoint.inbox(.done, before: "t", limit: 50).request.path == "/v1/inbox?state=done&before=t&limit=50")
        #expect(Endpoint.inbox(before: "t").request.path == "/v1/inbox?before=t")
        let (page, at) = try await served("inbox-done-page").read(.inbox(.done))
        #expect(page == InboxPage(items: [mentionOfBob.done(at: instant)], inboxOpen: 1, inboxNeedsYou: 1) && at == Cursor(20))
        let request = Endpoint.reopen(item: mention).request
        #expect(request.method == .post && request.path == "/v1/inbox/\(mention):reopen" && request.body == nil)
        let (reopened, then) = try await served("inbox-reopened").read(.reopen(item: mention))
        #expect(reopened == InboxItem.Counted(item: mentionOfBob, inboxOpen: 2, inboxNeedsYou: 2) && then == Cursor(21))
    }

    /// Another person's item and a gone one are one absence, in the server's words.
    @Test func anItemNotInTheInboxIsRefusedInTheServersWords() async throws {
        await #expect(throws: SailError.refused(Refusal(code: .known(.notFound), message: "That item is not in your inbox."))) {
            try await served("refusal-inbox-not-yours").send(.done(item: mention))
        }
    }

    /// An agent's ask is answered in its thread or snoozed: its done is refused in the server's words.
    @Test func aDoneOfAnAgentsAskIsRefusedInTheServersWords() async throws {
        await #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: "Answer this in the thread, or snooze it."))) {
            try await served("refusal-inbox-done-ask").send(.done(item: approval))
        }
        #expect(InboxKind.allCases.filter { !$0.canBeMarkedDone } == [.ask, .approval])
    }

    /// Each inbox event carries the item whole (one marked done with when), or its id once it is gone, with the person's open count
    /// after it.
    @Test func eachInboxFrameCarriesTheItemOrItsIdAndTheOpenCount() throws {
        let added = try Self.object(InboxItem.Counted.self, of: "stream-inbox-added")
        #expect(added == .init(item: mentionOfBob, inboxOpen: 1, inboxNeedsYou: 1))
        let changed = try Self.object(InboxItem.Counted.self, of: "stream-inbox-changed")
        #expect(changed == .init(item: mentionOfBob.snoozed(.instant(tomorrow)), inboxOpen: 1, inboxNeedsYou: 1))
        let replied = try Self.object(InboxItem.Counted.self, of: "stream-inbox-changed-replied")
        #expect(replied == .init(item: waitsOnBob, inboxOpen: 1, inboxNeedsYou: 1))
        #expect(try Self.object(InboxItem.Gone.self, of: "stream-inbox-removed") == .init(id: mention, inboxOpen: 1, inboxNeedsYou: 1))
        #expect(try Self.object(InboxItem.Counted.self, of: "stream-inbox-changed-done") == .init(item: mentionOfBob.done(at: instant), inboxOpen: 1, inboxNeedsYou: 1))
        let kinds = try ["stream-inbox-added-approval", "stream-inbox-added-review", "stream-inbox-added-waits"].map { try Self.object(InboxItem.Counted.self, of: $0).item.kind }
        #expect(kinds == [.known(.approval), .known(.review), .known(.waits)])
    }

    /// A kind and a state this client does not know are kept, and an item written back is the item the server sent.
    @Test func aKindAndAStateThisClientDoesNotKnowAreKept() async throws {
        let exchange = try Exchange("inbox", in: "wire").altered(at: ["items", 0, "kind"], to: "deadline").altered(at: ["items", 1, "state"], to: "archived")
        let page = try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.inbox())
        #expect(page.items[0].kind == .unknown("deadline") && page.items[1].state == .unknown("archived"))
        for kind in InboxKind.allCases {
            let known = try Exchange("inbox", in: "wire").altered(at: ["items", 0, "kind"], to: kind.rawValue)
            #expect(try await SailClient(transport: RecordedServer([known]), token: "tok").send(.inbox()).items[0].kind == .known(kind))
        }
    }

    private static func object<Object: Decodable>(_ type: Object.Type, of frame: String) throws -> Object {
        let data = try #require(try Goldens.object("wire/\(frame).json")["data"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: try #require(data["object"]))
        return try SailJSON.decode(Object.self, from: object, route: frame)
    }
}

private extension InboxItem {
    func snoozed(_ until: Until) -> InboxItem {
        InboxItem(
            id: id, kind: kind, threadID: threadID, channelID: channelID, message: message, text: text, options: options, at: at,
            state: .known(.snoozed), snoozedUntil: until, threadTitle: threadTitle, unread: unread
        )
    }

    func done(at when: Date) -> InboxItem {
        InboxItem(
            id: id, kind: kind, threadID: threadID, channelID: channelID, message: message, text: text, options: options, at: at,
            state: .known(.done), doneAt: when, threadTitle: threadTitle, unread: unread
        )
    }
}
