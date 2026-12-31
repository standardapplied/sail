import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// The New workspace form over a store on the recorded wire: what it offers, what it sends, a refusal under the field it names, one
/// sent twice, and a form that is left or signed out of while its answer is on its way.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewWorkspaceModelTests {
    private static let ops = "00000000-0000-7000-8000-000000000197", app = "00000000-0000-7000-8000-000000000001"
    private static let create = "POST /v1/channels/\(ops)/threads", start = "POST /v1/threads/\(Wire.thread)/computer:start"

    /// A store launched with #app and #ops, and the form opened in #ops over it.
    @MainActor
    private final class Rig {
        let desk = StreamDesk(), clock = HeldClock(), changes = WaitQueue<Int>()
        let store: SessionStore, form: NewWorkspaceModel
        var opened: [String] = []
        private var waiting: [StreamDesk.Asked] = []

        init(writes: Bool = true, home: String? = NewWorkspaceModelTests.ops) {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            form = NewWorkspaceModel(store: store, home: home, standing: { AgentsStanding(admin: false, writes: writes) })
            form.onCreated = { [weak self] in self?.opened.append($0) }
            store.onChange = { [weak self, changes] _ in
                self?.form.heard()
                changes.put(0)
            }
        }

        func launch() async throws {
            store.start()
            try await asked("GET /v1/me").answer(try Wire.answer("me", seq: 1) { me in
                me["channels"] = [
                    ["id": NewWorkspaceModelTests.ops, "name": "ops", "agents_paused": false, "unread": false],
                    ["id": NewWorkspaceModelTests.app, "name": "app", "agents_paused": false, "unread": false],
                ]
            })
            try #require(await desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 1))
            try await until { self.store.connection == .live }
        }

        /// The form shown with its channel's setup, the templates and the machines read: the server itself, and `more`.
        func shown(more: [[String: Any]] = [], own: String = "ops-box") async throws {
            try await launch()
            form.start()
            try await asked("GET /v1/runners").answer(try Wire.answer("runners-with-local", seq: 6) { body in
                body["runners"] = (body["runners"] as? [[String: Any]] ?? []) + more
            })
            try await asked("GET /v1/channels/\(NewWorkspaceModelTests.ops)/setup").answer(
                try Wire.answer("channel-setup", in: "wire-next", seq: 6) { $0["template"] = own }
            )
            try await asked("GET /v1/templates").answer(try Wire.answer("templates", in: "wire-next", seq: 6))
            try await until { self.store.channelSetups[NewWorkspaceModelTests.ops]?.templates.value != nil && self.store.foundations.runners?.value != nil }
        }

        func asked(_ line: String) async throws -> StreamDesk.Asked {
            if let at = waiting.firstIndex(where: { $0.line == line }) { return waiting.remove(at: at) }
            while true {
                let next = try #require(await desk.asked.next(), "never asked: \(line)")
                if next.line == line { return next }
                waiting.append(next)
            }
        }

        func until(_ condition: () -> Bool) async throws {
            while !condition() { try #require(await changes.next() != nil) }
        }

        func sent(_ line: String) -> Int {
            desk.requests.withLock { $0.filter { $0 == line }.count }
        }
    }

    private static let cloud: [String: Any] = [
        "id": "run_2", "name": "hetzner-2", "kind": "cloud_incus", "status": "offline", "active_computers": 0, "max_computers": 8, "os": "linux", "arch": "amd64",
    ]

    private static func body(_ asked: StreamDesk.Asked) throws -> [String: Any] {
        let sent = try #require(asked.request.body)
        return try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
    }

    private static func made(seq: Int = 9, status: Int = 201) throws -> HTTPResponse {
        let made = try Wire.answer("thread-created", seq: seq) { $0["channel_id"] = ops }
        return HTTPResponse(status: status, headers: made.headers, body: made.body)
    }

    private static func refused(_ code: String, _ message: String, fields: [[String: Any]] = []) throws -> HTTPResponse {
        let error: [String: Any] = ["code": code, "message": message, "field_errors": fields, "schema_version": 1]
        return HTTPResponse(status: 409, body: try JSONSerialization.data(withJSONObject: ["error": error, "schema_version": 1]))
    }

    // MARK: What it offers

    @Test func itOffersThePersonsChannelsTheOtherTemplatesAndTheMachines() async throws {
        let rig = Rig()
        #expect(!rig.form.creates && rig.form.channel == nil)
        try await rig.shown(more: [Self.cloud])
        #expect(rig.form.channels.map(\.name) == ["app", "ops"] && rig.form.channel == Self.ops)
        #expect(rig.form.templates.map(\.id) == [nil, "backend"] && rig.form.templates.map(\.title) == ["The channel’s template", "Backend Services"])
        #expect(rig.form.templates.first?.detail == "ops-box")
        #expect(rig.form.hosts.map(\.id) == [nil, "local", "run_2"] && rig.form.hosts.map(\.detail) == [nil, nil, "Offline"])
        #expect(!rig.form.creates && rig.form.leaving == nil, "no title yet, and nothing to lose")
        rig.form.title = "  Billing  "
        #expect(rig.form.creates && rig.form.leaving == .unsaved)
    }

    @Test func aFieldWithNothingToChooseIsHidden() async throws {
        let rig = Rig()
        try await rig.shown(own: "backend")
        #expect(rig.form.templates.isEmpty && rig.form.hosts.isEmpty, "the channel's own is the one template, the server the one machine")
    }

    /// Choices that could not be read are said so, not hidden as nothing to choose, until they are read again; the form creates
    /// all the same.
    @Test func choicesThatCouldNotBeReadAreSaidAndReadAgain() async throws {
        let rig = Rig(), setup = "GET /v1/channels/\(Self.ops)/setup"
        try await rig.launch()
        rig.form.start()
        #expect(rig.form.unread.isEmpty, "being read is no failure")
        try await rig.asked("GET /v1/runners").answer(try Self.refused("conflict", "The machines are away."))
        try await rig.asked(setup).answer(try Self.refused("conflict", "The channel is away."))
        try await rig.asked("GET /v1/templates").answer(try Wire.answer("templates", in: "wire-next", seq: 6))
        try await rig.until { rig.form.unread.count == 2 && rig.store.channelSetups[Self.ops]?.templates.value != nil }
        #expect(rig.form.unread[.host]?.words == "Sail can’t read the machines. The machines are away." && rig.form.unread[.host]?.again == true)
        #expect(rig.form.unread[.template]?.words == "Sail can’t read the templates. The channel is away.")
        rig.form.title = "Billing"
        #expect(rig.form.creates && rig.form.hosts.isEmpty && rig.form.templates.isEmpty)
        rig.clock.advance(by: SessionStore.agentsFloor)
        rig.form.tryAgain(.host)
        rig.form.tryAgain(.template)
        #expect(rig.form.unread.isEmpty)
        _ = try await rig.asked("GET /v1/runners")
        _ = try await rig.asked(setup)
    }

    @Test func aViewerCreatesNothing() async throws {
        let rig = Rig(writes: false)
        try await rig.shown()
        rig.form.title = "Billing"
        #expect(!rig.form.creates && rig.form.create() == nil)
    }

    @Test func aFormOpenedNowhereStartsInTheFirstChannelAndAnotherPickedReadsItsOwnTemplates() async throws {
        let rig = Rig(home: nil)
        try await rig.launch()
        rig.form.start()
        _ = try await rig.asked("GET /v1/channels/\(Self.app)/setup")
        #expect(rig.form.channel == Self.app && rig.form.leaving == nil)
        rig.form.channel = Self.ops
        _ = try await rig.asked("GET /v1/channels/\(Self.ops)/setup")
        #expect(rig.form.channel == Self.ops && rig.form.leaving == .unsaved && Array(rig.store.channelSetups.keys) == [Self.ops])
        rig.form.stop()
        #expect(rig.store.channelSetups.isEmpty)
    }

    // MARK: Creating

    @Test func aWorkspaceIsCreatedPrivateAndKeptWithNoAgentAndItsThreadIsHandedBack() async throws {
        let rig = Rig()
        try await rig.shown(more: [Self.cloud])
        rig.form.title = "  Billing  "
        (rig.form.template, rig.form.host) = ("backend", "local")
        let creating = rig.form.create()
        #expect(rig.form.busy && !rig.form.creates && rig.form.create() == nil, "pressed twice, it is sent once")
        let asked = try await rig.asked(Self.create)
        var body = try Self.body(asked)
        #expect((body.removeValue(forKey: "client_id") as? String)?.isEmpty == false)
        #expect(body as NSDictionary == [
            "title": "Billing", "text": "Billing", "visibility": "restricted", "agent": "none", "keep_alive": true, "template": "backend", "runner_id": "local",
        ])
        asked.answer(try Self.made())
        await creating?.value
        #expect(rig.form.createdThread?.id == Wire.thread && rig.form.createdThread?.channelID == Self.ops)
        #expect(rig.opened == [Wire.thread] && rig.form.created == Wire.thread && !rig.form.busy && rig.form.leaving == nil)
        #expect(rig.sent(Self.create) == 1 && rig.sent(Self.start) == 0, "the server starts the sandbox of the thread it makes")
        #expect(rig.form.create() == nil)
    }

    @Test func whatIsLeftToTheChannelAndTheServerIsNotSent() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.form.title = "Billing"
        let creating = rig.form.create()
        let asked = try await rig.asked(Self.create)
        let body = try Self.body(asked)
        #expect(body["template"] == nil && body["runner_id"] == nil && body["keep_alive"] as? Bool == true)
        asked.answer(try Self.made())
        await creating?.value
        #expect(rig.opened == [Wire.thread])
    }

    @Test func aRefusalStandsUnderTheFieldItNamesUntilThatFieldChanges() async throws {
        let rig = Rig()
        try await rig.shown(more: [Self.cloud])
        rig.form.title = "Billing"
        rig.form.host = "run_2"
        let creating = rig.form.create()
        try await rig.asked(Self.create).answer(try Self.refused("conflict", "It was refused.", fields: [
            ["field": "runner_id", "message": "That machine is offline.", "remedy": "Choose another one."], ["field": "novel", "message": "Something else."],
        ]))
        await creating?.value
        #expect(rig.form.refusals == [.host: FieldProblem("That machine is offline.", remedy: "Choose another one.")])
        #expect(rig.form.refusal == FieldProblem("Something else.") && rig.opened.isEmpty && rig.form.creates && rig.form.leaving == .unsaved)
        rig.form.host = "local"
        #expect(rig.form.refusals.isEmpty)
    }

    /// The server makes the thread, then refuses to start its sandbox: asked again, the same thread's start is asked.
    @Test func aStartRefusedAfterTheThreadWasMadeIsAskedAgainOfThatThread() async throws {
        let rig = Rig()
        try await rig.shown(more: [Self.cloud])
        rig.form.title = "Billing"
        let first = rig.form.create()
        let asked = try await rig.asked(Self.create)
        asked.answer(try Self.refused("conflict", "You have 4 computers running."))
        await first?.value
        #expect(rig.form.refusal == FieldProblem("You have 4 computers running.") && rig.form.refusals.isEmpty)
        rig.form.host = "local"
        let second = rig.form.create()
        #expect(rig.form.refusal == nil)
        let again = try await rig.asked(Self.create)
        #expect(try Self.body(again)["client_id"] as? String == Self.body(asked)["client_id"] as? String)
        again.answer(try Self.made(status: 200))
        let starting = try await rig.asked(Self.start)
        #expect(try Self.body(starting) as NSDictionary == ["runner_id": "local", "keep_alive": true])
        #expect(rig.form.busy && rig.opened.isEmpty)
        starting.answer(try Wire.answer("thread-computer-start", seq: 11))
        await second?.value
        #expect(rig.opened == [Wire.thread])
    }

    /// The first send's answer was lost after the server made the thread and its sandbox: another machine picked since is not asked
    /// for, as the server moves no sandbox.
    @Test func aWorkspaceFoundWithItsSandboxStaysOnTheMachineItIsOn() async throws {
        let rig = Rig()
        try await rig.shown(more: [Self.cloud])
        rig.form.title = "Billing"
        rig.form.host = "local"
        let first = rig.form.create()
        try await rig.asked(Self.create).reply(.failure(.unreachable("cut")))
        await first?.value
        rig.form.host = "run_2"
        let second = rig.form.create()
        let found = try Wire.answer("thread-created", seq: 9) { body in
            body["channel_id"] = Self.ops
            body["computer"] = ["kind": "workspace", "state": "starting", "since": "2026-11-27T09:00:00.000Z", "keep_alive": true]
        }
        try await rig.asked(Self.create).answer(HTTPResponse(status: 200, headers: found.headers, body: found.body))
        let starting = try await rig.asked(Self.start)
        #expect(try Self.body(starting) as NSDictionary == ["keep_alive": true])
        starting.answer(try Wire.answer("thread-computer-start-again", seq: 11))
        await second?.value
        #expect(rig.opened == [Wire.thread] && rig.form.refusal == nil)
    }

    @Test func anotherTitleIsAnotherWorkspace() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.form.title = "Billing"
        let first = rig.form.create()
        let asked = try await rig.asked(Self.create)
        asked.reply(.failure(.unreachable("cut")))
        await first?.value
        #expect(rig.form.refusal != nil)
        rig.form.title = "Payments"
        let second = rig.form.create()
        let again = try await rig.asked(Self.create)
        #expect(try Self.body(again)["client_id"] as? String != Self.body(asked)["client_id"] as? String)
        again.answer(try Self.made())
        await second?.value
        #expect(rig.opened == [Wire.thread] && rig.sent(Self.start) == 0)
    }

    @Test func aTitleTooLongOrAPickOfferedNoLongerIsSaidAndNothingSent() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.form.title = String(repeating: "é", count: 201)
        rig.form.template = "deleted"
        #expect(rig.form.create() == nil && Set(rig.form.refusals.keys) == [.title, .template])
        #expect(rig.form.refusals[.title]?.said == "A title is at most 200 characters.")
        rig.form.title = String(repeating: "é", count: 200)
        rig.form.template = nil
        #expect(rig.form.refusals.isEmpty && rig.sent(Self.create) == 0)
    }

    // MARK: Left behind

    @Test func aFormThatIsGoneOpensNothing() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.form.title = "Billing"
        let creating = rig.form.create()
        let asked = try await rig.asked(Self.create)
        rig.form.stop()
        asked.answer(try Self.made())
        await creating?.value
        #expect(rig.opened.isEmpty)
    }

    @Test func anAnswerAfterTheSignOutSaysNothing() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.form.title = "Billing"
        let creating = rig.form.create()
        let asked = try await rig.asked(Self.create)
        rig.store.stop()
        asked.answer(try Self.made())
        await creating?.value
        #expect(rig.opened.isEmpty && !rig.form.busy && rig.form.created == nil && rig.form.refusal == nil)
    }
}
