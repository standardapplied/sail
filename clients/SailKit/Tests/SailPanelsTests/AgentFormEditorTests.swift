import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// A company agent's edit page over a store on the recorded wire: a new agent saved as one create then its triggers and grants, a
/// webhook's secret shown once and let go, another person's change told, a read the page's own writes overtook not taken, and the
/// delete.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentFormEditorTests {
    private static let made = "00000000-0000-7000-8000-000000000200", ops = "00000000-0000-7000-8000-000000000197"
    private static let eng = "00000000-0000-7000-8000-000000000198", read = "00000000-0000-7000-8000-000000000146"
    private static let ada = "fde_00000000000000000000000000000001"

    /// A store over the recorded wire, launched as Ada in #ops and #eng, and the ways to answer and wait on it.
    @MainActor
    private final class Rig {
        let desk = StreamDesk(), clock = HeldClock(), changes = WaitQueue<Int>()
        let store: SessionStore
        var stream: StreamDesk.Opened?
        private var waiting: [StreamDesk.Asked] = []

        init() {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            store.onChange = { [changes] _ in changes.put(0) }
        }

        func launch() async throws {
            store.start()
            try await asked("GET /v1/me").answer(try Wire.answer("me", seq: 1) { me in
                me["person"] = ["id": AgentFormEditorTests.ada, "name": "Ada", "role": "admin"]
                me["channels"] = [
                    ["id": AgentFormEditorTests.ops, "name": "ops", "agents_paused": false, "unread": false],
                    ["id": AgentFormEditorTests.eng, "name": "eng", "agents_paused": false, "unread": false],
                ]
            })
            let opened = try #require(await desk.opened.next())
            opened.write(Wire.hello(), Wire.live(cursor: 1))
            stream = opened
            try await until { store.connection == .live }
        }

        func asked(_ line: String) async throws -> StreamDesk.Asked {
            if let at = waiting.firstIndex(where: { $0.line == line }) { return waiting.remove(at: at) }
            while true {
                let next = try #require(await desk.asked.next(), "never asked: \(line)")
                if next.line == line { return next }
                waiting.append(next)
            }
        }

        /// Waits until the read asked after the save waits out the floor on the clock, so advancing the clock is never lost before it.
        func floorWaited() async {
            while let length = await clock.sleeps.next(), length != SessionStore.agentsFloor {}
        }

        func until(_ condition: () -> Bool) async throws {
            while !condition() { try #require(await changes.next() != nil) }
        }

        /// Answers a read of agent `id`: its routine as `routine` recorded it (id set), its triggers and grants as given.
        func answerRead(_ id: String, routine: String, seq: Int, triggers: [[String: Any]], grants: [[String: Any]], _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
            try await asked("GET /v1/routines/\(id)").answer(try Wire.answer(routine, seq: seq) { body in
                body["id"] = id
                change(&body)
            })
            try await asked("GET /v1/routines/\(id)/triggers").answer(try Wire.answer("routine-triggers", seq: seq) { $0["triggers"] = triggers })
            try await asked("GET /v1/routines/\(id)/grants").answer(try Wire.answer("routine-grants", seq: seq) { $0["grants"] = grants })
        }
    }

    private func editor(_ rig: Rig, agent: String?, server: URL? = URL(string: "https://sail.example.com/"), opened: Date = .distantPast) -> AgentEditor {
        AgentEditor(
            store: rig.store, agent: agent, standing: { AgentsStanding(admin: true, writes: true) }, server: { server }, zone: "America/Chicago",
            now: { opened }
        )
    }

    /// A new agent's page filled with a name, a home and what it is asked, and started.
    private func filled(_ page: AgentEditor) {
        page.start()
        page.values.name = "Morning Triage"
        page.values.channelID = Self.ops
        page.values.prompt = "Review #ops open threads."
    }

    private static let webhook: [String: Any] = [
        "id": "00000000-0000-7000-8000-000000000204", "routine_id": made, "kind": "webhook", "enabled": true, "has_webhook_secret": true,
        "created_at": "2026-11-11T12:00:00.656Z", "updated_at": "2026-11-11T12:00:00.656Z",
    ]
    private static let grant: [String: Any] = [
        "id": "00000000-0000-7000-8000-000000000206", "routine_id": made, "channel_id": eng, "channel_name": "eng", "action": "post_message",
        "granted_by": ada, "created_at": "2026-11-11T12:00:00.656Z",
    ]

    @Test func aNewAgentIsMadeThenItsTriggerAndGrantAndItsWebhookShownOnce() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: nil)
        page.start()
        #expect(page.state == .shown && page.form?.id == nil && page.channels.map(\.name) == ["eng", "ops"])
        try await rig.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        try await rig.until { rig.store.companyAgents?.list != nil }
        page.heard()
        #expect(page.values.agent == page.harnesses.first?.id && page.values.agent != nil, "a new agent runs on the first coding agent")
        #expect(page.form?.changed == false && !page.unsaved && !page.holds, "which is its default, nothing the person changed")
        #expect(page.engines.map(\.value) == page.harnesses.map { AgentEngine.harness($0.id) } + [.helios] && page.engineSaid == page.harnesses.first?.name)
        page.values.name = "Morning Triage"
        page.values.channelID = Self.ops
        page.values.prompt = "Review #ops open threads and post a concise morning digest."
        page.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        page.grant(.postMessage, in: Self.eng, true)
        let saving = Task { await page.save() }
        let create = try await rig.asked("POST /v1/routines")
        let sent = try #require(try JSONSerialization.jsonObject(with: create.request.body ?? Data()) as? [String: Any])
        #expect(sent["slug"] as? String == "morning-triage" && sent["trigger_kind"] as? String == "manual" && sent["channel_id"] as? String == Self.ops)
        create.answer(try Wire.answer("routine-created", seq: 9))
        try await rig.asked("POST /v1/routines/\(Self.made)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 17))
        try await rig.asked("POST /v1/routines/\(Self.made)/grants").answer(try Wire.answer("routine-grant-post-message", seq: 24))
        #expect(page.busy && page.holds, "a save on its way holds the page")
        await saving.value
        #expect(page.id == Self.made && page.form?.saving == false && page.form?.changed == false)
        let shown = try #require(page.webhooks.first)
        #expect(page.busy && page.holds && !page.unsaved, "a secret not seen yet holds the page")
        #expect(shown.address == "https://sail.example.com/v1/webhooks/triggers/00000000-0000-7000-8000-000000000204")
        #expect(shown.secret.revealed == "whsec_00000000000000000000000000000001")
        #expect(shown.masked == "whsec_" + String(repeating: "•", count: 24) && !shown.masked.contains("0001"))
        #expect(FormWords.masked("sail_run_0001") == "sail_" + String(repeating: "•", count: 24))
        #expect(FormWords.masked("0123456789abcdef") == String(repeating: "•", count: 24), "a secret with no prefix is drawn as dots alone")
        #expect(FormWords.masked("0123456789abcdef_tail") == String(repeating: "•", count: 24), "what stands before a late mark is the secret, not its kind")
        page.closeWebhook(shown.id)
        #expect(page.webhooks.isEmpty && !page.holds, "closed, the secret is let go")
        try await rig.answerRead(Self.made, routine: "routine-created", seq: 25, triggers: [Self.webhook], grants: [Self.grant])
        try await rig.until { rig.store.heldAgent(Self.made)?.value != nil }
        page.heard()
        #expect(page.form?.notice == nil, "the page's own writes are no one else's change")
        #expect(page.form?.triggers.map(\.id) == ["own", "00000000-0000-7000-8000-000000000204"], "the recorded create answers its own schedule")
        page.stop()
        #expect(rig.store.heldAgent(Self.made) == nil)
    }

    @Test func anothersChangeIsToldAndThePersonsOwnEditIsKept() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: Self.read)
        page.start()
        #expect(page.state == .reading && page.form == nil)
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 2, triggers: [], grants: [])
        try await rig.until { rig.store.heldAgent(Self.read)?.value != nil }
        page.heard()
        #expect(page.state == .shown && page.form?.mayEdit == true && page.values.name == "Ops Brief")
        page.values.prompt = "Mine."
        rig.clock.advance(by: SessionStore.agentsFloor)
        rig.stream?.write(try Wire.frame("foundations-changed", id: 5) { $0["object"] = ["kind": "routine", "id": Self.read] })
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 5, triggers: [], grants: []) { $0["name"] = "Ops Digest" }
        try await rig.until { rig.store.heldAgent(Self.read)?.value?.settings.name == "Ops Digest" }
        page.heard()
        #expect(page.values.name == "Ops Digest" && page.values.prompt == "Mine." && page.unsaved && page.holds && !page.busy)
        #expect(page.form?.notice == "Someone changed this agent: its name.")
        page.stop()
    }

    @Test func aReadThatWentBeforeTheSaveWasOverIsNotTaken() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: Self.read)
        page.start()
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 2, triggers: [], grants: [])
        try await rig.until { rig.store.heldAgent(Self.read)?.value != nil }
        page.heard()
        page.values.name = "Ops Morning Triage"
        rig.clock.advance(by: SessionStore.agentsFloor)
        rig.stream?.write(try Wire.frame("foundations-changed", id: 5) { $0["object"] = ["kind": "routine", "id": Self.read] })
        let stale = try await rig.asked("GET /v1/routines/\(Self.read)")
        let saving = Task { await page.save() }
        try await rig.asked("PUT /v1/routines/\(Self.read)").answer(try Wire.answer("routine-get", seq: 6) { $0["name"] = "Ops Morning Triage" })
        await saving.value
        stale.answer(try Wire.answer("routine-get", seq: 5))
        try await rig.asked("GET /v1/routines/\(Self.read)/triggers").answer(try Wire.answer("routine-triggers", seq: 5) { $0["triggers"] = [Any]() })
        try await rig.asked("GET /v1/routines/\(Self.read)/grants").answer(try Wire.answer("routine-grants", seq: 5) { $0["grants"] = [Any]() })
        try await rig.until { rig.store.heldAgentRead(Self.read) == 2 }
        page.heard()
        #expect(page.values.name == "Ops Morning Triage" && page.form?.notice == nil, "a read the save overtook is not taken")
        await rig.floorWaited()
        rig.clock.advance(by: SessionStore.agentsFloor)
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 7, triggers: [], grants: []) { $0["name"] = "Ops Morning Triage" }
        try await rig.until { rig.store.heldAgentRead(Self.read) == 3 }
        page.heard()
        #expect(page.values.name == "Ops Morning Triage" && page.form?.notice == nil && page.form?.changed == false)
        page.stop()
    }

    @Test func deleteGoesOnceTheServerTookItAndSaysItsRefusalOtherwise() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: Self.read)
        page.start()
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 2, triggers: [], grants: [])
        try await rig.until { rig.store.heldAgent(Self.read)?.value != nil }
        page.heard()
        let refused = Task { await page.delete() }
        try await rig.asked("DELETE /v1/routines/\(Self.read)").answer(try Wire.answer("refusal-routine-not-owner", seq: 0))
        await refused.value
        #expect(page.deleteRefusal == "Only the agent owner or an admin may manage this agent." && !page.deleted && !page.deleting)
        let deleting = Task { await page.delete() }
        try await rig.asked("DELETE /v1/routines/\(Self.read)").answer(HTTPResponse(status: 204, headers: ["seq": "8"], body: Data()))
        await deleting.value
        #expect(page.deleted && page.deleteRefusal == nil)
        page.stop()
    }

    @Test func anAgentThatCannotBeReadSaysWhyAndTryAgainReadsIt() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: Self.read)
        page.start()
        try await rig.asked("GET /v1/routines/\(Self.read)").answer(try Wire.answer("refusal-routine-not-owner", seq: 0))
        try await rig.until { rig.store.heldAgent(Self.read)?.failure != nil }
        page.heard()
        #expect(page.state == .failed("Only the agent owner or an admin may manage this agent.", mayTryAgain: true))
        rig.clock.advance(by: SessionStore.agentsFloor)
        page.tryAgain()
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 3, triggers: [], grants: [])
        try await rig.until { rig.store.heldAgent(Self.read)?.value != nil }
        page.heard()
        #expect(page.state == .shown)
        #expect(page.address(of: "t9") == "https://sail.example.com/v1/webhooks/triggers/t9")
        #expect(page.address(of: "", own: true) == "https://sail.example.com/v1/webhooks/routines/\(Self.read)")
        page.stop()
    }

    @Test func twoWebhooksMadeInOneSaveAreShownOneAfterTheOtherAndWithNoAddressStill() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: nil, server: nil)
        filled(page)
        page.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        page.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        let saving = Task { await page.save() }
        try await rig.asked("POST /v1/routines").answer(try Wire.answer("routine-created", seq: 9))
        try await rig.asked("POST /v1/routines/\(Self.made)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 17))
        try await rig.asked("POST /v1/routines/\(Self.made)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 18) { body in
            body["id"] = "00000000-0000-7000-8000-000000000214"
            body["webhook_secret"] = "whsec_00000000000000000000000000000002"
        })
        await saving.value
        #expect(page.webhooks.map(\.id) == ["00000000-0000-7000-8000-000000000204", "00000000-0000-7000-8000-000000000214"])
        #expect(page.webhooks.map(\.address) == [nil, nil], "with no server address the secret is still shown")
        page.closeWebhook("00000000-0000-7000-8000-000000000214")
        page.closeWebhook("00000000-0000-7000-8000-000000000214")
        #expect(page.webhooks.map(\.id) == ["00000000-0000-7000-8000-000000000204"], "closing one never skips the other")
        page.stop()
    }

    @Test func aSaveThatLandsAfterThePageWentKeepsItsSecretAndHoldsNothing() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: nil)
        filled(page)
        try await rig.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents", seq: 1))
        page.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        let saving = Task { await page.save() }
        let create = try await rig.asked("POST /v1/routines")
        page.stop()
        create.answer(try Wire.answer("routine-created", seq: 9))
        try await rig.asked("POST /v1/routines/\(Self.made)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 17))
        await saving.value
        #expect(page.webhooks.map(\.secret.revealed) == ["whsec_00000000000000000000000000000001"], "a secret made after the page went is kept for its sheet")
        #expect(rig.store.heldAgent(Self.made) == nil, "the save takes no hold once the page went")
        rig.clock.advance(by: SessionStore.agentsFloor)
        rig.stream?.write(try Wire.frame("foundations-changed", id: 30) { $0["object"] = ["kind": "routine", "id": Self.made] })
        try await rig.until { rig.store.cursor == Cursor(30) }
        rig.clock.advance(by: SessionStore.agentsFloor)
        try await rig.until { rig.store.running == 1 }
        #expect(rig.desk.asked.count == 0, "nothing reads the agent for a page that went")
    }

    @Test func aCreateWhoseAnswerWasLostTakesTheAgentItMadeWhenTheRetryFindsItsSlugTaken() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: nil, opened: .distantPast)
        filled(page)
        let first = Task { await page.save() }
        try await rig.asked("POST /v1/routines").reply(.failure(.unreachable("The network connection was lost.")))
        await first.value
        #expect(page.form?.createUnconfirmed == "morning-triage" && page.id == nil)
        let again = Task { await page.save() }
        try await rig.asked("POST /v1/routines").answer(try Wire.answer("refusal-routine-slug-taken", seq: 0))
        try await rig.asked("GET /v1/routines/morning-triage").answer(try Wire.answer("routine-get", seq: 10) { $0["id"] = Self.made })
        await again.value
        #expect(page.id == Self.made && page.form?.refusals.isEmpty == true && page.form?.createUnconfirmed == nil)
        page.stop()
    }

    @Test func aSlugTakenBySomethingOlderStandsUnderTheName() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: nil, opened: Date(timeIntervalSince1970: 1_900_000_000))
        filled(page)
        let first = Task { await page.save() }
        try await rig.asked("POST /v1/routines").reply(.failure(.unreachable("The network connection was lost.")))
        await first.value
        let again = Task { await page.save() }
        try await rig.asked("POST /v1/routines").answer(try Wire.answer("refusal-routine-slug-taken", seq: 0))
        try await rig.asked("GET /v1/routines/morning-triage").answer(try Wire.answer("routine-get", seq: 10))
        await again.value
        #expect(page.id == nil && page.form?.refusals[.name] == FieldProblem("Agent slug 'morning-triage' already exists.", remedy: "Try 'morning-triage-2'."), "made before this page opened: not this page's")
        page.stop()
    }

    @Test func deleteWaitsForASaveOnItsWay() async throws {
        let rig = Rig()
        try await rig.launch()
        let page = editor(rig, agent: Self.read)
        page.start()
        try await rig.answerRead(Self.read, routine: "routine-get", seq: 2, triggers: [], grants: [])
        try await rig.until { rig.store.heldAgent(Self.read)?.value != nil }
        page.heard()
        page.values.name = "Ops Digest"
        let saving = Task { await page.save() }
        let change = try await rig.asked("PUT /v1/routines/\(Self.read)")
        await page.delete()
        #expect(!page.deleting && !page.deleted, "no delete while a save is on its way")
        change.answer(try Wire.answer("routine-get", seq: 3) { $0["name"] = "Ops Digest" })
        await saving.value
        #expect(page.form?.base.name == "Ops Digest" && !page.deleted)
        page.stop()
    }
}
