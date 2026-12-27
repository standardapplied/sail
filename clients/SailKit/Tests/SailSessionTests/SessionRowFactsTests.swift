import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let me = "fde_00000000000000000000000000000002"
private let top = "00000000-0000-7000-8000-000000000004"
private let emptyThread = "00000000-0000-7000-8000-000000000005"

/// A channel's rows say the server's own facts of each thread (WIRE.md 4zf): the step a working agent is on (N1), what an ask of
/// the person asks and who asks it (N2), and a desk's latest run and next run (N3); a step that changes moves no row and leaves it
/// read.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionRowFactsTests {
    /// The recorded `thread.changed` of a turn's step (`wire-next/stream-thread-changed-turn-doing.json`), told of a thread below
    /// another the person has read: its row says the step, stays where it stood, and stays read.
    @Test func aTurnsStepSaysOnItsRowAsItChangesWithoutMovingItOrMarkingItUnread() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try page([row(top, activity: 20), row(turnThread, activity: 8, turn: true)]))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent())
        await bench.until { bench.store.threads[channelID]?.count == 2 }
        #expect(lead(bench, turnThread) == .working(by: "Claude Code", doing: nil))
        stream.write(try Wire.frame("thread-changed-turn-doing", in: "wire-next", id: 30) { frame in
            frame["channel_id"] = channelID
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread["channel_id"] = channelID
            frame["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(30) }
        let rows = try #require(bench.store.channelScreen(channelID, now: Date())?.rows)
        #expect(rows.map(\.id) == [top, turnThread])
        #expect(rows.last?.lead == .working(by: "Claude Code", doing: "Print probe-ok") && rows.last?.row.new == false)
        #expect(bench.store.me?.channels.first?.unread == false && bench.desk.asked.count == 0)
    }

    /// An ask of the person says what it asks and the agent its ask names; one that names neither says what it did before.
    @Test func anAskOfThePersonSaysWhatItAsksAndWhoAsks() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        let asked = ["message": "\(top).2", "to": me, "by": "claude-code", "summary": "Write current date into stamp.txt"]
        let bare = ["message": "\(turnThread).2", "to": me]
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try page([row(top, activity: 20, ask: asked), row(turnThread, activity: 8, ask: bare)]))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent())
        await bench.until { bench.store.threads[channelID]?.count == 2 }
        #expect(lead(bench, top) == .needsYou(by: "Claude Code", asks: "Write current date into stamp.txt"))
        #expect(lead(bench, turnThread) == .needsYou(by: "Claude Code", asks: nil))
    }

    /// A row carries its newest message as a channel's page says it: who wrote it, of what kind, whether it is the person, and its
    /// first line with its Markdown marks taken out; a thread that holds no message carries none.
    @Test func aRowCarriesItsNewestMessagesAuthorAndFirstLinePlain() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        let byAgent = row(top, activity: 20, last: ["seq": 4, "author": "claude-code", "text": "**Reading** the `Q3` actuals\nThen the plan", "at": "2026-11-27T09:00:00.000Z"])
        let byMe = row(turnThread, activity: 8, last: ["seq": 3, "author": me, "text": "\n## Looks right, [ship it](https://example.com)", "at": "2026-11-27T09:00:00.000Z"])
        let none = row(emptyThread, activity: 4, last: ["seq": 0, "author": me, "text": "", "at": "2026-11-27T09:00:00.000Z"])
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try page([byAgent, byMe, none]))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent())
        await bench.until { bench.store.threads[channelID]?.count == 3 && bench.store.members[channelID] != nil }
        let rows = try #require(bench.store.channelScreen(channelID, now: Date())?.rows)
        #expect(rows.map(\.last) == [
            LastLine(author: "claude-code", name: "Claude Code", kind: .agent(harness: "claude-code"), you: false, words: "Reading the Q3 actuals"),
            LastLine(author: me, name: "Bob", kind: .person, you: true, words: "Looks right, ship it"),
            nil,
        ])
    }

    /// A message's first line as a row says it: the first line with words, its block's and its inline marks taken out.
    @Test func aFirstLineIsSaidPlain() {
        #expect(LastLine.firstLine("> quoted *words*\nnext") == "quoted words")
        #expect(LastLine.firstLine("- [x] done item") == "done item")
        #expect(LastLine.firstLine("1. first step") == "first step")
        #expect(LastLine.firstLine("```swift\nlet a = 1\n```") == "let a = 1")
        #expect(LastLine.firstLine("   \n\n") == "")
    }

    /// The recorded desk's routine (`wire-next/routine-desk-thread.json`) rides on its row whole: its latest run and its next.
    @Test func aDesksRowCarriesItsRoutinesLastRunAndNextRun() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        let routine: [String: Any] = [
            "id": "r1", "slug": "chief-of-staff", "name": "Chief of Staff", "next_run_at": "2026-11-30T08:30:00.000Z",
            "last_run": ["status": "noop", "at": "2026-11-27T08:30:00.000Z"],
        ]
        try await bench.answerChannel { page in
            var threads = page["threads"] as? [[String: Any]] ?? []
            threads[0]["routine"] = routine
            page["threads"] = threads
        }
        await bench.until { bench.store.threads[channelID] != nil }
        let desk = try #require(bench.store.channelScreen(channelID, now: Date())?.rows?.first?.routine)
        #expect(desk.name == "Chief of Staff" && desk.nextRunAt == Date(timeIntervalSince1970: 1_796_027_400))
        #expect(desk.lastRun == ChannelThread.Desk.Run(status: .known(.noop), at: Date(timeIntervalSince1970: 1_795_768_200)))
    }
}

@MainActor
private func lead(_ bench: Bench, _ id: String) -> ThreadRowFacts.Lead? {
    bench.store.channelScreen(channelID, now: Date())?.rows?.first { $0.id == id }?.lead
}

/// A first page, the recorded one's shape, holding `threads`.
private func page(_ threads: [[String: Any]]) throws -> HTTPResponse {
    try Wire.answer("channel-threads-first-page", seq: 25) { page in
        let recorded = (page["threads"] as? [[String: Any]])?.first ?? [:]
        page["threads"] = threads.map { recorded.merging($0) { $1 } }
        page["next"] = nil
    }
}

/// A thread read by the person with Claude Code as its agent, at `activity`, its turn open or asking `ask`.
private func row(_ id: String, activity: Int, turn: Bool = false, ask: [String: Any]? = nil, last: [String: Any]? = nil) -> [String: Any] {
    let agent: [String: Any] = ["id": "claude-code", "for_person": me, "direct": "owner", "direct_effective": "owner"]
    var row: [String: Any] = ["id": id, "title": "Thread \(activity)", "activity": activity, "channel_id": channelID, "last_read_seq": 1, "agent": agent, "agents": [agent]]
    if turn { row["turn"] = ["agent": "claude-code", "since": "2026-11-27T09:00:00.000Z", "turn_id": "\(id).1"] }
    row["ask"] = ask
    if let last { row["last"] = last }
    return row
}

/// The recorded members of the channel, and Claude Code among them.
private func withAgent() throws -> HTTPResponse {
    try Wire.answer("channel-members", seq: 25) { list in
        let agent: [String: Any] = ["channel_id": channelID, "kind": "agent", "id": "claude-code", "name": "Claude Code", "handle": "claude-code", "left": false, "for_person": me]
        list["members"] = (list["members"] as? [[String: Any]] ?? []) + [agent]
    }
}
