import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// People and agents kept live: a channel's members, while a screen watches them, are read again once as it shows and as the stream
/// says the channel's open turns moved; coalesced, a burst one read and no two closer than the floor; never unwatched, never for
/// another channel; the screen that watched last owns the watch. A paused company agent resumed from its row: under way until its
/// own answer, which places its member resumed; a refusal
/// said in the server's words; an answer that never comes sends nothing more.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionLiveMembersTests {
    private let engLead = "00000000-0000-7000-8000-000000000117"
    private var membersLine: String {
        "GET /v1/channels/\(channelID)/members"
    }

    private var resumeLine: String {
        "POST /v1/routines/\(engLead):resume"
    }

    /// The channel open, its members the recorded people and agents (Eng Lead paused).
    private func opened() async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: 0))
        try await bench.asked(membersLine).answer(try members(seq: 0))
        await bench.until { bench.store.members[channelID] != nil }
        return (bench, stream)
    }

    /// Opened and watched, its first read again answered as the members were.
    private func watched() async throws -> (Bench, StreamDesk.Opened) {
        let (bench, stream) = try await opened()
        _ = bench.store.watchMembers(of: channelID)
        try await bench.asked(membersLine).answer(try members(seq: 0))
        await bench.until { !bench.store.membersDue }
        return (bench, stream)
    }

    /// The recorded people and agents of a channel, as members of the bench's, each as `change` leaves it.
    private func members(seq: Int, _ change: @escaping (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        try Wire.answer("channel-members-people-and-agents", in: "wire-next", seq: seq) { body in
            body["members"] = (body["members"] as? [[String: Any]] ?? []).map { member in
                var member = member
                member["channel_id"] = channelID
                change(&member)
                return member
            }
        }
    }

    /// Eng Lead as the server says it once resumed: idle, its pause's reason and failures gone.
    private func resumed(_ member: inout [String: Any]) {
        guard member["id"] as? String == "00000000-0000-7000-8000-000000000117" else { return }
        member["status"] = "idle"
        (member["paused_reason"], member["consecutive_failures"]) = (nil, nil)
    }

    /// The recorded open turn, of the held thread of the channel (`turn` nil: its turn closed).
    private func turn(_ turnID: String?, at event: Int, channel: String = channelID) throws -> [UInt8] {
        try Wire.frame("thread-changed-turn-open", id: event) { data in
            data["channel_id"] = channel
            var object = data["object"] as? [String: Any] ?? [:]
            (object["channel_id"], object["id"]) = (channel, threadID)
            object["turn"] = turnID.map { ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": $0] }
            data["object"] = object
            data["thread_id"] = threadID
        }
    }

    /// Whether a read again waits out the floor: the next sleep of that length (the stream's own waits sleep on the clock too).
    private func floorWaited(_ bench: Bench) async -> Bool {
        while let length = await bench.clock.sleeps.next() {
            if length == SessionStore.membersFloor { return true }
        }
        return false
    }

    private func status(_ bench: Bench, of id: String) -> Open<CompanyRoutineAgent.Status>? {
        bench.store.members[channelID]?.first { $0.id == id }?.status
    }

    // MARK: Watching

    @Test func watchingReadsTheMembersOnceNowAndHoldsWhatTheyNowSay() async throws {
        let (bench, _) = try await opened()
        #expect(bench.store.members[channelID]?.first { $0.id == "claude-code" }?.workingThreads == 1)
        _ = bench.store.watchMembers(of: channelID)
        _ = bench.store.watchMembers(of: channelID)
        try await bench.asked(membersLine).answer(try members(seq: 1) { member in
            if member["id"] as? String == "claude-code" { member["working_threads"] = 2 }
        })
        await bench.until { bench.store.members[channelID]?.first { $0.id == "claude-code" }?.workingThreads == 2 }
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "watching twice reads once")
    }

    @Test func aBurstOfTurnsMovingIsOneReadAndNoTwoAreCloserThanTheFloor() async throws {
        let (bench, stream) = try await watched()
        stream.write(try turn("t.1", at: 5), try turn(nil, at: 6), try turn("t.2", at: 7))
        await bench.until { bench.store.cursor == Cursor(7) }
        #expect(await floorWaited(bench), "the last read went just now: the next waits out the floor")
        #expect(bench.desk.asked.count == 0, "nothing is read before the floor")
        bench.clock.advance(by: SessionStore.membersFloor)
        let again = try await bench.asked(membersLine)
        stream.write(try turn(nil, at: 8))
        await bench.until { bench.store.cursor == Cursor(8) }
        again.answer(try members(seq: 8))
        #expect(await floorWaited(bench), "heard while on its way: one more, after the floor")
        bench.clock.advance(by: SessionStore.membersFloor)
        try await bench.asked(membersLine).answer(try members(seq: 8))
        await bench.until { !bench.store.membersDue }
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "four events, two reads")
    }

    @Test func aTurnThatDidNotMoveAnotherChannelAndTheUnwatchedReadNothing() async throws {
        let (bench, stream) = try await watched()
        stream.write(try turn(nil, at: 5))
        stream.write(try turn(nil, at: 6, channel: elsewhere))
        stream.write(try Wire.frame("thread-changed", id: 7))
        await bench.until { bench.store.cursor == Cursor(7) }
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "a turn as held, another channel's, a thread's words: no read")

        bench.store.unwatchMembers(bench.store.membersWatcher)
        stream.write(try turn("t.1", at: 8), try Wire.frame("counts-changed", in: "wire-next", id: 9))
        await bench.until { bench.store.cursor == Cursor(9) }
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0 && bench.store.watchedMembers == nil, "not watched, nothing is read")
    }

    /// Two sheets of one channel, the second shown before the first is gone: the first's unwatch, late, ends nothing.
    @Test func aLateUnwatchOfAnEarlierScreenEndsNoWatch() async throws {
        let (bench, stream) = try await opened()
        let first = bench.store.watchMembers(of: channelID)
        let second = bench.store.watchMembers(of: channelID)
        try await bench.asked(membersLine).answer(try members(seq: 0))
        await bench.until { !bench.store.membersDue }
        bench.store.unwatchMembers(first)
        #expect(bench.store.watchedMembers == channelID)
        bench.clock.advance(by: SessionStore.membersFloor)
        stream.write(try turn("t.1", at: 5))
        _ = try await bench.asked(membersLine)
        bench.store.unwatchMembers(second)
        #expect(bench.store.watchedMembers == nil)
    }

    /// A company agent's run or pause is told on its home channel by `foundations.changed`, which may be another than the one
    /// watched: the watched members are read again for it.
    @Test func aRoutineChangedReadsTheWatchedMembersAgain() async throws {
        let (bench, stream) = try await watched()
        bench.clock.advance(by: SessionStore.membersFloor)
        stream.write(try Wire.frame("foundations-changed", id: 5) { data in
            data["object"] = ["kind": "routine", "id": "r1"]
            data["channel_id"] = elsewhere
        })
        _ = try await bench.asked(membersLine)
    }

    @Test func thePersonsCountsMovingReadsTheWatchedMembersAgain() async throws {
        let (bench, stream) = try await watched()
        stream.write(try Wire.frame("counts-changed", in: "wire-next", id: 5))
        #expect(await floorWaited(bench))
        bench.clock.advance(by: SessionStore.membersFloor)
        _ = try await bench.asked(membersLine)
    }

    @Test func aReadAgainThatAMembersOwnEventOvertookIsNotHeldAndAsksAnother() async throws {
        let (bench, stream) = try await watched()
        bench.clock.advance(by: SessionStore.membersFloor)
        stream.write(try turn("t.1", at: 5))
        let again = try await bench.asked(membersLine)
        stream.write(try Wire.frame("member-changed", id: 6) { data in
            var object = data["object"] as? [String: Any] ?? [:]
            (object["channel_id"], object["id"], object["name"], object["kind"], object["left"]) = (channelID, "claude-code", "Claude", "agent", false)
            data["object"] = object
            data["channel_id"] = channelID
        })
        await bench.until { bench.store.members[channelID]?.first { $0.id == "claude-code" }?.name == "Claude" }
        again.answer(try members(seq: 5))
        #expect(await floorWaited(bench))
        #expect(bench.store.members[channelID]?.first { $0.id == "claude-code" }?.name == "Claude", "the older read is not held")
        bench.clock.advance(by: SessionStore.membersFloor)
        _ = try await bench.asked(membersLine)
    }

    @Test func aReadAgainThatFailsKeepsTheMembersHeld() async throws {
        let (bench, stream) = try await watched()
        bench.clock.advance(by: SessionStore.membersFloor)
        stream.write(try turn("t.1", at: 5))
        try await bench.asked(membersLine).reply(.failure(.unreachable("gone")))
        await bench.until { !bench.store.membersDue }
        #expect(bench.store.members[channelID]?.count == 6)
    }

    // MARK: Resume

    @Test func aResumedAgentIsUnderWayUntilItsAnswerWhichPlacesItResumedAndTheMembersAreReadAgain() async throws {
        let (bench, _) = try await watched()
        bench.clock.advance(by: SessionStore.membersFloor)
        bench.store.resume(routine: engLead, in: channelID)
        #expect(bench.store.outcome(ofResume: engLead) == .underWay)
        let resume = try await bench.asked(resumeLine)
        bench.store.resume(routine: engLead, in: channelID)
        resume.answer(try Wire.answer("routine-resumed", in: "wire-next", seq: 32))
        let read = try await bench.asked(membersLine)
        #expect(bench.store.routineResumes.isEmpty && bench.store.outcome(ofResume: engLead) == nil, "its own answer ends it")
        let member = bench.store.members[channelID]?.first { $0.id == engLead }
        #expect(member?.status == .known(.idle) && member?.pausedReason == nil && member?.consecutiveFailures == nil, "as the answer says")
        read.reply(.failure(.unreachable("gone")))
        await bench.until { !bench.store.membersDue }
        #expect(status(bench, of: engLead) == .known(.idle) && bench.store.outcome(ofResume: engLead) == nil, "a read again that fails pins nothing")
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0, "pressed twice, sent once")
    }

    @Test func aRefusedResumeIsSaidInTheServersWordsAndMayBeAskedAgain() async throws {
        let (bench, _) = try await watched()
        bench.store.resume(routine: engLead, in: channelID)
        try await bench.asked(resumeLine).answer(try Wire.answer("refusal-template-not-admin", seq: 0) { body in
            body["error"] = ["code": "forbidden", "field_errors": [String](), "message": "Only its owner or an admin may resume this agent."]
        })
        await bench.until { bench.store.outcome(ofResume: engLead) != .underWay }
        #expect(bench.store.outcome(ofResume: engLead) == .refused("Only its owner or an admin may resume this agent."))
        #expect(status(bench, of: engLead) == .known(.paused))
        bench.store.resume(routine: engLead, in: channelID)
        _ = try await bench.asked(resumeLine)
    }

    @Test func aResumeWhoseAnswerNeverComesStaysUnderWayAndSendsNothingMore() async throws {
        let (bench, _) = try await watched()
        bench.store.resume(routine: engLead, in: channelID)
        let resume = try await bench.asked(resumeLine)
        for _ in 0 ..< 3 { bench.store.resume(routine: engLead, in: channelID) }
        await bench.until { bench.store.running == 2 }
        #expect(bench.desk.asked.count == 0 && bench.store.outcome(ofResume: engLead) == .underWay)
        resume.reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.outcome(ofResume: engLead) != .underWay }
        guard case .unconfirmed? = bench.store.outcome(ofResume: engLead) else { Issue.record("not said unconfirmed"); return }
        bench.store.unwatchMembers(bench.store.membersWatcher)
        #expect(bench.store.outcome(ofResume: engLead) == nil, "its screen gone, the failure goes with it")
    }

    /// A resume whose answer, a failure, lands after its screen went is let go: the sheet opened again starts clean.
    @Test func aResumeFailureThatLandsWithNoScreenIsLetGo() async throws {
        let (bench, _) = try await watched()
        bench.store.resume(routine: engLead, in: channelID)
        let resume = try await bench.asked(resumeLine)
        bench.store.unwatchMembers(bench.store.membersWatcher)
        #expect(bench.store.outcome(ofResume: engLead) == .underWay, "one on its way is not let go with the screen")
        resume.reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.routineResumes.isEmpty }
        #expect(bench.store.outcome(ofResume: engLead) == nil)
    }

    @Test func theInboxsResumeIsTheSameRequestAndReadsTheWatchedMembersAgain() async throws {
        let (bench, _) = try await watched()
        bench.clock.advance(by: SessionStore.membersFloor)
        bench.store.openInbox()
        try await bench.asked("GET /v1/inbox?limit=50").answer(try Wire.answer("inbox-agent-paused", in: "wire-next", seq: 11) { body in
            body["items"] = (body["items"] as? [[String: Any]] ?? []).map { item in
                var item = item
                item["channel_id"] = channelID
                return item
            }
        })
        await bench.until { bench.store.inbox?.isRead == true }
        let item = try #require(bench.store.inbox?.items.first { $0.paused != nil })
        bench.store.resume(item: item.id)
        let routine = try #require(item.paused?.routineID)
        try await bench.asked("POST /v1/routines/\(routine):resume").answer(try Wire.answer("routine-resumed", in: "wire-next", seq: 32))
        _ = try await bench.asked(membersLine)
    }
}
