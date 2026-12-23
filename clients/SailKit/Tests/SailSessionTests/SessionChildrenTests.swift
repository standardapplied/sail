import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A thread's sub-threads as the store holds them (WIRE.md sections 4r and 4s): read once where a screen lists them or the open
/// thread's conversation notes one, a page at a time, then followed by the stream with nothing more asked.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionChildrenTests {
    private static let second = "00000000-0000-7000-8000-000000000064"

    @Test func listedSubThreadsAreReadOnceAndHeldNewestMadeFirst() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild(), try sibling(Self.second, title: "Design spec", minutes: 5)])
        #expect(bench.store.children[threadID]?.map(\.id) == [Self.second, childID])
        #expect(bench.store.children[threadID]?.allSatisfy { $0.parentThreadID == threadID } == true)
        #expect(bench.store.threads[channelID]?.map(\.id) == [threadID], "a sub-thread is no row of its channel's list")
        let asked = bench.gets
        bench.store.list(childrenOf: [])
        bench.store.list(childrenOf: [threadID])
        #expect(bench.store.reading == 0 && bench.gets == asked, "sub-threads held at a cursor are not read again")
    }

    @Test func aSubThreadAddedJoinsThoseHeldAndNoChannelsList() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        let asked = bench.gets
        stream.write(try frame("thread-added", of: try sibling(Self.second, title: "Design spec", minutes: 5), id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.children[threadID]?.map(\.id) == [Self.second, childID] && bench.store.childrenAt[threadID] == Cursor(30))
        #expect(bench.store.threads[channelID]?.map(\.id) == [threadID] && bench.gets == asked)
    }

    @Test func aSubThreadAddedToAThreadWhoseSubThreadsAreNotHeldIsNotHeld() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let asked = bench.gets
        stream.write(try frame("thread-added", of: try recordedChild(), id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.children.isEmpty && bench.store.threads[channelID]?.map(\.id) == [threadID] && bench.gets == asked)
    }

    @Test func aSubThreadChangedIsReplacedWhereItIsHeldWithNothingAsked() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        try #require(bench.store.children[threadID]?.first?.turn != nil)
        let asked = bench.gets
        stream.write(try frame(of: try recordedChild { $0["turn"] = nil }, id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        let held = try #require(bench.store.children[threadID]?.first)
        #expect(held.turn == nil && held.lastReadSeq == 0, "a shared event leaves the person's own mark as it was held")
        stream.write(try frame(of: try sibling(Self.second, title: "On a page not read", minutes: 5), id: 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.children[threadID]?.map(\.id) == [childID], "one changed that is not held is left to its page")
        #expect(bench.gets == asked)
    }

    /// Only a page of sub-threads names the newest file one made (WIRE.md N5): an event that changes one held is silent on it, so
    /// the name held stands.
    @Test func aSubThreadChangedKeepsTheNewestFileItsPageNamed() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild { $0["latest_artifact"] = "spec.md" }], at: 3)
        #expect(bench.store.children[threadID]?.first?.latestArtifact == "spec.md")
        stream.write(try frame(of: try recordedChild { $0["turn"] = nil }, id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        let held = try #require(bench.store.children[threadID]?.first)
        #expect(held.turn == nil && held.latestArtifact == "spec.md")
        stream.write(try frame(of: try recordedChild { $0["latest_artifact"] = "plan.md" }, id: 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.children[threadID]?.first?.latestArtifact == "plan.md", "one an event names is the event's")
    }

    @Test func anEventAtOrBelowTheirCursorChangesNoSubThread() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 30)
        stream.write(try frame(of: try recordedChild { $0["turn"] = nil }, id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.children[threadID]?.first?.turn != nil)
    }

    @Test func aSubThreadRemovedLeavesThoseHeldAndTakesItsOwnWithIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        try await bench.list(children: [try sibling(Self.second, title: "Deeper", minutes: 5, of: childID)], of: childID, at: 3)
        stream.write(try frame("thread-removed", of: try recordedChild(), id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.children[threadID] == [] && bench.store.children[childID] == nil && bench.store.childrenAt[childID] == nil)
    }

    /// No recorded example holds a thread with the two counts: the recorded thread's own change carries them as the contract names
    /// them.
    @Test func aThreadsCountsFollowItsOwnChangeWithNothingAsked() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let asked = bench.gets
        var parent = try recordedThread()
        (parent["children_count"], parent["children_running"]) = (2, 1)
        stream.write(try frame(of: parent, id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        let row = try #require(bench.store.threads[channelID]?.first)
        #expect(row.childrenCount == 2 && row.childrenRunning == 1 && bench.gets == asked)
        #expect(bench.store.channelScreen(channelID, now: .now)?.rows?.first?.children == 2)
        parent["children_running"] = nil
        stream.write(try frame(of: parent, id: 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.threads[channelID]?.first?.childrenRunning == nil && bench.gets == asked)
    }

    @Test func theNextPageOfSubThreadsJoinsThoseHeldAndTheLastPageLeavesNoneToRead() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try sibling(Self.second, title: "Newer", minutes: 5)], at: 9, next: "children.MQ")
        #expect(bench.store.moreChildren(leftOf: threadID))
        bench.store.moreChildren(of: threadID)
        bench.store.moreChildren(of: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)/children?before=children.MQ&limit=50").answer(try Wire.answer("thread-children", in: "wire-next", seq: 7) { page in
            page["threads"] = [try? recordedChild()]
        })
        await bench.until { bench.store.children[threadID]?.count == 2 }
        #expect(bench.store.children[threadID]?.map(\.id) == [Self.second, childID])
        #expect(!bench.store.moreChildren(leftOf: threadID) && bench.store.childrenAt[threadID] == Cursor(7), "held at the older of the two cursors")
        #expect(bench.store.reading == 0, "a page on its way is not asked twice")
    }

    @Test func aBreakReadsTheListedAgainAndLetsGoOfTheRest() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()])
        try await bench.list(children: [try sibling(Self.second, title: "Deeper", minutes: 5, of: childID)], of: childID)
        bench.store.list(childrenOf: [threadID])
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let reads = try await bench.asked(together: ["GET /v1/threads/\(threadID)/children?limit=50", "GET /v1/channels/\(channelID)/threads?limit=50"])
        #expect(bench.store.children[threadID]?.map(\.id) == [childID] && bench.store.childrenAt[threadID] == nil, "held as it was, at no cursor, until its read answers")
        #expect(bench.store.children[childID] == nil, "one no screen lists is let go")
        try #require(reads["GET /v1/threads/\(threadID)/children?limit=50"]).answer(try Wire.answer("thread-children", in: "wire-next", seq: 30) { page in
            page["threads"] = [try? recordedChild { $0["turn"] = nil }]
        })
        try #require(reads["GET /v1/channels/\(channelID)/threads?limit=50"]).answer(try Wire.answer("channel-threads", seq: 30))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 30))
        _ = try #require(await bench.desk.opened.next())
        await bench.until { bench.store.childrenAt[threadID] == Cursor(30) }
        #expect(bench.store.children[threadID]?.first?.turn == nil)
    }

    @Test func aFailedReadOfSubThreadsIsSaidAndAskedAgainOnlyWhenAsked() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.list(childrenOf: [threadID])
        try await bench.asked("GET /v1/threads/\(threadID)/children?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.children(threadID)] != nil }
        #expect(bench.store.childRows(of: threadID, now: .now) == ThreadChildren(rows: nil, failed: .unreachable("gone")))
        bench.store.list(childrenOf: [threadID])
        #expect(bench.store.reading == 0, "listing again does not ask again a read that failed")
        bench.store.retry(.children(threadID))
        try await bench.answerChildren([try recordedChild()])
        #expect(bench.store.failed.isEmpty && bench.store.children[threadID]?.count == 1)
    }

    @Test func aNoteOfASubThreadStartedReadsTheOpenThreadsSubThreadsOnce() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3)], at: 3)
        try await bench.answerChildren([try recordedChild()], at: 3)
        let asked = bench.gets
        stream.write(try Wire.frame("message-added", id: 30) { data in
            data["object"] = try? spawnNote(seq: 4)
            data["thread_id"] = threadID
        })
        await bench.until { bench.store.messages.count == 4 }
        #expect(bench.gets == asked && bench.store.reading == 0, "a note of a sub-thread held asks nothing")
    }

    @Test func aThreadWhoseMessagesNoteNoSubThreadAsksForNone() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        #expect(bench.store.reading == 0 && !bench.gets.contains { $0.contains("/children") })
    }

    @Test func aNoteHeardInTheOpenThreadReadsItsSubThreads() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID, at: 3)
        stream.write(try Wire.frame("message-added", id: 30) { data in
            data["object"] = try? spawnNote(seq: 3)
            data["thread_id"] = threadID
        })
        try await bench.answerChildren([try recordedChild()], at: 30)
        #expect(bench.store.children[threadID]?.map(\.id) == [childID])
    }

    @Test func aNoteOfASubThreadOnAPageNotReadAsksTheNextPageAndStopsAtTheLast() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(notes: [try spawnNote(seq: 3), try spawnNote(seq: 4, child: "unseen", title: "Not mine")], at: 3)
        try await bench.answerChildren([try sibling(Self.second, title: "Newer", minutes: 5)], at: 3, next: "children.MQ")
        try await bench.asked("GET /v1/threads/\(threadID)/children?before=children.MQ&limit=50").answer(try Wire.answer("thread-children", in: "wire-next", seq: 3) { page in
            page["threads"] = [try? recordedChild()]
        })
        await bench.until { bench.store.children[threadID]?.count == 2 }
        #expect(bench.store.reading == 0 && !bench.store.moreChildren(leftOf: threadID), "one no page holds is asked for no more")
    }

    @Test func aMessageInASubThreadMovesItsRowAndReadsNoRowOfItsChannelsList() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        let asked = bench.gets
        stream.write(try Wire.frame("message-added", id: 30) { data in
            var message = data["object"] as? [String: Any] ?? [:]
            (message["thread_id"], message["id"], message["seq"], message["event"], message["text"]) = (childID, "\(childID).1", 1, 30, "Steps drafted.")
            data["object"] = message
            data["thread_id"] = childID
            data["channel_id"] = channelID
        })
        await bench.until { bench.store.cursor == Cursor(30) }
        let held = try #require(bench.store.children[threadID]?.first)
        #expect(held.last.seq == 1 && held.last.text == "Steps drafted." && held.activity == 30)
        #expect(bench.gets == asked && bench.store.reading == 0 && bench.store.threads[channelID]?.map(\.id) == [threadID])
    }

    @Test func aMessageInASubThreadNotMetIsReadOnceAndJoinsNoList() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let heard = { (seq: Int, id: Int) in
            try Wire.frame("message-added", id: id) { data in
                var message = data["object"] as? [String: Any] ?? [:]
                (message["thread_id"], message["id"], message["seq"], message["event"]) = (childID, "\(childID).\(seq)", seq, id)
                data["object"] = message
                data["thread_id"] = childID
                data["channel_id"] = channelID
            }
        }
        stream.write(try heard(1, 30))
        try await bench.asked("GET /v1/threads/\(childID)").answer(try Wire.answer("thread", seq: 30) { $0 = (try? recordedChild()) ?? $0 })
        await bench.until { bench.store.parents[childID] == threadID }
        stream.write(try heard(2, 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.threads[channelID]?.map(\.id) == [threadID] && bench.store.reading == 0)
    }

    @Test func aChannelReadReadsItsSubThreadsHeld() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild { child in
            child["last"] = ["at": "2026-11-11T09:00:00.656Z", "author": recordedAda, "seq": 2, "text": "Done."]
            child["activity"] = 15
        }], at: 20)
        try #require(bench.store.children[threadID]?.first?.isUnread == true)
        stream.write(try Wire.frame("channel-changed", id: 40) { data in
            var object = data["object"] as? [String: Any] ?? [:]
            (object["read_up_to"], object["unread"]) = (20, false)
            data["object"] = object
        })
        await bench.until { bench.store.cursor == Cursor(40) }
        #expect(bench.store.children[threadID]?.first?.isUnread == false)
    }

    @Test func aChannelGoneTakesItsSubThreadsWithIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        stream.write(try Wire.frame("channel-removed", id: 40))
        await bench.until { bench.store.cursor == Cursor(40) }
        #expect(bench.store.children.isEmpty && bench.store.listedChildren.isEmpty && bench.store.childrenAt.isEmpty)
    }

    /// A task's change is told alone, with no `thread.changed`: it reaches a sub-thread's row among its parent's.
    @Test func aSubThreadsTaskChangedAloneReachesItsRow() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        let asked = bench.gets
        stream.write(try Wire.frame("task-changed", id: 30) { data in
            data["thread_id"] = childID
            data["channel_id"] = channelID
        })
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.children[threadID]?.first?.task != nil && bench.store.childrenAt[threadID] == Cursor(30) && bench.gets == asked)
        #expect(bench.said.last?.contains(.children) == true)
    }

    @Test func subThreadsTheServerRefusesAreLetGoAndAnAnswerForAThreadNoLongerWantedIsNotHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        bench.store.list(childrenOf: [threadID])
        try await bench.asked("GET /v1/threads/\(threadID)/children?limit=50").answer(try Wire.answer("refusal-not-found", seq: 4))
        await bench.until { bench.said.contains(.children) }
        #expect(bench.store.children[threadID] == nil && bench.store.failed[.children(threadID)] == nil)
        bench.store.list(childrenOf: [threadID])
        let read = try await bench.asked("GET /v1/threads/\(threadID)/children?limit=50")
        bench.store.list(childrenOf: [])
        read.answer(try Wire.answer("thread-children", in: "wire-next", seq: 5))
        await bench.until { bench.store.reading == 0 }
        #expect(bench.store.children[threadID] == nil && bench.store.childrenAt[threadID] == nil)
    }

    @Test func aSubThreadsTurnIsStoppedBeforeItIsOpenAndItsAnswerHeldAmongItsParents() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.list(children: [try recordedChild()], at: 3)
        bench.store.interrupt(thread: childID)
        let stop = try await bench.asked("POST /v1/threads/\(childID):interrupt")
        #expect(stop.request.body == nil)
        stop.answer(try Wire.answer("thread-interrupted", in: "wire-next", seq: 10) { $0 = (try? recordedChild { $0["title"] = "Stopping" }) ?? $0 })
        await bench.until { bench.store.children[threadID]?.first?.title == "Stopping" }
        stream.write(try frame(of: try recordedChild { $0["title"] = "Before the stop" }, id: 9))
        await bench.until { bench.store.cursor == Cursor(9) }
        #expect(bench.store.children[threadID]?.first?.title == "Stopping", "an event below the answer does not take it back")
        #expect(bench.store.refusals.isEmpty)
    }

    @Test func aRefusedStopOfASubThreadIsKeptAsItsOwn() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.interrupt(thread: childID)
        try await bench.asked("POST /v1/threads/\(childID):interrupt").answer(try Wire.answer("refusal-interrupt-not-director", in: "wire-next", seq: 10))
        await bench.until { bench.store.refusals[childID] != nil }
        #expect(bench.store.refusals.keys.sorted() == [childID])
    }
}
