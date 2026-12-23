import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What the screens draw of a thread's sub-threads, derived from the store: their rows under their thread's, the block in its
/// conversation where its agent started them, and the thread a sub-thread's header names.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SubThreadScreensTests {
    private static let second = "00000000-0000-7000-8000-000000000064"
    /// Six minutes and a second after the recorded sub-thread's turn opened.
    private static let now = Date(timeIntervalSince1970: Double(Goldens.pinnedMilliseconds) / 1000 + 361)
    private static let claude = ProgramMark.of(harness: "claude-code")

    @Test func subThreadsAreLoadingThenRowsEachWithItsAgentsMarkAndItsOwnCount() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        #expect(bench.store.childRows(of: threadID, now: Self.now) == ThreadChildren(rows: nil))
        try await bench.list(children: [
            try recordedChild { $0["children_count"] = 2 },
            try sibling(Self.second, title: "Design spec", minutes: 5) { child in
                (child["turn"], child["agent"], child["agents"], child["done"]) = (nil, nil, nil, true)
            },
        ], next: "children.MQ")
        let listed = bench.store.childRows(of: threadID, now: Self.now)
        let rows = try #require(listed.rows)
        #expect(listed.more && listed.failed == nil && rows.map(\.id) == [Self.second, childID])
        #expect(rows.map(\.row.title) == ["Design spec", "Drive steps"] && rows.map(\.children) == [0, 2])
        #expect(rows.map(\.agent) == [nil, Self.claude])
        #expect(rows.map(\.row.status) == [Status(.done), Status(.working, said: "Working")])
        #expect(rows.map(\.done) == [true, false])
    }

    @Test func aChannelsOwnThreadCarriesNoAgentsMarkAndSaysDoneByNoGlyph() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let row = try #require(bench.store.channelScreen(channelID, now: Self.now)?.rows?.first)
        #expect(row.agent == nil && row.children == 0 && row.row.status == nil)
    }

    @Test func notesOfSubThreadsStartedOneAfterAnotherAreOneBlockWithARowEach() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3), try spawnNote(seq: 4, child: Self.second, title: "Design spec")], at: 3)
        try await bench.answerChildren([
            try recordedChild(),
            try sibling(Self.second, title: "Design spec", minutes: 5) { ($0["turn"], $0["done"]) = (nil, true) },
        ], at: 3)
        let lines = try #require(bench.store.threadScreen(now: Self.now)?.lines)
        #expect(lines.map(\.key) == [.new, .message("\(threadID).1"), .message("\(threadID).2"), .spawned("\(threadID).3")])
        guard case let .spawned(block)? = lines.last?.facts else {
            Issue.record("the notes are no block")
            return
        }
        #expect(block.head == "2 sub-threads · 1 running" && block.running == 1)
        #expect(block.rows == [
            SpawnFacts.Row(id: childID, title: "Drive steps", status: Status(.working, said: "Working"), agent: Self.claude, said: "Working · 6 min", span: "6 min"),
            SpawnFacts.Row(id: Self.second, title: "Design spec", status: Status(.done), agent: Self.claude, said: "Done"),
        ])
    }

    @Test func takeOverIsOfferedToASubThreadsOwnerOnlyWhileItsAgentsTurnIsOpen() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3), try spawnNote(seq: 4, child: Self.second, title: "Design spec")], at: 3)
        try await bench.answerChildren([
            try recordedChild { $0["owner"] = recordedBob },
            try sibling(Self.second, title: "Design spec", minutes: 5),
        ], at: 3)
        #expect(try rows(bench).map(\.takesOver) == [true, false], "the person owns the first alone")
        stream.write(try frame(of: try recordedChild { ($0["owner"], $0["turn"]) = (recordedBob, nil) }, id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(try rows(bench).map(\.takesOver) == [false, false] && rows(bench).map(\.said) == ["", "Working · 6 min"])
        #expect(try rows(bench).map(\.span) == [nil, "6 min"], "only a sub-thread whose agent works says how long")
        #expect(try #require(bench.store.threadScreen(now: Self.now)?.lines.last).facts == .spawned(SpawnFacts(rows: try rows(bench), running: 1)))
    }

    @Test func aSubThreadNotReadYetIsARowAsItsNoteNamesItAndOffersNothing() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3)], at: 3)
        let children = try await bench.asked("GET /v1/threads/\(threadID)/children?limit=50")
        #expect(try rows(bench) == [SpawnFacts.Row(id: childID, title: "Drive steps", agent: Self.claude, pending: true)])
        children.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.children(threadID)] != nil }
        let lines = try #require(bench.store.threadScreen(now: Self.now)?.lines)
        #expect(lines.last == ThreadLine(key: .message("\(threadID).3"), facts: .message(.line("Started sub-thread: Drive steps"))), "a read that failed leaves the note's own words")
    }

    @Test func aNoteOfASubThreadThePersonCannotSeeStaysItsOwnQuietLineAfterTheBlock() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3, child: "unseen", title: "Not mine"), try spawnNote(seq: 4)], at: 3)
        try await bench.answerChildren([try recordedChild()], at: 3)
        let lines = try #require(bench.store.threadScreen(now: Self.now)?.lines)
        #expect(lines.suffix(2).map(\.key) == [.spawned("\(threadID).4"), .message("\(threadID).3")])
        #expect(lines.last?.facts == .message(.line("Started sub-thread: Not mine")))
        #expect(try rows(bench).map(\.id) == [childID])
    }

    @Test func notesApartAreBlocksApart() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3)], at: 3)
        try await bench.answerChildren([try recordedChild(), try sibling(Self.second, title: "Design spec", minutes: 5)], at: 3)
        for (seq, id) in [(4, 30), (5, 31)] {
            stream.write(try Wire.frame("message-added", id: id) { data in
                var message = (seq == 5 ? try? spawnNote(seq: 5, child: Self.second, title: "Design spec") : data["object"] as? [String: Any]) ?? [:]
                (message["id"], message["seq"], message["event"]) = ("\(threadID).\(seq)", seq, id)
                data["object"] = message
            })
        }
        await bench.until { bench.store.messages.count == 5 }
        let keys = try #require(bench.store.threadScreen(now: Self.now)?.lines.map(\.key))
        #expect(keys.suffix(3) == [.spawned("\(threadID).3"), .message("\(threadID).4"), .spawned("\(threadID).5")])
    }

    @Test func aSubThreadsHeaderNamesTheThreadItWasStartedFromWhereItIsHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: childID)
        try await bench.asked("GET /v1/threads/\(childID)").answer(try Wire.answer("thread", seq: 3) { $0 = (try? recordedChild()) ?? $0 })
        try await bench.asked("GET /v1/threads/\(childID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3) { $0["messages"] = [] })
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.openParent == ThreadParent(id: threadID, title: nil))
        try await bench.open(channel: channelID)
        #expect(bench.store.openParent == ThreadParent(id: threadID, title: "Launch checklist"))
        #expect(bench.store.held(thread: childID)?.id == childID && bench.store.held(thread: "none") == nil)
    }

    @Test func aChannelsOwnThreadHasNoParent() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        #expect(bench.store.openParent == nil)
    }

    @Test func theBlocksHeadCountsItsRowsAndLeavesNoneRunningUnsaid() {
        #expect(SubThreadWords.head(1, running: 0) == "1 sub-thread" && SubThreadWords.head(3, running: 2) == "3 sub-threads · 2 running")
        #expect(SpawnMeasure.height(rows: 2) == 110)
        #expect(ProgramMark.of(agent: "codex")?.family == .codex && ProgramMark.of(agent: "someone-else") == nil && ProgramMark.of(agent: nil) == nil)
    }

    /// The rows of the open thread's only block.
    private func rows(_ bench: Bench) throws -> [SpawnFacts.Row] {
        let lines = try #require(bench.store.threadScreen(now: Self.now)?.lines)
        let blocks = lines.compactMap { line in if case let .spawned(block) = line.facts { block } else { SpawnFacts?.none } }
        return try #require(blocks.count == 1 ? blocks.first : nil).rows
    }
}
