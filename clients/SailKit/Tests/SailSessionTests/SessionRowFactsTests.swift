import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

private let me = "fde_00000000000000000000000000000002"
private let top = "00000000-0000-7000-8000-000000000004"
private let emptyThread = "00000000-0000-7000-8000-000000000005"
private let (blankThread, strangerThread) = ("00000000-0000-7000-8000-000000000006", "00000000-0000-7000-8000-000000000007")

/// A thread's newest message, as the wire carries it.
private func last(_ seq: Int, _ author: String, _ text: String) -> [String: Any] {
    ["seq": seq, "author": author, "text": text, "at": "2026-11-27T09:00:00.000Z"]
}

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
    /// first line with its Markdown marks taken out; a message with no words keeps its author; a thread that holds no message carries
    /// none; and a list that does not draw the line does not read it.
    @Test func aRowCarriesItsNewestMessagesAuthorAndFirstLinePlain() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        let byAgent = row(top, activity: 20, last: last(4, "claude-code", "**Reading** the `Q3` actuals\nThen the plan"))
        let byMe = row(turnThread, activity: 8, last: last(3, me, "\n## Looks right, [ship it](https://example.com)"))
        let blank = row(blankThread, activity: 6, last: last(2, me, "   "))
        let stranger = row(strangerThread, activity: 5, last: last(2, "fde_00000000000000000000000000000077", "Hello"))
        let none = row(emptyThread, activity: 4, last: last(0, me, ""))
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try page([byAgent, byMe, blank, stranger, none]))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent())
        await bench.until { bench.store.threads[channelID]?.count == 5 && bench.store.members[channelID] != nil }
        #expect(bench.store.channelScreen(channelID, now: Date())?.rows?.allSatisfy { $0.last == nil } == true, "unasked, no line is read")
        #expect(bench.store.lastLinesRead == 0)
        let rows = try #require(bench.store.channelScreen(channelID, now: Date(), lastLines: true)?.rows)
        #expect(rows.map(\.last) == [
            LastLine(author: "claude-code", name: "Claude Code", kind: .agent(harness: "claude-code"), you: false, words: "Reading the Q3 actuals"),
            LastLine(author: me, name: "Bob", kind: .person, you: true, words: "Looks right, ship it"),
            LastLine(author: me, name: "Bob", kind: .person, you: true, words: ""),
            LastLine(author: "fde_00000000000000000000000000000077", name: "", kind: .unknown, you: false, words: "Hello"),
            nil,
        ])
    }

    /// A draw of a channel reads each thread's line once; a stream event that changes one thread's newest message reads that one
    /// line again, not all of them.
    @Test func aChangeToOneThreadReadsOneLineAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: false)
        bench.store.open(channel: channelID)
        let rows = [row(top, activity: 20, last: last(4, me, "First")), row(turnThread, activity: 8, last: last(3, me, "Second"))]
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try page(rows))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try withAgent())
        await bench.until { bench.store.threads[channelID]?.count == 2 && bench.store.members[channelID] != nil }
        _ = bench.store.channelScreen(channelID, now: Date(), lastLines: true)
        _ = bench.store.channelScreen(channelID, now: Date(), lastLines: true)
        #expect(bench.store.lastLinesRead == 2, "drawn twice, each line read once")
        stream.write(try Wire.frame("thread-changed-turn-doing", in: "wire-next", id: 30) { frame in
            frame["channel_id"] = channelID
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread["channel_id"] = channelID
            thread["last"] = ["seq": 9, "author": me, "text": "Third", "at": "2026-11-27T09:05:00.000Z"]
            frame["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(30) }
        let after = try #require(bench.store.channelScreen(channelID, now: Date(), lastLines: true)?.rows)
        #expect(after.compactMap(\.last?.words).contains("Third"))
        #expect(bench.store.lastLinesRead == 3, "the one thread that changed is read again, the other is not")
    }

    /// A message's first line as a row says it: the first line with words, its block's and its inline marks taken out, CommonMark's
    /// space required after a heading's and a quote's mark; a fence's lines as written; a break or a table row passed over.
    @Test func aFirstLineIsSaidPlain() {
        #expect(LastLine.firstLine("> quoted *words*\nnext") == "quoted words")
        #expect(LastLine.firstLine("- [x] done item") == "done item")
        #expect(LastLine.firstLine("1. first step") == "first step")
        #expect(LastLine.firstLine("```swift\n# let a = 1\n```") == "# let a = 1")
        #expect(LastLine.firstLine("   \n\n") == "")
        #expect(LastLine.firstLine("#stead is live") == "#stead is live")
        #expect(LastLine.firstLine("#3 done") == "#3 done")
        #expect(LastLine.firstLine(">_<") == ">_<")
        #expect(LastLine.firstLine("## Plan") == "Plan")
        #expect(LastLine.firstLine("---\nAfter the rule") == "After the rule")
        #expect(LastLine.firstLine("| a | b |\n|---|---|\nUnder the table") == "Under the table")
        #expect(LastLine.firstLine("***") == "")
    }

    /// The inline marks read away the same on every platform: Linux's reader (``SailDesign/InlineMarkdown/plain(_:)``) says what Foundation's
    /// parser says on Apple's, case by case.
    @Test(arguments: [
        ("**Reading** the `Q3` actuals", "Reading the Q3 actuals"), ("2 * 3 = 6", "2 * 3 = 6"), ("_emphasis_ here", "emphasis here"),
        ("snake_case_name", "snake_case_name"), ("\\*not emphasis\\*", "*not emphasis*"), ("![diagram](https://x/y.png) attached", "diagram attached"),
        ("[ship it](https://example.com)", "ship it"), ("~~old~~ new", "old new"), ("*unclosed", "*unclosed"), ("a&amp;b", "a&b"),
        ("x__y__z", "x__y__z"), ("**bold *nested* text**", "bold nested text"), ("`code *stays*`", "code *stays*"), ("C:\\path\\dir", "C:\\path\\dir"),
    ])
    func inlineMarksReadTheSameEverywhere(line: String, said: String) {
        #expect(InlineMarkdown.plain(line) == said)
        #expect(LastLine.firstLine(line) == said)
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
