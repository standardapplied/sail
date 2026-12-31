import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession

/// A trigger being entered on an agent's form, in place under its row: a new one (its kind still chosen) or one of the form's
/// opened to change, its time of day as typed. What it may become is the kit's to say (``TriggerDraft``); a time or a zone that
/// does not read is said under its field, and nothing is taken until it does.
package struct TriggerEntry: Equatable, Sendable {
    /// The form's row it changes; nil for a new trigger.
    package let row: String?
    /// The row as the server holds it; nil for one it does not hold yet.
    package let saved: TriggerDraft?
    /// It is the agent's own schedule or webhook, which is never turned off, only deleted.
    package let own: Bool
    /// The row as it stood when it was opened; nil for a new trigger.
    let opened: TriggerDraft?
    package var draft: TriggerDraft
    package var time: String

    init(row: AgentTriggerRow) {
        self.row = row.id
        saved = row.saved
        own = row.origin == .own
        opened = row.draft
        draft = row.draft
        time = WallClock.typed(hour: row.draft.hour, minute: row.draft.minute)
    }

    init(new draft: TriggerDraft) {
        (row, saved, own, opened) = (nil, nil, false, nil)
        self.draft = draft
        time = WallClock.typed(hour: draft.hour, minute: draft.minute)
    }

    private var asksTime: Bool {
        draft.kind == .schedule && draft.preset.asksTime
    }

    /// Why its time of day cannot be taken; nil where it can, or none is asked.
    package var timeProblem: String? {
        asksTime && WallClock.read(time) == nil ? AgentFormWords.notATime : nil
    }

    /// Why its zone cannot be taken: the system knows no zone of that name.
    package var zoneProblem: String? {
        draft.kind == .schedule && TimeZone(identifier: draft.zone) == nil ? AgentFormWords.notAZone : nil
    }

    /// Why the kit will not take it as entered (a cron short of five fields, a stage taken off).
    package var problem: String? {
        draft.entryProblem(from: saved)
    }

    /// The trigger as entered, its time read; nil while something of it cannot be taken.
    package var entered: TriggerDraft? {
        guard timeProblem == nil, zoneProblem == nil, !draft.blocked(from: saved) else { return nil }
        var entered = draft
        if asksTime, let time = WallClock.read(time) { (entered.hour, entered.minute) = time }
        return entered
    }

    /// Taking it would change the form: it is new, or differs from the row as it was opened.
    package var changes: Bool {
        opened == nil || entered != opened
    }
}

/// A company agent's form in Configure, new or of one that exists (``AgentEditor``, the phone's, over the Mac's store): Agents › New
/// agent and an agent's Edit. It makes the editor as its page shows and lets it go when the form is left, saved or deleted; holds
/// what the kit does not (a budget as typed, the trigger being entered, whether Advanced is open); sends the save and the delete
/// once at a time, each to the editor it was asked of alone; shows a webhook a save made once, before anything else; and says when
/// the form did what it was for (``onDone``), only while its page shows. Another person's sign-in holds nothing of the last one's.
@Observable
@MainActor
package final class ConfigureAgentEdit: ConfigureForm {
    /// A budget typed as dollars.
    package enum Amount: Hashable, Sendable {
        case daily, run
    }

    /// The agent's edit page over the store; nil while no form shows, or no one is signed in.
    package private(set) var editor: AgentEditor?
    /// The trigger being entered; nil while none is.
    package var entry: TriggerEntry?
    /// Advanced is open.
    package var advanced = false
    /// The budgets as the person typed them, until they are saved.
    package private(set) var typed: [Amount: String] = [:]
    /// The person asked to save a form that may not be: what it still needs is said under its fields.
    package private(set) var tried = false
    /// The save and the delete under way, what a test awaits.
    @ObservationIgnored package private(set) var saving: Task<Void, Never>?
    @ObservationIgnored package private(set) var deleting: Task<Void, Never>?

    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    /// Where the person's server is, which a webhook's address is made from.
    @ObservationIgnored package var server: @MainActor () -> URL? = { nil }
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored package var locale = Locale.current
    /// The zone a new schedule is read in: the person's.
    @ObservationIgnored package var zone = TimeZone.current.identifier
    /// The form did what it was for: saved whole (the agent's page shows next, by its id) or the agent deleted (nil: the list).
    @ObservationIgnored var onDone: @MainActor (_ agent: String?) -> Void = { _ in }
    @ObservationIgnored private var store: SessionStore?
    /// What the editor was made for (``ConfigureOpened/new``, or an agent's edit).
    @ObservationIgnored private var target: ConfigureOpened?
    /// Its page shows now.
    @ObservationIgnored private var shown = false
    /// A save ended with nothing left to save: the form is done once nothing of it is still to be seen.
    @ObservationIgnored private var saved = false
    /// The editor held: an answer to one let go since changes nothing.
    @ObservationIgnored private let hold = ConfigureHold()
    @ObservationIgnored private let asks: ConfigureAsker

    package init(asks: ConfigureAsker = ConfigureAsker()) {
        self.asks = asks
    }

    /// The store of the person signed in, or none: the form of the last one's is let go, and an answer on its way is no one's.
    func use(_ store: SessionStore?) {
        self.store = store
        shown = false
        discard()
    }

    /// Agents shows `opened` over its list: for a form, its editor made and started, or the one it holds told what the store holds
    /// now, and done where it finished while its page was away; for anything else, its page no longer shows.
    func show(_ opened: ConfigureOpened?) {
        guard let opened, Self.isForm(opened) else { return shown = false }
        shown = true
        guard target != opened || editor == nil else {
            editor?.heard()
            return settle()
        }
        make(opened)
    }

    /// The new agent's form shown is one of `channel`'s, at home there from the start; one with something typed in it stands as it is.
    func begin(in channel: String) {
        guard shown, target == .new, leaving == nil, !busy else { return }
        make(.new, home: channel)
    }

    private func make(_ opened: ConfigureOpened, home: String? = nil) {
        discard()
        guard let store else { return }
        let made = AgentEditor(store: store, agent: opened.id, home: home, standing: { [weak self] in self?.standing() ?? AgentsStanding(nil) }, server: { [weak self] in self?.server() }, zone: zone, now: now)
        (editor, target) = (made, opened)
        made.start()
    }

    /// Whether `opened` is this form: a new agent's, or an agent's edit.
    package static func isForm(_ opened: ConfigureOpened) -> Bool {
        switch opened {
        case .new, .edit: true
        case .row, .adding, .setup: false
        }
    }

    /// What the store told while Agents shows: the editor hears what its form is drawn from.
    func told(_ changed: SessionStore.Changed) {
        guard !changed.isDisjoint(with: Self.kinds) else { return }
        editor?.heard()
    }

    /// The kinds of change the form is drawn from: the agent read again, the coding agents, the person's channels.
    static let kinds: SessionStore.Changed = [.routines, .agents, .me]

    /// The form as the editor holds it; nil while the agent is read.
    package var form: AgentForm? {
        editor?.form
    }

    package var values: AgentValues {
        get { editor?.values ?? AgentValues() }
        set {
            editor?.values = newValue
            saved = false
        }
    }

    /// The webhook to show now: a save made it, and Sail shows its secret once.
    package var webhook: WebhookShown? {
        editor?.webhooks.first
    }

    package var busy: Bool {
        saving != nil || deleting != nil || form?.saving == true || editor?.deleting == true
    }

    package var leaving: FormLeaving? {
        guard let editor else { return nil }
        if !editor.webhooks.isEmpty { return AgentFormWords.secretLeave }
        return editor.unsaved || (entry?.changes == true && form?.mayEdit == true) ? .unsaved : nil
    }

    /// Back from the form of an agent that exists is its page; from a new agent's, the list.
    package var back: ConfigureOpened? {
        if case let .edit(id)? = target { .row(id) } else { nil }
    }

    /// The form may be sent: the kit says so and every budget typed reads, or the trigger being entered would change it.
    package var saves: Bool {
        guard let form, webhook == nil, !busy, Amount.allCases.allSatisfy({ amountProblem($0) == nil }) else { return false }
        guard let entry, entry.changes else { return form.saves }
        return entry.entered != nil && form.mayEdit && form.problems.isEmpty
    }

    /// Why `field` cannot be saved as it is: the server's refusal of it, what the kit says is wrong with what was typed, and, once
    /// the person asked to save, what it still needs.
    package func problem(_ field: AgentField) -> FieldProblem? {
        guard let form else { return nil }
        if let refusal = form.refusals[field] { return refusal }
        guard let problem = form.problems[field] else { return nil }
        return tried || Self.typedProblems.contains(problem) ? FieldProblem(problem) : nil
    }

    /// What is wrong only once something was typed, so it is said at once.
    private static let typedProblems = [AgentFormWords.instructionsTooLong, AgentFormWords.modelTooLong, AgentFormWords.slugNeeded]

    /// A budget as its field shows it: what the person typed, else what the form holds.
    package func amount(_ which: Amount) -> String {
        if let typed = typed[which] { return typed }
        switch which {
        case .daily: return values.dailyTyped(locale: locale)
        case .run: return values.runTyped(locale: locale)
        }
    }

    /// A budget typed: kept as typed, and taken by the form where it reads as one.
    package func type(_ which: Amount, _ words: String) {
        guard form?.saving != true, words != amount(which) else { return }
        typed[which] = words
        switch (which, read(which)) {
        case (.daily, .empty): values.dailyBudgetCents = 0
        case let (.daily, .cents(cents)): values.dailyBudgetCents = cents
        case (.run, .empty): values.budgetCents = nil
        case let (.run, .cents(cents)): values.budgetCents = cents
        case (_, .refused): break
        }
    }

    private func read(_ which: Amount) -> AmountTyped {
        let words = amount(which)
        switch which {
        case .daily: return AgentValues.daily(words, locale: locale)
        case .run: return AgentValues.perRun(words, locale: locale, held: form?.base.budgetCents)
        }
    }

    /// Why a budget cannot be taken: what the kit says of what was typed, else the server's refusal of it.
    package func amountProblem(_ which: Amount) -> FieldProblem? {
        read(which).problem.map { FieldProblem($0) } ?? form?.refusals[which == .daily ? .dailyBudget : .budget]
    }

    /// A trigger's row opened to change, or (nil) a new one begun; one at a time.
    package func enter(trigger row: String?) {
        guard let form, form.mayEdit, !form.saving, entry == nil else { return }
        if let row {
            guard let shown = form.triggers.first(where: { $0.id == row && !$0.deleting }) else { return }
            entry = TriggerEntry(row: shown)
        } else {
            entry = TriggerEntry(new: TriggerDraft(kind: .schedule, zone: zone, channel: values.channelID))
        }
    }

    /// A new trigger's kind chosen.
    package func pick(_ kind: RoutineTrigger.Kind) {
        guard let entered = entry, entered.row == nil else { return }
        entry = TriggerEntry(new: entered.draft.switched(to: kind, home: values.channelID))
    }

    /// Done on the trigger being entered: the form takes it, where it may be taken; false while it may not.
    @discardableResult
    package func takeEntry() -> Bool {
        guard let entry, let editor else { return true }
        guard let entered = entry.entered else { return false }
        if let row = entry.row { editor.change(trigger: row, to: entered) } else { editor.add(entered) }
        self.entry = nil
        saved = false
        return true
    }

    package func turn(trigger row: String, on: Bool) {
        editor?.turn(trigger: row, on: on)
        saved = false
    }

    /// Delete on a trigger's row: one the server holds is asked first, since the agent stops running on it once the form is saved;
    /// one only entered here just goes. Its entry closes with it.
    package func askDelete(trigger row: String) {
        guard let editor, let shown = form?.triggers.first(where: { $0.id == row }), form?.mayEdit == true, form?.saving != true else { return }
        let mine = hold.mine()
        let delete = { [weak self] in
            guard let self, mine() else { return }
            editor.delete(trigger: row)
            if entry?.row == row { entry = nil }
            saved = false
        }
        guard shown.saved != nil else { return delete() }
        let ask = ConfigureAsk(title: AgentFormWords.deleteTriggerAsk, body: AgentFormWords.deleteTriggerSaid, confirm: AgentFormWords.removeTrigger, weight: .destroys)
        asks(ask) { confirmed in if confirmed { delete() } }
    }

    /// The channels the agent may `action` in, as the person wants them, each by its name.
    package func granted(_ action: RoutineGrant.Action) -> [(row: AgentGrantRow, title: String)] {
        (form?.granted(action) ?? []).map { row in (row: row, title: FoundationWords.channel(row.channelName ?? form?.channelNames[row.channelID] ?? row.channelID)) }
    }

    /// The person's channels the agent may not `action` in yet, which one more is chosen among.
    package func grantable(_ action: RoutineGrant.Action) -> [(value: String, title: String)] {
        let granted = Set((form?.granted(action) ?? []).map(\.channelID))
        return (editor?.channels ?? []).filter { !granted.contains($0.id) }.map { (value: $0.id, title: FoundationWords.channel($0.name)) }
    }

    package func grant(_ action: RoutineGrant.Action, in channel: String, _ wanted: Bool) {
        editor?.grant(action, in: channel, wanted)
        saved = false
    }

    /// Save: the trigger being entered taken first, then every write of the form sent in turn. It does nothing where the form may
    /// not be sent, but say what it still needs; nor while a webhook's secret shows, which only Done lets go.
    package func submit() {
        guard let editor, webhook == nil, !busy else { return }
        guard saves, takeEntry(), editor.form?.saves == true else {
            if !tried { tried = true }
            return
        }
        let mine = hold.mine()
        saving = Task { [weak self] in
            await editor.save()
            guard let self, mine() else { return }
            saving = nil
            typed = typed.filter { amountProblem($0.key) != nil }
            saved = editor.form?.id != nil && editor.form?.changed == false
            settle()
        }
    }

    /// Done, on the page that shows a webhook's secret: the person's word that they have it. The next one made shows, or the form
    /// is done.
    package func doneWithWebhook() {
        guard let editor, let shown = editor.webhooks.first else { return }
        editor.closeWebhook(shown.id)
        settle()
    }

    /// Delete agent, asked first on a sheet whose purpose is to destroy, then sent to the editor it was asked of, and to no other.
    /// Deleted, the form is done and its list shows; refused, the server's words stand by the button.
    package func askDelete() {
        guard let editor, let form, form.id != nil, form.mayEdit, !busy else { return }
        let ask = ConfigureAsk(title: AgentFormWords.deleteAsk(form.base.name), body: AgentFormWords.deleteSaid, confirm: AgentFormWords.deleteAgent, weight: .destroys)
        let mine = hold.mine()
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine(), !busy else { return }
            deleting = Task { [weak self] in
                await editor.delete()
                guard let self, mine() else { return }
                deleting = nil
                settle()
            }
        }
    }

    /// The form did what it was for, said once nothing of it is still to be seen and only while its page shows: the agent deleted,
    /// or a save that left nothing to save and no secret unseen.
    private func settle() {
        guard shown, let editor, !busy, editor.webhooks.isEmpty else { return }
        if editor.deleted { return onDone(nil) }
        if saved, entry == nil, let id = editor.form?.id, editor.form?.changed == false { onDone(id) }
    }

    package func discard() {
        hold.letGo()
        editor?.stop()
        (editor, target, entry, saving, deleting) = (nil, nil, nil, nil, nil)
        (advanced, tried, saved) = (false, false, false)
        typed = [:]
    }
}

extension ConfigureAgentEdit.Amount: CaseIterable {}
