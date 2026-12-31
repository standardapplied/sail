import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// A company agent's form in Configure, over a store on the recorded wire: who is offered it; a new agent made from it and its page
/// shown next; a refusal said where it is about; a webhook a save made shown once before the form is done; an agent edited while
/// someone else changes it; a trigger entered in place, turned and deleted, asked first; the agent deleted, asked first; and no
/// answer that comes after another sign-in, or while its page is away, acted on.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureAgentEditTests {
    typealias Bench = ConfigureTests.Bench

    private static let made = "00000000-0000-7000-8000-000000000200", held = "00000000-0000-7000-8000-000000000146"
    private static let acme = "00000000-0000-7000-8000-000000000085", beta = "00000000-0000-7000-8000-000000000090"
    private static let schedule = "00000000-0000-7000-8000-000000000202", webhook = "00000000-0000-7000-8000-000000000204"

    /// Configure over a bench's pages as the window wires it, the agents' form's questions held for the test to answer, and what
    /// the form said it was done with.
    @MainActor
    private final class Desk {
        let bench: Bench
        let configure = ConfigureModel(defaults: Support.defaults())
        var asked: [ConfigureAsk] = []
        var answers: [@MainActor (Bool) -> Void] = []
        var done: [String?] = []

        var edit: ConfigureAgentEdit {
            bench.pages.agents.editing
        }

        init(admin: Bool = true) async throws {
            bench = try await Bench(admin: admin)
            let pages = bench.pages, configure = configure
            configure.form = { pages.form(of: $0, $1) }
            configure.onChoose = { page in pages.show(page, open: configure.opened) }
            configure.asks.shows = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
            pages.asks.shows = { [weak self] ask, answer in self?.ask(ask, answer) ?? false }
            edit.onDone = { [weak self] agent in
                self?.done.append(agent)
                configure.finish(showing: agent.map(ConfigureOpened.row))
            }
            edit.zone = "America/Chicago"
            edit.locale = Locale(identifier: "en_US")
            configure.choose(.agents)
        }

        private func ask(_ ask: ConfigureAsk, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool {
            asked.append(ask)
            answers.append(answer)
            return true
        }

        /// A new agent's form opened and filled with what it needs.
        func filled() {
            configure.open(.new)
            edit.values.name = "Morning Triage"
            edit.values.channelID = ConfigureAgentEditTests.acme
            edit.values.prompt = "Review the open threads."
        }

        /// Agent `held`'s edit form opened and read, with `triggers` and `grants`.
        func editing(triggers: [[String: Any]] = [], grants: [[String: Any]] = []) async throws {
            configure.open(.edit(ConfigureAgentEditTests.held))
            try await read(seq: 2, triggers: triggers, grants: grants)
            await bench.until { self.edit.form != nil }
        }

        func read(seq: Int, triggers: [[String: Any]] = [], grants: [[String: Any]] = [], _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
            let id = ConfigureAgentEditTests.held
            try await bench.asked("GET /v1/routines/\(id)").answer(try Wire.answer("routine-get", seq: seq, change))
            try await bench.asked("GET /v1/routines/\(id)/triggers").answer(try Wire.answer("routine-triggers", seq: seq) { $0["triggers"] = triggers })
            try await bench.asked("GET /v1/routines/\(id)/grants").answer(try Wire.answer("routine-grants", seq: seq) { $0["grants"] = grants })
        }

        func triggers() throws -> [[String: Any]] {
            let body = try JSONSerialization.jsonObject(with: try Wire.answer("routine-triggers", seq: 1).body) as? [String: Any]
            return try #require(body?["triggers"] as? [[String: Any]])
        }

        func sent(_ asked: StreamDesk.Asked) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: asked.request.body ?? Data()) as? [String: Any])
        }
    }

    /// Whoever writes in a channel of theirs is offered New agent, a viewer is not; the form says what it still needs only once
    /// asked to save; it sends one create, busy and not left meanwhile, and once made the agent's page shows and the form is let go.
    @Test func aNewAgentIsMadeFromItsFormAndItsPageShowsNext() async throws {
        let desk = try await Desk(), edit = desk.edit, configure = desk.configure
        #expect(desk.bench.pages.adds(.agents) == AgentFormWords.newAgent && ConfigurePage.agents.opens(.new) && ConfigurePage.agents.opens(.edit("a")))
        configure.open(.new)
        #expect(configure.formShown === edit && edit.form?.id == nil && edit.leaving == nil && !edit.busy && !edit.saves)
        #expect(desk.bench.pages.title(of: .agents, open: .new) == AgentFormWords.newAgent && edit.problem(.name) == nil)
        edit.submit()
        #expect(edit.saving == nil && edit.problem(.name) == FieldProblem(AgentFormWords.nameNeeded) && edit.problem(.channel) == FieldProblem(AgentFormWords.homeNeeded), "asked to save: what it needs is said")
        desk.filled()
        #expect(edit.leaving == .unsaved && edit.saves && edit.problem(.name) == nil)
        edit.submit()
        edit.submit()
        let create = try await desk.bench.asked("POST /v1/routines")
        let sent = try desk.sent(create)
        #expect(sent["slug"] as? String == "morning-triage" && sent["channel_id"] as? String == Self.acme && edit.busy && !edit.saves)
        configure.backToList()
        configure.choose(.skills)
        #expect(configure.chosen == .agents && configure.opened == .new && desk.asked.isEmpty, "not left while its write is under way")
        create.answer(try Wire.answer("routine-created", seq: 9))
        await edit.saving?.value
        #expect(desk.done == [Self.made] && configure.opened == .row(Self.made) && edit.editor == nil && desk.asked.isEmpty)
        #expect(desk.bench.lines.filter { $0 == "POST /v1/routines" }.count == 1, "sent once")
        #expect(desk.bench.pages.shown?.open == .row(Self.made) && desk.bench.pages.agents.page == Self.made)
        let viewer = try await Desk(admin: false)
        #expect(viewer.bench.pages.adds(.agents) == nil)
        viewer.configure.open(.new)
        viewer.edit.values.name = "Mine"
        viewer.edit.submit()
        #expect(viewer.edit.saving == nil && !viewer.edit.saves && viewer.edit.leaving == nil, "who may not write saves nothing and loses nothing")
    }

    /// A refusal that names a field stands under it, any other over the form, each in the server's words; what was typed stays
    /// and the form stays, to be sent again; retyping the field lets its refusal go. A budget that does not read is said under
    /// its field and holds the save; one that does is taken as cents, an empty spend a day as no limit.
    @Test func aRefusalStandsWhereItIsAboutAndABudgetIsReadAsTyped() async throws {
        let desk = try await Desk(), edit = desk.edit
        desk.filled()
        edit.submit()
        try await desk.bench.asked("POST /v1/routines").answer(try Wire.answer("refusal-routine-slug-taken", seq: 0))
        await edit.saving?.value
        #expect(edit.problem(.name) == FieldProblem("Agent slug 'morning-triage' already exists.", remedy: "Try 'morning-triage-2'.") && edit.form?.refusal == nil && desk.done.isEmpty)
        #expect(desk.configure.opened == .new && edit.values.name == "Morning Triage" && edit.leaving == .unsaved && !edit.busy)
        edit.values.name = "Morning Triage 2"
        #expect(edit.problem(.name) == nil && edit.saves)
        edit.submit()
        try await desk.bench.asked("POST /v1/routines").answer(try Wire.answer("refusal-routine-not-owner", seq: 0))
        await edit.saving?.value
        #expect(edit.form?.refusal == FieldProblem("Only the agent owner or an admin may manage this agent.") && edit.problem(.name) == nil && desk.done.isEmpty)
        edit.type(.daily, "abc")
        #expect(edit.amount(.daily) == "abc" && edit.amountProblem(.daily) == FieldProblem(AgentFormWords.notAnAmount) && !edit.saves && edit.values.dailyBudgetCents == 0)
        edit.submit()
        #expect(edit.saving == nil, "a budget that does not read holds the save")
        edit.type(.daily, "12.50")
        edit.type(.run, "4")
        #expect(edit.values.dailyBudgetCents == 1250 && edit.values.budgetCents == 400 && edit.amountProblem(.daily) == nil && edit.saves)
        edit.type(.daily, "")
        edit.type(.run, "")
        #expect(edit.values.dailyBudgetCents == 0 && edit.values.budgetCents == nil && edit.amount(.daily).isEmpty)
    }

    /// A webhook entered in place is the form's until it is saved; the save makes the agent, then the webhook, whose secret shows
    /// once before anything else: no key saves again, leaving asks in the secret's words, and only Done lets it go and ends the form.
    @Test func aWebhookASaveMadeIsShownOnceBeforeTheFormIsDone() async throws {
        let desk = try await Desk(), edit = desk.edit, configure = desk.configure
        edit.server = { URL(string: "https://sail.example.com/") }
        desk.filled()
        edit.enter(trigger: nil)
        #expect(edit.entry?.draft.kind == .schedule && edit.entry?.draft.zone == "America/Chicago" && edit.entry?.draft.channelID == Self.acme)
        edit.pick(.webhook)
        #expect(edit.entry?.draft.kind == .webhook && edit.form?.triggers.isEmpty == true)
        edit.submit()
        #expect(edit.entry == nil && edit.form?.triggers.map(\.draft.kind) == [.webhook], "Save takes the trigger being entered first")
        try await desk.bench.asked("POST /v1/routines").answer(try Wire.answer("routine-created", seq: 9))
        try await desk.bench.asked("POST /v1/routines/\(Self.made)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 17))
        await edit.saving?.value
        let shown = try #require(edit.webhook)
        #expect(shown.address == "https://sail.example.com/v1/webhooks/triggers/\(Self.webhook)" && shown.secret.revealed == "whsec_00000000000000000000000000000001")
        #expect(desk.done.isEmpty && configure.opened == .new && edit.leaving == AgentFormWords.secretLeave && !edit.saves)
        edit.submit()
        #expect(edit.saving == nil && edit.webhook != nil, "no key that presses a form's primary lets the secret go")
        configure.backToList()
        #expect(desk.asked == [ConfigureAsk(AgentFormWords.secretLeave)] && configure.opened == .new && edit.webhook != nil, "leaving would lose the secret: asked first")
        edit.doneWithWebhook()
        #expect(desk.done == [Self.made] && configure.opened == .row(Self.made) && edit.editor == nil && edit.webhook == nil)
    }

    /// An agent's form is read as it opens, held while another person's change is read (nothing of it is cleared meanwhile): their
    /// change is taken and said, the person's own edit kept; Save sends what the person changed alone, and the agent's page shows.
    @Test func anAgentIsEditedWhileSomeoneElseChangesIt() async throws {
        let desk = try await Desk(), edit = desk.edit, configure = desk.configure
        configure.open(.edit(Self.held))
        #expect(configure.formShown === edit && edit.editor?.state == .reading && edit.form == nil && edit.leaving == nil)
        try await desk.read(seq: 2)
        await desk.bench.until { edit.form != nil }
        #expect(edit.form?.mayEdit == true && edit.values.name == "Ops Brief" && edit.amount(.run) == "2.50" && !edit.saves && edit.leaving == nil)
        edit.values.prompt = "Mine."
        desk.bench.clock.advance(by: SessionStore.agentsFloor)
        edit.editor?.tryAgain()
        let again = try await desk.bench.asked("GET /v1/routines/\(Self.held)")
        #expect(edit.form?.values.name == "Ops Brief" && edit.editor?.state == .shown, "what it shows stands until its replacement comes")
        again.answer(try Wire.answer("routine-get", seq: 5) { $0["name"] = "Ops Digest" })
        try await desk.bench.asked("GET /v1/routines/\(Self.held)/triggers").answer(try Wire.answer("routine-triggers", seq: 5) { $0["triggers"] = [Any]() })
        try await desk.bench.asked("GET /v1/routines/\(Self.held)/grants").answer(try Wire.answer("routine-grants", seq: 5) { $0["grants"] = [Any]() })
        await desk.bench.until { edit.form?.notice != nil }
        #expect(edit.values.name == "Ops Digest" && edit.values.prompt == "Mine." && edit.form?.notice == "Someone changed this agent: its name.")
        edit.submit()
        let change = try await desk.bench.asked("PUT /v1/routines/\(Self.held)")
        #expect(try desk.sent(change).keys.sorted() == ["prompt"])
        change.answer(try Wire.answer("routine-get", seq: 6) {
            $0["name"] = "Ops Digest"
            $0["prompt"] = "Mine."
        })
        await edit.saving?.value
        #expect(desk.done == [Self.held] && configure.opened == .row(Self.held) && edit.editor == nil)
        #expect(desk.bench.pages.title(of: .agents, open: .edit(Self.held)) == nil, "an agent the list does not hold has no name to say")
    }

    /// A save answered after another person signed in tells no one, shows nothing of it, and leaves the form the new person has
    /// open, and its own save under way, as they are; one answered while Configure is away is done only once its page shows again.
    @Test func aSaveAnsweredAfterAnotherSignInOrWhileItsPageIsAwayIsNotActedOn() async throws {
        let desk = try await Desk(), edit = desk.edit
        desk.filled()
        edit.enter(trigger: nil)
        edit.pick(.webhook)
        edit.submit()
        let create = try await desk.bench.asked("POST /v1/routines")
        let first = try #require(edit.saving)
        let another = try await Bench()
        desk.configure.closeOpened()
        desk.bench.pages.use(another.store)
        #expect(edit.editor == nil && !edit.busy && edit.leaving == nil)
        desk.bench.pages.show(.agents)
        desk.filled()
        edit.values.name = "Theirs"
        edit.submit()
        let second = try #require(edit.saving)
        _ = try await another.asked("POST /v1/routines")
        create.answer(try Wire.answer("routine-created", seq: 9))
        try await desk.bench.asked("POST /v1/routines/\(Self.made)/triggers").answer(try Wire.answer("routine-trigger-webhook-created", seq: 17))
        await first.value
        #expect(desk.done.isEmpty && edit.webhook == nil && edit.form?.id == nil, "another person sees no secret and no agent of the last one's")
        #expect(edit.saving == second && edit.busy && edit.values.name == "Theirs", "and their own save goes on")

        let away = try await Desk(), form = away.edit
        away.filled()
        form.submit()
        let sent = try await away.bench.asked("POST /v1/routines")
        away.bench.pages.show(nil)
        sent.answer(try Wire.answer("routine-created", seq: 9))
        await form.saving?.value
        #expect(away.done.isEmpty && form.form?.id == Self.made && away.configure.opened == .new, "its page is away: nothing moves")
        away.bench.pages.show(.agents, open: .new)
        #expect(away.done == [Self.made] && away.configure.opened == .row(Self.made))
    }

    /// A trigger is entered in place, one at a time: a time or a zone that does not read is said and holds it; taken, the form
    /// holds it until it is saved. A row is turned off in place. Delete asks first for one the server holds, and just removes one
    /// only entered here. An entry that changes something is something to lose.
    @Test func aTriggerIsEnteredInPlaceTurnedAndDeletedAskedFirst() async throws {
        let desk = try await Desk(), edit = desk.edit
        try await desk.editing(triggers: try desk.triggers())
        #expect(edit.form?.triggers.map(\.id).contains(Self.schedule) == true)
        edit.enter(trigger: Self.schedule)
        var entry = try #require(edit.entry)
        #expect(entry.time == "17:00" && entry.draft.preset == .weekly && !entry.changes && edit.leaving == nil && entry.entered == entry.draft)
        edit.enter(trigger: Self.webhook)
        #expect(edit.entry?.row == Self.schedule, "one at a time")
        entry.time = "25:00"
        entry.draft.zone = "Mars/Phobos"
        edit.entry = entry
        #expect(entry.timeProblem == AgentFormWords.notATime && entry.zoneProblem == AgentFormWords.notAZone && !edit.takeEntry() && edit.entry != nil)
        entry.time = "9:30"
        entry.draft.zone = "America/Chicago"
        edit.entry = entry
        #expect(edit.leaving == .unsaved && edit.saves, "an entry that changes something is something to lose, and Save would take it")
        #expect(edit.takeEntry() && edit.entry == nil)
        let row = try #require(edit.form?.triggers.first { $0.id == Self.schedule })
        #expect(row.draft.schedule == "30 9 * * 5" && row.pending && edit.leaving == .unsaved)
        edit.turn(trigger: Self.schedule, on: false)
        #expect(edit.form?.triggers.first { $0.id == Self.schedule }?.draft.enabled == false)
        edit.askDelete(trigger: Self.webhook)
        #expect(desk.asked == [ConfigureAsk(title: AgentFormWords.deleteTriggerAsk, body: AgentFormWords.deleteTriggerSaid, confirm: AgentFormWords.removeTrigger, weight: .destroys)])
        try #require(desk.answers.count == 1)
        desk.answers[0](false)
        #expect(edit.form?.triggers.first { $0.id == Self.webhook }?.deleting == false, "kept")
        edit.askDelete(trigger: Self.webhook)
        try #require(desk.answers.count == 2)
        desk.answers[1](true)
        #expect(edit.form?.triggers.first { $0.id == Self.webhook }?.deleting == true)
        edit.enter(trigger: Self.webhook)
        #expect(edit.entry == nil, "a trigger to be deleted is not entered")
        let count = edit.form?.triggers.count
        edit.enter(trigger: nil)
        edit.pick(.manual)
        #expect(edit.takeEntry() && edit.form?.triggers.count == count.map { $0 + 1 })
        let new = try #require(edit.form?.triggers.last)
        edit.askDelete(trigger: new.id)
        #expect(edit.form?.triggers.count == count && desk.answers.count == 2, "one only entered here just goes")
        #expect(desk.bench.lines.allSatisfy { !$0.hasPrefix("PUT") && !$0.hasPrefix("POST") && !$0.hasPrefix("DELETE") }, "nothing is sent until the form is saved")
    }

    /// Back from an agent's edit is its page, whether its form is read yet or not.
    @Test func backFromAnEditNotYetReadGoesToTheAgentsPage() async throws {
        let desk = try await Desk()
        desk.configure.open(.edit(Self.held))
        #expect(desk.edit.form == nil)
        desk.configure.back()
        #expect(desk.configure.opened == .row(Self.held))
    }

    /// The channels the agent may post in are those granted, one more chosen among the person's channels not granted yet; one
    /// taken off before it was saved just goes.
    @Test func aChannelIsGrantedFromThoseNotGrantedYet() async throws {
        let desk = try await Desk(), edit = desk.edit
        try await desk.editing()
        #expect(edit.granted(.postMessage).isEmpty && edit.grantable(.postMessage).map(\.title) == ["# acme", "# beta"])
        edit.grant(.postMessage, in: Self.beta, true)
        #expect(edit.granted(.postMessage).map(\.title) == ["# beta"] && edit.grantable(.postMessage).map(\.value) == [Self.acme])
        #expect(edit.grantable(.knowledgeRead).count == 2 && edit.leaving == .unsaved && edit.saves)
        edit.grant(.postMessage, in: Self.beta, false)
        #expect(edit.granted(.postMessage).isEmpty && edit.leaving == nil && !edit.saves)
    }

    /// Delete agent is asked first on a sheet whose purpose is to destroy; kept, nothing is sent; refused, the server's words
    /// stand and the form stays; deleted, the form is done and the list shows. One answered after another sign-in tells no one.
    @Test func anAgentIsDeletedFromItsFormAskedFirst() async throws {
        let desk = try await Desk(), edit = desk.edit, configure = desk.configure
        try await desk.editing()
        edit.askDelete()
        #expect(desk.asked == [ConfigureAsk(title: AgentFormWords.deleteAsk("Ops Brief"), body: AgentFormWords.deleteSaid, confirm: AgentFormWords.deleteAgent, weight: .destroys)])
        try #require(desk.answers.count == 1)
        desk.answers[0](false)
        #expect(edit.deleting == nil && !desk.bench.lines.contains { $0.hasPrefix("DELETE") }, "kept: nothing is sent")
        edit.askDelete()
        try #require(desk.answers.count == 2)
        desk.answers[1](true)
        let refused = try await desk.bench.asked("DELETE /v1/routines/\(Self.held)")
        #expect(edit.busy)
        edit.askDelete()
        edit.submit()
        #expect(desk.answers.count == 2 && edit.saving == nil, "one at a time")
        refused.answer(try Wire.answer("refusal-routine-not-owner", seq: 0))
        await edit.deleting?.value
        #expect(edit.editor?.deleteRefusal == "Only the agent owner or an admin may manage this agent." && desk.done.isEmpty && configure.opened == .edit(Self.held))
        edit.askDelete()
        try #require(desk.answers.count == 3)
        desk.answers[2](true)
        try await desk.bench.asked("DELETE /v1/routines/\(Self.held)").answer(HTTPResponse(status: 204, headers: ["seq": "9"], body: Data()))
        await edit.deleting?.value
        #expect(desk.done == [nil] && configure.opened == nil && edit.editor == nil)

        let other = try await Desk(), form = other.edit
        try await other.editing()
        form.askDelete()
        try #require(other.answers.count == 1)
        other.answers[0](true)
        let sent = try await other.bench.asked("DELETE /v1/routines/\(Self.held)")
        let deleting = try #require(form.deleting)
        other.bench.pages.use(SessionStore(client: SailClient(transport: StreamDesk(), token: "another")))
        sent.answer(HTTPResponse(status: 204, headers: ["seq": "9"], body: Data()))
        await deleting.value
        #expect(other.done.isEmpty && form.editor == nil && form.deleting == nil)
    }

    /// A form left with something to lose is asked first, and let go once the person says so: it opens fresh next time. A
    /// question answered after the form was left deletes nothing.
    @Test func aFormLeftIsLetGoAndAQuestionAnsweredAfterItDeletesNothing() async throws {
        let desk = try await Desk(), edit = desk.edit, configure = desk.configure
        desk.filled()
        edit.advanced = true
        configure.backToList()
        #expect(desk.asked == [ConfigureAsk(.unsaved)] && configure.opened == .new)
        try #require(desk.answers.count == 1)
        desk.answers[0](true)
        #expect(configure.opened == nil && edit.editor == nil && !edit.advanced)
        configure.open(.new)
        #expect(edit.values.name.isEmpty && edit.leaving == nil)
        configure.backToList()
        try await desk.editing(triggers: try desk.triggers())
        let first = try #require(edit.editor)
        edit.askDelete(trigger: Self.webhook)
        edit.askDelete()
        try #require(desk.answers.count == 3)
        configure.backToList()
        configure.open(.edit(Self.held))
        #expect(edit.editor !== first)
        desk.answers[1](true)
        desk.answers[2](true)
        #expect(edit.deleting == nil && edit.form?.triggers.contains { $0.deleting } != true && !desk.bench.lines.contains { $0.hasPrefix("DELETE") })
    }
}
