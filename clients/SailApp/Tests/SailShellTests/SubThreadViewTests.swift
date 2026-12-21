import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// Sub-threads in the window over the store, the store over recorded answers: a thread's row says how many it has and lists them
/// once shown, asking once; the block in its conversation where its agent started them, live; Inspect and Take over; and a
/// sub-thread's header.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SubThreadViewTests {
    typealias Bench = ChannelsViewTests.Bench
    static let child = "00000000-0000-7000-8000-000000000063", second = "00000000-0000-7000-8000-000000000064"
    static let childrenRoute = "GET /v1/threads/\(Wire.thread)/children?limit=50"

    /// The recorded sub-thread (`wire-next/thread-children`), as one of the recorded thread in the recorded channel, owned by the
    /// person the benches sign in, as `change` leaves it.
    static func recordedChild(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        let answer = try #require(try Goldens.object("wire-next/thread-children.json")["response"] as? [String: Any])
        var child = try #require(((answer["body"] as? [String: Any])?["threads"] as? [[String: Any]])?.first)
        (child["parent_thread_id"], child["channel_id"], child["owner"]) = (Wire.thread, Wire.channel, ThreadPaneTests.bob)
        change(&child)
        return child
    }

    /// The recorded sub-thread as another, made later, at rest and marked done.
    static func doneChild() throws -> [String: Any] {
        try recordedChild { child in
            (child["id"], child["title"], child["created_at"]) = (second, "Design spec", "2026-11-11T09:05:00.656Z")
            (child["turn"], child["done"]) = (nil, true)
        }
    }

    /// The recorded note of a sub-thread started (`wire-next/thread-messages-after`), as message `seq` of the recorded thread.
    static func note(seq: Int, child: String, title: String) throws -> [String: Any] {
        let answer = try #require(try Goldens.object("wire-next/thread-messages-after.json")["response"] as? [String: Any])
        let messages = try #require((answer["body"] as? [String: Any])?["messages"] as? [[String: Any]])
        var note = try #require(messages.first { $0["reason"] as? String == ChannelMessage.Spawned.reason })
        (note["thread_id"], note["id"], note["seq"], note["client_id"]) = (Wire.thread, "\(Wire.thread).\(seq)", seq, "note-\(seq)")
        (note["child_thread_id"], note["child_title"], note["text"]) = (child, title, "Started sub-thread: \(title)")
        return note
    }

    /// The section launched with the recorded thread saying it has two sub-threads, one running.
    static func launch(_ bench: Bench) async throws -> StreamDesk.Opened {
        try await ThreadPaneTests.launch(bench) { page in
            var parent = (page["threads"] as? [[String: Any]])?.first ?? [:]
            (parent["children_count"], parent["children_running"]) = (2, 1)
            page["threads"] = [parent]
        }
    }

    static func answerChildren(_ bench: Bench, at cursor: Int = 7) async throws {
        try await bench.asked(childrenRoute).answer(try Wire.answer("thread-children", in: "wire-next", seq: cursor) { page in
            page["threads"] = [try? recordedChild(), try? doneChild()].compactMap(\.self)
        })
        await bench.until { bench.store.children[Wire.thread]?.count == 2 }
    }

    /// The recorded thread opened with the notes of its two sub-threads after its messages, and their read answered.
    static func openParent(_ bench: Bench) async throws -> SpawnBlock {
        try await ThreadPaneTests.open(bench) { page in
            let notes = [try? note(seq: 4, child: second, title: "Design spec"), try? note(seq: 3, child: child, title: "Drive steps")].compactMap(\.self)
            page["messages"] = notes + (page["messages"] as? [[String: Any]] ?? [])
        }
        try await answerChildren(bench)
        bench.view.layoutSubtreeIfNeeded()
        return try ThreadPaneTests.view(bench, .spawned("\(Wire.thread).3"))
    }

    @Test func aThreadsRowSaysHowManySubThreadsItHasAndListsThemOnceShownAskingOnce() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench)
        let panel = bench.view.channelsPanel
        #expect(panel.lines.compactMap(\.thread).map(\.children) == [2] && bench.store.listedChildren.isEmpty)
        panel.setExpanded(Wire.thread, true)
        #expect(panel.said(under: Wire.thread) == [PanelWords.loading])
        try await Self.answerChildren(bench)
        #expect(panel.said(under: Wire.thread) == ["Done: Design spec", "Working: Drive steps"])
        let rows = panel.lines.compactMap { line in if case let .child(facts, _, _, level) = line { (facts, level) } else { nil } }
        #expect(rows.map(\.1) == [2, 2] && rows.map(\.0.agent) == Array(repeating: ProgramMark.of(harness: "claude-code"), count: 2))
        let asked = bench.desk.requests.withLock { $0 }
        stream.write(try Wire.frame("thread-changed", id: 30) { data in
            data["object"] = try? Self.recordedChild { $0["turn"] = nil }
            data["thread_id"] = Self.child
        })
        await bench.until { panel.said(under: Wire.thread) == ["Done: Design spec", "Drive steps"] }
        panel.setExpanded(Wire.thread, false)
        #expect(panel.said(under: Wire.thread).isEmpty)
        panel.setExpanded(Wire.thread, true)
        #expect(panel.said(under: Wire.thread) == ["Done: Design spec", "Drive steps"])
        #expect(bench.desk.requests.withLock { $0 } == asked, "a change, and showing them again, ask nothing")
    }

    @Test func theConversationShowsOneBlockOfLiveRowsWhereTheSubThreadsWereStarted() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench)
        let block = try await Self.openParent(bench)
        #expect(block.facts.head == "2 sub-threads · 1 running" && block.facts.rows.map(\.title) == ["Drive steps", "Design spec"])
        #expect(block.facts.rows.map(\.said) == ["Working · 5 min", "Done"] && block.facts.rows.map(\.takesOver) == [true, false])
        #expect(block.frame.height == SpawnMeasure.height(rows: 2) && block.frame.minX > bench.view.pane.conversation.views[.message("\(Wire.thread).2")]?.frame.minX ?? .infinity)
        #expect(bench.view.pane.conversation.lines.map(\.key).suffix(2) == [.message("\(Wire.thread).2"), .spawned("\(Wire.thread).3")])
        let asked = bench.desk.requests.withLock { $0 }
        stream.write(try Wire.frame("thread-changed", id: 30) { data in
            data["object"] = try? Self.recordedChild { ($0["turn"], $0["done"]) = (nil, true) }
            data["thread_id"] = Self.child
        })
        await bench.until { block.facts.running == 0 }
        #expect(block.facts.head == "2 sub-threads" && block.facts.rows.map(\.said) == ["Done", "Done"] && block.facts.rows.map(\.takesOver) == [false, false])
        #expect(try ThreadPaneTests.view(bench, .spawned("\(Wire.thread).3"), as: SpawnBlock.self) === block, "the block keeps its view as its rows change")
        #expect(bench.desk.requests.withLock { $0 } == asked)
    }

    @Test func inspectOpensTheSubThreadAndItsHeaderNamesTheThreadItWasStartedFrom() async throws {
        let bench = try Bench()
        _ = try await Self.launch(bench)
        let block = try await Self.openParent(bench)
        block.onInspect(Self.child)
        try await bench.asked("GET /v1/threads/\(Self.child)").answer(try Wire.answer("thread", seq: 9) { $0 = (try? Self.recordedChild()) ?? $0 })
        try await bench.asked("GET /v1/threads/\(Self.child)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 9) { $0["messages"] = [] })
        await bench.until { bench.view.pane.header?.facts.title == "Drive steps" }
        let header = try #require(bench.view.pane.header)
        #expect(header.parent == "Launch checklist" && header.channel == "# app" && bench.store.openThread == Self.child)
        header.onParent()
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        #expect(bench.store.openThread == Wire.thread)
    }

    @Test func takeOverStopsTheSubThreadsTurnOpensItAndGivesItsComposerTheKeys() async throws {
        let bench = try Bench()
        _ = try await Self.launch(bench)
        let block = try await Self.openParent(bench)
        bench.window.makeFirstResponder(bench.elsewhere)
        block.onTakeOver(Self.child)
        let asked = try await bench.asked(together: ["POST /v1/threads/\(Self.child):interrupt", "GET /v1/threads/\(Self.child)"])
        try #require(asked["POST /v1/threads/\(Self.child):interrupt"]).answer(try Wire.answer("thread-interrupted", in: "wire-next", seq: 9) { $0 = (try? Self.recordedChild()) ?? $0 })
        try #require(asked["GET /v1/threads/\(Self.child)"]).answer(try Wire.answer("thread", seq: 9) { $0 = (try? Self.recordedChild()) ?? $0 })
        try await bench.asked("GET /v1/threads/\(Self.child)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 9) { $0["messages"] = [] })
        await bench.until { bench.view.pane.header?.facts.title == "Drive steps" }
        #expect(bench.store.openThread == Self.child && bench.window.firstResponder === bench.view.pane.composer.field)
    }

    @Test func aChannelsOwnThreadsHeaderNamesNoParent() async throws {
        let bench = try Bench()
        _ = try await Self.launch(bench)
        try await ThreadPaneTests.open(bench)
        #expect(bench.view.pane.header?.parent == nil && !bench.desk.requests.withLock { $0 }.contains(Self.childrenRoute))
    }
}
