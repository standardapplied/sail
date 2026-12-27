import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// What the stream tells of the company and of lists the store does not hold: the server's new name and logo replace the person's
/// (`server.changed`, WIRE.md 4n), and a terminal session, a foundation, a runner or a person changed is said as what it touched, for
/// the screen that lists it to read it again (`terminal.sessions.changed`, `foundations.changed`, `runner.changed`, `person.changed`;
/// 4n, 4p, 4o).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionCompanyEventsTests {
    @Test func theCompanysNewNameAndLogoReplaceThePersonsServer() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let before = try #require(bench.store.me)
        stream.write(try Wire.frame("server-changed", id: 3))
        await bench.until { bench.store.me?.server.name == "Standard Applied" }
        #expect(bench.said.last == .me && bench.store.me?.server == Me.Server(id: serverID, name: "Standard Applied"))
        #expect(bench.store.me?.channels == before.channels && bench.store.me?.inboxOpen == before.inboxOpen)
        stream.write(try Wire.frame("server-changed", id: 4) { frame in
            frame["object"] = ["server": ["id": serverID, "name": "Stead", "logo": ["url": "/v1/server/logo", "etag": "e2"]]]
        })
        await bench.until { bench.store.me?.server.logo?.etag == "e2" }
        #expect(bench.store.me?.server.name == "Stead")
    }

    /// A `server.changed` at or below the cursor the person was read at is what that read holds already.
    @Test func aServerChangeTheReadHoldsAlreadyIsNotApplied() async throws {
        let bench = Bench()
        let stream = try await bench.launch(at: 5)
        stream.write(try Wire.frame("server-changed", id: 5))
        stream.write(try Wire.frame("channel-changed", id: 6) { $0["object"] = ["id": channelID, "name": "marker", "agents_paused": false] })
        await bench.until { bench.store.cursor == Cursor(6) }
        #expect(bench.store.me?.server.name == nil)
    }

    /// Each recorded frame, a foundation of each kind told by the recorded `foundations.changed` with its kind changed.
    @Test func eachListTheStoreDoesNotHoldIsSaidChangedByItsEvent() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let told: [(kind: String?, frame: String, said: SessionStore.Changed)] = [
            (nil, "terminal-sessions-changed", .terminals), (nil, "foundations-changed", .skills), ("routine", "foundations-changed", .routines),
            ("integration", "foundations-changed", .integrations), ("agent", "foundations-changed", .agents), (nil, "runner-changed", .runners),
            (nil, "person-changed", .people),
        ]
        for (index, told) in told.enumerated() {
            let (kind, frame, said, event) = (told.kind, told.frame, told.said, 10 + index)
            stream.write(try Wire.frame(frame, id: event) { data in
                guard let kind else { return }
                data["object"] = ["kind": kind, "id": "f\(event)"]
            })
            await bench.until { bench.store.cursor == Cursor(event) }
            #expect(bench.said.last == said, "\(frame) \(kind ?? "")")
        }
        stream.write(try Wire.frame("foundations-changed", id: 20) { $0["object"] = ["kind": "portal", "id": "p1"] })
        await bench.until { bench.store.cursor == Cursor(20) }
        #expect(bench.said.last == [], "a kind this app does not know touches nothing")
        stream.write(try Wire.frame("checkpoints-changed", id: 21))
        await bench.until { bench.store.cursor == Cursor(21) }
        #expect(bench.said.last == .checkpoints)
    }

    /// A thread's checkpoints told changed (`checkpoints.changed`, WIRE.md 4zt Y2) are held by their thread until taken, for the pages
    /// of them to read them again; taken, nothing is held; a thread removed leaves them.
    @Test func aThreadsCheckpointsToldChangedAreHeldByItsThreadUntilTaken() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let recorded = "00000000-0000-7000-8000-000000000177"
        #expect(bench.store.takeCheckpointsTold() == CheckpointsTold())
        stream.write(try Wire.frame("checkpoints-changed", id: 21))
        stream.write(try Wire.frame("checkpoints-changed", id: 22))
        stream.write(try Wire.frame("checkpoints-changed", id: 23) { $0["object"] = ["thread_id": "t-other"] })
        await bench.until { bench.store.cursor == Cursor(23) }
        #expect(bench.store.takeCheckpointsTold() == CheckpointsTold(threads: [recorded, "t-other"]))
        #expect(bench.store.takeCheckpointsTold() == CheckpointsTold(), "taken, it is let go")
        stream.write(try Wire.frame("checkpoints-changed", id: 24))
        await bench.until { bench.store.cursor == Cursor(24) }
        stream.write(try Wire.frame("thread-removed", id: 25) { (data: inout [String: Any]) in
            var thread = data["object"] as? [String: Any] ?? [:]
            thread["id"] = recorded
            data["object"] = thread
        })
        await bench.until { bench.store.cursor == Cursor(25) }
        #expect(bench.store.checkpointsTold == CheckpointsTold(), "a thread removed leaves the set")
    }

    /// The stream back after a break says a change of any thread's checkpoints may have gone untold (nothing replays the break's
    /// events once the person is read again), once.
    @Test func theStreamBackAfterABreakSaysCheckpointsMayHaveChanged() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(bench.store.checkpointsTold == CheckpointsTold(), "the first connection is no break")
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9))
        await bench.until { bench.store.checkpointsTold.afterBreak }
        #expect(bench.said.contains(.checkpoints))
        #expect(bench.store.takeCheckpointsTold() == CheckpointsTold(afterBreak: true) && !bench.store.checkpointsTold.afterBreak)
    }

    /// Knowledge files told changed (`knowledge.changed`, WIRE.md 4zu) are held in the order told until taken, and said apart, as
    /// `knowledge`, so only the pages that show knowledge hear of them.
    @Test func knowledgeToldChangedIsHeldInOrderUntilTaken() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(bench.store.takeKnowledgeTold() == KnowledgeTold())
        stream.write(try Wire.frame("knowledge-changed", id: 21))
        stream.write(try Wire.frame("knowledge-changed", id: 22) { (data: inout [String: Any]) in
            var object = data["object"] as? [String: Any] ?? [:]
            (object["id"], object["path"], object["revision"], object["deleted"]) = ("knw_other", "notes/old.md", 3, true)
            data["object"] = object
        })
        await bench.until { bench.store.cursor == Cursor(22) }
        #expect(bench.said.last == .knowledge)
        let told = bench.store.takeKnowledgeTold()
        #expect(told.changes.map(\.path) == ["decisions.md", "notes/old.md"] && told.changes.map(\.deleted) == [false, true])
        #expect(told.changes.map(\.channelID) == ["00000000-0000-7000-8000-000000000182", "00000000-0000-7000-8000-000000000182"])
        #expect(bench.store.takeKnowledgeTold() == KnowledgeTold(), "taken, it is let go")
    }

    /// What is told of knowledge stays small however long no page takes it: a file's latest change in place of its earlier, and past
    /// the most files held, what a break says.
    @Test func knowledgeToldKeepsEachFilesLatestChangeAndPastItsCeilingSaysABreak() {
        func change(_ id: String, _ revision: Int) -> KnowledgeChange {
            KnowledgeChange(id: id, scope: .known(.company), path: id + ".md", revision: revision)
        }
        var told = KnowledgeTold()
        told.told(change("a", 1))
        told.told(change("b", 1))
        told.told(change("a", 2))
        #expect(told.changes.map(\.id) == ["a", "b"] && told.changes.map(\.revision) == [2, 1])
        for index in 0 ..< KnowledgeTold.most { told.told(change("f\(index)", 1)) }
        #expect(told.changes.isEmpty && told.afterBreak)
    }

    /// The stream back after a break says any knowledge file may have changed untold, once.
    @Test func theStreamBackAfterABreakSaysKnowledgeMayHaveChanged() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(bench.store.knowledgeTold == KnowledgeTold(), "the first connection is no break")
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9))
        await bench.until { bench.store.knowledgeTold.afterBreak }
        #expect(bench.said.contains(.knowledge))
        #expect(bench.store.takeKnowledgeTold() == KnowledgeTold(afterBreak: true))
    }

    /// A channel joined or left changes which agents the person's channels offer (WIRE.md 4n): each is said to touch them.
    @Test func aChannelJoinedOrLeftTouchesTheAgents() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("channel-removed", id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.said.last?.contains(.agents) == true && bench.store.me?.channels.isEmpty == true)
        let joined = "00000000-0000-7000-8000-000000000099"
        stream.write(try Wire.frame("channel-added", id: 31) { data in
            data["channel_id"] = joined
            data["object"] = ["id": joined, "name": "ops", "agents_paused": false, "unread": false]
        })
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.said.last?.contains(.agents) == true)
        stream.write(try Wire.frame("channel-changed", id: 32) { $0["object"] = ["id": joined, "name": "ops2", "agents_paused": false] })
        await bench.until { bench.store.cursor == Cursor(32) }
        #expect(bench.said.last?.contains(.agents) == false, "a channel renamed changes no agent")
    }
}
