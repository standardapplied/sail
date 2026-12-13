import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let agentsChannel = "00000000-0000-7000-8000-000000000008"
private let starting = ThreadComputerFacts(state: .starting)
private let why = "Incus could not clone the channel's template: the storage pool is full."

/// A thread's own computer (WIRE.md section 4i): a `computer.changed` replaces the computer of the thread it names wherever it is held,
/// under the store's rules, and makes no row of a thread held nowhere; its owner's start of it is under way, refused in the server's
/// words or not confirmed, and its answer is the computer's version in the open thread; and why it failed is read by its owner alone,
/// once a failure.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionComputerTests {
    /// The build check thread open, owned by `owner`, its computer as `computer` says, and the stream.
    private func opened(owner: String = bob, computer: [String: Any] = ["kind": "workspace", "state": "running"]) async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0) { thread in
            (thread["owner"], thread["computer"]) = (owner, computer)
        })
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0))
        await bench.until { bench.store.thread != nil }
        return (bench, stream)
    }

    private func computer(_ bench: Bench) -> ThreadComputerFacts? {
        bench.store.threadScreen(now: .now)?.computer
    }

    /// The recorded `computer.changed` of `state`, at `id`, told of `thread` in the agents channel, its computer's fields as `change`
    /// leaves them.
    private func changed(_ state: String, id: Int, thread: String = turnThread, _ change: @escaping (inout [String: Any]) -> Void = { _ in }) throws -> [UInt8] {
        try Wire.frame("computer-changed-\(state)", id: id) { frame in
            var object = frame["object"] as? [String: Any] ?? [:]
            change(&object)
            (frame["object"], frame["thread_id"], frame["channel_id"]) = (object, thread, agentsChannel)
        }
    }

    @Test func aComputersChangeReplacesItInTheListAndTheOpenThreadOnceAndMakesNoRowOfAThreadHeldNowhere() async throws {
        let (bench, stream) = try await opened()
        bench.store.open(channel: agentsChannel)
        try await bench.asked("GET /v1/channels/\(agentsChannel)/threads?limit=50").answer(try Wire.answer("channel-threads-ask", seq: 0))
        try await bench.asked("GET /v1/channels/\(agentsChannel)/members").answer(try Wire.answer("channel-members", seq: 0) { $0["members"] = [] })
        await bench.until { bench.store.threads[agentsChannel] != nil }
        let rows = bench.store.threads[agentsChannel]?.map(\.id)
        stream.write(try changed("starting", id: 10))
        await bench.until { computer(bench) == starting }
        #expect(bench.store.threads[agentsChannel]?.first { $0.id == turnThread }?.computer.state == .known(.starting))
        stream.write(try changed("running", id: 10), try changed("none", id: 11, thread: threadID))
        await bench.until { bench.store.cursor == Cursor(11) }
        #expect(computer(bench) == starting, "an event at the cursor the thread is held at is applied once")
        #expect(bench.store.threads[agentsChannel]?.map(\.id) == rows && bench.store.threads[channelID] == nil && bench.desk.asked.count == 0)
        stream.write(try changed("running", id: 12))
        await bench.until { computer(bench) == ThreadComputerFacts(state: .running) }
        #expect(bench.store.thread?.computer.templateVersion == "v4")
    }

    /// The start's answer is the computer's version in the open thread: an event below it, of the computer or of the whole thread, does
    /// not take it back; one above it moves it on.
    @Test func aStartsAnswerIsTheComputersVersionWhichAnOlderEventDoesNotUndo() async throws {
        let (bench, stream) = try await opened(computer: ["kind": "none", "state": "none"])
        #expect(computer(bench) == ThreadComputerFacts(state: .none))
        bench.store.startComputer(thread: turnThread)
        let start = try await bench.asked("POST /v1/threads/\(turnThread)/computer:start")
        #expect(start.request.body == nil)
        start.answer(try Wire.answer("thread-computer-start", seq: 20))
        await bench.until { computer(bench) == starting }
        stream.write(try changed("none", id: 15), try Wire.frame("thread-changed-turn-open", id: 16) { frame in
            var thread = frame["object"] as? [String: Any] ?? [:]
            (thread["owner"], thread["title"], thread["computer"]) = (bob, "Renamed", ["kind": "none", "state": "none"])
            frame["object"] = thread
        })
        await bench.until { bench.store.thread?.title == "Renamed" }
        #expect(computer(bench) == starting)
        stream.write(try changed("running", id: 21))
        await bench.until { computer(bench) == ThreadComputerFacts(state: .running) }
    }

    /// A start under way is said and not sent twice; one refused says why in the server's words, and its next press is a start of its
    /// own; one whose answer never came is not confirmed. Either failure is said only while the computer is as it was when it was sent.
    @Test func aStartIsUnderWayRefusedInTheServersWordsOrNotConfirmedWhileTheComputerStaysAsItWas() async throws {
        let (bench, stream) = try await opened(computer: ["kind": "none", "state": "none"])
        bench.store.startComputer(thread: turnThread)
        let refused = try await bench.asked("POST /v1/threads/\(turnThread)/computer:start")
        #expect(computer(bench) == ThreadComputerFacts(state: .none, start: .underWay))
        bench.store.startComputer(thread: turnThread)
        #expect(bench.desk.asked.count == 0, "nothing is sent while a start is on its way")
        refused.answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { computer(bench)?.start != .underWay }
        #expect(computer(bench) == ThreadComputerFacts(state: .none, start: .refused("You have 4 computers running: “Build check”, “Build check”, “Build check” and 1 more. Stop one in Workspaces first.")))
        bench.store.startComputer(thread: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:start").reply(.failure(.unreachable("cut")))
        await bench.until { computer(bench)?.start != .underWay }
        let unconfirmed = if case .unconfirmed? = computer(bench)?.start { true } else { false }
        #expect(unconfirmed && bench.desk.asked.count == 0, "not known, and never sent again by the store")
        stream.write(try changed("starting", id: 10))
        await bench.until { computer(bench)?.state == .starting }
        #expect(computer(bench) == starting, "the computer moved on since the start was sent")
    }

    /// Its owner reads why the computer failed once for each failure: not again while it stays failed, nor once that read is refused,
    /// and again for a later failure.
    @Test func itsOwnerReadsWhyItFailedOnceAFailure() async throws {
        let (bench, stream) = try await opened()
        stream.write(try changed("failed", id: 12))
        try await bench.asked("GET /v1/threads/\(turnThread)/computer").answer(try Wire.answer("thread-computer-failed", seq: 12))
        await bench.until { computer(bench) == ThreadComputerFacts(state: .failed(reason: why)) }
        stream.write(try Wire.frame("thread-changed-turn-open", id: 13) { frame in
            var thread = frame["object"] as? [String: Any] ?? [:]
            (thread["owner"], thread["title"], thread["computer"]) = (bob, "Renamed", ["kind": "workspace", "state": "failed", "since": "2026-11-27T09:00:00.000Z"])
            frame["object"] = thread
        })
        await bench.until { bench.store.thread?.title == "Renamed" }
        #expect(computer(bench) == ThreadComputerFacts(state: .failed(reason: why)) && bench.desk.asked.count == 0)
        stream.write(try changed("failed", id: 14) { $0["since"] = "2026-11-11T09:00:05.656Z" })
        try await bench.asked("GET /v1/threads/\(turnThread)/computer").answer(try Wire.answer("refusal-thread-computer-not-owner", seq: 0))
        await bench.until { bench.store.asking.isEmpty }
        #expect(computer(bench) == ThreadComputerFacts(state: .failed(reason: nil)))
        stream.write(try changed("starting", id: 15), try changed("failed", id: 16) { $0["since"] = "2026-11-11T09:00:05.656Z" })
        try await bench.asked("GET /v1/threads/\(turnThread)/computer").answer(try Wire.answer("thread-computer-failed", seq: 16))
        await bench.until { computer(bench) == ThreadComputerFacts(state: .failed(reason: why)) }
    }

    /// Anyone else is told the computer failed as everyone is, is never said its state, and never asks why.
    @Test func anyoneElseNeverAsksWhyItFailed() async throws {
        let (bench, stream) = try await opened(owner: ada)
        stream.write(try changed("failed", id: 12))
        await bench.until { bench.store.thread?.computer.state == .known(.failed) }
        stream.write(try Wire.frame("channel-changed", id: 13) { channel in
            channel["object"] = ["id": channelID, "name": "marker", "agents_paused": false]
        })
        await bench.until { bench.store.cursor == Cursor(13) }
        #expect(computer(bench) == nil && bench.desk.asked.count == 0)
    }
}
