import Foundation

/// How a company agent asks before it acts (`approval_policy`, WIRE.md 4p): never; before it changes its own blueprint; before it
/// sends anything outside Sail (a post in another channel, an outbound connector call, a shell or web command); before every act.
public enum ApprovalPolicy: String, Sendable, CaseIterable {
    case auto
    case askBlueprint = "ask_blueprint"
    case askOutbound = "ask_outbound"
    case askAll = "ask_all"
}

/// What runs a company agent's turns (`runtime_kind`, WIRE.md 4r): a coding agent's harness, or Sail's own Helios.
public enum RuntimeKind: String, Sendable, CaseIterable {
    case harness, helios
}

/// A company agent's routine whole, as its owner edits it and as a write of it answers (`GET /v1/routines/{id}`, `POST /v1/routines`,
/// `PUT /v1/routines/{id}`, WIRE.md 4p, 4r, 4zzd AE1): who it is, where it lives, what it is told and asked, how it asks, what it may
/// spend, what runs it, and its own trigger (a schedule or a webhook) beside the rules of `/triggers`. What the server leaves out is
/// nil.
public struct RoutineSettings: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let slug: String
    public let name: String
    public let description: String?
    public let channelID: String
    public let ownerID: String?
    public let trigger: Open<Routine.Trigger>
    public let schedule: String?
    public let timezone: String?
    public let prompt: String
    public let agent: String?
    public let threadMode: Open<Routine.ThreadMode>?
    public let approvalPolicy: Open<ApprovalPolicy>?
    public let budgetCents: Int?
    public let dailyBudgetCents: Int?
    public let enabled: Bool
    public let runtimeKind: Open<RuntimeKind>?
    public let model: String?
    public let instructions: String?
    public let precheckCommand: String?
    public let silentOnNoop: Bool?
    public let hasWebhookSecret: Bool?
    public let threadID: String?
    public let nextRunAt: Date?
    public let createdBy: String?
    public let createdAt: Date?
    public let updatedAt: Date?

    public init(
        id: String, slug: String, name: String, description: String? = nil, channelID: String, ownerID: String? = nil, trigger: Open<Routine.Trigger>,
        schedule: String? = nil, timezone: String? = nil, prompt: String, agent: String? = nil, threadMode: Open<Routine.ThreadMode>? = nil,
        approvalPolicy: Open<ApprovalPolicy>? = nil, budgetCents: Int? = nil, dailyBudgetCents: Int? = nil, enabled: Bool, runtimeKind: Open<RuntimeKind>? = nil,
        model: String? = nil, instructions: String? = nil, precheckCommand: String? = nil, silentOnNoop: Bool? = nil, hasWebhookSecret: Bool? = nil,
        threadID: String? = nil, nextRunAt: Date? = nil, createdBy: String? = nil, createdAt: Date? = nil, updatedAt: Date? = nil
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.channelID = channelID
        self.ownerID = ownerID
        self.trigger = trigger
        self.schedule = schedule
        self.timezone = timezone
        self.prompt = prompt
        self.agent = agent
        self.threadMode = threadMode
        self.approvalPolicy = approvalPolicy
        self.budgetCents = budgetCents
        self.dailyBudgetCents = dailyBudgetCents
        self.enabled = enabled
        self.runtimeKind = runtimeKind
        self.model = model
        self.instructions = instructions
        self.precheckCommand = precheckCommand
        self.silentOnNoop = silentOnNoop
        self.hasWebhookSecret = hasWebhookSecret
        self.threadID = threadID
        self.nextRunAt = nextRunAt
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, description, timezone, prompt, agent, enabled, model
        case channelID = "channel_id"
        case ownerID = "owner_id"
        case trigger = "trigger_kind"
        case schedule = "schedule_cron"
        case threadMode = "thread_mode"
        case approvalPolicy = "approval_policy"
        case budgetCents = "budget_cents"
        case dailyBudgetCents = "daily_budget_cents"
        case runtimeKind = "runtime_kind"
        case instructions = "instructions_md"
        case precheckCommand = "precheck_command"
        case silentOnNoop = "silent_on_noop"
        case hasWebhookSecret = "has_webhook_secret"
        case threadID = "thread_id"
        case nextRunAt = "next_run_at"
        case createdBy = "created_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// What a create or a change of a routine sends (WIRE.md 4p, 4r, 4zzd AE1): each field set, and nothing for one left nil, so a change
/// names only what the person changed and the server keeps the rest. `""` clears `precheck_command`, `model` and `instructions_md`.
public struct RoutineFields: Encodable, Equatable, Sendable {
    public var slug: String?
    public var name: String?
    public var description: String?
    public var channelID: String?
    public var trigger: Routine.Trigger?
    public var schedule: String?
    public var timezone: String?
    public var prompt: String?
    public var agent: String?
    public var threadMode: Routine.ThreadMode?
    public var approvalPolicy: ApprovalPolicy?
    public var budgetCents: Int?
    public var dailyBudgetCents: Int?
    public var enabled: Bool?
    public var runtimeKind: RuntimeKind?
    public var model: String?
    public var instructions: String?
    public var precheckCommand: String?
    public var silentOnNoop: Bool?

    public init() {}

    /// Nothing is set: a change of nothing is not sent.
    public var isEmpty: Bool {
        self == Self()
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encodeIfPresent(slug, forKey: .slug)
        try fields.encodeIfPresent(name, forKey: .name)
        try fields.encodeIfPresent(description, forKey: .description)
        try fields.encodeIfPresent(channelID, forKey: .channelID)
        try fields.encodeIfPresent(trigger?.rawValue, forKey: .trigger)
        try fields.encodeIfPresent(schedule, forKey: .schedule)
        try fields.encodeIfPresent(timezone, forKey: .timezone)
        try fields.encodeIfPresent(prompt, forKey: .prompt)
        try fields.encodeIfPresent(agent, forKey: .agent)
        try fields.encodeIfPresent(threadMode?.rawValue, forKey: .threadMode)
        try fields.encodeIfPresent(approvalPolicy?.rawValue, forKey: .approvalPolicy)
        try fields.encodeIfPresent(budgetCents, forKey: .budgetCents)
        try fields.encodeIfPresent(dailyBudgetCents, forKey: .dailyBudgetCents)
        try fields.encodeIfPresent(enabled, forKey: .enabled)
        try fields.encodeIfPresent(runtimeKind?.rawValue, forKey: .runtimeKind)
        try fields.encodeIfPresent(model, forKey: .model)
        try fields.encodeIfPresent(instructions, forKey: .instructions)
        try fields.encodeIfPresent(precheckCommand, forKey: .precheckCommand)
        try fields.encodeIfPresent(silentOnNoop, forKey: .silentOnNoop)
    }

    private enum Key: String, CodingKey {
        case slug, name, description, timezone, prompt, agent, enabled, model
        case channelID = "channel_id"
        case trigger = "trigger_kind"
        case schedule = "schedule_cron"
        case threadMode = "thread_mode"
        case approvalPolicy = "approval_policy"
        case budgetCents = "budget_cents"
        case dailyBudgetCents = "daily_budget_cents"
        case runtimeKind = "runtime_kind"
        case instructions = "instructions_md"
        case precheckCommand = "precheck_command"
        case silentOnNoop = "silent_on_noop"
    }
}

/// A routine's rules that wake it (`GET /v1/routines/{id}/triggers`, WIRE.md 4r, 4zzd AE2), oldest first.
public struct RoutineTriggers: Codable, Equatable, Sendable {
    public let triggers: [RoutineTrigger]

    public init(triggers: [RoutineTrigger]) {
        self.triggers = triggers
    }
}

/// What a trigger's create or change sends (WIRE.md 4r, 4zzd AE2): its kind on a create alone (it never changes), and each field set.
/// A schedule is five cron fields and an IANA zone; an event is `thread.added` or `task.changed` in a channel (the routine's home
/// where none is named), a stage of `task.changed` alone.
public struct TriggerFields: Encodable, Equatable, Sendable {
    public var kind: RoutineTrigger.Kind?
    public var enabled: Bool?
    public var schedule: String?
    public var timezone: String?
    public var event: Open<RoutineTrigger.Event>?
    public var eventChannelID: String?
    public var eventStage: String?
    public var promptOverride: String?

    public init() {}

    /// Nothing is set: a change of nothing is not sent.
    public var isEmpty: Bool {
        self == Self()
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encodeIfPresent(kind?.rawValue, forKey: .kind)
        try fields.encodeIfPresent(enabled, forKey: .enabled)
        try fields.encodeIfPresent(schedule, forKey: .schedule)
        try fields.encodeIfPresent(timezone, forKey: .timezone)
        try fields.encodeIfPresent(event?.rawValue, forKey: .event)
        try fields.encodeIfPresent(eventChannelID, forKey: .eventChannelID)
        try fields.encodeIfPresent(eventStage, forKey: .eventStage)
        try fields.encodeIfPresent(promptOverride, forKey: .promptOverride)
    }

    private enum Key: String, CodingKey {
        case kind, enabled, timezone
        case schedule = "schedule_cron"
        case event = "event_type"
        case eventChannelID = "event_channel_id"
        case eventStage = "event_stage"
        case promptOverride = "prompt_override"
    }
}

/// A webhook trigger's secret (`whsec_…`), shown once as the trigger is made and never readable again (WIRE.md 4zzd AE2). It says
/// nothing of itself where it is printed, logged or dumped: only ``revealed`` gives its words, for the one screen that shows it.
public struct WebhookSecret: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let words: String

    public init(_ words: String) {
        self.words = words
    }

    public init(from decoder: any Decoder) throws {
        words = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(words)
    }

    /// Its words, for the sheet that shows it once and the copy it offers.
    public var revealed: String {
        words
    }

    public var description: String {
        "whsec_…"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// A trigger made (`201`, WIRE.md 4r, 4zzd AE2): the trigger as the server holds it, and a webhook's secret, which comes this once.
/// The recorded answer is the trigger's own fields beside the secret; WIRE's prose names it `{ trigger, webhook_secret? }`: both are
/// read, so a webhook made is never an answer this client cannot read, and its secret never lost to one.
public struct TriggerMade: Codable, Equatable, Sendable {
    public let trigger: RoutineTrigger
    public let secret: WebhookSecret?

    public init(trigger: RoutineTrigger, secret: WebhookSecret? = nil) {
        self.trigger = trigger
        self.secret = secret
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        trigger = try fields.contains(.trigger) ? fields.decode(RoutineTrigger.self, forKey: .trigger) : RoutineTrigger(from: decoder)
        secret = try fields.decodeIfPresent(WebhookSecret.self, forKey: .secret)
    }

    public func encode(to encoder: any Encoder) throws {
        try trigger.encode(to: encoder)
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encodeIfPresent(secret, forKey: .secret)
    }

    private enum Key: String, CodingKey {
        case trigger
        case secret = "webhook_secret"
    }
}

/// A routine's standing grants in other channels (`GET /v1/routines/{id}/grants`, WIRE.md 4v K3d, 4zx, 4zzd AE3).
public struct RoutineGrants: Codable, Equatable, Sendable {
    public let grants: [RoutineGrant]

    public init(grants: [RoutineGrant]) {
        self.grants = grants
    }
}

/// One standing grant: a routine may read the knowledge of a channel, or post in it without asking.
public struct RoutineGrant: Codable, Equatable, Sendable, Identifiable {
    public enum Action: String, Sendable, CaseIterable {
        case knowledgeRead = "knowledge_read"
        case postMessage = "post_message"
    }

    public let id: String
    public let routineID: String
    public let channelID: String
    public let channelName: String?
    public let action: Open<Action>
    public let grantedBy: String?
    public let createdAt: Date?

    public init(
        id: String, routineID: String, channelID: String, channelName: String? = nil, action: Open<Action>, grantedBy: String? = nil, createdAt: Date? = nil
    ) {
        self.id = id
        self.routineID = routineID
        self.channelID = channelID
        self.channelName = channelName
        self.action = action
        self.grantedBy = grantedBy
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, action
        case routineID = "routine_id"
        case channelID = "channel_id"
        case channelName = "channel_name"
        case grantedBy = "granted_by"
        case createdAt = "created_at"
    }
}

/// What a grant sends: what, in which channel.
private struct GrantAsked: Encodable {
    let action: String
    let channelID: String

    enum CodingKeys: String, CodingKey {
        case action
        case channelID = "channel_id"
    }
}

/// A routine made (`201`, WIRE.md 4p, 4zzd AE1): the routine as the server holds it. The recorded answer is the routine's own fields;
/// WIRE's prose names it `{ routine, webhook_secret? }`: both are read, so a server that follows either never turns a create that
/// landed into an answer this client cannot read. It is written back as recorded.
public struct RoutineMade: Codable, Equatable, Sendable {
    public let routine: RoutineSettings

    public init(routine: RoutineSettings) {
        self.routine = routine
    }

    public init(from decoder: any Decoder) throws {
        let wrapped = try decoder.container(keyedBy: Key.self)
        routine = try wrapped.contains(.routine) ? wrapped.decode(RoutineSettings.self, forKey: .routine) : RoutineSettings(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try routine.encode(to: encoder)
    }

    private enum Key: String, CodingKey {
        case routine
    }
}

extension Endpoint where Response == RoutineMade {
    /// Makes a routine (`POST /v1/routines`, `201`): `slug`, `name`, `channel_id`, `trigger_kind` and `prompt` are required; a slug
    /// taken is `409`, a channel the caller is not an active member of `404`, a bad cron or budget `422`.
    public static func createRoutine(_ fields: RoutineFields) throws(SailError) -> Self {
        Self(.post, Route.routines, body: try SailJSON.encode(fields))
    }
}

extension Endpoint where Response == RoutineSettings {
    /// One visible routine whole, by id or slug (`GET /v1/routines/{id}`, WIRE.md 4zo S7).
    public static func routine(_ id: String) -> Self {
        Self(.get, Route.routines + [id])
    }

    /// Changes routine `id` (`PUT /v1/routines/{id}`): only what `fields` sets, the rest kept; its owner or an admin alone may (`403`).
    public static func changeRoutine(_ id: String, _ fields: RoutineFields) throws(SailError) -> Self {
        Self(.put, Route.routines + [id], body: try SailJSON.encode(fields))
    }
}

extension Endpoint where Response == RoutineTriggers {
    public static func triggers(ofRoutine id: String) -> Self {
        Self(.get, Route.routines + [id, "triggers"])
    }
}

extension Endpoint where Response == TriggerMade {
    /// Adds a trigger to routine `id` (`201`); a webhook's answer carries its secret, once.
    public static func addTrigger(toRoutine id: String, _ fields: TriggerFields) throws(SailError) -> Self {
        Self(.post, Route.routines + [id, "triggers"], body: try SailJSON.encode(fields))
    }
}

extension Endpoint where Response == RoutineTrigger {
    /// Changes trigger `trigger` of routine `id`: only what `fields` sets; its kind never changes.
    public static func changeTrigger(_ trigger: String, ofRoutine id: String, _ fields: TriggerFields) throws(SailError) -> Self {
        Self(.put, Route.routines + [id, "triggers", trigger], body: try SailJSON.encode(fields))
    }
}

extension Endpoint where Response == RoutineGrants {
    /// Routine `id`'s grants; its owner or an admin alone may read them (`403`).
    public static func grants(ofRoutine id: String) -> Self {
        Self(.get, Route.routines + [id, "grants"])
    }
}

extension Endpoint where Response == RoutineGrant {
    /// Grants routine `id` `action` in channel `channel` (`201` the first time, `200` sent again); a channel the caller is not an active
    /// member of, or one archived, is `403`.
    public static func grant(_ action: RoutineGrant.Action, in channel: String, toRoutine id: String) throws(SailError) -> Self {
        Self(.post, Route.routines + [id, "grants"], body: try SailJSON.encode(GrantAsked(action: action.rawValue, channelID: channel)))
    }
}

extension Endpoint where Response == NoContent {
    /// Deletes routine `id` (`204`), its triggers and grants with it; its desk thread is let go and stays.
    public static func deleteRoutine(_ id: String) -> Self {
        Self(.delete, Route.routines + [id])
    }

    /// Deletes trigger `trigger` of routine `id` (`204`): a webhook's secret goes with it, which is how one is rotated.
    public static func deleteTrigger(_ trigger: String, ofRoutine id: String) -> Self {
        Self(.delete, Route.routines + [id, "triggers", trigger])
    }

    /// Takes grant `grant` from routine `id` (`204`; `404` where it is gone).
    public static func revokeGrant(_ grant: String, ofRoutine id: String) -> Self {
        Self(.delete, Route.routines + [id, "grants", grant])
    }
}
