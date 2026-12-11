import Foundation
import SailAPI
import SailChat
import SailKitTestSupport
@testable import SailSession
import Testing

private let zed = "fde_00000000000000000000000000000005"

/// Add People: who can be added is read once each time it shows and held only while it does; a person added joins the channel's
/// members once, where the server lists them, whichever of the answer and its `member.added` comes first; a refusal is said in the
/// server's words; and an add whose answer never came is sent again as it was until the server answers.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionMembersTests {
    /// The channel open, its members Ada, Zed and an agent: Bob, added, belongs between the two people.
    private func opened() async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await answerChannel(bench, at: 0)
        await bench.until { bench.store.members[channelID] != nil }
        return (bench, stream)
    }

    private func answerChannel(_ bench: Bench, at cursor: Int) async throws {
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: cursor))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: cursor) { list in
            let people = (list["members"] as? [[String: Any]] ?? []).filter { $0["id"] as? String == ada }
            list["members"] = people + [person(zed, "Zed"), ["channel_id": channelID, "id": "codex", "kind": "agent", "left": false, "name": "Codex", "harness": "codex"]]
        })
    }

    private func person(_ id: String, _ name: String, left: Bool = false) -> [String: Any] {
        ["channel_id": channelID, "id": id, "kind": "person", "left": left, "name": name]
    }

    private func present(_ bench: Bench) -> [String] {
        (bench.store.members[channelID] ?? []).filter { !$0.left }.map(\.id)
    }

    @Test func whoCanBeAddedIsReadOnceEachTimeItShowsAndHeldOnlyWhileItDoes() async throws {
        let (bench, stream) = try await opened()
        #expect(bench.store.addable(to: channelID) == nil)
        bench.store.readCandidates(of: channelID)
        #expect(bench.store.candidates?.list == .reading && bench.store.addable(to: channelID) == nil)
        let read = try await bench.asked("GET /v1/channels/\(channelID)/candidates")
        bench.store.readCandidates(of: channelID)
        read.answer(try Wire.answer("channel-candidates", seq: 1))
        await bench.until { bench.store.candidates?.list != .reading }
        let bobCandidate = Candidate(id: bob, name: "Bob", handle: "bob")
        #expect(bench.store.addable(to: channelID) == .success([bobCandidate]))
        bench.store.readCandidates(of: channelID)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "held while it shows: opening asks once")

        stream.write(try Wire.frame("member-added", id: 3))
        await bench.until { bench.store.cursor == Cursor(3) }
        #expect(bench.store.addable(to: channelID) == .success([]), "one who joined meanwhile is taken out, by the members held")
        #expect(bench.store.candidates?.list == .read([bobCandidate]))

        bench.store.closeCandidates()
        #expect(bench.store.candidates == nil && bench.store.addable(to: channelID) == nil)
        bench.store.readCandidates(of: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/candidates").answer(try Wire.answer("channel-candidates", seq: 3) { $0["candidates"] = [Any]() })
        await bench.until { bench.store.candidates?.list != .reading }
        #expect(bench.store.addable(to: channelID) == .success([]) && bench.desk.asked.count == 0)
    }

    @Test func aReadOfWhoCanBeAddedThatFailedSaysWhyAndIsAskedAgain() async throws {
        let (bench, _) = try await opened()
        bench.store.readCandidates(of: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/candidates").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.candidates?.list != .reading }
        #expect(bench.store.addable(to: channelID) == .failure(.unreachable("gone")))
        bench.store.readCandidates(of: channelID)
        #expect(bench.store.candidates?.list == .reading)
        try await bench.asked("GET /v1/channels/\(channelID)/candidates").answer(try Wire.answer("channel-candidates", seq: 1))
        await bench.until { bench.store.candidates?.list != .reading }
        #expect(bench.store.addable(to: channelID) == .success([Candidate(id: bob, name: "Bob", handle: "bob")]))
    }

    @Test func anAnswerAfterItClosedIsNotHeldAndAStoppedStoreAsksNothing() async throws {
        let (bench, _) = try await opened()
        bench.store.readCandidates(of: channelID)
        let read = try await bench.asked("GET /v1/channels/\(channelID)/candidates")
        bench.store.closeCandidates()
        read.answer(try Wire.answer("channel-candidates", seq: 1))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.candidates == nil)
        bench.store.stop()
        bench.store.readCandidates(of: channelID)
        #expect(bench.store.candidates == nil && bench.store.add(bob, to: channelID) == nil && bench.store.pending.isEmpty)
        await bench.until { bench.store.running == 0 }
        #expect(bench.desk.asked.count == 0)
    }

    /// An event older than the answer, heard after it, does not take the member back: Bob left at 4 and was added again at 5.
    @Test(arguments: [true, false])
    func aPersonAddedJoinsTheMembersOnceWhereTheServerListsThemWhicheverOfTheAnswerAndTheEventComesFirst(_ answerFirst: Bool) async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        #expect(bench.store.outcome(of: id) == .underWay && present(bench) == [ada, zed, "codex"])
        let add = try await bench.asked("POST /v1/channels/\(channelID)/members")
        #expect(try object(add.request.body) == object(try #require(try Exchange("channel-member-added", in: "wire").requestBody)))
        let left = try Wire.frame("member-added", id: 4) { $0["type"] = "member.changed"; $0["object"] = person(bob, "Bob", left: true) }
        let added = try Wire.frame("member-added", id: 5)
        if answerFirst {
            add.answer(try Wire.answer("channel-member-added", seq: 5))
            await bench.until { bench.store.outcome(of: id) == .made(bob) }
            stream.write(left)
            await bench.until { bench.store.cursor == Cursor(4) }
            #expect(present(bench) == [ada, bob, zed, "codex"], "what the answer placed is not taken back by an event older than it")
            stream.write(added)
        } else {
            stream.write(left, added)
            await bench.until { bench.store.cursor == Cursor(5) }
            #expect(present(bench) == [ada, bob, zed, "codex"])
            add.answer(try Wire.answer("channel-member-added", seq: 5))
            await bench.until { bench.store.outcome(of: id) == .made(bob) }
        }
        await bench.until { bench.store.cursor == Cursor(5) && bench.store.running == 1 }
        #expect(present(bench) == [ada, bob, zed, "codex"] && bench.store.members[channelID]?.count == 4)
        bench.store.discard(id)
        #expect(bench.store.pending.isEmpty && bench.store.outcome(of: id) == nil && bench.desk.asked.count == 0)
    }

    /// The stream broke while the add was on its way: the channel is read again from before the add, and its answer, which came
    /// first, is kept by that read; the add's own event, replayed, adds no one twice.
    @Test func aReadOfTheChannelTakenBeforeAnAddKeepsTheMemberItsAnswerPlaced() async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        let add = try await bench.asked("POST /v1/channels/\(channelID)/members")
        stream.writer.finish()
        while try #require(await bench.clock.sleeps.next()) != .milliseconds(500) {}
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        let threads = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        add.answer(try Wire.answer("channel-member-added", seq: 5))
        await bench.until { bench.store.outcome(of: id) == .made(bob) }
        #expect(present(bench) == [ada, bob, zed, "codex"])
        threads.answer(try Wire.answer("channel-threads", seq: 2))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 2) { list in
            list["members"] = [person(ada, "Ada Lovelace"), person(zed, "Zed")]
        })
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), try Wire.frame("member-added", id: 5), Wire.live(cursor: 5))
        await bench.until { bench.store.connection == .live && bench.store.cursor == Cursor(5) }
        #expect(present(bench) == [ada, bob, zed])
    }

    @Test func anAddTheServerRefusesIsSaidInItsWordsAndAddsNoOne() async throws {
        let (bench, _) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        try await bench.asked("POST /v1/channels/\(channelID)/members").answer(try Wire.answer("refusal-client-id-reused", seq: 3) { $0 = notActive($0) })
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.outcome(of: id) == .refused("Person to add is not an active person.") && present(bench) == [ada, zed, "codex"])
        bench.store.discard(id)
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.pending.isEmpty && bench.desk.asked.count == 0, "a refusal made nothing: it is let go and not sent again")
    }

    /// An add whose answer never came may follow a member the server made: it is not known, and sent again as it was only when the
    /// person asks. Let go by its screen it is let go: nothing more is sent for it, now or at a reconnect, where a resend would add
    /// again someone who had since left.
    @Test func anAddWhoseAnswerNeverCameIsNotKnownAndLetGoIsNeverSentAgain() async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        let first = try await bench.asked("POST /v1/channels/\(channelID)/members")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.outcome(of: id) == .unconfirmed("Sail could not reach the control plane: gone"))
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/channels/\(channelID)/members")
        #expect(again.request.body == first.request.body && bench.store.outcome(of: id) == .underWay)
        again.reply(.failure(.unexpected(route: "POST /v1/channels/\(channelID)/members", status: 502)))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        bench.store.discard(id)
        #expect(bench.store.pending.isEmpty && bench.store.outcome(of: id) == nil)
        stream.write(try Wire.frame("member-added", id: 5), try Wire.frame("member-added", id: 6) { $0["type"] = "member.changed"; $0["object"] = person(bob, "Bob", left: true) })
        await bench.until { bench.store.cursor == Cursor(6) }
        stream.writer.finish()
        while try #require(await bench.clock.sleeps.next()) != .milliseconds(500) {}
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 6) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        try await answerChannel(bench, at: 6)
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), Wire.live(cursor: 6))
        await bench.until { bench.store.connection == .live && bench.store.running == 1 }
        #expect(present(bench) == [ada, zed, "codex"] && bench.desk.asked.count == 0, "he left meanwhile: nothing adds him again")
    }

    /// The members held the person before the add's request failed: the add is done, and the failure is not kept against it.
    @Test func anAddTheMembersSettledBeforeItsRequestFailedIsNotMarkedFailed() async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        let add = try await bench.asked("POST /v1/channels/\(channelID)/members")
        stream.write(try Wire.frame("member-added", id: 5))
        await bench.until { bench.store.outcome(of: id) == .made(bob) }
        add.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.pending.first?.failed == nil && bench.store.outcome(of: id) == .made(bob))
    }

    /// An add has no client id, so no refusal of a later send, a conflict too, says what came of an earlier one: it stays the
    /// server's maybe, in the words of the refusal, until the members settle it.
    @Test func aRefusalOfALaterSendDoesNotSettleAnAddThatMayBeTheServers() async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        try await bench.asked("POST /v1/channels/\(channelID)/members").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        bench.store.retry(id)
        try await bench.asked("POST /v1/channels/\(channelID)/members").answer(try Wire.answer("refusal-client-id-reused", seq: 3))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        let pending = try #require(bench.store.pending.first)
        #expect(pending.mayBeTaken && !pending.unattended && pending.failed?.settlesARetry == true && pending.failed?.tookNothing == true)
        #expect(bench.store.outcome(of: id) == .unconfirmed(ChatWords.refusal(try #require(pending.failed)) ?? ""))
        stream.write(try Wire.frame("member-added", id: 5))
        await bench.until { bench.store.outcome(of: id) == .made(bob) }
    }

    /// The person leaves the channel: an add to it is no longer theirs to make, and goes.
    @Test func leavingTheChannelLetsGoOfItsAdds() async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        try await bench.asked("POST /v1/channels/\(channelID)/members").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        stream.write(try Wire.frame("channel-removed", id: 4))
        await bench.until { bench.store.cursor == Cursor(4) }
        #expect(bench.store.pending.isEmpty && bench.store.outcome(of: id) == nil)
    }

    /// The members say an add not known was made: an event that names the person a member, or a read of the members that does.
    @Test(arguments: [true, false])
    func anAddNotKnownIsDoneOnceTheMembersHoldThePerson(_ byEvent: Bool) async throws {
        let (bench, stream) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        try await bench.asked("POST /v1/channels/\(channelID)/members").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        if byEvent {
            stream.write(try Wire.frame("member-added", id: 5))
        } else {
            stream.writer.finish()
            while try #require(await bench.clock.sleeps.next()) != .milliseconds(500) {}
            bench.store.reconnectNow()
            try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 5) { me in
                me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
            })
            try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: 5))
            try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 5))
            try #require(await bench.desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 5))
            await bench.until { bench.store.connection == .live }
        }
        await bench.until { bench.store.outcome(of: id) == .made(bob) }
        #expect(present(bench).contains(bob) && bench.store.pending.map(\.failed) == [nil])
        bench.store.discard(id)
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.pending.isEmpty && bench.desk.asked.count == 0)
    }

    /// An add let go while it is under way is done with: its answer still places the member, its failure is said nowhere, and no
    /// entry of it outlives it.
    @Test(arguments: [true, false])
    func anAddLetGoWhileUnderWayLeavesNothingBehind(_ answered: Bool) async throws {
        let (bench, _) = try await opened()
        let id = try #require(bench.store.add(bob, to: channelID))
        let add = try await bench.asked("POST /v1/channels/\(channelID)/members")
        bench.store.discard(id)
        #expect(bench.store.pending.isEmpty && bench.store.outcome(of: id) == nil)
        if answered { add.answer(try Wire.answer("channel-member-added", seq: 5)) } else { add.reply(.failure(.unreachable("gone"))) }
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.pending.isEmpty && present(bench) == (answered ? [ada, bob, zed, "codex"] : [ada, zed, "codex"]) && bench.desk.asked.count == 0)
    }

    /// Closed and opened again while its first read is still asked: only the read of the sheet that shows is held. The first's
    /// answer, or its failure, coming first or last, is not.
    @Test(arguments: [true, false])
    func aReadLetGoIsNeverHeldInPlaceOfTheOneThatShows(_ firstFails: Bool) async throws {
        let (bench, _) = try await opened()
        bench.store.readCandidates(of: channelID)
        let first = try await bench.asked("GET /v1/channels/\(channelID)/candidates")
        bench.store.closeCandidates()
        bench.store.readCandidates(of: channelID)
        let second = try await bench.asked("GET /v1/channels/\(channelID)/candidates")
        if firstFails { first.reply(.failure(.unreachable("gone"))) } else { first.answer(try Wire.answer("channel-candidates", seq: 1) { $0["candidates"] = [Any]() }) }
        await bench.until { bench.store.running == 2 }
        #expect(bench.store.candidates?.list == .reading, "the read let go was held")
        second.answer(try Wire.answer("channel-candidates", seq: 2))
        await bench.until { bench.store.candidates?.list != .reading }
        #expect(bench.store.addable(to: channelID) == .success([Candidate(id: bob, name: "Bob", handle: "bob")]))
    }
}

/// The recorded refusal in the words the server refuses an id that is no active person with.
private func notActive(_ recorded: Any?) -> [String: Any] {
    var body = recorded as? [String: Any] ?? [:]
    var error = body["error"] as? [String: Any] ?? [:]
    error["message"] = "Person to add is not an active person."
    body["error"] = error
    return body
}
