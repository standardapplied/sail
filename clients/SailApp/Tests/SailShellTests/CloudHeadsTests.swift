import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailPanels
@testable import SailShell
import Testing

/// The Cloud's sandboxes as Terminals' side panel heads them, over a server whose every answer the test gives: every one listed,
/// running or not, those kept first; what each head says at its end, shows under the pointer and offers in its menu, by how it stands
/// and what the person may do; one ask at a time; and an ask refused said under its head until it is dismissed or done.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CloudHeadsTests {
    typealias Head = TerminalsPanelModel.HeadItem

    @MainActor
    private final class Rig {
        let desk = StreamDesk(), panel = TerminalsPanelModel(defaults: Support.defaults())

        init(writes: Bool = true) {
            panel.standing = AgentsStanding(admin: false, writes: writes)
            panel.cloud.reach = { [desk] in SailClient(transport: desk, token: "tok") }
            panel.cloud.channelName = { $0 == "c1" ? "app" : nil }
        }

        func list(_ sandboxes: [String: Any]..., seq: Int = 10) async throws {
            let read = panel.refresh()
            try await answer("GET /v1/terminals", ["terminals": sandboxes, "schema_version": 1], seq: seq)
            await read?.value
        }

        func answer(_ line: String, status: Int = 200, _ body: [String: Any], seq: Int) async throws {
            let asked = try #require(await desk.asked.next(), "never asked: \(line)")
            try #require(asked.line == line)
            asked.answer(HTTPResponse(status: status, headers: ["seq": String(seq)], body: try JSONSerialization.data(withJSONObject: body)))
        }

        /// The ask of `thread`'s sandbox on its way answered.
        func answered(_ thread: String) async throws {
            try #require(await Turns.until { self.panel.cloud.group(thread)?.busy == nil })
        }

        func group(_ thread: String) throws -> CloudTerminalsModel.Group {
            try #require(panel.cloud.group(thread))
        }

        /// The menu of `thread`'s head: its rows' titles, "-" for a separator, one that is off in brackets.
        func menu(_ thread: String) throws -> [String] {
            panel.menu(of: try group(thread)).map { item in item.choice.map { $0.enabled ? $0.title : "(\($0.title))" } ?? "-" }
        }
    }

    private static func sandbox(_ thread: String, _ state: String, kept: Bool = false, sessions: Int = 0) -> [String: Any] {
        [
            "thread_id": thread, "channel_id": "c1", "title": thread.uppercased(), "thread_state": "quiet", "computer": ["state": state], "keep_alive": kept,
            "sessions": (0 ..< sessions).map { ["name": "s\($0)", "opener": "sam", "attached": 0, "command": ["bash"], "created_at": "2026-11-27T09:00:00.000Z"] },
            "template_name": "acme", "runner_id": "local", "runner_kind": "local_incus", "runner_name": "This server",
        ]
    }

    private static func refusal(_ message: String, remedy: String? = nil) -> [String: Any] {
        let fields = remedy.map { [["field": "thread", "message": message, "remedy": $0]] } ?? []
        return ["schema_version": 1, "error": ["code": "conflict", "message": message, "field_errors": fields] as [String: Any]]
    }

    private static func started(_ state: String) -> [String: Any] {
        ["schema_version": 1, "thread_id": "a", "computer": ["kind": "workspace", "state": state, "since": "2026-11-27T09:00:00.000Z"]]
    }

    /// Every sandbox is headed, with sessions or without; the kept first, then those with a session, then the rest; each says how it
    /// stands at its end and, while the keys walk the list, only the sessions are walked.
    @Test func everySandboxIsHeadedTheKeptFirstAndSaysHowItStands() async throws {
        let rig = Rig()
        try await rig.list(
            Self.sandbox("r", "running"), Self.sandbox("s", "running", sessions: 2), Self.sandbox("k", "running", kept: true, sessions: 1), Self.sandbox("b", "starting"),
            Self.sandbox("z", "stopped"), Self.sandbox("y", "stopped", kept: true), Self.sandbox("x", "starting", kept: true)
        )
        let heads = rig.panel.cloud.sandboxes
        #expect(heads.map(\.id) == ["k", "y", "x", "s", "r", "b", "z"])
        #expect(heads.map(\.stands) == ["Kept", "Kept · Stopped", "Kept · Starting…", nil, nil, "Starting…", "Stopped"])
        #expect(heads.map(\.said).first == "# app › K" && heads.map(\.place).first == "acme · This server")
        #expect(rig.panel.walked == ["k/s0", "s/s0", "s/s1"])
    }

    /// What a head shows under the pointer: Start while its sandbox is stopped, `+` while it runs, nothing while it starts; and its
    /// menu, which offers nothing the kit does not.
    @Test func aHeadOffersWhatItsSandboxTakesAsItStands() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("r", "running"), Self.sandbox("k", "running", kept: true), Self.sandbox("b", "starting"), Self.sandbox("z", "stopped"))
        let shown = try ["r", "k", "b", "z"].map { rig.panel.action(of: try rig.group($0)) }
        #expect(shown == [.newSession, .newSession, nil, .start])
        #expect(try rig.menu("r") == ["New terminal in this thread", "-", "Keep sandbox", "Open thread"])
        #expect(try rig.menu("k") == ["New terminal in this thread", "-", "Stop keeping", "Open thread"])
        #expect(try rig.menu("b") == ["Keep sandbox", "Open thread"])
        #expect(try rig.menu("z") == ["Start", "-", "Keep sandbox", "Open thread"])
    }

    /// Someone who may not write is offered no act and no new workspace, and may still open the thread and a session; what they may do
    /// changing changes what is offered.
    @Test func whoMayNotWriteIsOfferedNoAct() async throws {
        let rig = Rig(writes: false)
        try await rig.list(Self.sandbox("r", "running"), Self.sandbox("z", "stopped"))
        #expect(rig.panel.action(of: try rig.group("z")) == nil && !rig.panel.offersWorkspaces)
        #expect(try rig.menu("z") == ["Open thread"])
        #expect(try rig.menu("r") == ["New terminal in this thread", "-", "Open thread"])
        rig.panel.standing = AgentsStanding(admin: false, writes: true)
        #expect(rig.panel.action(of: try rig.group("z")) == .start && rig.panel.offersWorkspaces)
        rig.panel.standing = .unread("Not reachable.")
        #expect(rig.panel.action(of: try rig.group("z")) == nil && !rig.panel.offersWorkspaces)
    }

    /// Start pressed: its head says Starting… at once, which the pointer does not take away, and every act of it is off until the
    /// answer; answered starting, the same; running, `+`.
    @Test func startSaysStartingAndEveryActWaits() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("a", "stopped"))
        rig.panel.act(.start, on: try rig.group("a"))
        #expect(try rig.group("a").stands == "Starting…" && rig.panel.action(of: try rig.group("a")) == nil)
        #expect(try rig.menu("a") == ["(Start)", "-", "(Keep sandbox)", "Open thread"])
        try await rig.answer("POST /v1/threads/a/computer:start", status: 202, Self.started("starting"), seq: 11)
        try await rig.answered("a")
        #expect(try rig.group("a").stands == "Starting…" && rig.panel.action(of: try rig.group("a")) == nil)
        try await rig.list(Self.sandbox("a", "running"), seq: 12)
        #expect(try rig.group("a").stands == nil && rig.panel.action(of: try rig.group("a")) == .newSession)
    }

    /// Keep and Stop keeping, from the menu: asked once, the head then says so and stands first.
    @Test func keepingStandsItFirst() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("r", "running", sessions: 1), Self.sandbox("a", "stopped"))
        rig.panel.act(.keep, on: try rig.group("a"))
        #expect(try rig.menu("a") == ["(Start)", "-", "(Keep sandbox)", "Open thread"])
        try await rig.answer("PATCH /v1/threads/a/computer", [
            "schema_version": 1, "kind": "workspace", "state": "stopped", "keep_alive": true, "project": "acme", "workspace": "t-a", "since": "2026-11-27T09:00:00.000Z",
        ], seq: 11)
        try await rig.answered("a")
        #expect(rig.panel.cloud.sandboxes.map(\.id) == ["a", "r"] && rig.panel.cloud.sandboxes.first?.stands == "Kept · Stopped")
        #expect(try rig.menu("a") == ["Start", "-", "Stop keeping", "Open thread"])
    }

    /// An ask refused is said under its head, with what to do where the server says; dismissed, it goes; asked again and taken, it goes.
    @Test func aRefusedAskIsSaidUntilDismissedOrDone() async throws {
        let rig = Rig(), words = "You have 4 sandboxes running."
        try await rig.list(Self.sandbox("a", "stopped"))
        rig.panel.act(.start, on: try rig.group("a"))
        try await rig.answer("POST /v1/threads/a/computer:start", status: 409, Self.refusal(words, remedy: "Stop one first."), seq: 11)
        try await rig.answered("a")
        #expect(try rig.group("a").refusal?.problem == FieldProblem(words, remedy: "Stop one first.") && rig.group("a").stands == "Stopped")
        #expect(rig.panel.action(of: try rig.group("a")) == .start)
        rig.panel.cloud.dismissRefusal(thread: "a")
        #expect(try rig.group("a").refusal == nil)
        rig.panel.act(.start, on: try rig.group("a"))
        try await rig.answer("POST /v1/threads/a/computer:start", status: 409, Self.refusal(words), seq: 12)
        try await rig.answered("a")
        #expect(try rig.group("a").refusal?.problem == FieldProblem(words))
        try await rig.list(Self.sandbox("a", "running"), seq: 13)
        #expect(try rig.group("a").refusal == nil, "it runs after all, so nothing is left to say")
    }

    /// New session and Open thread, from a head's menu, are told with the sandbox they are of.
    @Test func newSessionAndOpenThreadAreToldOfTheirSandbox() async throws {
        let rig = Rig()
        try await rig.list(Self.sandbox("r", "running"), Self.sandbox("z", "stopped"))
        var told: [String] = []
        rig.panel.onNewSession = { told.append("new \($0.id)") }
        rig.panel.onOpenThread = { told.append("open \($0.id)") }
        rig.panel.act(.newSession, on: try rig.group("r"))
        rig.panel.act(.openThread, on: try rig.group("z"))
        #expect(told == ["new r", "open z"])
    }
}
