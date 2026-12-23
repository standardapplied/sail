import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let deep = "00000000-0000-7000-8000-000000000005"
private let listed = "00000000-0000-7000-8000-000000000004"
private let me = "fde_00000000000000000000000000000002"
private let firstPage = "GET /v1/channels/\(channelID)/threads?limit=50"
private let active = "GET /v1/channels/\(channelID)/threads?filter=active&limit=50"

/// A screen that sorts a channel's threads by what they ask of the person (WIRE.md section 4x, "Active Thread Filter"): every thread
/// active for them is held with the first page, each once, however far down the list it stands, and one that comes to ask
/// something of them later is read alone and joins the list. A screen that does not sort asks nothing more.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionActiveThreadsTests {
    @Test func theActiveThreadsJoinTheFirstPageEachOnceAndTheListPagesOnAsBefore() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID, active: true)
        try await bench.asked(firstPage).answer(try Wire.answer("channel-threads-first-page", seq: 25))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent(seq: 25))
        try await bench.asked(active).answer(try activePage([listedRow(), deepRow(activity: 3, turn: true)], seq: 24))
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed, deep])
        #expect(bench.store.threads[channelID]?.last?.turn != nil)
        bench.store.more(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?before=MjU&limit=50").answer(try activePage([deepRow(activity: 3, turn: true)], seq: 26))
        await bench.until { bench.store.running == 1 && bench.store.channelScreen(channelID, now: Date())?.more == false }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed, deep])
    }

    @Test func everyPageOfTheActiveThreadsIsReadBeforeTheListIsHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID, active: true)
        try await bench.asked(firstPage).answer(try Wire.answer("channel-threads-first-page", seq: 25))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent(seq: 25))
        try await bench.asked(active).answer(try activePage([listedRow()], next: "YQ", seq: 25))
        #expect(bench.store.threads[channelID] == nil)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?filter=active&before=YQ&limit=50").answer(try activePage([deepRow(activity: 2, ask: true)], seq: 25))
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed, deep])
        let lead = bench.store.channelScreen(channelID, now: Date())?.rows?.last?.lead
        #expect(lead == .needsYou(by: "Claude Code"))
    }

    @Test func aListHeldBeforeAScreenSortsItReadsItsActiveThreadsOnceAndTheyJoinIt() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        try await bench.asked(firstPage).answer(try Wire.answer("channel-threads-first-page", seq: 25))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent(seq: 25))
        await bench.until { bench.store.threads[channelID] != nil }
        bench.store.open(channel: channelID, active: true)
        try await bench.asked(active).answer(try activePage([deepRow(activity: 3, turn: true)], seq: 26))
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed, deep])
        bench.store.open(channel: channelID, active: true)
        await bench.until { bench.store.running == 1 }
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aThreadBelowThePagesHeldThatNowAsksSomethingOfThePersonIsReadAndJoinsASortedList() async throws {
        let bench = Bench()
        let stream = try await sorted(bench)
        stream.write(try Wire.frame("thread-changed", id: 30) { frame in
            rename(&frame, deep, "Nightly sweep", activity: 3)
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread["turn"] = ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": "\(deep).1"]
            frame["object"] = thread
        })
        try await bench.asked("GET /v1/threads/\(deep)").answer(try Wire.answer("thread", seq: 30) { $0.merge(deepRow(activity: 3, turn: true)) { $1 } })
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed, deep])
        #expect(bench.store.channelScreen(channelID, now: Date())?.rows?.last?.lead == .working(by: "Claude Code"))
    }

    @Test func aTaskBelowThePagesHeldThatNowWaitsOnThePersonReadsItsThreadIntoASortedList() async throws {
        let bench = Bench()
        let stream = try await sorted(bench)
        stream.write(try Wire.frame("task-changed", id: 30) { frame in
            frame["channel_id"] = channelID
            frame["thread_id"] = deep
            var task = frame["object"] as? [String: Any] ?? [:]
            task["needs"] = me
            frame["object"] = task
        })
        try await bench.asked("GET /v1/threads/\(deep)").answer(try Wire.answer("thread", seq: 30) { $0.merge(deepRow(activity: 3)) { $1 } })
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed, deep])
    }

    @Test func aChangeBelowThePagesHeldThatAsksNothingOfThePersonReadsNothing() async throws {
        let bench = Bench()
        let stream = try await sorted(bench)
        stream.write(
            try Wire.frame("thread-changed", id: 30) { rename(&$0, deep, "Nightly sweep", activity: 3) },
            try Wire.frame("task-changed", id: 31) { frame in
                frame["channel_id"] = channelID
                frame["thread_id"] = deep
            }
        )
        await bench.until { bench.store.cursor == Cursor(31) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed] && bench.desk.asked.count == 0)
    }

    @Test func aListThatIsNotSortedReadsNoActiveThreadsAndNoThreadThatStartsATurnBelowIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        try await bench.asked(firstPage).answer(try Wire.answer("channel-threads-first-page", seq: 25))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent(seq: 25))
        await bench.until { bench.store.threads[channelID] != nil }
        stream.write(try Wire.frame("thread-changed", id: 30) { frame in
            rename(&frame, deep, "Nightly sweep", activity: 3)
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread["turn"] = ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": "\(deep).1"]
            frame["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(30) && bench.store.running == 1 }
        #expect(bench.store.threads[channelID]?.map(\.id) == [listed] && bench.desk.asked.count == 0)
    }

    @Test func aDeskThreadsRowNamesItsRoutine() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        try await bench.answerChannel { page in
            var threads = page["threads"] as? [[String: Any]] ?? []
            threads[0]["routine"] = ["id": "r1", "slug": "chief-of-staff", "name": "Chief of Staff"]
            page["threads"] = threads
        }
        await bench.until { bench.store.threads[channelID] != nil }
        let rows = try #require(bench.store.channelScreen(channelID, now: Date())?.rows)
        #expect(rows.first?.desk == "Chief of Staff" && rows.dropFirst().allSatisfy { $0.desk == nil })
    }
}

/// The store launched, its channel opened sorted and read: the recorded first page, one thread at position 25 and a page after it,
/// and no thread active.
@MainActor
private func sorted(_ bench: Bench) async throws -> StreamDesk.Opened {
    let stream = try await bench.launch(unread: false)
    bench.store.open(channel: channelID, active: true)
    try await bench.asked(firstPage).answer(try Wire.answer("channel-threads-first-page", seq: 25))
    try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent(seq: 25))
    try await bench.asked(active).answer(try activePage([], seq: 25))
    await bench.until { bench.store.threads[channelID] != nil }
    return stream
}

/// A page of active threads, recorded's shape, holding `threads`.
private func activePage(_ threads: [[String: Any]], next: String? = nil, seq: Int) throws -> HTTPResponse {
    try Wire.answer("channel-threads-first-page", seq: seq) { page in
        let recorded = (page["threads"] as? [[String: Any]])?.first ?? [:]
        page["threads"] = threads.map { recorded.merging($0) { $1 } }
        page["next"] = next
    }
}

/// The recorded first page's thread, as it is.
private func listedRow() -> [String: Any] {
    ["id": listed]
}

/// A thread far below the first page, at `activity`, read by the person, with an agent, its turn open or an ask to the person.
private func deepRow(activity: Int, turn: Bool = false, ask: Bool = false) -> [String: Any] {
    let agent: [String: Any] = ["id": "claude-code", "for_person": me, "direct": "owner", "direct_effective": "owner"]
    var row: [String: Any] = [
        "id": deep, "title": "Nightly sweep", "activity": activity, "channel_id": channelID, "last_read_seq": 1, "agent": agent, "agents": [agent],
    ]
    if turn { row["turn"] = ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": "\(deep).1"] }
    if ask { row["ask"] = ["message": "\(deep).1", "to": me] }
    return row
}

/// The recorded members of the channel, and Claude Code among them, at `seq`.
private func withAgent(seq: Int) throws -> HTTPResponse {
    try Wire.answer("channel-members", seq: seq) { list in
        let agent: [String: Any] = ["channel_id": channelID, "kind": "agent", "id": "claude-code", "name": "Claude Code", "handle": "claude-code", "left": false, "for_person": me]
        list["members"] = (list["members"] as? [[String: Any]] ?? []) + [agent]
    }
}
