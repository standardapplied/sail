import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

let madeChannel = "00000000-0000-7000-8000-000000000011"

/// A channel the person creates: shown at once at the end of the sidebar, the server's channel in its place once, whichever of its
/// answer and its `channel.added` comes first; refused in the server's words; sent again under its client id; nothing after a stop.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionChannelsTests {
    @Test(arguments: [true, false])
    func aNewChannelShowsAtOnceAndIsReplacedOnceWhicheverOfItsAnswerAndItsEventComesFirst(_ answerFirst: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        #expect(bench.store.sidebar() == [.channel(app), .creating(id, name: "design", unconfirmed: false)] && bench.store.outcome(of: id) == .underWay)
        let create = try await bench.asked("POST /v1/channels")
        var expected = try object(try #require(try Exchange("channel-created", in: "wire").requestBody))
        expected["client_id"] = id.rawValue
        expected["name"] = "design"
        #expect(try object(create.request.body) == expected)
        let added = try Wire.frame("channel-added", id: 5) { $0["object"] = design($0["object"]) }
        if answerFirst {
            create.answer(try Wire.answer("channel-created", seq: 7) { $0 = design($0) })
            await bench.until { bench.store.outcome(of: id) == .made(madeChannel) }
            #expect(bench.store.sidebar() == [.channel(app), .channel(designRow)])
            stream.write(added)
            await bench.until { bench.store.cursor == Cursor(5) }
        } else {
            stream.write(added)
            await bench.until { bench.store.cursor == Cursor(5) }
            #expect(bench.store.sidebar() == [.channel(app), .channel(designRow)], "the name the server holds is not listed twice")
            create.answer(try Wire.answer("channel-created", seq: 7) { $0 = design($0) })
            await bench.until { bench.store.outcome(of: id) == .made(madeChannel) }
        }
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.sidebar() == [.channel(app), .channel(designRow)] && bench.store.pending.map(\.made) == [madeChannel])
        bench.store.discard(id)
        #expect(bench.store.pending.isEmpty && bench.store.outcome(of: id) == nil, "the made create is kept only until its screen lets it go")
        #expect(bench.store.me?.channels.map(\.id) == [channelID, madeChannel] && bench.desk.asked.count == 0)
    }

    @Test func aRefusedChannelIsSaidInTheServersWordsAndLeavesTheSidebar() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        try await bench.asked("POST /v1/channels").answer(try Wire.answer("refusal-client-id-reused", seq: 3) { $0 = taken($0) })
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.outcome(of: id) == .refused("Channel name 'design' is already taken."))
        #expect(bench.store.sidebar() == [.channel(app)] && bench.store.me?.channels.count == 1)
        bench.store.discard(id)
        #expect(bench.store.outcome(of: id) == nil && bench.store.pending.isEmpty)
    }

    /// An answer that never came may follow a channel the server made: the create is not known, said not confirmed, and sent again
    /// under its client id, which makes nothing twice.
    @Test func aChannelWhoseAnswerNeverCameIsNotConfirmedAndIsSentAgainUnderItsClientID() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        let first = try await bench.asked("POST /v1/channels")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.outcome(of: id) == .unconfirmed("Sail could not reach the server: gone"))
        #expect(bench.store.sidebar() == [.channel(app), .creating(id, name: "design", unconfirmed: true)])
        bench.store.retry(id)
        #expect(bench.store.sidebar() == [.channel(app), .creating(id, name: "design", unconfirmed: false)])
        let again = try await bench.asked("POST /v1/channels")
        #expect(again.request.body == first.request.body)
        again.answer(try Wire.answer("channel-created", seq: 7) { $0 = design($0) })
        await bench.until { bench.store.outcome(of: id) == .made(madeChannel) }
        #expect(bench.store.me?.channels.map(\.id) == [channelID, madeChannel])
    }

    /// A create not known that its screen lets go is not let go: it is sent again under its client id at once, and at each reconnect
    /// while still not known, until the server answers; made, it is done with, and refused in words, nothing was made.
    @Test(arguments: [true, false])
    func aCreateNotKnownThatIsLetGoIsSentAgainUntilTheServerAnswers(_ made: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        let first = try await bench.asked("POST /v1/channels")
        first.reply(.failure(.unexpected(route: "POST /v1/channels", status: 502)))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        bench.store.discard(id)
        let again = try await bench.asked("POST /v1/channels")
        #expect(again.request.body == first.request.body && bench.store.pending.map(\.unattended) == [true])
        again.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.sidebar() == [.channel(app), .creating(id, name: "design", unconfirmed: true)])
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), Wire.live(cursor: 0))
        let third = try await bench.asked("POST /v1/channels")
        #expect(third.request.body == first.request.body)
        if made {
            third.answer(try Wire.answer("channel-created", seq: 7) { $0 = design($0) })
            await bench.until { bench.store.pending.isEmpty }
            #expect(bench.store.me?.channels.map(\.id) == [channelID, madeChannel])
        } else {
            third.answer(try Wire.answer("refusal-client-id-reused", seq: 3) { $0 = taken($0) })
            await bench.until { bench.store.pending.isEmpty }
            #expect(bench.store.me?.channels.map(\.id) == [channelID])
        }
        #expect(bench.store.sidebar().count == bench.store.me?.channels.count)
        #expect(bench.desk.asked.count == 0)
    }

    @Test func onlyAFailureInTheServersOwnWordsMadeNothing() {
        #expect(SailError.refused(Refusal(code: .known(.conflict), message: "taken")).tookNothing && SailError.unsendable("x").tookNothing)
        #expect(!SailError.refused(Refusal(code: .known(.internal), message: "boom")).tookNothing && !SailError.unreachable("gone").tookNothing)
        #expect(!SailError.unexpected(route: "POST /v1/channels", status: 502).tookNothing)
    }

    @Test func anAnswerAfterAStopIsNotUsed() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        let create = try await bench.asked("POST /v1/channels")
        bench.store.stop()
        create.answer(try Wire.answer("channel-created", seq: 7) { $0 = design($0) })
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.pending.map(\.made) == [nil] && bench.store.me?.channels.map(\.id) == [channelID])
        #expect(bench.store.sidebar() == [.channel(app)] && bench.store.outcome(of: id) == .underWay)
    }

    @Test func aNameKeepsTheWiresRuleOrSaysWhatItBreaks() {
        #expect(ChannelName.broken("design-2") == nil && ChannelName.broken("") == nil && ChannelName.broken(String(repeating: "a", count: 64)) == nil)
        #expect(ChannelName.broken("Design") == .characters && ChannelName.broken("dé") == .characters && ChannelName.broken("a b") == .characters)
        #expect(ChannelName.broken("-design") == .start && ChannelName.broken(String(repeating: "a", count: 65)) == .length)
        #expect(ChannelName.kept("Design Team_2!") == "design-team-2" && ChannelName.kept("--Ops") == "ops" && ChannelName.kept(String(repeating: "b", count: 70)).count == 64)
        #expect(ChannelName.kept("design ") == "design" && ChannelName.kept("Design !") == "design" && ChannelName.kept("ops-") == "ops-")
    }

    /// As it is typed, a name is mended where typing can mend it, its end left open for the next word; what has no mend stays for
    /// the rule to say.
    @Test func aNameTypedIsMendedWhereTypingCanMendIt() {
        #expect(ChannelName.typed("Launch Plans") == "launch-plans" && ChannelName.typed("launch ") == "launch-" && ChannelName.typed("Q1_Plan") == "q1-plan")
        #expect(ChannelName.typed("dé!") == "dé!" && ChannelName.broken(ChannelName.typed("dé!")) == .characters)
        #expect(ChannelName.typed("-ops") == "-ops" && ChannelName.broken(ChannelName.typed("-ops")) == .start)
        #expect(ChannelName.kept("Design Team_2!") == ChannelName.kept(ChannelName.typed("Design Team_2!")))
    }
}

private let app = SidebarChannel(id: channelID, name: "app", unread: true, agentsPaused: false)
private let designRow = SidebarChannel(id: madeChannel, name: "design", unread: false, agentsPaused: false)

/// The recorded channel as the one the person created: `design`.
private func design(_ recorded: Any?) -> [String: Any] {
    var channel = recorded as? [String: Any] ?? [:]
    channel["id"] = madeChannel
    channel["name"] = "design"
    return channel
}

/// The recorded conflict in the words the server refuses a name taken with.
func taken(_ recorded: Any?) -> [String: Any] {
    var body = recorded as? [String: Any] ?? [:]
    var error = body["error"] as? [String: Any] ?? [:]
    error["message"] = "Channel name 'design' is already taken."
    body["error"] = error
    return body
}
