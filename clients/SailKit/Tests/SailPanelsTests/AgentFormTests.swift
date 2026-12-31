import Foundation
import SailAPI
@testable import SailPanels
import SailSession
import Testing

/// A company agent's edit page as a value: what may be saved and by whom, what a save sends and in what order, where each answer and
/// refusal lands, and another person's change read while it is open.
@Suite struct AgentFormTests {
    static let deals = "00000000-0000-7000-8000-000000000301", sales = "00000000-0000-7000-8000-000000000302"
    static let ada = "fde_00000000000000000000000000000001", bob = "fde_00000000000000000000000000000002"
    static let names = [deals: "deals", sales: "sales"]
    static let instant = Date(timeIntervalSince1970: 1_800_000_000)

    static func settings(
        name: String = "Deal Desk", trigger: Routine.Trigger = .manual, cron: String? = nil, prompt: String = "Move every renewal.", budget: Int? = 400,
        updated: Date = instant
    ) -> RoutineSettings {
        RoutineSettings(
            id: "r1", slug: "deal-desk", name: name, channelID: deals, ownerID: ada, trigger: .known(trigger), schedule: cron, timezone: cron == nil ? nil : "UTC",
            prompt: prompt, agent: "claude-code", threadMode: .known(.newThread), approvalPolicy: .known(.askOutbound), budgetCents: budget, enabled: true,
            updatedAt: updated
        )
    }

    static func trigger(_ id: String, kind: RoutineTrigger.Kind, cron: String? = nil, event: RoutineTrigger.Event? = nil, enabled: Bool = true) -> RoutineTrigger {
        RoutineTrigger(
            id: id, routineID: "r1", kind: .known(kind), enabled: enabled, scheduleCron: cron, timezone: cron == nil ? nil : "UTC",
            eventType: event.map { .known($0) }, eventChannelID: event == nil ? nil : deals, createdAt: instant, updatedAt: instant
        )
    }

    static func grant(_ id: String, _ action: RoutineGrant.Action, in channel: String) -> RoutineGrant {
        RoutineGrant(id: id, routineID: "r1", channelID: channel, channelName: names[channel], action: .known(action))
    }

    static func held(_ settings: RoutineSettings = settings(), triggers: [RoutineTrigger] = [], grants: [RoutineGrant] = []) -> AgentHeld {
        AgentHeld(settings: settings, triggers: triggers, grants: grants)
    }

    static func edit(_ held: AgentHeld = held(), me: String = ada, admin: Bool = false) -> AgentForm {
        AgentForm(held, me: me, admin: admin, writes: true, zone: "America/Chicago", channels: names)
    }

    static func fresh() -> AgentForm {
        AgentForm(writes: true, channel: nil, agent: "claude-code", zone: "America/Chicago", channels: names)
    }

    static func filled() -> AgentForm {
        var form = fresh()
        form.values.name = "Deal Desk"
        form.values.channelID = deals
        form.values.prompt = "Move every renewal."
        return form
    }

    /// A save begun, which must begin.
    static func saving(_ form: inout AgentForm) throws {
        let began = form.save()
        try #require(began)
    }

    /// The next write a save sends, which must be one.
    static func ask(_ form: inout AgentForm) throws -> AgentAsk {
        let next = form.next()
        return try #require(next)
    }

    static func refusal(_ code: ErrorCode, _ message: String) -> SailError {
        .refused(Refusal(code: .known(code), message: message))
    }

    // MARK: What may be saved

    @Test func aSlugIsTheNamesLettersAndDigitsJoinedByOneHyphen() {
        #expect(AgentValues.slug(of: "Morning Triage") == "morning-triage")
        #expect(AgentValues.slug(of: "  Deal -- Desk 2!  ") == "deal-desk-2")
        #expect(AgentValues.slug(of: "Café Bot") == "cafe-bot")
        #expect(AgentValues.slug(of: "Équipe Ventes") == "equipe-ventes")
        #expect(AgentValues.slug(of: "!!!") == nil)
    }

    @Test func aNewAgentNeedsANameAHomeAndWhatItIsAskedBeforeItSaves() {
        var form = Self.fresh()
        #expect(form.problems == [.name: AgentFormWords.nameNeeded, .channel: AgentFormWords.homeNeeded, .prompt: AgentFormWords.promptNeeded])
        let began = form.save()
        #expect(!form.saves && !began)
        form.values.name = "!!!"
        #expect(form.problems[.name] == AgentFormWords.slugNeeded)
        form = Self.filled()
        #expect(form.problems.isEmpty && form.saves && form.changed)
    }

    @Test func instructionsAndAModelPastTheirLimitsAreSaidBeforeTheyAreSent() {
        var form = Self.filled()
        form.values.instructions = String(repeating: "a", count: AgentValues.mostInstructions + 1)
        form.values.model = String(repeating: "m", count: AgentValues.mostModel + 1)
        #expect(form.problems == [.instructions: AgentFormWords.instructionsTooLong, .model: AgentFormWords.modelTooLong])
        #expect(!form.saves)
    }

    @Test func onlyItsOwnerOrAnAdminWhoWritesMayEditIt() {
        #expect(Self.edit(me: Self.ada).mayEdit)
        #expect(!Self.edit(me: Self.bob).mayEdit)
        #expect(Self.edit(me: Self.bob, admin: true).mayEdit)
        let viewer = AgentForm(Self.held(), me: Self.ada, admin: true, writes: false, zone: "UTC", channels: [:])
        #expect(!viewer.mayEdit && !viewer.saves)
        #expect(!AgentForm(writes: false, channel: Self.deals, agent: nil, zone: "UTC", channels: [:]).mayEdit)
    }

    @Test func anAgentOpenedUnchangedHasNothingToSave() {
        var form = Self.edit()
        #expect(!form.changed && !form.saves)
        form.values.name = "Deal Desk"
        #expect(!form.changed)
        form.values.name = "Deals"
        #expect(form.changed && form.saves && form.changedFields == [.name])
    }

    // MARK: A new agent's save

    @Test func aNewAgentIsOneCreateThenItsTriggersThenItsGrantsInOrder() throws {
        var form = Self.filled()
        form.values.instructions = "You keep every renewal moving."
        var weekly = TriggerDraft(kind: .schedule, zone: "America/Chicago", channel: nil)
        weekly.preset = .weekdays
        form.add(weekly)
        form.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        form.grant(.knowledgeRead, in: Self.sales, true)
        try Self.saving(&form)
        let create = try Self.ask(&form)
        var expected = RoutineFields()
        expected.slug = "deal-desk"
        expected.name = "Deal Desk"
        expected.channelID = Self.deals
        expected.trigger = .manual
        expected.prompt = "Move every renewal."
        expected.approvalPolicy = .askOutbound
        expected.dailyBudgetCents = 0
        expected.threadMode = .newThread
        expected.runtimeKind = .harness
        expected.silentOnNoop = false
        expected.agent = "claude-code"
        expected.instructions = "You keep every renewal moving."
        #expect(create == .create(expected))
        #expect(form.routineBusy)
        #expect(form.values.name == "Deal Desk")
        form.values.name = "Changed while saving"
        #expect(form.values.name == "Deal Desk", "nothing changes while a save is on its way")
        form.answered(create, with: .routine(Self.settings(budget: nil)))
        #expect(form.id == "r1" && !form.routineBusy)
        let schedule = try Self.ask(&form)
        guard case let .addTrigger(row, routine, fields) = schedule else { Issue.record("not a trigger: \(schedule)"); return }
        #expect(routine == "r1" && fields.kind == .schedule && fields.schedule == "0 9 * * 1-5" && fields.timezone == "America/Chicago")
        #expect(form.triggers.first?.busy == true)
        form.answered(schedule, with: .trigger(Self.trigger("t1", kind: .schedule, cron: "0 9 * * 1-5")))
        #expect(form.triggers.map(\.id).first == "t1" && row.hasPrefix("new-"))
        let hook = try Self.ask(&form)
        form.answered(hook, with: .trigger(Self.trigger("t2", kind: .webhook)))
        let grant = try Self.ask(&form)
        #expect(grant == .grant(row: "knowledge_read:" + Self.sales, routine: "r1", action: .knowledgeRead, channel: Self.sales))
        form.answered(grant, with: .grant(Self.grant("g1", .knowledgeRead, in: Self.sales)))
        let last = form.next()
        #expect(last == nil)
        #expect(!form.saving && !form.changed && form.triggers.map(\.id) == ["t1", "t2"] && form.grants.map(\.grantID) == ["g1"])
    }

    @Test func aCreateRefusedMakesNothingAndSaysItOnItsField() throws {
        var form = Self.filled()
        form.add(TriggerDraft(kind: .manual, zone: "UTC", channel: nil))
        try Self.saving(&form)
        let create = try Self.ask(&form)
        form.refused(create, Self.refusal(.conflict, "Routine slug 'deal-desk' already exists."))
        let last = form.next()
        #expect(last == nil, "a create refused stops the save: nothing else can be sent")
        #expect(form.id == nil && form.refusals == [.name: FieldProblem("Routine slug 'deal-desk' already exists.")] && form.triggers.count == 1)
        form.values.name = "Deal Desk 2"
        #expect(form.refusals.isEmpty, "typed again, the refusal goes")
    }

    @Test func aChannelNotFoundOnACreateIsTheHomeChannelsAndABudgetsRefusalTheBudgets() {
        #expect(AgentForm.field(of: Self.refusal(.notFound, "Channel not found."), creating: true) == .channel)
        #expect(AgentForm.field(of: Self.refusal(.notFound, "Channel not found."), creating: false) == nil)
        #expect(AgentForm.field(of: Self.refusal(.invalidRequest, "budget_cents must be between 0 and 100000000."), creating: true) == .budget)
        #expect(AgentForm.field(of: Self.refusal(.invalidRequest, "daily_budget_cents must be between 0 and 100000000."), creating: true) == .dailyBudget)
        #expect(AgentForm.field(of: Self.refusal(.forbidden, "Only the routine owner or an admin may manage this routine."), creating: false) == nil)
        let named = SailError.refused(Refusal(code: .known(.invalidRequest), message: "Bad.", fieldErrors: [FieldError(field: "precheck_command", message: "Bad.")]))
        #expect(AgentForm.field(of: named, creating: false) == .precheck)
        #expect(AgentForm.field(of: .unreachable("offline"), creating: true) == nil)
    }

    @Test func onceMadeARefusedTriggerKeepsWhatWasSavedAndIsSavedAgainAlone() throws {
        var form = Self.filled()
        var custom = TriggerDraft(kind: .schedule, zone: "UTC", channel: nil)
        custom.preset = .custom
        custom.cron = "99 99 * * *"
        form.add(custom)
        form.grant(.postMessage, in: Self.sales, true)
        try Self.saving(&form)
        form.answered(try Self.ask(&form), with: .routine(Self.settings()))
        let trigger = try Self.ask(&form)
        form.refused(trigger, Self.refusal(.invalidRequest, "Value 99 out of range [0, 59] in cron minute field."))
        let grant = try Self.ask(&form)
        form.answered(grant, with: .grant(Self.grant("g1", .postMessage, in: Self.sales)))
        let last = form.next()
        #expect(last == nil)
        #expect(form.id == "r1" && form.changed && form.saves)
        #expect(form.triggers.map(\.refusal) == [FieldProblem("Value 99 out of range [0, 59] in cron minute field.")])
        try Self.saving(&form)
        guard case .addTrigger? = form.next() else { Issue.record("the trigger is sent again"); return }
    }

    // MARK: An agent's changes

    @Test func aChangeSendsOnlyWhatThePersonChanged() throws {
        var form = Self.edit()
        form.values.name = "Deals"
        form.values.precheck = "test -s /tmp/q"
        try Self.saving(&form)
        var expected = RoutineFields()
        expected.name = "Deals"
        expected.precheckCommand = "test -s /tmp/q"
        let last = form.next()
        #expect(last == .change(routine: "r1", expected))
    }

    @Test func aClearedModelOrCheckIsSentEmptyWhichClearsIt() throws {
        var settings = Self.settings()
        settings = RoutineSettings(
            id: settings.id, slug: settings.slug, name: settings.name, channelID: settings.channelID, ownerID: Self.ada, trigger: settings.trigger,
            prompt: settings.prompt, enabled: true, model: "claude-opus-4-6", precheckCommand: "true"
        )
        var form = Self.edit(Self.held(settings))
        form.values.model = ""
        form.values.precheck = ""
        try Self.saving(&form)
        guard case let .change(_, fields)? = form.next() else { Issue.record("no change"); return }
        #expect(fields.model == "" && fields.precheckCommand == "" && fields.name == nil)
    }

    @Test func theRoutinesOwnScheduleIsChangedOrTakenOffOnTheRoutineItself() throws {
        let held = Self.held(Self.settings(trigger: .schedule, cron: "30 8 * * 1-5"))
        var form = Self.edit(held)
        let own = try #require(form.triggers.first)
        #expect(own.origin == .own && own.draft.preset == .weekdays && own.draft.hour == 8 && own.draft.minute == 30)
        var later = own.draft
        later.hour = 9
        form.change(trigger: own.id, to: later)
        try Self.saving(&form)
        guard case let .change(_, fields)? = form.next() else { Issue.record("no change"); return }
        #expect(fields.schedule == "30 9 * * 1-5" && fields.timezone == nil && fields.trigger == nil)
        var gone = Self.edit(held)
        gone.delete(trigger: AgentForm.ownID)
        try Self.saving(&gone)
        guard case let .change(_, off)? = gone.next() else { Issue.record("no change"); return }
        #expect(off.trigger == .manual)
        gone.answered(.change(routine: "r1", off), with: .routine(Self.settings()))
        #expect(gone.triggers.isEmpty && gone.next() == nil)
    }

    @Test func aRuleChangedSendsWhatChangedAndOneDeletedGoesOnceAnswered() throws {
        let held = Self.held(triggers: [Self.trigger("t1", kind: .schedule, cron: "0 17 * * 5"), Self.trigger("t2", kind: .manual)])
        var form = Self.edit(held)
        form.turn(trigger: "t1", on: false)
        form.delete(trigger: "t2")
        try Self.saving(&form)
        let off = try Self.ask(&form)
        var expected = TriggerFields()
        expected.enabled = false
        #expect(off == .changeTrigger(row: "t1", trigger: "t1", routine: "r1", expected))
        form.answered(off, with: .trigger(Self.trigger("t1", kind: .schedule, cron: "0 17 * * 5", enabled: false)))
        let delete = try Self.ask(&form)
        #expect(delete == .deleteTrigger(row: "t2", trigger: "t2", routine: "r1"))
        #expect(form.triggers.last?.busy == true)
        form.answered(delete, with: .gone)
        let last = form.next()
        #expect(last == nil && form.triggers.map(\.id) == ["t1"] && form.triggers.first?.draft.enabled == false && !form.changed)
    }

    @Test func aTriggerAddedAndDeletedBeforeASaveIsNeverSent() {
        var form = Self.edit()
        form.add(TriggerDraft(kind: .manual, zone: "UTC", channel: nil))
        #expect(form.changed)
        form.delete(trigger: "new-1")
        #expect(!form.changed && form.triggers.isEmpty)
    }

    @Test func aTriggersKindNeverChangesAndTheOwnScheduleIsNeverTurnedOff() throws {
        let held = Self.held(Self.settings(trigger: .schedule, cron: "0 9 * * *"), triggers: [Self.trigger("t1", kind: .manual)])
        var form = Self.edit(held)
        form.change(trigger: "t1", to: TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        form.turn(trigger: AgentForm.ownID, on: false)
        #expect(!form.changed)
    }

    @Test func aGrantIsAddedAndTakenOffEachItsOwnWrite() throws {
        let held = Self.held(grants: [Self.grant("g1", .postMessage, in: Self.sales)])
        var form = Self.edit(held)
        #expect(form.granted(.postMessage).map(\.channelID) == [Self.sales])
        form.grant(.postMessage, in: Self.sales, false)
        form.grant(.knowledgeRead, in: Self.deals, true)
        #expect(form.granted(.postMessage).isEmpty && form.changed)
        try Self.saving(&form)
        let revoke = try Self.ask(&form)
        #expect(revoke == .revoke(row: "post_message:" + Self.sales, grant: "g1", routine: "r1"))
        form.refused(revoke, Self.refusal(.notFound, "Grant not found."))
        let add = try Self.ask(&form)
        form.refused(add, Self.refusal(.forbidden, "You must be an active member of the target channel to grant access."))
        let last = form.next()
        #expect(last == nil)
        #expect(form.grants.map(\.refusal) == [FieldProblem("Grant not found."), FieldProblem("You must be an active member of the target channel to grant access.")])
        form.grant(.knowledgeRead, in: Self.deals, false)
        #expect(form.grants.map(\.id) == ["post_message:" + Self.sales], "a grant never made and unwanted just goes")
    }

    // MARK: Another person's change

    @Test func anothersChangeIsReadIntoWhatThePersonLeftAndSaidWithWhatChanged() {
        var form = Self.edit()
        form.values.prompt = "Mine."
        form.reread(Self.held(Self.settings(name: "Renewals", prompt: "Theirs.", budget: 900)))
        #expect(form.values.name == "Renewals" && form.values.budgetCents == 900, "what the person left takes theirs")
        #expect(form.values.prompt == "Mine.", "what the person changed is kept")
        #expect(form.changedFields == [.prompt])
        #expect(form.notice == "Someone changed this agent: its name, what it is asked each run and a run's budget.")
        form.letGoNotice()
        #expect(form.notice == nil)
    }

    @Test func aReadThatSaysWhatThePageShowsSaysNothing() {
        var form = Self.edit()
        form.reread(Self.held())
        #expect(form.notice == nil && !form.changed)
    }

    @Test func anothersTriggersAndGrantsFollowTheServerAndThePersonsPendingOnesAreKept() {
        let held = Self.held(triggers: [Self.trigger("t1", kind: .manual), Self.trigger("t2", kind: .webhook)])
        var form = Self.edit(held)
        form.add(TriggerDraft(kind: .manual, zone: "UTC", channel: nil))
        form.turn(trigger: "t2", on: false)
        form.grant(.postMessage, in: Self.sales, true)
        let read = Self.held(triggers: [Self.trigger("t2", kind: .webhook), Self.trigger("t3", kind: .event, event: .threadAdded)], grants: [Self.grant("g9", .knowledgeRead, in: Self.deals)])
        form.reread(read)
        #expect(form.triggers.map(\.id) == ["t2", "t3", "new-1"])
        #expect(form.triggers.first?.draft.enabled == false, "the person's own change is kept")
        #expect(form.grants.map(\.id) == ["knowledge_read:" + Self.deals, "post_message:" + Self.sales])
        #expect(form.notice == "Someone changed this agent: its triggers and what it may do.")
    }

    @Test func nothingIsReadInWhileASaveIsOnItsWay() throws {
        var form = Self.edit()
        form.values.name = "Deals"
        try Self.saving(&form)
        _ = try Self.ask(&form)
        form.reread(Self.held(Self.settings(prompt: "Theirs.")))
        #expect(form.values.prompt == "Move every renewal." && form.notice == nil)
    }

    @Test func aSavesAnswerIsTakenAsTheServersValues() throws {
        var form = Self.edit()
        form.values.name = "Deals"
        try Self.saving(&form)
        let change = try Self.ask(&form)
        form.answered(change, with: .routine(Self.settings(name: "Deals")))
        let last = form.next()
        #expect(last == nil && !form.changed && form.base.name == "Deals")
        form.refused(.change(routine: "r1", RoutineFields()), Self.refusal(.forbidden, "Only the routine owner or an admin may manage this routine."))
        #expect(form.refusal == FieldProblem("Only the routine owner or an admin may manage this routine."))
    }

    // MARK: Answers that never came

    @Test func aCreateWhoseAnswerWasLostIsSentAgainUnderItsSlug() throws {
        var form = Self.filled()
        try Self.saving(&form)
        let create = try Self.ask(&form)
        form.refused(create, .unreachable("The network connection was lost."))
        let over = form.next()
        #expect(over == nil && !form.saving)
        #expect(form.createUnconfirmed == "deal-desk" && form.refusal == FieldProblem(AgentFormWords.createNotKnown) && form.refusals.isEmpty)
        form.values.name = "Renewals"
        try Self.saving(&form)
        guard case let .create(fields) = try Self.ask(&form) else { Issue.record("no create"); return }
        #expect(fields.slug == "deal-desk" && fields.name == "Renewals", "sent again under the slug it may have been made by")
        form.answered(.create(fields), with: .routine(Self.settings()))
        #expect(form.createUnconfirmed == nil && form.id == "r1")
        var refused = Self.filled()
        try Self.saving(&refused)
        refused.refused(try Self.ask(&refused), Self.refusal(.conflict, "Routine slug 'deal-desk' already exists."))
        #expect(refused.createUnconfirmed == nil && refused.refusals[.name] != nil, "a refusal is proof nothing was made")
    }

    @Test func aTriggerWhoseAnswerWasLostWaitsForTheReadAndIsTakenAsMadeWhereItIs() throws {
        var form = Self.edit()
        form.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        form.add(TriggerDraft(kind: .manual, zone: "UTC", channel: nil))
        try Self.saving(&form)
        let hook = try Self.ask(&form)
        form.refused(hook, .unreachable("The network connection was lost."))
        let manual = try Self.ask(&form)
        form.refused(manual, .unreachable("The network connection was lost."))
        let last = form.next()
        #expect(last == nil && form.triggers.map(\.unconfirmed) == [true, true])
        let shown = try #require(form.triggers.first)
        #expect(form.line(shown, calendar: Calendar(identifier: .gregorian), now: Self.instant).detail == AgentFormWords.notKnownSaved)
        try Self.saving(&form)
        let waits = form.next()
        #expect(waits == nil, "not sent again before the agent is read: it may be made")
        form.reread(Self.held(triggers: [Self.trigger("t9", kind: .webhook)]))
        #expect(form.triggers.map(\.id) == ["t9", "new-2"] && form.notice == nil, "the webhook found is the create's, no one else's change")
        let adopted = try #require(form.triggers.first)
        #expect(adopted.secretLost && !adopted.pending)
        #expect(form.line(adopted, calendar: Calendar(identifier: .gregorian), now: Self.instant).detail == AgentFormWords.secretLost)
        try Self.saving(&form)
        guard case let .addTrigger(row, _, fields)? = form.next() else { Issue.record("the one not found is sent again"); return }
        #expect(row == "new-2" && fields.kind == .manual)
    }

    @Test func aTriggerNotSavedYetSaysSoOnAnAgentThatExists() throws {
        var form = Self.edit(Self.held(triggers: [Self.trigger("t1", kind: .manual)]))
        form.add(TriggerDraft(kind: .webhook, zone: "UTC", channel: nil))
        form.turn(trigger: "t1", on: false)
        let calendar = Calendar(identifier: .gregorian)
        #expect(form.triggers.map { form.line($0, calendar: calendar, now: Self.instant).detail } == ["Off · Not saved yet", "Not saved yet"])
        var fresh = Self.filled()
        fresh.add(TriggerDraft(kind: .manual, zone: "UTC", channel: nil))
        let row = try #require(fresh.triggers.first)
        #expect(fresh.line(row, calendar: calendar, now: Self.instant).detail == nil, "on a new agent everything is unsaved: nothing said")
    }
}
