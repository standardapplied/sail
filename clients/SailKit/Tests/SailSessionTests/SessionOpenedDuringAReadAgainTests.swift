import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A piece a screen opens whose first read the store asks again after a break: a channel's lists, a thread, a board, an Environment,
/// the inbox.
enum OpenedPiece: CaseIterable, Sendable {
    case channel, thread, board, environment, inbox

    private static let environed = "00000000-0000-7000-8000-000000000038"

    var scope: SessionStore.Scope {
        switch self {
        case .channel: .channel(channelID)
        case .thread: .thread(threadID)
        case .board: .board(.channel(boardChannel))
        case .environment: .environment(Self.environed)
        case .inbox: .inbox(.active)
        }
    }

    /// The request its first read asks first.
    var line: String {
        switch self {
        case .channel: "GET /v1/channels/\(channelID)/threads?limit=50"
        case .thread: "GET /v1/threads/\(threadID)"
        case .board: "GET /v1/channels/\(boardChannel)/board?limit=50"
        case .environment: "GET /v1/channels/\(Self.environed)/environment"
        case .inbox: "GET /v1/inbox?limit=50"
        }
    }

    @MainActor
    func open(_ store: SessionStore) {
        switch self {
        case .channel: store.open(channel: channelID)
        case .thread: store.open(thread: threadID)
        case .board: store.open(board: .channel(boardChannel))
        case .environment: store.open(environment: Self.environed)
        case .inbox: store.openInbox()
        }
    }

    @MainActor
    func isRead(_ store: SessionStore) -> Bool {
        switch self {
        case .channel: store.listsAt[channelID] != nil
        case .thread: store.openThread == threadID && store.threadAt != nil
        case .board: store.board?.isRead == true
        case .environment: store.environment?.isRead == true
        case .inbox: store.inbox?.isRead == true
        }
    }

    /// Answers the next first read of it, true at `seq`.
    @MainActor
    func answer(_ bench: Bench, seq: Int) async throws {
        switch self {
        case .channel: try await bench.answerChannel(at: seq)
        case .thread:
            try await bench.asked(line).answer(try Wire.answer("thread", seq: seq))
            try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: seq))
        case .board: try await bench.asked(line).answer(try Wire.answer("board", seq: seq))
        case .environment: try await bench.asked(line).answer(try Wire.answer("environment", seq: seq))
        case .inbox: try await bench.asked(line).answer(try Wire.answer("inbox", seq: seq))
        }
    }
}

/// A piece opened while everything is read again after a break is read twice at once, by its screen and by the read again. Whichever
/// answers first holds it, and a failure of the other, before or after, says nothing once it is held: no failure stays over a piece
/// held, with a Try Again that would ask nothing.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionOpenedDuringAReadAgainTests {
    /// The store launched and its stream broken: the read again waits on the person, whose read is returned unanswered.
    private func readingAgain() async throws -> (Bench, StreamDesk.Asked) {
        let bench = Bench()
        let stream = try await bench.launch()
        try await breakStream(bench, stream)
        return (bench, try await bench.asked("GET /v1/me"))
    }

    @Test(arguments: OpenedPiece.allCases)
    func theOpensReadFailsAndThenTheReadAgainHoldsIt(piece: OpenedPiece) async throws {
        let (bench, me) = try await readingAgain()
        piece.open(bench.store)
        try await bench.asked(piece.line).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[piece.scope] != nil }
        me.answer(try Wire.answer("me", seq: 20))
        try await piece.answer(bench, seq: 20)
        _ = try #require(await bench.desk.opened.next())
        #expect(piece.isRead(bench.store) && bench.store.failed[piece.scope] == nil)
    }

    @Test(arguments: OpenedPiece.allCases)
    func theReadAgainHoldsItAndThenTheOpensReadFails(piece: OpenedPiece) async throws {
        let (bench, me) = try await readingAgain()
        piece.open(bench.store)
        let opening = try await bench.asked(piece.line)
        me.answer(try Wire.answer("me", seq: 20))
        try await piece.answer(bench, seq: 20)
        _ = try #require(await bench.desk.opened.next())
        #expect(piece.isRead(bench.store))
        opening.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.reading == 0 }
        #expect(piece.isRead(bench.store) && bench.store.failed[piece.scope] == nil)
    }

    @Test(arguments: OpenedPiece.allCases)
    func theOpenHoldsItAndThenTheReadAgainFails(piece: OpenedPiece) async throws {
        let (bench, me) = try await readingAgain()
        piece.open(bench.store)
        try await piece.answer(bench, seq: 20)
        await bench.until { piece.isRead(bench.store) }
        me.answer(try Wire.answer("me", seq: 20))
        try await bench.asked(piece.line).reply(.failure(.unreachable("gone")))
        _ = try #require(await bench.desk.opened.next())
        #expect(piece.isRead(bench.store) && bench.store.failed[piece.scope] == nil)
    }

    /// A board and an inbox held with a next page whose read failed while they were read again, and which the server refuses
    /// now, are let go with what failed of them: opened again, they say only their own reads.
    @Test func aPieceTheReadAgainLetsGoTakesItsNextPagesFailure() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(lower)], next: "past")
        try await openInbox(bench, items: [try inboxItem(item1)], next: "past")
        try await breakStream(bench, stream)
        let me = try await bench.asked("GET /v1/me")
        bench.store.moreCards()
        bench.store.moreInbox()
        let pages = ["GET /v1/channels/\(boardChannel)/board?before=past&limit=50", "GET /v1/inbox?before=past&limit=50"]
        for page in try await bench.asked(together: Set(pages)).values { page.reply(.failure(.unreachable("gone"))) }
        await bench.until { bench.store.failed[.cards(.channel(boardChannel))] != nil && bench.store.failed[.inboxPage(.active)] != nil }
        me.answer(try Wire.answer("me", seq: 20))
        try await bench.asked(OpenedPiece.board.line).answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        try await bench.asked(OpenedPiece.inbox.line).answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.board == nil && bench.store.inbox == nil)
        #expect(bench.store.failed[.cards(.channel(boardChannel))] == nil && bench.store.failed[.inboxPage(.active)] == nil)
    }

    /// The next page of a list read again is asked though the old list's next page is still on its way; the old one's answer is let go.
    @Test func theNextPageOfAListReadAgainIsAskedThoughTheOldListsIsOnItsWay() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 9) { $0["next"] = "Nw" }
        await bench.until { bench.store.listsAt[channelID] != nil }
        try await breakStream(bench, stream)
        let me = try await bench.asked("GET /v1/me")
        bench.store.more(channel: channelID)
        let old = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=Nw&limit=50")
        me.answer(try Wire.answer("me", seq: 20))
        try await bench.answerChannel(at: 20) { $0["next"] = "Ox" }
        _ = try #require(await bench.desk.opened.next())
        bench.store.more(channel: channelID)
        try #require(bench.store.reading == 2, "the new list's next page was not asked")
        let new = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=Ox&limit=50")
        old.reply(.failure(.unreachable("gone")))
        new.answer(try Wire.answer("channel-threads", seq: 20) { $0["next"] = nil })
        await bench.until { bench.store.reading == 0 }
        #expect(bench.store.next[channelID] == nil && bench.store.failed[.channel(channelID)] == nil)
    }

    /// A channel's next page asked while its list is read again is of a list no longer held once the read again holds the new one,
    /// which has no next page: the page's failure says nothing, as Try Again would have no page to ask.
    @Test func aNextPageOfAListReadAgainMeanwhileFailsSayingNothing() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.answerChannel(at: 9) { $0["next"] = "Nw" }
        await bench.until { bench.store.listsAt[channelID] != nil }
        try await breakStream(bench, stream)
        let me = try await bench.asked("GET /v1/me")
        bench.store.more(channel: channelID)
        let page = try await bench.asked("GET /v1/channels/\(channelID)/threads?before=Nw&limit=50")
        me.answer(try Wire.answer("me", seq: 20))
        try await bench.answerChannel(at: 20) { $0["next"] = nil }
        _ = try #require(await bench.desk.opened.next())
        page.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.reading == 0 }
        #expect(bench.store.next[channelID] == nil && bench.store.failed[.channel(channelID)] == nil)
    }

    /// A board's and an inbox's next pages that failed while they were read again, and whose read again then failed too, are let go
    /// with the first pages: a next page is asked only of a first page held, so Try Again on it would ask nothing. The first pages'
    /// failures are said, and asked again.
    @Test func aNextPageThatFailedIsLetGoWhenTheReadAgainOfItsFirstPageFails() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openBoard(bench, cards: [try card(lower)], next: "past")
        try await openInbox(bench, items: [try inboxItem(item1)], next: "past")
        try await breakStream(bench, stream)
        let me = try await bench.asked("GET /v1/me")
        bench.store.moreCards()
        bench.store.moreInbox()
        let pages = ["GET /v1/channels/\(boardChannel)/board?before=past&limit=50", "GET /v1/inbox?before=past&limit=50"]
        for page in try await bench.asked(together: Set(pages)).values { page.reply(.failure(.unreachable("gone"))) }
        await bench.until { bench.store.failed[.cards(.channel(boardChannel))] != nil && bench.store.failed[.inboxPage(.active)] != nil }
        me.answer(try Wire.answer("me", seq: 20))
        try await bench.asked(OpenedPiece.board.line).reply(.failure(.unreachable("gone")))
        try await bench.asked(OpenedPiece.inbox.line).reply(.failure(.unreachable("gone")))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.failed[.cards(.channel(boardChannel))] == nil && bench.store.failed[.inboxPage(.active)] == nil)
        #expect(bench.store.failed[.board(.channel(boardChannel))] != nil && bench.store.failed[.inbox(.active)] != nil)
        bench.store.retry(.board(.channel(boardChannel)))
        bench.store.retry(.inbox(.active))
        _ = try await bench.asked(together: [OpenedPiece.board.line, OpenedPiece.inbox.line])
    }
}
