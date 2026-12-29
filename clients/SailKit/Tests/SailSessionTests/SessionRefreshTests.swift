import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A pull to refresh on a channel's threads (DESIGN-SYSTEM.md section 3.7, Loading, rule 3: the pull holds its spinner until the
/// read it asked has answered): the first page read whatever is held, and the pull over as the read lands, as it fails, as the
/// store stops or moves on, as its screen goes and as the pull itself is cancelled. None waits for ever and none ends twice.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionRefreshTests {
    private let threadsLine = "GET /v1/channels/\(channelID)/threads?limit=50"

    @Test func aPullOfAChannelReadsItsFirstPageWhateverIsHeldAndEndsAsItLands() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID, at: 3)
        let held = try #require(bench.store.threads[channelID])
        try #require(!held.isEmpty)
        bench.store.open(channel: channelID)
        #expect(bench.desk.asked.count == 0, "held at a cursor: opening it again reads nothing")
        let pull = Task { await bench.store.refresh(channel: channelID) }
        try await bench.answerChannel(channelID, at: 8) { $0["threads"] = [] }
        await pull.value
        #expect(bench.store.threads[channelID]?.isEmpty == true && bench.store.listsAt[channelID] == Cursor(8), "the page read stands in place of what was held")
        #expect(bench.store.pulls.isEmpty)
    }

    @Test func aPullOfAChannelThatFailsEndsWithWhatIsHeldKeptAndNothingSaid() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID, at: 3)
        let held = bench.store.threads[channelID]?.map(\.id)
        let pull = Task { await bench.store.refresh(channel: channelID) }
        try await bench.asked(threadsLine).reply(.failure(.unreachable("gone")))
        await pull.value
        #expect(bench.store.threads[channelID]?.map(\.id) == held && bench.store.listsAt[channelID] == Cursor(3))
        #expect(bench.store.failed[.channel(channelID)] == nil && bench.store.pulls.isEmpty)
    }

    @Test func aPullEndsAsTheStoreStopsAndItsLateAnswerEndsItNoSecondTime() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID, at: 3)
        let pull = Task { await bench.store.refresh(channel: channelID) }
        let unanswered = try await bench.asked(threadsLine)
        bench.store.stop()
        await pull.value
        unanswered.reply(.failure(.unreachable("gone")))
        #expect(bench.store.pulls.isEmpty)
        await bench.store.refresh(channel: channelID)
        #expect(bench.desk.asked.count == 0, "a store that does not ask reads nothing and waits for nothing")
    }

    @Test func aPullCancelledWithItsPageEndsBeforeItsReadAnswers() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID, at: 3)
        let pull = Task { await bench.store.refresh(channel: channelID) }
        let unanswered = try await bench.asked(threadsLine)
        pull.cancel()
        await pull.value
        #expect(bench.store.pulls.isEmpty, "the page left: its pull waits no more")
        unanswered.answer(try Wire.answer("channel-threads", seq: 8) { $0["threads"] = [] })
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 8))
        await bench.until { bench.store.listsAt[channelID] == Cursor(8) }
        #expect(bench.store.threads[channelID]?.isEmpty == true, "the read it asked still lands where the channel shows")
    }

    @Test func twoPullsAtOnceEachEndWithItsOwnRead() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID, at: 3)
        let first = Task { await bench.store.refresh(channel: channelID) }
        let firstAsked = try await bench.asked(threadsLine)
        let second = Task { await bench.store.refresh(channel: channelID) }
        let secondAsked = try await bench.asked(threadsLine)
        #expect(bench.store.pulls.count == 2)
        secondAsked.reply(.failure(.unreachable("gone")))
        await second.value
        #expect(bench.store.pulls.count == 1, "the other still waits for its own")
        firstAsked.reply(.failure(.unreachable("gone")))
        await first.value
        #expect(bench.store.pulls.isEmpty)
    }
}
