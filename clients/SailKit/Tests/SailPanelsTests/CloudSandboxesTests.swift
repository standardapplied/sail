import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// The Terminals list's sandboxes in every state, which of them are listed, over a server whose every answer the test gives in its own order: their order and
/// words, a start and a keep from the ask to the stream's word of it, refusals, and answers and reads that overtake each other.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CloudSandboxesTests {
    /// One sandbox as the server lists it.
    private static func sandbox(_ thread: String, _ state: String, kept: Bool = false, sessions: Int = 0, _ more: [String: Any] = [:]) -> [String: Any] {
        var listed: [String: Any] = [
            "thread_id": thread, "channel_id": "c1", "title": thread.uppercased(), "thread_state": "quiet", "computer": ["state": state],
            "sessions": (0 ..< sessions).map { ["name": "s\($0)", "opener": "sam", "attached": 0, "command": ["bash"], "created_at": "2026-11-27T09:00:00.000Z"] },
            "template_name": "acme", "runner_id": "local", "runner_kind": "local_incus", "runner_name": "This server",
        ]
        if kept { listed["keep_alive"] = true }
        return listed.merging(more) { $1 }
    }

    /// The list over a desk, and who is signed in.
    @MainActor
    private final class Rig {
        let desk = StreamDesk()
        let model = CloudTerminalsModel()
        var signedIn = true
        var standing = AgentsStanding(admin: false, writes: true)

        init() {
            model.reach = { [weak self, desk] in self?.signedIn == true ? SailClient(transport: desk, token: "tok") : nil }
            model.standing = { [weak self] in self?.standing ?? AgentsStanding(nil) }
        }

        func list(_ sandboxes: [String: Any]..., seq: Int = 10) async throws {
            let read = model.refresh()
            try await answerList(sandboxes, seq: seq)
            await read?.value
        }

        func answerList(_ sandboxes: [[String: Any]], seq: Int) async throws {
            let read = try await asked("GET /v1/terminals")
            read.answer(try CloudSandboxesTests.listing(sandboxes, seq: seq))
        }

        func asked(_ line: String) async throws -> StreamDesk.Asked {
            let next = try #require(await desk.asked.next(), "never asked: \(line)")
            try #require(next.line == line)
            return next
        }
    }

    private static func listing(_ sandboxes: [[String: Any]], seq: Int) throws -> HTTPResponse {
        try json(["terminals": sandboxes, "schema_version": 1], seq: seq)
    }

    private static func json(_ body: [String: Any], status: Int = 200, seq: Int) throws -> HTTPResponse {
        HTTPResponse(status: status, headers: ["seq": String(seq)], body: try JSONSerialization.data(withJSONObject: body))
    }

    /// A start's answer for a kept sandbox, which alone is listed stopped.
    private static func started(_ state: String, seq: Int) throws -> HTTPResponse {
        try Wire.answer("thread-computer-start", seq: seq) { body in
            var computer = body["computer"] as? [String: Any] ?? [:]
            computer["state"] = state
            computer["keep_alive"] = true
            body["computer"] = computer
        }
    }

    private static func patched(kept: Bool, state: String = "running", seq: Int) throws -> HTTPResponse {
        try Wire.answer("thread-computer-patched", in: "wire-next", seq: seq) { body in
            body["keep_alive"] = kept ? true : nil
            body["state"] = state
        }
    }

    private static let start = "POST /v1/threads/a/computer:start", patch = "PATCH /v1/threads/a/computer"

    // MARK: What is listed

    @Test func aSandboxThatDoesNotRunIsListedOnlyWhileItIsKeptOrHasASession() async throws {
        let rig = Rig()
        try await rig.list(
            Self.sandbox("kept", "stopped", kept: true), Self.sandbox("keptfailed", "failed", kept: true), Self.sandbox("running", "running"),
            Self.sandbox("starting", "starting"), Self.sandbox("hibernating", "hibernating"), Self.sandbox("held", "stopped", sessions: 1),
            Self.sandbox("stopped", "stopped"), Self.sandbox("failed", "failed"), Self.sandbox("none", "none")
        )
        #expect(rig.model.sandboxes.map(\.id) == ["kept", "keptfailed", "held", "running", "starting", "hibernating"])
        #expect(rig.model.group("stopped") == nil && rig.model.acts(of: "stopped").isEmpty && rig.model.start(thread: "stopped") == nil)
        #expect(rig.model.acts(of: "kept") == [.start, .stopKeeping], "one kept is started from the list")
        try await rig.list(Self.sandbox("stopped", "stopped"), Self.sandbox("failed", "failed"), seq: 11)
        #expect(rig.model.state == .listed([]) && rig.model.computers.isEmpty, "only what is not listed: the list is empty, and says so")
    }

    @Test func aSandboxThatStopsLeavesTheListAndOneRefusedStaysUntilItsRefusalIsLetGo() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "running"), Self.sandbox("b", "running"))
        let keeping = rig.model.keep(thread: "a")
        try await rig.asked(Self.patch).reply(.failure(.unreachable("cut")))
        await keeping?.value
        try await rig.list(Self.sandbox("a", "stopped"), Self.sandbox("b", "stopped"), seq: 11)
        #expect(rig.model.sandboxes.map(\.id) == ["a"], "the one that only stopped is gone, the one refused stands with why")
        #expect(rig.model.group("a")?.refusal?.act == .keep && rig.model.group("a")?.standing == "Stopped" && rig.model.acts(of: "a") == [.start, .keep])
        rig.model.dismissRefusal(thread: "a")
        #expect(rig.model.state == .listed([]) && rig.model.group("a") == nil && rig.model.acts(of: "a").isEmpty)
    }

    @Test func aSandboxAskedOfStaysListedUntilItsAnswerAndAStartRefusedStaysWithWhy() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true))
        let letting = rig.model.stopKeeping(thread: "a")
        let asked = try await rig.asked(Self.patch)
        let read = rig.model.told(.computers)
        try await rig.answerList([Self.sandbox("a", "stopped")], seq: 11)
        await read?.value
        #expect(rig.model.group("a")?.busy == .stopKeeping && rig.model.group("a")?.kept == false, "it does not leave under the ask")
        asked.answer(try Self.patched(kept: false, state: "stopped", seq: 11))
        await letting?.value
        #expect(rig.model.state == .listed([]), "kept no longer and stopped, it is listed no longer")
        try await rig.list(Self.sandbox("a", "stopped", kept: true), seq: 12)
        let starting = rig.model.start(thread: "a")
        try await rig.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 12))
        await starting?.value
        try await rig.list(Self.sandbox("a", "stopped"), seq: 13)
        #expect(rig.model.group("a")?.refusal?.act == .start && rig.model.acts(of: "a") == [.start, .keep], "a start refused stands with why, and is asked again")
    }

    @Test func theKeptComeFirstThenThoseWithASessionThenTheRestAsTheServerOrdersThem() async throws {
        let rig = Rig()
        try await rig.list(
            Self.sandbox("k1", "running", kept: true), Self.sandbox("k2", "stopped", kept: true), Self.sandbox("r1", "running"),
            Self.sandbox("r2", "running", sessions: 1), Self.sandbox("s1", "starting"), Self.sandbox("r3", "running", sessions: 2), Self.sandbox("z1", "stopped")
        )
        #expect(rig.model.sandboxes.map(\.id) == ["k1", "k2", "r2", "r3", "r1", "s1"])
        #expect(rig.model.groups.map(\.id) == ["r2", "r3"])
        #expect(rig.model.computers.map(\.id) == ["k1", "r2", "r3", "r1"], "a new session starts only where one can")
    }

    @Test func aSandboxSaysWhereItStandsWhatItWasMadeFromAndWhereItIs() async throws {
        let rig = Rig()
        let bare = Self.sandbox("d", "stopped", kept: true).filter { !["template_name", "runner_id", "runner_kind", "runner_name"].contains($0.key) }
        try await rig.list(
            Self.sandbox("a", "running", kept: true), Self.sandbox("b", "starting", ["template_name": NSNull()]), Self.sandbox("c", "hibernating"), bare
        )
        let model = rig.model
        #expect(model.sandboxes.map(\.id) == ["a", "d", "b", "c"], "a state this app does not know is listed too")
        #expect(model.group("a")?.standing == nil && model.group("a")?.kept == true && model.group("a")?.place == "acme · This server")
        #expect(model.group("a")?.host == .init(id: "local", name: "This server", kind: .known(.local)))
        #expect(model.group("b")?.standing == "Starting…" && model.group("b")?.place == "This server")
        #expect(model.group("c")?.standing == "Hibernating" && model.group("c")?.sandbox == .unknown("hibernating"))
        #expect(model.group("d")?.standing == "Stopped" && model.group("d")?.place == nil && model.group("d")?.host == nil)
    }

    @Test func whatMayBeAskedFollowsWhereItStandsAndWhatThePersonMayDo() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true), Self.sandbox("b", "running", kept: true), Self.sandbox("c", "starting"))
        #expect(rig.model.acts(of: "a") == [.start, .stopKeeping] && rig.model.acts(of: "b") == [.stopKeeping] && rig.model.acts(of: "c") == [.keep])
        #expect(rig.model.acts(of: "gone").isEmpty && rig.model.start(thread: "b") == nil && rig.model.keep(thread: "b") == nil)
        #expect(rig.model.acts(of: "a").map(CloudTerminalsWords.said) == ["Start", "Stop keeping"] && rig.model.acts(of: "c").map(CloudTerminalsWords.said) == ["Keep sandbox"])
        rig.standing = AgentsStanding(admin: false, writes: false)
        #expect(rig.model.acts(of: "a").isEmpty && rig.model.start(thread: "a") == nil, "a viewer is offered nothing the server refuses")
        rig.standing = .unread("Not reachable.")
        #expect(rig.model.acts(of: "a").isEmpty)
        #expect(rig.desk.requests.withLock { $0 } == ["GET /v1/terminals"])
    }

    // MARK: Starting

    @Test func aStoppedSandboxStartsAndRunsAsTheServerSaysIt() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true), Self.sandbox("b", "stopped", kept: true))
        let starting = rig.model.start(thread: "a", on: "local")
        #expect(rig.model.group("a")?.busy == .start && rig.model.group("a")?.standing == "Starting…")
        #expect(rig.model.group("a")?.sandbox == .known(.stopped), "it starts once the server says so")
        #expect(rig.model.start(thread: "a") == nil && rig.model.keep(thread: "a") == nil, "one ask of a sandbox at a time")
        #expect(rig.model.group("b")?.busy == nil)
        let asked = try await rig.asked(Self.start)
        #expect(asked.request.body.map { String(decoding: $0, as: UTF8.self) } == #"{"runner_id":"local"}"#)
        asked.answer(try Self.started("starting", seq: 11))
        await starting?.value
        #expect(rig.model.group("a")?.sandbox == .known(.starting) && rig.model.group("a")?.busy == nil && rig.model.acts(of: "a") == [.stopKeeping])
        let read = rig.model.told(.computers)
        try await rig.answerList([Self.sandbox("a", "running", kept: true), Self.sandbox("b", "stopped", kept: true)], seq: 12)
        await read?.value
        #expect(rig.model.group("a")?.standing == nil && rig.model.computers.map(\.id) == ["a"])
    }

    @Test func aStartRefusedIsSaidInTheServersWordsUntilAskedAgainOrLetGo() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true))
        let starting = rig.model.start(thread: "a")
        try await rig.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 10))
        await starting?.value
        let refusal = try #require(rig.model.group("a")?.refusal)
        #expect(refusal.act == .start && refusal.problem.said.hasPrefix("You have ") && rig.model.group("a")?.busy == nil)
        #expect(rig.model.group("a")?.standing == "Stopped" && rig.model.acts(of: "a") == [.start, .stopKeeping])
        rig.model.dismissRefusal(thread: "a")
        #expect(rig.model.group("a")?.refusal == nil)
        let again = rig.model.start(thread: "a")
        try await rig.asked(Self.start).reply(.failure(.unreachable("cut")))
        await again?.value
        #expect(rig.model.group("a")?.refusal != nil)
        let read = rig.model.told(.computers)
        try await rig.answerList([Self.sandbox("a", "starting", kept: true)], seq: 11)
        await read?.value
        #expect(rig.model.group("a")?.refusal == nil, "one whose answer was lost was taken after all")
    }

    // MARK: Keeping

    @Test func aSandboxIsKeptAndKeptNoLonger() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("b", "running", sessions: 1), Self.sandbox("a", "starting"))
        let keeping = rig.model.keep(thread: "a")
        #expect(rig.model.group("a")?.busy == .keep && rig.model.group("a")?.kept == false && rig.model.group("a")?.standing == "Starting…")
        try await rig.asked(Self.patch).answer(try Self.patched(kept: true, state: "starting", seq: 11))
        await keeping?.value
        #expect(rig.model.group("a")?.kept == true && rig.model.sandboxes.map(\.id) == ["a", "b"], "the kept stand first")
        let letting = rig.model.stopKeeping(thread: "a")
        let asked = try await rig.asked(Self.patch)
        #expect(asked.request.body.map { String(decoding: $0, as: UTF8.self) } == #"{"keep_alive":false}"#)
        asked.answer(try Self.patched(kept: false, state: "starting", seq: 12))
        await letting?.value
        #expect(rig.model.group("a")?.kept == false && rig.model.sandboxes.map(\.id) == ["b", "a"])
    }

    @Test func aKeepRefusedToOneWhoIsNotItsOwnerChangesNothingAndSaysWhy() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "running"))
        let keeping = rig.model.keep(thread: "a")
        let words = "Only this thread's owner changes its computer."
        try await rig.asked(Self.patch).answer(
            try Self.json(["error": ["code": "forbidden", "message": words, "schema_version": 1], "schema_version": 1], status: 403, seq: 10)
        )
        await keeping?.value
        #expect(rig.model.group("a")?.kept == false && rig.model.group("a")?.refusal == .init(act: .keep, problem: FieldProblem(words)))
    }

    /// A sandbox moves once: where its ask's answer places it is where the server lists it when it is read again.
    @Test func anAskMovesASandboxOnceToWhereTheServerListsIt() async throws {
        let rig = Rig()
        var orders: [[String]] = []
        rig.model.onChange = { [unowned model = rig.model] in
            let order = model.sandboxes.map(\.id)
            if orders.last != order { orders.append(order) }
        }
        let others = [Self.sandbox("k", "stopped", kept: true), Self.sandbox("r", "running"), Self.sandbox("s", "starting")]
        try await rig.list(others[0], others[1], Self.sandbox("a", "running"), others[2])
        let keeping = rig.model.keep(thread: "a")
        try await rig.asked(Self.patch).answer(try Self.patched(kept: true, seq: 11))
        await keeping?.value
        try await rig.list(Self.sandbox("a", "running", kept: true), others[0], others[1], others[2], seq: 12)
        #expect(orders == [["k", "r", "a", "s"], ["a", "k", "r", "s"]])
        orders = []
        try await rig.list(others[0], Self.sandbox("a", "stopped", kept: true), others[1], others[2], Self.sandbox("z", "stopped"), seq: 13)
        let starting = rig.model.start(thread: "a")
        try await rig.asked(Self.start).answer(try Self.started("starting", seq: 14))
        await starting?.value
        try await rig.list(Self.sandbox("a", "starting", kept: true), others[0], others[1], others[2], Self.sandbox("z", "stopped"), seq: 15)
        #expect(orders == [["k", "a", "r", "s"], ["a", "k", "r", "s"]])
    }

    // MARK: Races

    @Test func aReadFromBeforeAKeepTakesNothingBackAndIsAskedAgain() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "running"))
        let read = rig.model.refresh()
        let early = try await rig.asked("GET /v1/terminals")
        let keeping = rig.model.keep(thread: "a")
        try await rig.asked(Self.patch).answer(try Self.patched(kept: true, seq: 12))
        await keeping?.value
        early.answer(try Self.listing([Self.sandbox("a", "running")], seq: 11))
        let again = try await rig.asked("GET /v1/terminals")
        #expect(rig.model.group("a")?.kept == true)
        again.answer(try Self.listing([Self.sandbox("a", "running", kept: true)], seq: 12))
        await read?.value
        #expect(rig.model.group("a")?.kept == true && rig.desk.asked.count == 0)
    }

    @Test func aStartsAnswerThatComesAfterALaterReadTakesNothingBack() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true))
        let starting = rig.model.start(thread: "a")
        let late = try await rig.asked(Self.start)
        let read = rig.model.told(.computers)
        try await rig.answerList([Self.sandbox("a", "running", kept: true)], seq: 13)
        await read?.value
        late.answer(try Self.started("starting", seq: 11))
        await starting?.value
        #expect(rig.model.group("a")?.sandbox == .known(.running) && rig.model.group("a")?.busy == nil && rig.model.group("a")?.standing == nil)
    }

    @Test func aReadSentBeforeAStartsAnswerButTrueAfterItIsTaken() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true))
        let starting = rig.model.start(thread: "a")
        let answer = try await rig.asked(Self.start)
        let read = rig.model.told(.computers)
        let running = try await rig.asked("GET /v1/terminals")
        answer.answer(try Self.started("starting", seq: 11))
        await starting?.value
        running.answer(try Self.listing([Self.sandbox("a", "running", kept: true)], seq: 13))
        await read?.value
        #expect(rig.model.group("a")?.sandbox == .known(.running), "it is not left starting, with no event to come")
    }

    @Test func anAnswerAfterTheSignOutSaysNothing() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped", kept: true))
        let starting = rig.model.start(thread: "a")
        let late = try await rig.asked(Self.start)
        rig.signedIn = false
        rig.model.told(.connection)
        #expect(rig.model.state == .signedOut)
        late.answer(try Wire.answer("refusal-computer-start-over-cap", seq: 10))
        await starting?.value
        #expect(rig.model.state == .signedOut && rig.model.sandboxes.isEmpty)
        rig.signedIn = true
        try await rig.list(Self.sandbox("a", "stopped", kept: true))
        #expect(rig.model.group("a")?.refusal == nil && rig.model.group("a")?.busy == nil && rig.model.acts(of: "a") == [.start, .stopKeeping])
    }

    @Test func aServerThatCountsAnewAfterABreakIsReadAsItStands() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "running"), seq: 90)
        let keeping = rig.model.keep(thread: "a")
        try await rig.asked(Self.patch).answer(try Self.patched(kept: true, seq: 91))
        await keeping?.value
        let read = rig.model.told(.connection)
        try await rig.answerList([Self.sandbox("a", "starting")], seq: 3)
        await read?.value
        #expect(rig.model.group("a")?.kept == false && rig.model.group("a")?.standing == "Starting…")
    }

    /// Another device starts and keeps it: the server tells `computer.changed`, and the list, told by the store, reads it again.
    @Test func aChangeFromAnotherDeviceShowsOnceTheStoreHearsIt() async throws {
        let rig = Rig(), clock = HeldClock(), drawn = WaitQueue<Int>()
        try await rig.list(Self.sandbox("a", "stopped"), seq: 2)
        let store = SessionStore(client: SailClient(transport: rig.desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        store.start()
        try await rig.asked("GET /v1/me").answer(try Wire.answer("me", seq: 3))
        let opened = try #require(await rig.desk.opened.next())
        store.onChange = { changed in
            if !changed.contains(.connection) { rig.model.told(changed) }
        }
        rig.model.onChange = { drawn.put(0) }
        opened.write(Wire.hello(), Wire.live(cursor: 3), try Wire.frame("computer-changed-running", id: 5))
        try await rig.answerList([Self.sandbox("a", "running", kept: true)], seq: 5)
        while rig.model.group("a")?.kept != true { try #require(await drawn.next() != nil) }
        #expect(rig.model.group("a")?.sandbox == .known(.running))
        store.stop()
    }
}
