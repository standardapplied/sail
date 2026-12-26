import Foundation

extension Route {
    package static let people = ["v1", "people"]
    package static let companyAgents = ["v1", "company", "agents"]
    package static let routines = ["v1", "routines"]
    package static let skills = ["v1", "skills"]
    package static let personalSkills = ["v1", "me", "skills"]
    package static let integrations = ["v1", "integrations"]
    package static let connectors = ["v1", "connectors"]
    package static let runners = ["v1", "runners"]
}

/// The company's people (`GET /v1/people`, WIRE.md 4n, I10): everyone signed in to it, in the order of their names.
public struct People: Codable, Equatable, Sendable {
    public let people: [CompanyPerson]

    public init(people: [CompanyPerson]) {
        self.people = people
    }
}

/// A person of the company as Configure ▸ Company lists them: their name, their handle, their role, and how many passkeys they
/// sign in with.
public struct CompanyPerson: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Sendable {
        case admin, member
    }

    public let id: String
    public let name: String
    public let handle: String
    public let role: Open<Role>
    public let passkeys: Int

    public init(id: String, name: String, handle: String, role: Open<Role>, passkeys: Int) {
        self.id = id
        self.name = name
        self.handle = handle
        self.role = role
        self.passkeys = passkeys
    }
}

/// The agents the company offers in the channels the caller sees (`GET /v1/company/agents`, WIRE.md 4n, I11), by harness; and the
/// company's own agents, its routines in those channels, by name (4ze), none when it has none.
public struct CompanyAgents: Codable, Equatable, Sendable {
    public let agents: [CompanyAgent]
    public let companyAgents: [CompanyRoutineAgent]?

    public init(agents: [CompanyAgent], companyAgents: [CompanyRoutineAgent]? = nil) {
        self.agents = agents
        self.companyAgents = companyAgents
    }

    private enum CodingKeys: String, CodingKey {
        case agents
        case companyAgents = "company_agents"
    }
}

/// One of the company's own agents (a routine, WIRE.md 4ze): its id, which a channel's members name it by (`kind: "company_agent"`),
/// its slug and name, the channel it lives in, what runs it, whether it is on, and what it is doing now: idle, working (a run of it is
/// open), or paused (after failed runs, or by a person); when it last ran.
public struct CompanyRoutineAgent: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable {
        case idle, working, paused
    }

    public let id: String
    public let slug: String
    public let name: String
    public let description: String?
    public let channelID: String
    public let runtimeKind: String
    /// Its harness; none where Sail's own runtime runs it.
    public let harness: String?
    public let enabled: Bool
    public let status: Open<Status>
    public let lastRunAt: Date?
    public let threadID: String?
    public let nextRunAt: Date?
    public let pausedReason: String?
    public let consecutiveFailures: Int?
    public let signedIn: Bool?
    public let authSource: Open<CompanyAgent.AuthSource>?
    public let ownerAuthSource: Open<CompanyAgent.AuthSource>?
    public let needsSignInBy: String?
    public let needsSignInByName: String?
    public let pausedAt: Date?
    public let pausedBy: String?
    public let run: ActiveRun?

    public struct ActiveRun: Codable, Equatable, Sendable {
        public let threadID: String
        public let threadTitle: String
        public let doing: String?
        public let startedAt: Date

        public init(threadID: String, threadTitle: String, doing: String? = nil, startedAt: Date) {
            self.threadID = threadID
            self.threadTitle = threadTitle
            self.doing = doing
            self.startedAt = startedAt
        }

        private enum CodingKeys: String, CodingKey {
            case doing
            case threadID = "thread_id"
            case threadTitle = "thread_title"
            case startedAt = "started_at"
        }
    }

    public init(
        id: String, slug: String, name: String, description: String? = nil, channelID: String, runtimeKind: String = "harness", harness: String? = nil,
        enabled: Bool = true, status: Open<Status> = .known(.idle), lastRunAt: Date? = nil,
        threadID: String? = nil, nextRunAt: Date? = nil, pausedReason: String? = nil, consecutiveFailures: Int? = nil,
        signedIn: Bool? = nil, authSource: Open<CompanyAgent.AuthSource>? = nil, needsSignInBy: String? = nil,
        ownerAuthSource: Open<CompanyAgent.AuthSource>? = nil, needsSignInByName: String? = nil,
        pausedAt: Date? = nil, pausedBy: String? = nil, run: ActiveRun? = nil
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.channelID = channelID
        self.runtimeKind = runtimeKind
        self.harness = harness
        self.enabled = enabled
        self.status = status
        self.lastRunAt = lastRunAt
        self.threadID = threadID
        self.nextRunAt = nextRunAt
        self.pausedReason = pausedReason
        self.consecutiveFailures = consecutiveFailures
        self.signedIn = signedIn
        self.authSource = authSource
        self.ownerAuthSource = ownerAuthSource
        self.needsSignInBy = needsSignInBy
        self.needsSignInByName = needsSignInByName
        self.pausedAt = pausedAt
        self.pausedBy = pausedBy
        self.run = run
    }

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, description, harness, enabled, status, run
        case channelID = "channel_id"
        case runtimeKind = "runtime_kind"
        case lastRunAt = "last_run_at"
        case threadID = "thread_id"
        case nextRunAt = "next_run_at"
        case pausedReason = "paused_reason"
        case consecutiveFailures = "consecutive_failures"
        case signedIn = "signed_in"
        case authSource = "auth_source"
        case ownerAuthSource = "owner_auth_source"
        case needsSignInBy = "needs_sign_in_by"
        case needsSignInByName = "needs_sign_in_by_name"
        case pausedAt = "paused_at"
        case pausedBy = "paused_by"
    }
}

/// An agent the company offers, as Configure ▸ Agents lists it: its name, its harness, whether it asks before it acts, the
/// channels that offer it, and the caller's own sign-in status.
public struct CompanyAgent: Codable, Equatable, Sendable, Identifiable {
    public enum AuthSource: String, Sendable {
        case subscription
        case apiKey = "api_key"
    }

    public enum SignInFlow: String, Sendable {
        case pasteCode = "paste_code"
        case deviceCode = "device_code"
        case terminal
    }

    public let id: String
    public let name: String
    public let harness: String
    public let asksFirst: Bool
    public let channels: [String]
    public let signedIn: Bool?
    public let authSource: Open<AuthSource>?
    public let signInFlow: Open<SignInFlow>?

    public init(
        id: String, name: String, harness: String, asksFirst: Bool, channels: [String],
        signedIn: Bool? = nil, authSource: Open<AuthSource>? = nil, signInFlow: Open<SignInFlow>? = nil
    ) {
        self.id = id
        self.name = name
        self.harness = harness
        self.asksFirst = asksFirst
        self.channels = channels
        self.signedIn = signedIn
        self.authSource = authSource
        self.signInFlow = signInFlow
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, harness, channels
        case asksFirst = "asks_first"
        case signedIn = "signed_in"
        case authSource = "auth_source"
        case signInFlow = "sign_in_flow"
    }
}

/// The company's routines in the channels the caller sees (`GET /v1/routines`, WIRE.md 4p).
public struct Routines: Codable, Equatable, Sendable {
    public let routines: [Routine]

    public init(routines: [Routine]) {
        self.routines = routines
    }
}

/// A routine as Configure lists it: its name, its channel, what wakes it and whether it is on; and, as the Agents page says a company
/// agent (WIRE.md 4r, 4w, 4zf N3), whose it is, where it keeps its desk, every rule that wakes it, how its last run ended, when it runs
/// next, and what it may spend and spent of API keys today. Each of those the server leaves out where it is empty.
public struct Routine: Codable, Equatable, Sendable, Identifiable {
    /// What wakes a routine.
    public enum Trigger: String, Sendable {
        case schedule, webhook, manual
    }

    /// Where its runs write: a new thread each, or the one desk thread it keeps.
    public enum ThreadMode: String, Sendable {
        case newThread = "new_thread"
        case reuseThread = "reuse_thread"
    }

    public let id: String
    public let name: String
    public let channelID: String
    public let trigger: Open<Trigger>
    /// Its schedule, a cron expression, and the zone it is read in, where a schedule wakes it.
    public let schedule: String?
    public let timezone: String?
    public let enabled: Bool
    /// The person it runs as, whose sign-in its own runs take, and who (with an admin) may change, pause, resume or run it.
    public let ownerID: String?
    public let description: String?
    public let threadMode: Open<ThreadMode>?
    /// Its desk thread, where it keeps one.
    public let threadID: String?
    /// Every rule that wakes it besides its own schedule, oldest first (WIRE.md 4w, K4a).
    public let triggers: [RoutineTrigger]?
    /// Its latest run, and when it ended or started (N3).
    public let lastRun: ChannelThread.Desk.Run?
    /// The earliest of its own and its schedule rules' next runs; none while it is off (N3).
    public let nextRunAt: Date?
    /// Its cap on a UTC day's API-key spend, in cents (0 or none: no cap), and what it spent of it today.
    public let dailyBudgetCents: Int?
    public let dailySpentCents: Int?
    /// When it was paused and who paused it (nil when auto-paused by the server, WIRE.md 4zo S2).
    public let pausedAt: Date?
    public let pausedBy: String?

    public init(
        id: String, name: String, channelID: String, trigger: Open<Trigger>, schedule: String? = nil, timezone: String? = nil, enabled: Bool,
        ownerID: String? = nil, description: String? = nil, threadMode: Open<ThreadMode>? = nil, threadID: String? = nil, triggers: [RoutineTrigger]? = nil,
        lastRun: ChannelThread.Desk.Run? = nil, nextRunAt: Date? = nil, dailyBudgetCents: Int? = nil, dailySpentCents: Int? = nil,
        pausedAt: Date? = nil, pausedBy: String? = nil
    ) {
        self.id = id
        self.name = name
        self.channelID = channelID
        self.trigger = trigger
        self.schedule = schedule
        self.timezone = timezone
        self.enabled = enabled
        self.ownerID = ownerID
        self.description = description
        self.threadMode = threadMode
        self.threadID = threadID
        self.triggers = triggers
        self.lastRun = lastRun
        self.nextRunAt = nextRunAt
        self.dailyBudgetCents = dailyBudgetCents
        self.dailySpentCents = dailySpentCents
        self.pausedAt = pausedAt
        self.pausedBy = pausedBy
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, timezone, enabled, description, triggers
        case channelID = "channel_id"
        case trigger = "trigger_kind"
        case schedule = "schedule_cron"
        case ownerID = "owner_id"
        case threadMode = "thread_mode"
        case threadID = "thread_id"
        case lastRun = "last_run"
        case nextRunAt = "next_run_at"
        case dailyBudgetCents = "daily_budget_cents"
        case dailySpentCents = "daily_spent_cents"
        case pausedAt = "paused_at"
        case pausedBy = "paused_by"
    }
}

/// One rule that wakes a routine (WIRE.md 4r, `routine_triggers`): a schedule, an event in a channel, a webhook, or a person's hand;
/// whether it is on; and, of a schedule, its cron, its zone and its next run.
public struct RoutineTrigger: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case schedule, event, webhook, manual
    }

    /// The event that wakes it: a thread made, or a task moved.
    public enum Event: String, Sendable {
        case threadAdded = "thread.added"
        case taskChanged = "task.changed"
    }

    public let id: String
    public let routineID: String
    public let kind: Open<Kind>
    public let enabled: Bool
    public let scheduleCron: String?
    public let timezone: String?
    public let nextRunAt: Date?
    public let eventType: Open<Event>?
    public let eventChannelID: String?
    public let eventStage: String?
    public let hasWebhookSecret: Bool?
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String, routineID: String, kind: Open<Kind>, enabled: Bool = true, scheduleCron: String? = nil, timezone: String? = nil, nextRunAt: Date? = nil,
        eventType: Open<Event>? = nil, eventChannelID: String? = nil, eventStage: String? = nil, hasWebhookSecret: Bool? = nil, createdAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.routineID = routineID
        self.kind = kind
        self.enabled = enabled
        self.scheduleCron = scheduleCron
        self.timezone = timezone
        self.nextRunAt = nextRunAt
        self.eventType = eventType
        self.eventChannelID = eventChannelID
        self.eventStage = eventStage
        self.hasWebhookSecret = hasWebhookSecret
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, enabled, timezone
        case routineID = "routine_id"
        case scheduleCron = "schedule_cron"
        case nextRunAt = "next_run_at"
        case eventType = "event_type"
        case eventChannelID = "event_channel_id"
        case eventStage = "event_stage"
        case hasWebhookSecret = "has_webhook_secret"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// A page of a routine's runs, newest first (`GET /v1/routines/{id}/runs?before=&limit=N`, WIRE.md 4p, 4u, 4v, 4zo S3/S4):
/// `next` is the cursor for the older page, absent on the last page.
public struct RoutineRuns: Codable, Equatable, Sendable {
    public let runs: [RoutineRun]
    public let next: String?

    public init(runs: [RoutineRun], next: String? = nil) {
        self.runs = runs
        self.next = next
    }
}

/// One run of a routine: what started it (`schedule`, `manual:<person>`, `mention:<thread>`, ...), the thread it ran in, where it
/// stands, when it started and ended, what it said of itself, and what it cost where an API key paid (`cost_cents` is left out where
/// a subscription did, WIRE.md 4u K2f).
public struct RoutineRun: Codable, Equatable, Sendable, Identifiable {
    public enum Billing: String, Sendable {
        case subscription
        case apiKey = "api_key"
    }

    public let id: String
    public let routineID: String
    public let triggerSource: String?
    public let threadID: String?
    public let status: Open<ChannelThread.Desk.Run.Status>
    public let billingSource: Open<Billing>?
    public let costCents: Int?
    public let summary: String?
    public let error: String?
    public let startedAt: Date
    public let endedAt: Date?

    public init(
        id: String, routineID: String, triggerSource: String? = nil, threadID: String? = nil, status: Open<ChannelThread.Desk.Run.Status>,
        billingSource: Open<Billing>? = nil, costCents: Int? = nil, summary: String? = nil, error: String? = nil, startedAt: Date, endedAt: Date? = nil
    ) {
        self.id = id
        self.routineID = routineID
        self.triggerSource = triggerSource
        self.threadID = threadID
        self.status = status
        self.billingSource = billingSource
        self.costCents = costCents
        self.summary = summary
        self.error = error
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, status, summary, error
        case routineID = "routine_id"
        case triggerSource = "trigger_source"
        case threadID = "thread_id"
        case billingSource = "billing_source"
        case costCents = "cost_cents"
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }
}

/// What `PUT /v1/routines/{id}` sends to turn a routine off: `enabled` alone.
private struct RoutineEnabled: Encodable {
    let enabled: Bool
}

/// The company's skills (`GET /v1/skills`, WIRE.md 4p).
public struct Skills: Codable, Equatable, Sendable {
    public let skills: [Skill]

    public init(skills: [Skill]) {
        self.skills = skills
    }
}

/// A company or personal skill as Configure lists it: its name, what it is for, and whether every channel takes it; and, for its own
/// page, what it says to an agent (its Markdown), its version, and who changed it last (`updatedByName`, W4) and when.
public struct Skill: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let slug: String
    public let name: String
    public let description: String?
    public let autoAttach: Bool
    public let content: String?
    public let version: Int?
    public let updatedBy: String?
    public let updatedByName: String?
    public let updatedAt: Date?

    public init(
        id: String, slug: String, name: String, description: String? = nil, autoAttach: Bool, content: String? = nil, version: Int? = nil,
        updatedBy: String? = nil, updatedByName: String? = nil, updatedAt: Date? = nil
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.autoAttach = autoAttach
        self.content = content
        self.version = version
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, description, version
        case autoAttach = "auto_attach"
        case content = "content_md"
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
        case updatedAt = "updated_at"
    }
}

/// The company's MCP connectors (`GET /v1/integrations`, WIRE.md 4p): their secrets' values are never sent.
public struct Integrations: Codable, Equatable, Sendable {
    public let integrations: [Integration]

    public init(integrations: [Integration]) {
        self.integrations = integrations
    }
}

/// An integration as Configure lists it: its name, how an agent reaches it, and whether it is on.
public struct Integration: Codable, Equatable, Sendable, Identifiable {
    /// How an agent reaches it: a command its computer runs, or an address over HTTP.
    public enum Kind: String, Sendable {
        case mcpStdio = "mcp_stdio"
        case mcpHTTP = "mcp_http"
    }

    public let id: String
    public let slug: String
    public let name: String
    public let kind: Open<Kind>
    public let enabled: Bool

    public init(id: String, slug: String, name: String, kind: Open<Kind>, enabled: Bool) {
        self.id = id
        self.slug = slug
        self.name = name
        self.kind = kind
        self.enabled = enabled
    }
}

/// The company's connectors and those of the channels the caller belongs to (`GET /v1/connectors`, WIRE.md 4y): never a person's own,
/// and never a credential.
public struct Connectors: Codable, Equatable, Sendable {
    public let connectors: [Connector]

    public init(connectors: [Connector]) {
        self.connectors = connectors
    }
}

/// A connector (WIRE.md 4y, 4x) as Integrations lists it: its name, what it reaches (its provider), whose it is (the company's or a
/// channel's, and which channel), where it stands, and why its last check failed, where one did.
public struct Connector: Codable, Equatable, Sendable, Identifiable {
    /// What it reaches: an HTTP API through the host, Google Workspace or Microsoft 365 by OAuth, or an MCP server over HTTP.
    public enum Provider: String, Sendable {
        case httpAPI = "http_api"
        case googleWorkspace = "google_workspace"
        case microsoft365 = "microsoft_365"
        case customMCP = "custom_mcp"
    }

    public enum Scope: String, Sendable {
        case company, channel, person
    }

    /// Connected, or its OAuth grant lapsed and someone must sign in to it again (`needs_reauth`).
    public enum Status: String, Sendable {
        case connected
        case needsReauth = "needs_reauth"
    }

    public let id: String
    public let slug: String
    public let name: String
    public let provider: Open<Provider>
    public let scope: Open<Scope>
    public let channelID: String?
    public let status: Open<Status>
    public let lastError: String?

    public init(
        id: String, slug: String, name: String, provider: Open<Provider>, scope: Open<Scope>, channelID: String? = nil, status: Open<Status>,
        lastError: String? = nil
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.provider = provider
        self.scope = scope
        self.channelID = channelID
        self.status = status
        self.lastError = lastError
    }

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, provider, scope, status
        case channelID = "channel_id"
        case lastError = "last_error"
    }
}

/// The computers the caller's work runs on (`GET /v1/runners`, WIRE.md 4o): every Cloud runner of the company and the caller's own
/// Macs, never another person's.
public struct Runners: Codable, Equatable, Sendable {
    public let runners: [CompanyRunner]

    public init(runners: [CompanyRunner]) {
        self.runners = runners
    }
}

/// A runner (WIRE.md 4o) as Configure lists it: its name, Cloud or a person's Mac, whether it is reached, and how many of the computers it may
/// hold it holds.
public struct CompanyRunner: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case cloud = "cloud_incus"
        case mac = "personal_mac"
    }

    /// Reached; not reached; reached and finishing the computers it holds, taking no new one (W3).
    public enum Status: String, Sendable {
        case online, offline, draining
    }

    public let id: String
    public let name: String
    public let kind: Open<Kind>
    public let status: Open<Status>
    public let activeComputers: Int
    public let maxComputers: Int
    /// Its system and architecture as the runner reported them; empty until it connected once.
    public let os: String?
    public let arch: String?
    /// When it was last heard from; none before its first heartbeat.
    public let lastSeen: Date?

    public init(
        id: String, name: String, kind: Open<Kind>, status: Open<Status>, activeComputers: Int, maxComputers: Int, os: String? = nil, arch: String? = nil,
        lastSeen: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.status = status
        self.activeComputers = activeComputers
        self.maxComputers = maxComputers
        self.os = os
        self.arch = arch
        self.lastSeen = lastSeen
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, status, os, arch
        case activeComputers = "active_computers"
        case maxComputers = "max_computers"
        case lastSeen = "last_seen"
    }
}

/// What a `foundations.changed` tells (WIRE.md 4p, 4zr): that a routine, a skill, an integration, an agent's offer or a connector was
/// made, changed or deleted, and which one, so a list of that kind is read again.
public struct FoundationChange: Codable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case routine, skill, integration, agent, connector
    }

    public let kind: Open<Kind>
    public let id: String

    public init(kind: Open<Kind>, id: String) {
        self.kind = kind
        self.id = id
    }
}

extension Endpoint where Response == People {
    public static var people: Self {
        Self(.get, Route.people)
    }
}

extension Endpoint where Response == CompanyAgents {
    public static var companyAgents: Self {
        Self(.get, Route.companyAgents)
    }
}

extension Endpoint where Response == CompanyRoutineAgent {
    /// One visible company agent by routine id or slug (`GET /v1/company/agents/{id}`, WIRE.md 4zo S7).
    public static func companyAgent(_ id: String) -> Self {
        Self(.get, Route.companyAgents + [id])
    }
}

extension Endpoint where Response == Routines {
    public static var routines: Self {
        Self(.get, Route.routines)
    }
}

extension Endpoint where Response == Routine {
    /// One visible routine by id or slug (`GET /v1/routines/{id}`, WIRE.md 4zo S7).
    public static func routine(_ id: String) -> Self {
        Self(.get, Route.routines + [id])
    }
}

extension Endpoint where Response == NoContent {
    /// Resumes routine `id`, paused by the server after its runs failed in a row (WIRE.md 4r and 4v, K3e): its failures are cleared and
    /// it is on again, its `agent_paused` item ending by its own `inbox.removed`; resumed already, it is answered as it is. Its owner or an
    /// admin alone may (`403`). The routine it answers is not read: what it changed reaches the app by the stream.
    public static func resume(routine id: String) -> Self {
        Self(.post, Route.routines + [id], action: "resume")
    }
}

extension Endpoint where Response == RoutineRuns {
    /// A page of the newest runs of routine `id` the caller sees (1 to 100), optionally older than `before` (S3).
    public static func runs(ofRoutine id: String, before: String? = nil, limit: Int) -> Self {
        Self(.get, Route.routines + [id, "runs"], query: [("before", before), ("limit", String(limit))])
    }
}

extension Endpoint where Response == NoContent {
    /// Turns routine `id` off (`PUT /v1/routines/{id}` with `enabled: false`, WIRE.md 4p): it is a company agent paused, which
    /// ``resume(routine:)`` turns on again. Its owner or an admin alone may (`403`). What it changed reaches the app by the stream.
    public static func pause(routine id: String) throws(SailError) -> Self {
        Self(.put, Route.routines + [id], body: try SailJSON.encode(RoutineEnabled(enabled: false)))
    }

    /// Runs routine `id` now, by hand (`POST /v1/routines/{id}:run`, WIRE.md 4p): its owner or an admin alone may (`403`), and not
    /// while a run of it is open (`409`). The run it answers is not read: it reaches the app by the stream, as every run does.
    public static func runNow(routine id: String) -> Self {
        Self(.post, Route.routines + [id], action: "run")
    }
}

extension Endpoint where Response == Skills {
    public static var skills: Self {
        Self(.get, Route.skills)
    }

    /// The caller's own personal skills (`GET /v1/me/skills`, WIRE.md 4x, W2).
    public static var personalSkills: Self {
        Self(.get, Route.personalSkills)
    }
}

extension Endpoint where Response == Integrations {
    public static var integrations: Self {
        Self(.get, Route.integrations)
    }
}

extension Endpoint where Response == Connectors {
    public static var connectors: Self {
        Self(.get, Route.connectors)
    }
}

extension Endpoint where Response == Runners {
    public static var runners: Self {
        Self(.get, Route.runners)
    }
}
