import Foundation
import SailAPI
import SailSession

/// One trigger on a company agent's edit page: the routine's own (its schedule or webhook, held on the routine itself), one of its
/// rules, or one added here and not saved yet; as the server holds it and as the person wants it; to be deleted; busy while its write
/// is on its way, and the server's refusal of it in its words.
public struct AgentTriggerRow: Identifiable, Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        case own
        case rule(String)
        case new
    }

    public let id: String
    public internal(set) var origin: Origin
    public internal(set) var saved: TriggerDraft?
    public internal(set) var draft: TriggerDraft
    public internal(set) var deleting = false
    public internal(set) var nextRunAt: Date?
    public internal(set) var busy = false
    public internal(set) var refusal: FieldProblem?
    /// Its create was sent and its answer never came: it may be on the server. It is not sent again until the agent is read again,
    /// which either finds it (it is taken as made) or does not (it is sent with the next save).
    public internal(set) var unconfirmed = false
    /// A webhook found made after its create's answer was lost: its secret was never received, so nothing can call it.
    public internal(set) var secretLost = false

    /// Something of it is not saved: it is new, changed, or to be deleted.
    public var pending: Bool {
        deleting || saved == nil || saved != draft
    }
}

/// One grant on the page: a channel the agent may read the knowledge of or post in, granted (its id) or to be, or to be taken off;
/// busy while its write is on its way, and the server's refusal in its words.
public struct AgentGrantRow: Identifiable, Equatable, Sendable {
    public let action: RoutineGrant.Action
    public let channelID: String
    public internal(set) var grantID: String?
    public internal(set) var channelName: String?
    public internal(set) var wanted: Bool
    public internal(set) var busy = false
    public internal(set) var refusal: FieldProblem?

    public var id: String {
        action.rawValue + ":" + channelID
    }

    /// Wanted and not granted, or granted and not wanted.
    public var pending: Bool {
        (grantID == nil) == wanted
    }
}

/// A write the page asks, in the order a save sends them: the routine (made, or changed by what changed), then each trigger, then
/// each grant, each its own write.
public enum AgentAsk: Equatable, Sendable {
    case create(RoutineFields)
    case change(routine: String, RoutineFields)
    case addTrigger(row: String, routine: String, TriggerFields)
    case changeTrigger(row: String, trigger: String, routine: String, TriggerFields)
    case deleteTrigger(row: String, trigger: String, routine: String)
    case grant(row: String, routine: String, action: RoutineGrant.Action, channel: String)
    case revoke(row: String, grant: String, routine: String)
}

/// What the server answered a write.
public enum AgentAnswer: Equatable, Sendable {
    case routine(RoutineSettings)
    case trigger(RoutineTrigger)
    case gone
    case grant(RoutineGrant)
}

/// A company agent's edit page, new or of one that exists (WIRE.md 4zzd AE1–AE3), as a value: what the server holds and what the
/// person changed, field by field, trigger by trigger, grant by grant; what may be saved and by whom; what a save sends, in order, and
/// where each answer and refusal lands; and another person's change read again while it is open. It owns every decision; the Mac and
/// the phone draw it.
///
/// A save sends the routine first (a new agent's one create, else a change of the fields changed alone, never one the person did not
/// touch), then its triggers and grants in order, each its own write. A create refused stops the save, nothing made; once made, the
/// page is that agent's, and a trigger or grant refused keeps what was saved before it, the refused one held to save again with the
/// server's words under it. A webhook's secret is never held here.
public struct AgentForm: Equatable, Sendable {
    /// The routine, once it exists.
    public private(set) var id: String?
    /// The routine as the server last answered or was read.
    public private(set) var settings: RoutineSettings?
    /// The values as the server holds them, and as the person has them.
    public private(set) var base: AgentValues
    /// What the person has: a change while a save is on its way is not taken (the page is still while it saves), and a field changed
    /// lets go of the refusal it had.
    public var values: AgentValues {
        get { typed }
        set {
            guard !saving else { return }
            for field in AgentField.allCases where !newValue.same(field, as: typed) { refusals[field] = nil }
            typed = newValue
        }
    }

    private var typed: AgentValues

    public private(set) var triggers: [AgentTriggerRow] = []
    public private(set) var grants: [AgentGrantRow] = []
    public private(set) var saving = false
    public private(set) var routineBusy = false
    /// The server's refusal of the routine's write, on the field it is about, or said for the page where it is about none.
    public private(set) var refusals: [AgentField: FieldProblem] = [:]
    public private(set) var refusal: FieldProblem?
    /// Another person's change read while the page was open: what is said, until the person saves or lets it go.
    public private(set) var notice: String?
    /// The person may change this agent: a new one where they write; else its owner or an admin who writes (WIRE.md 4p).
    public let mayEdit: Bool
    /// The zone a new schedule is read in: the person's.
    public let zone: String
    /// Channel names by id: the person's channels, and those a grant names.
    public private(set) var channelNames: [String: String]
    private var made = 0
    private var attempted: Set<String> = []
    private var halted = false
    /// The slug a create was sent under whose answer never came: the next create is sent under it again, so a create that landed is
    /// found by its slug (``createUnconfirmed``).
    public private(set) var createUnconfirmed: String?

    /// A new agent, by a person who may write (`writes`), at home in `channel`, run by `agent`; `zone` the person's.
    public init(writes: Bool, channel: String?, agent: String?, zone: String, channels: [String: String]) {
        base = AgentValues(channel: channel, agent: agent)
        typed = base
        mayEdit = writes
        self.zone = zone
        channelNames = channels
    }

    /// Company agent `held` as read, edited by `me` (an admin where `admin`), who may write where `writes`.
    public init(_ held: AgentHeld, me: String?, admin: Bool, writes: Bool, zone: String, channels: [String: String]) {
        base = AgentValues(held.settings)
        typed = base
        id = held.settings.id
        settings = held.settings
        mayEdit = writes && (admin || (me != nil && held.settings.ownerID == me))
        self.zone = zone
        channelNames = channels
        triggers = Self.rows(of: held, zone: zone)
        grants = held.grants.compactMap(Self.row)
        learnNames(held.grants)
    }

    private static func rows(of held: AgentHeld, zone: String) -> [AgentTriggerRow] {
        var rows: [AgentTriggerRow] = []
        if let own = ownRow(held.settings, zone: zone) { rows.append(own) }
        for trigger in held.triggers {
            guard let draft = TriggerDraft(trigger, zone: zone) else { continue }
            rows.append(AgentTriggerRow(id: trigger.id, origin: .rule(trigger.id), saved: draft, draft: draft, nextRunAt: trigger.nextRunAt))
        }
        return rows
    }

    /// The routine's own trigger, where it is a schedule or a webhook.
    private static func ownRow(_ settings: RoutineSettings, zone: String) -> AgentTriggerRow? {
        let schedule = settings.trigger == .known(.schedule) && settings.schedule != nil
        guard schedule || settings.trigger == .known(.webhook) else { return nil }
        let draft = TriggerDraft(own: settings, zone: zone)
        return AgentTriggerRow(id: ownID, origin: .own, saved: draft, draft: draft, nextRunAt: schedule ? settings.nextRunAt : nil)
    }

    static let ownID = "own"

    private static func row(_ grant: RoutineGrant) -> AgentGrantRow? {
        guard case let .known(action) = grant.action else { return nil }
        return AgentGrantRow(action: action, channelID: grant.channelID, grantID: grant.id, channelName: grant.channelName, wanted: true)
    }

    private mutating func learnNames(_ grants: [RoutineGrant]) {
        for grant in grants {
            if let name = grant.channelName, channelNames[grant.channelID] == nil { channelNames[grant.channelID] = name }
        }
    }

    // MARK: What may be done

    /// Why it cannot be saved as it is, by field; empty where it can.
    public var problems: [AgentField: String] {
        var problems: [AgentField: String] = [:]
        let name = AgentValues.trimmed(values.name)
        if name.isEmpty {
            problems[.name] = AgentFormWords.nameNeeded
        } else if id == nil, AgentValues.slug(of: name) == nil {
            problems[.name] = AgentFormWords.slugNeeded
        }
        if values.channelID == nil { problems[.channel] = AgentFormWords.homeNeeded }
        if AgentValues.trimmed(values.prompt).isEmpty { problems[.prompt] = AgentFormWords.promptNeeded }
        if values.instructions.count > AgentValues.mostInstructions { problems[.instructions] = AgentFormWords.instructionsTooLong }
        if AgentValues.trimmed(values.model).count > AgentValues.mostModel { problems[.model] = AgentFormWords.modelTooLong }
        return problems
    }

    /// The fields the person changed from what the server holds.
    public var changedFields: [AgentField] {
        values.changed(from: base)
    }

    /// Something is not saved: a new agent's anything, a field changed, a trigger or a grant not saved.
    public var changed: Bool {
        id == nil ? hasAnything : !changedFields.isEmpty || triggers.contains(where: \.pending) || grants.contains(where: \.pending)
    }

    private var hasAnything: Bool {
        values != base || !triggers.isEmpty || grants.contains(where: \.wanted)
    }

    /// The check may be pressed: the person may edit, something is to save, nothing is wrong with it, and no save is on its way.
    public var saves: Bool {
        mayEdit && !saving && problems.isEmpty && (id == nil || changed) && triggers.allSatisfy { triggerProblem($0) == nil }
    }

    /// Why trigger `row` cannot be sent as it is.
    public func triggerProblem(_ row: AgentTriggerRow) -> String? {
        guard !row.deleting else { return nil }
        guard let saved = row.saved else { return row.draft.problem }
        return row.draft.changeProblem(from: saved)
    }

    // MARK: The person's changes to triggers and grants

    /// A trigger added on the sheet: held until saved.
    public mutating func add(_ draft: TriggerDraft) {
        made += 1
        triggers.append(AgentTriggerRow(id: "new-\(made)", origin: .new, saved: nil, draft: draft))
    }

    /// Trigger `id` as the sheet left it: its kind kept.
    public mutating func change(trigger id: String, to draft: TriggerDraft) {
        guard let index = triggers.firstIndex(where: { $0.id == id }), triggers[index].draft.kind == draft.kind else { return }
        triggers[index].draft = draft
        triggers[index].refusal = nil
    }

    /// Trigger `id` turned on or off.
    public mutating func turn(trigger id: String, on: Bool) {
        guard let index = triggers.firstIndex(where: { $0.id == id }), triggers[index].origin != .own else { return }
        triggers[index].draft.enabled = on
        triggers[index].refusal = nil
    }

    /// Trigger `id` deleted (asked first): one not saved yet just goes.
    public mutating func delete(trigger id: String) {
        guard let index = triggers.firstIndex(where: { $0.id == id }) else { return }
        if triggers[index].origin == .new {
            triggers.remove(at: index)
        } else {
            triggers[index].deleting = true
            triggers[index].refusal = nil
        }
    }

    /// The channels the agent may `action` in, as the person wants them.
    public func granted(_ action: RoutineGrant.Action) -> [AgentGrantRow] {
        grants.filter { $0.action == action && $0.wanted }
    }

    /// The person chose whether the agent may `action` in `channel`.
    public mutating func grant(_ action: RoutineGrant.Action, in channel: String, _ wanted: Bool) {
        if let index = grants.firstIndex(where: { $0.action == action && $0.channelID == channel }) {
            grants[index].wanted = wanted
            grants[index].refusal = nil
            if !grants[index].pending, grants[index].grantID == nil { grants.remove(at: index) }
        } else if wanted {
            grants.append(AgentGrantRow(action: action, channelID: channel, grantID: nil, channelName: channelNames[channel], wanted: true))
        }
    }

    /// A trigger's row as the page says it: its sentence, and under it what is so of it before where and when: its secret lost, its
    /// create not known to have saved, or, on an agent that exists, that it is not saved yet.
    public func line(_ row: AgentTriggerRow, calendar: Calendar, now: Date) -> (title: String, detail: String?) {
        let said = AgentFormWords.line(row, channels: channelNames, home: typed.channelID, calendar: calendar, now: now)
        if row.secretLost { return (said.title, AgentFormWords.secretLost) }
        if row.unconfirmed { return (said.title, AgentFormWords.notKnownSaved) }
        guard id != nil, row.pending, row.origin != .own || !row.deleting else { return said }
        return (said.title, [said.detail, AgentFormWords.notSavedYet].compactMap(\.self).joined(separator: " · "))
    }

    /// A new agent runs on coding agent `agent`, the first the agents' list names once it is read: its default where the person
    /// chose none, and nothing they changed, so a page they did not touch still holds nothing to save.
    public mutating func runs(on agent: String) {
        guard id == nil, base.agent == nil else { return }
        base.agent = agent
        if typed.agent == nil { typed.agent = agent }
    }

    /// The person let the notice go.
    public mutating func letGoNotice() {
        notice = nil
    }
}

extension AgentForm {
    // MARK: Saving

    /// The check pressed: a save begins, or nothing where none may.
    public mutating func save() -> Bool {
        guard saves else { return false }
        (saving, halted, attempted, refusal, notice) = (true, false, [], nil, nil)
        refusals = [:]
        return true
    }

    /// The next write the save sends, marked busy; nil once nothing is left to send, the save then over.
    public mutating func next() -> AgentAsk? {
        guard saving else { return nil }
        if let ask = nextAsk() {
            attempted.insert(key(of: ask))
            mark(ask, busy: true)
            return ask
        }
        saving = false
        return nil
    }

    private func nextAsk() -> AgentAsk? {
        guard !halted else { return nil }
        guard let id else {
            guard let slug = createUnconfirmed ?? AgentValues.slug(of: values.name) else { return nil }
            return .create(values.created(slug: slug))
        }
        if !attempted.contains(Self.routineKey), let fields = routineChange { return .change(routine: id, fields) }
        for row in triggers where row.pending && !row.unconfirmed && !attempted.contains(row.id) {
            if let ask = ask(row, of: id) { return ask }
        }
        for row in grants where row.pending && !attempted.contains(row.id) {
            if let grant = row.grantID {
                return .revoke(row: row.id, grant: grant, routine: id)
            }
            return .grant(row: row.id, routine: id, action: row.action, channel: row.channelID)
        }
        return nil
    }

    /// What the routine's change sends: the fields changed, and its own trigger's schedule changed or taken off.
    private var routineChange: RoutineFields? {
        var fields = values.sent(changedFields)
        if let own = triggers.first(where: { $0.origin == .own && $0.pending }), let saved = own.saved {
            if own.deleting {
                fields.trigger = .manual
            } else {
                if own.draft.schedule != saved.schedule { fields.schedule = own.draft.schedule }
                if own.draft.zone != saved.zone { fields.timezone = own.draft.zone }
            }
        }
        return fields.isEmpty ? nil : fields
    }

    private func ask(_ row: AgentTriggerRow, of routine: String) -> AgentAsk? {
        switch row.origin {
        case .own:
            return nil
        case .new:
            return .addTrigger(row: row.id, routine: routine, row.draft.created)
        case let .rule(trigger):
            if row.deleting { return .deleteTrigger(row: row.id, trigger: trigger, routine: routine) }
            guard let saved = row.saved else { return nil }
            let fields = row.draft.changes(from: saved)
            return fields.isEmpty ? nil : .changeTrigger(row: row.id, trigger: trigger, routine: routine, fields)
        }
    }

    private static let routineKey = "routine"

    private func key(of ask: AgentAsk) -> String {
        switch ask {
        case .create, .change: Self.routineKey
        case let .addTrigger(row, _, _), let .changeTrigger(row, _, _, _), let .deleteTrigger(row, _, _): row
        case let .grant(row, _, _, _), let .revoke(row, _, _): row
        }
    }

    private mutating func mark(_ ask: AgentAsk, busy: Bool) {
        switch ask {
        case .create, .change:
            routineBusy = busy
            if let index = triggers.firstIndex(where: { $0.origin == .own }) { triggers[index].busy = busy }
        case let .addTrigger(row, _, _), let .changeTrigger(row, _, _, _), let .deleteTrigger(row, _, _):
            if let index = triggers.firstIndex(where: { $0.id == row }) { triggers[index].busy = busy }
        case let .grant(row, _, _, _), let .revoke(row, _, _):
            if let index = grants.firstIndex(where: { $0.id == row }) { grants[index].busy = busy }
        }
    }

    /// `ask` answered: what the server holds now is held, the person's values of what it sent taken as saved.
    public mutating func answered(_ ask: AgentAsk, with answer: AgentAnswer) {
        mark(ask, busy: false)
        switch (ask, answer) {
        case let (.create, .routine(settings)), let (.change, .routine(settings)):
            took(settings)
        case let (.addTrigger(row, _, _), .trigger(trigger)), let (.changeTrigger(row, _, _, _), .trigger(trigger)):
            guard let index = triggers.firstIndex(where: { $0.id == row }), let draft = TriggerDraft(trigger, zone: zone) else { return }
            triggers[index] = AgentTriggerRow(id: trigger.id, origin: .rule(trigger.id), saved: draft, draft: draft, nextRunAt: trigger.nextRunAt)
        case let (.deleteTrigger(row, _, _), .gone):
            triggers.removeAll { $0.id == row }
        case let (.grant(row, _, _, _), .grant(grant)):
            guard let index = grants.firstIndex(where: { $0.id == row }) else { return }
            grants[index].grantID = grant.id
            grants[index].channelName = grant.channelName ?? grants[index].channelName
            learnNames([grant])
        case let (.revoke(row, _, _), .gone):
            grants.removeAll { $0.id == row }
        default:
            break
        }
    }

    /// The routine as the server answered a write of it: the page is that agent's, the values it holds now the server's (nothing is
    /// changed while a save is on its way, so every field changed was sent), its own trigger as it now stands.
    private mutating func took(_ answered: RoutineSettings) {
        let now = AgentValues(answered)
        typed = now
        base = now
        id = answered.id
        settings = answered
        createUnconfirmed = nil
        let own = Self.ownRow(answered, zone: zone)
        if let index = triggers.firstIndex(where: { $0.origin == .own }) {
            if let own { triggers[index] = own } else { triggers.remove(at: index) }
        } else if let own {
            triggers.insert(own, at: 0)
        }
    }

    /// `ask` refused with `error`: said where it is about, the rest of the save going on where it may. A routine's write refused stops
    /// the save (a create made nothing, so nothing else can be sent). A failure that is no refusal (the answer was lost) is no proof
    /// nothing was made: a create keeps its slug to be found by, a trigger's create waits for the agent read again.
    public mutating func refused(_ ask: AgentAsk, _ error: SailError) {
        mark(ask, busy: false)
        let words = Self.words(error)
        // Over the whole page or a row, what any field error says to do; under a field, what the ones it says say.
        let whole = FieldProblem(words, of: error)
        func under(_ field: AgentField) -> FieldProblem {
            FieldProblem(words, of: error) { Self.wired[$0] == field }
        }
        switch ask {
        case let .create(fields):
            halted = true
            if !error.tookNothing {
                createUnconfirmed = fields.slug
                refusal = FieldProblem(AgentFormWords.createNotKnown)
            } else if let field = Self.field(of: error, creating: true) {
                refusals[field] = under(field)
            } else {
                refusal = whole
            }
        case .change:
            halted = true
            if let field = Self.field(of: error, creating: false) { refusals[field] = under(field) } else { refusal = whole }
        case let .addTrigger(row, _, _):
            guard let index = triggers.firstIndex(where: { $0.id == row }) else { return }
            triggers[index].unconfirmed = !error.tookNothing
            triggers[index].refusal = error.tookNothing ? whole : nil
        case let .changeTrigger(row, _, _, _), let .deleteTrigger(row, _, _):
            if let index = triggers.firstIndex(where: { $0.id == row }) { triggers[index].refusal = whole }
        case let .grant(row, _, _, _), let .revoke(row, _, _):
            if let index = grants.firstIndex(where: { $0.id == row }) { grants[index].refusal = whole }
        }
    }

    /// The server's words for a refusal, or what is said of a failure it did not word.
    public static func words(_ error: SailError) -> String {
        if case let .refused(refusal) = error { return refusal.message }
        return error.description
    }

    /// The field a routine's refusal is about: the one its field errors name; else a slug taken (`409`) is the name's, a channel not
    /// found (`404`) on a create the home channel's, a budget out of range the budget's (its message names it).
    static func field(of error: SailError, creating: Bool) -> AgentField? {
        guard case let .refused(refusal) = error else { return nil }
        if let named = refusal.fieldErrors.first.flatMap({ wired[$0.field] }) { return named }
        switch refusal.code {
        case .known(.conflict): return .name
        case .known(.notFound): return creating ? .channel : nil
        case .known(.invalidRequest):
            if refusal.message.hasPrefix("daily_budget_cents") { return .dailyBudget }
            if refusal.message.hasPrefix("budget_cents") { return .budget }
            if refusal.message.hasPrefix("instructions_md") { return .instructions }
            return nil
        default: return nil
        }
    }

    private static let wired: [String: AgentField] = [
        "name": .name, "slug": .name, "channel_id": .channel, "instructions_md": .instructions, "prompt": .prompt, "approval_policy": .approval,
        "daily_budget_cents": .dailyBudget, "budget_cents": .budget, "thread_mode": .threadMode, "runtime_kind": .runtime, "agent": .agent,
        "model": .model, "precheck_command": .precheck, "silent_on_noop": .silent,
    ]
}

extension AgentForm {
    // MARK: Another person's change

    /// The agent read again as the stream said it changed: each field the person did not touch takes what the server holds; one they
    /// changed keeps their value; triggers and grants not pending follow the server, pending ones are kept. Where what the server
    /// holds differs from what the page was shown, the notice says so, naming what changed. None is taken while a save is on its way
    /// (the one who reads it asks for a read sent after the save, so a save's own writes are never told as someone else's change).
    public mutating func reread(_ held: AgentHeld) {
        guard !saving else { return }
        let now = AgentValues(held.settings)
        var theirs = base.changed(from: now).map(\.said)
        for field in AgentField.allCases where typed.same(field, as: base) { typed.take(field, from: now) }
        base = now
        id = held.settings.id
        settings = held.settings
        learnNames(held.grants)
        if rereadTriggers(held) { theirs.append("its triggers") }
        if rereadGrants(held.grants) { theirs.append("what it may do") }
        var unique: [String] = []
        for said in theirs where !unique.contains(said) { unique.append(said) }
        if !unique.isEmpty { notice = AgentFormWords.changed(by: nil, fields: unique) }
    }

    /// The triggers as read: whether any the page showed saved changed. A trigger the page did not know that is what an unconfirmed
    /// create sent is taken as that create's, made (a webhook's secret then lost); an unconfirmed create the read does not hold was
    /// not made, and is sent with the next save.
    private mutating func rereadTriggers(_ held: AgentHeld) -> Bool {
        var read = Self.rows(of: held, zone: zone)
        let known = Set(triggers.filter { $0.origin != .new }.map(\.id))
        for index in read.indices where !known.contains(read[index].id) {
            guard let draft = read[index].saved, let found = triggers.firstIndex(where: { $0.unconfirmed && $0.draft.created == draft.created }) else { continue }
            read[index].secretLost = draft.kind == .webhook
            triggers[found] = read[index]
        }
        for index in triggers.indices where triggers[index].unconfirmed { triggers[index].unconfirmed = false }
        var changed = false
        var rows: [AgentTriggerRow] = []
        for row in read {
            if var shown = triggers.first(where: { $0.id == row.id }) {
                if shown.saved != row.saved { changed = true }
                if !shown.pending { shown.draft = row.draft }
                (shown.saved, shown.nextRunAt) = (row.saved, row.nextRunAt)
                rows.append(shown)
            } else {
                changed = true
                rows.append(row)
            }
        }
        let gone = triggers.filter { shown in shown.origin != .new && known.contains(shown.id) && !read.contains { $0.id == shown.id } }
        if !gone.isEmpty { changed = true }
        rows += triggers.filter { $0.origin == .new }
        triggers = rows
        return changed
    }

    /// The grants as read: whether any the page showed granted changed.
    private mutating func rereadGrants(_ read: [RoutineGrant]) -> Bool {
        let rows = read.compactMap(Self.row)
        let before = Set(grants.filter { $0.grantID != nil }.map(\.id))
        var kept: [AgentGrantRow] = []
        for var row in rows {
            if let shown = grants.first(where: { $0.id == row.id }) {
                (row.wanted, row.refusal) = (shown.wanted, shown.refusal)
            }
            kept.append(row)
        }
        kept += grants.filter { shown in shown.grantID == nil && shown.wanted && !rows.contains { $0.id == shown.id } }
        grants = kept
        return before != Set(rows.map(\.id))
    }
}
