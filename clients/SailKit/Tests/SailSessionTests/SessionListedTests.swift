import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The channels a screen lists beside the open one (Home's side panel's channels shown open): each read as an opened one is, held,
/// read again after a break while listed and let go after one once not, and asked again where its read failed without opening it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionListedTests {
    @Test func aListedChannelIsReadAndHeldBesideTheOpenOne() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.list(channels: [elsewhere])
        try await bench.answerChannel(elsewhere)
        await bench.until { bench.store.threads[elsewhere] != nil }
        #expect(bench.store.openChannel == channelID && bench.store.listed == [elsewhere] && bench.store.listsAt[elsewhere] == Cursor(0))
        bench.store.list(channels: [elsewhere, channelID])
        #expect(bench.store.reading == 0, "a list held at a cursor is not read again")
    }

    @Test func aBreakReadsTheListedAgainAndLetsGoOfTheUnlisted() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.list(channels: [elsewhere])
        try await bench.answerChannel(elsewhere)
        await bench.until { bench.store.threads[elsewhere] != nil }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.answerChannel(at: 30)
        try await bench.answerChannel(elsewhere, at: 30)
        let again = try #require(await bench.desk.opened.next())
        #expect(bench.store.listsAt[elsewhere] == Cursor(30) && bench.store.listsAt[channelID] == Cursor(30))
        bench.store.list(channels: [])
        try await breakStream(bench, again)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 40))
        try await bench.answerChannel(at: 40)
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.threads[elsewhere] == nil && bench.store.listsAt[channelID] == Cursor(40))
    }

    @Test func aListedChannelWhoseReadFailedIsAskedAgainWithoutOpeningIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.list(channels: [elsewhere])
        try await bench.asked("GET /v1/channels/\(elsewhere)/threads?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.channel(elsewhere)] != nil }
        bench.store.retry(.channel(elsewhere))
        try await bench.answerChannel(elsewhere)
        await bench.until { bench.store.threads[elsewhere] != nil }
        #expect(bench.store.openChannel == channelID && bench.store.failed.isEmpty)
    }

    @Test func aListedChannelTakenAwayIsNoLongerListed() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.list(channels: [channelID])
        try await bench.answerChannel()
        await bench.until { bench.store.threads[channelID] != nil }
        stream.write(try Wire.frame("channel-removed", id: 40))
        await bench.until { bench.store.cursor == Cursor(40) }
        #expect(bench.store.listed.isEmpty && bench.store.threads[channelID] == nil)
    }
}
