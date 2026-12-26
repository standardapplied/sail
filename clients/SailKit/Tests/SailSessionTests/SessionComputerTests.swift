import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let agentsChannel = "00000000-0000-7000-8000-000000000008"
private let starting = ThreadComputerFacts(state: .starting)
private let why = "Incus could not clone the channel's template: the storage pool is full."
private let laterThread = "00000000-0000-7000-8000-00000000000a"

/// A thread's own computer (WIRE.md section 4i): a `computer.changed` replaces the computer of the thread it names wherever it is held,
/// under the store's rules, and makes no row of a thread held nowhere, though every one is told (`computers`); its owner's start of it is under way, refused in the server's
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
        #expect(bench.said.last == .computers, "a computer held nowhere is still told, for the list of the person's running computers")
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
        #expect(computer(bench) == ThreadComputerFacts(state: .none, start: .refused("You have 4 computers running, in “Fix the flaky upload test”, “Docs for the release”, “Bump the SDK” and “Try Postgres 17”. Stop one in its thread first.")))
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

    /// V8 rule 16: its owner's stop is under way until the thread is told its computer after the stop's answer, not by a change told
    /// below that answer; it is not sent twice meanwhile; and it ends when the stop's answer finds it stopped already.
    @Test func aStopIsUnderWayUntilTheComputerIsToldAfterItsAnswer() async throws {
        let (bench, stream) = try await opened()
        bench.store.stopComputer(thread: turnThread)
        let stop = try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop")
        #expect(stop.request.body == nil && bench.store.outcome(ofComputerEnd: turnThread) == .underWay)
        bench.store.stopComputer(thread: turnThread)
        #expect(bench.desk.asked.count == 0, "nothing is sent while a stop is on its way")
        stop.answer(try Wire.answer("thread-computer-stop", seq: 20))
        await bench.until { bench.store.computerEnds[turnThread]?.answeredAt == Cursor(20) }
        stream.write(try changed("running", id: 19))
        await bench.until { bench.store.cursor == Cursor(19) }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == .underWay, "a change below the answer is not the stop's")
        stream.write(try changed("stopped", id: 21))
        await bench.until { computer(bench) == ThreadComputerFacts(state: .stopped) }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == nil)

        bench.store.stopComputer(thread: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop").answer(try Wire.answer("thread-computer-stop", seq: 22) { body in
            body["computer"] = ["kind": "workspace", "state": "stopped"]
        })
        await bench.until { bench.store.computerEnds.isEmpty }
        #expect(computer(bench) == ThreadComputerFacts(state: .stopped), "stopped already: nothing more is told, nothing waits")
    }

    /// B3: a stop that came back with the computer running still is asked why, once, by its owner, and said in the server's words
    /// while the computer stands so; the computer moving on, or another stop asked, lets it go; a stop that stopped asks nothing.
    @Test func aStopThatDidNothingIsSaidWhyInTheServersWordsWhileTheComputerStandsSo() async throws {
        let since = "2026-11-27T09:00:00.000Z"
        let why = "An agent is working in this thread's computer: stop its turn first."
        let (bench, stream) = try await opened(computer: ["kind": "workspace", "state": "running", "since": since])
        bench.store.stopComputer(thread: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop").answer(try Wire.answer("thread-computer-stop", seq: 20))
        stream.write(try changed("running", id: 21) { $0["since"] = since })
        try await bench.asked("GET /v1/threads/\(turnThread)/computer").answer(try Wire.answer("thread-computer-ended", seq: 21))
        await bench.until { computer(bench)?.ended == why }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == nil)
        stream.write(try changed("stopped", id: 22) { $0["since"] = "2026-11-27T10:00:00.000Z" })
        await bench.until { computer(bench)?.state == .stopped }
        #expect(computer(bench)?.ended == nil, "the computer moved on")

        stream.write(try changed("running", id: 23) { $0["since"] = since })
        await bench.until { computer(bench)?.state == .running }
        bench.store.stopComputer(thread: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop").answer(try Wire.answer("thread-computer-stop", seq: 24) { body in
            body["computer"] = ["kind": "workspace", "state": "stopped"]
        })
        await bench.until { bench.store.computerEnds.isEmpty }
        #expect(bench.desk.asked.count == 0 && computer(bench)?.ended == nil, "a stop that stopped asks nothing")
    }

    /// The computer told before the stop's answer came ends the stop once the answer comes only when it was told above that answer:
    /// one told below it, a template's move re-telling every computer say, is not the stop's, which waits on. One told above it as
    /// it was, a stop the server could not do, ends it, leaves Stop offered again, and asks why it did nothing; told before the answer
    /// came from above it, the answer ends it and asks why.
    @Test func theComputerToldBeforeTheAnswerEndsTheStopOnceItComesOnlyFromAboveIt() async throws {
        let (bench, stream) = try await opened()
        bench.store.stopComputer(thread: turnThread)
        let below = try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop")
        stream.write(try changed("running", id: 19))
        await bench.until { bench.store.computerEnds[turnThread]?.heard == Cursor(19) }
        below.answer(try Wire.answer("thread-computer-stop", seq: 20))
        await bench.until { bench.store.computerEnds[turnThread]?.answeredAt == Cursor(20) }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == .underWay, "a change told below the answer is not the stop's")
        stream.write(try changed("running", id: 21))
        await bench.until { bench.store.computerEnds.isEmpty }
        try await bench.asked("GET /v1/threads/\(turnThread)/computer").answer(try Wire.answer("thread-computer", seq: 21))
        await bench.until { bench.store.asking.isEmpty }

        bench.store.stopComputer(thread: turnThread)
        let stop = try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop")
        stream.write(try changed("running", id: 23))
        await bench.until { bench.store.computerEnds[turnThread]?.heard == Cursor(23) }
        stop.answer(try Wire.answer("thread-computer-stop", seq: 22))
        await bench.until { bench.store.computerEnds.isEmpty }
        try await bench.asked("GET /v1/threads/\(turnThread)/computer").answer(try Wire.answer("thread-computer-ended", seq: 23))
        await bench.until { computer(bench)?.ended != nil }
        #expect(computer(bench) == ThreadComputerFacts(state: .running, ended: "An agent is working in this thread's computer: stop its turn first."))
    }

    /// A read again after a break ends a stop answered below the person's read, whose telling may have come in the break, and keeps
    /// one answered above it; one not answered yet is held as told at that read, so its answer, coming from below it, ends it.
    @Test func aReadAgainEndsTheStopsItsReadSaysAreDone() async throws {
        let (bench, stream) = try await opened()
        bench.store.stopComputer(thread: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop").answer(try Wire.answer("thread-computer-stop", seq: 20))
        bench.store.stopComputer(thread: threadID)
        try await bench.asked("POST /v1/threads/\(threadID)/computer:stop").answer(try Wire.answer("thread-computer-stop", seq: 40))
        bench.store.stopComputer(thread: laterThread)
        let late = try await bench.asked("POST /v1/threads/\(laterThread)/computer:stop")
        await bench.until { bench.store.computerEnds[turnThread]?.answeredAt == Cursor(20) && bench.store.computerEnds[threadID]?.answeredAt == Cursor(40) }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 30) { thread in
            (thread["owner"], thread["computer"]) = (bob, ["kind": "workspace", "state": "stopped"])
        })
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 30))
        try #require(await bench.desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 30))
        await bench.until { bench.store.connection == .live }
        #expect(Set(bench.store.computerEnds.keys) == [threadID, laterThread])
        #expect(computer(bench) == ThreadComputerFacts(state: .stopped))
        late.answer(try Wire.answer("thread-computer-stop", seq: 25))
        await bench.until { bench.store.computerEnds[laterThread] == nil }
        #expect(Set(bench.store.computerEnds.keys) == [threadID])
    }

    /// A stop refused is said in the server's words until it is let go or asked again, which sends it again as it was; one whose answer
    /// never came is not confirmed, and the store never sends it again by itself.
    @Test func aStopRefusedIsSaidUntilLetGoOrAskedAgain() async throws {
        let (bench, _) = try await opened()
        bench.store.stopComputer(thread: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop").answer(try Wire.answer("refusal-computer-stop-not-owner", seq: 0))
        await bench.until { bench.store.outcome(ofComputerEnd: turnThread) != .underWay }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == .refused("Only this thread's owner stops its computer."))
        bench.store.retry(computerEnd: turnThread)
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop").reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.outcome(ofComputerEnd: turnThread) != .underWay }
        let unconfirmed = if case .unconfirmed? = bench.store.outcome(ofComputerEnd: turnThread) { true } else { false }
        #expect(unconfirmed && bench.desk.asked.count == 0)
        bench.store.discard(computerEnd: turnThread)
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == nil)
        bench.store.discard(computerEnd: turnThread)
        bench.store.retry(computerEnd: turnThread)
        #expect(bench.desk.asked.count == 0, "nothing failed is held: nothing to let go or ask again")
    }

    /// The look at what the stopped computer holds is its owner's to ask: its answer, or why it failed, is the newest look's alone, and
    /// it is let go when they cancel. Their delete sends the word of the look they confirmed, lets the look go, and is under way until
    /// the thread is told its computer is none.
    @Test func aLookAnswersForItselfAloneAndTheDeleteSendsTheWordItsOwnerConfirmed() async throws {
        let (bench, stream) = try await opened(computer: ["kind": "workspace", "state": "stopped"])
        bench.store.lookAtComputer(thread: turnThread)
        let first = try await bench.asked("GET /v1/threads/\(turnThread)/computer/holdings")
        #expect(bench.store.computerLook?.thread == turnThread && bench.store.computerLook?.holdings == nil)
        bench.store.lookAtComputer(thread: turnThread)
        let second = try await bench.asked("GET /v1/threads/\(turnThread)/computer/holdings")
        second.answer(try Wire.answer("thread-computer-holdings", seq: 11))
        await bench.until { bench.store.computerLook?.holdings != nil }
        first.answer(try Wire.answer("thread-computer-holdings", seq: 11) { $0["confirm"] = "older" })
        await bench.until { bench.store.running == 1 }
        let looked = try #require(bench.store.computerLook?.holdings)
        #expect(looked.confirm == "3e4322307d4994c99db1a4a2b26c2767536778519f14f30d96c7431fc269b9c5" && looked.repositories.count == 2)
        bench.store.endLook()
        #expect(bench.store.computerLook == nil)

        bench.store.lookAtComputer(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)/computer/holdings").answer(try Wire.answer("refusal-thread-computer-not-owner", seq: 0))
        await bench.until { bench.store.computerLook?.failed != nil }
        #expect(bench.store.computerLook?.holdings == nil)

        bench.store.deleteComputer(thread: turnThread, confirm: looked.confirm)
        #expect(bench.store.computerLook == nil, "the look is let go once the delete is sent")
        let delete = try await bench.asked("POST /v1/threads/\(turnThread)/computer:delete")
        #expect(try JSONSerialization.jsonObject(with: delete.request.body ?? Data()) as? [String: String] == ["confirm": looked.confirm])
        delete.answer(try Wire.answer("thread-computer-delete", seq: 20))
        await bench.until { bench.store.computerEnds[turnThread]?.answeredAt == Cursor(20) }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == .underWay)
        stream.write(try changed("none", id: 21))
        await bench.until { computer(bench) == ThreadComputerFacts(state: .none) }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == nil)
    }

    /// A delete refused because what the computer holds changed since its owner looked is said in the server's words, naming what
    /// it holds now.
    @Test func aDeleteRefusedNamesWhatTheComputerHoldsNow() async throws {
        let (bench, _) = try await opened(computer: ["kind": "workspace", "state": "stopped"])
        bench.store.deleteComputer(thread: turnThread, confirm: "older")
        try await bench.asked("POST /v1/threads/\(turnThread)/computer:delete").answer(try Wire.answer("refusal-computer-delete-holds-work", seq: 0))
        await bench.until { bench.store.outcome(ofComputerEnd: turnThread) != .underWay }
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == .refused(
            "This thread's computer is not deleted: workspace/app holds 2 uncommitted changes, 1 untracked file and 1 unpushed commit;"
                + " workspace/docs is not in it. Delete computer in the thread shows what it holds and deletes it once you confirm."
        ))
        bench.store.retry(computerEnd: turnThread)
        let again = try await bench.asked("POST /v1/threads/\(turnThread)/computer:delete")
        #expect(try JSONSerialization.jsonObject(with: again.request.body ?? Data()) as? [String: String] == ["confirm": "older"], "asked again, it sends the word its owner confirmed")
        #expect(bench.store.outcome(ofComputerEnd: turnThread) == .underWay)
        again.answer(try Wire.answer("refusal-computer-delete-holds-work", seq: 0))
        await bench.until { bench.store.outcome(ofComputerEnd: turnThread) != .underWay }
    }

    /// A delete lets go of the look at its own thread's computer alone: one at another thread's stays.
    @Test func aDeleteLetsGoOfItsOwnThreadsLookAlone() async throws {
        let (bench, _) = try await opened(computer: ["kind": "workspace", "state": "stopped"])
        bench.store.lookAtComputer(thread: threadID)
        let look = try await bench.asked("GET /v1/threads/\(threadID)/computer/holdings")
        bench.store.deleteComputer(thread: turnThread, confirm: "word")
        let delete = try await bench.asked("POST /v1/threads/\(turnThread)/computer:delete")
        #expect(bench.store.computerLook?.thread == threadID)
        look.answer(try Wire.answer("thread-computer-holdings", seq: 11))
        delete.answer(try Wire.answer("refusal-computer-delete-holds-work", seq: 0))
        await bench.until { bench.store.computerLook?.holdings != nil && bench.store.outcome(ofComputerEnd: turnThread) != .underWay }
    }

    /// The store stopped (a sign-out) lets go of a look and a stop under way: an answer after it, which a connection that did not
    /// hear the cancel still brings, places nothing.
    @Test func aStoppedStoreLetsGoOfItsLookAndItsStop() async throws {
        let (bench, _) = try await opened()
        bench.desk.deaf.withLock { $0 = true }
        bench.store.stopComputer(thread: turnThread)
        let stop = try await bench.asked("POST /v1/threads/\(turnThread)/computer:stop")
        bench.store.lookAtComputer(thread: turnThread)
        let look = try await bench.asked("GET /v1/threads/\(turnThread)/computer/holdings")
        bench.store.stop()
        #expect(bench.store.computerEnds.isEmpty && bench.store.computerLook == nil)
        stop.answer(try Wire.answer("thread-computer-stop", seq: 20) { $0["computer"] = ["kind": "workspace", "state": "stopped"] })
        look.answer(try Wire.answer("thread-computer-holdings", seq: 20))
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.computerEnds.isEmpty && bench.store.computerLook == nil, "nothing held after the store stopped")
        #expect(bench.store.thread?.computer.state == .known(.running), "the stop's answer, come after, is placed nowhere")
    }
}
