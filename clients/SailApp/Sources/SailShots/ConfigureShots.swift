import Foundation
import SailAPI
import SailPanels
import SailSession
import SailShell

/// Configure's pages drawn from a store over the shots' own control plane (``ConfigureDesk``), as the app draws them: the person an
/// admin of Standard Applied with a day's spend against its cap, two channels; five company agents (one that needs the person's
/// sign-in, one working at its desk, one paused after failed runs, one on a schedule, one idle) and two coding agents; the scheduled
/// one's routine with two triggers and its runs; the server itself, Cloud servers and a Mac; skills of the company's and the person's
/// own; connectors of the company's, one whose sign-in lapsed, and a channel's. An enrolment of a machine is answered as its shot
/// asks (``Enroll``).
@MainActor
enum ConfigureShots {
    /// The agent whose page the agent's shots open, the skill, and the machine.
    static let chief = "a1", skill = "s1", machine = "n2"

    /// Where the enrolment's form stands in a shot: as it opens, a name typed, the server's refusal over it, its write under way,
    /// and the machine's token shown once.
    enum Enroll {
        case empty, filled, refused, busy, token
    }

    /// The store over `desk`, started, once what `page` draws is read; the pages over it showing `page` with `open` opened.
    static func pages(_ page: ConfigurePage, open: ConfigureOpened?, admin: Bool, desk: ConfigureDesk = ConfigureDesk()) async -> (ConfigureModel, ConfigurePages) {
        let defaults = UserDefaults(suiteName: "sail.shots.configure") ?? .standard
        defaults.removePersistentDomain(forName: "sail.shots.configure")
        let configure = ConfigureModel(defaults: defaults)
        configure.show(page, open: open)
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        pages.reach = { SailClient(transport: ConfigureDesk(), token: "shots") }
        pages.now = { ConfigureDesk.now }
        pages.agents.now = { ConfigureDesk.now }
        let capabilities: [Open<Capability>] = admin ? [.known(.read), .known(.write), .known(.admin)] : [.known(.read), .known(.write)]
        pages.standing = { AgentsStanding(Whoami(role: .known(admin ? .admin : .member), capabilities: capabilities)) }
        let store = SessionStore(client: SailClient(transport: desk, token: "shots"))
        store.onChange = { [weak pages] changed in pages?.told(changed) }
        store.start()
        await until { store.me != nil }
        pages.use(store)
        pages.show(page, open: open)
        await until { drawn(page, open: open, pages) }
        await pages.people.reading?.value
        return (configure, pages)
    }

    /// The enrolment's form put where `enroll` says, through what the person would do: a kind chosen and a name typed, then Enroll.
    static func put(_ enrollment: RunnerEnrollment, at enroll: Enroll) async {
        guard enroll != .empty else { return }
        enrollment.draft.kind = .cloud
        enrollment.draft.name = "hetzner-3"
        guard enroll != .filled else { return }
        enrollment.submit()
        if enroll == .busy { return await until { enrollment.busy } }
        await enrollment.sending?.value
    }

    /// Whether what `page` draws is read whole.
    static func drawn(_ page: ConfigurePage, open: ConfigureOpened?, _ pages: ConfigurePages) -> Bool {
        switch page {
        case .company, .environments, .account: true
        case .templates: pages.templates.list.map { $0.state != .reading } == true
        case .agents where open.map(ConfigureAgentEdit.isForm) == true: pages.agents.editing.editor?.state == .shown
        case .agents:
            pages.store?.routines?.value != nil && (open == nil ? pages.agents.panel.state == .listed : pages.agents.agent?.state == .shown && pages.agents.agent?.runs != .reading)
        case .skills: open?.id == nil ? pages.foundation?.state == .listed : pages.skill?.state == .shown
        case .connectors: pages.foundation?.state == .listed
        case .compute: pages.foundation?.state == .listed && (open?.id == nil || pages.compute.machine?.state == .shown)
        }
    }

    /// Waits, a turn at a time and a bounded number of turns, until `holds`.
    static func until(_ holds: () -> Bool) async {
        for _ in 0 ..< 100_000 where !holds() {
            await Task.yield()
        }
    }
}

/// What the shots' control plane answers Configure's reads with, its stream open and silent; and an enrolment as `enroll` says: the
/// machine made with a token no server ever gave, a refusal, or no answer while the shot is drawn.
struct ConfigureDesk: Transport {
    var enroll: ConfigureShots.Enroll?
    var agent: AgentShots.Stand?

    /// What an enrolment is answered with: the machine and its token, shown once.
    static var enrolled: [String: Any] { [
        "schema_version": 1, "runner_token": "sail_run_shown0once0in0this0shot0only0", "connect_url": "wss://sail.standardapplied.com/v1/runner/connect",
        "connect_command": "SAIL_RUNNER_TOKEN='sail_run_shown0once0in0this0shot0only0' sail runner connect --url 'wss://sail.standardapplied.com/v1/runner/connect' --kind cloud_incus",
        "runner": ["id": "n4", "name": "hetzner-3", "kind": "cloud_incus", "status": "offline", "active_computers": 0, "max_computers": 16],
    ] }

    /// The server's refusal of an enrolment.
    static var refused: [String: Any] { [
        "schema_version": 1, "error": ["code": "conflict", "message": "A machine named hetzner-3 is enrolled already. Choose another name.", "field_errors": [] as [Any]],
    ] }

    static let now = (try? Date("2026-12-30T00:00:00Z", strategy: .iso8601)) ?? Date()

    static func at(_ seconds: Double) -> String {
        now.addingTimeInterval(seconds).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static var bodies: [String: [String: Any]] { [
        "GET /v1/me": [
            "schema_version": 1, "inbox_open": 0, "inbox_needs_you": 0, "running": 1, "tasks_open": 0, "unread_threads": 0,
            "person": ["id": "p3", "name": "Uday Chandra", "role": "admin"],
            "server": ["id": "s1", "name": "Standard Applied", "daily_budget_cents": 12000, "daily_spent_cents": 4180],
            "channels": [
                ["id": "c1", "name": "sail", "agents_paused": false, "unread": false, "needs_you": false, "pinned": false, "notifications": "all"],
                ["id": "c2", "name": "infra", "agents_paused": false, "unread": false, "needs_you": false, "pinned": false, "notifications": "all"],
            ],
        ],
        "GET /v1/people": [
            "schema_version": 1,
            "people": [
                ["id": "p1", "name": "Ada Lovelace", "handle": "ada", "role": "member", "passkeys": 1],
                ["id": "p2", "name": "Grace Hopper", "handle": "grace", "role": "member", "passkeys": 2],
                ["id": "p3", "name": "Uday Chandra", "handle": "uday", "role": "admin", "passkeys": 2],
            ],
        ],
        "GET /v1/company/agents": [
            "schema_version": 1,
            "agents": [
                ["id": "claude-code", "name": "Claude Code", "harness": "claude-code", "asks_first": true, "channels": ["c1", "c2"], "signed_in": true, "auth_source": "subscription"],
                ["id": "codex", "name": "Codex CLI", "harness": "codex", "asks_first": false, "channels": ["c1"], "signed_in": false],
            ],
            "company_agents": [
                [
                    "id": "a1", "slug": "chief-of-staff", "name": "Chief of Staff", "channel_id": "c1", "runtime_kind": "harness", "harness": "claude-code",
                    "enabled": true, "status": "idle", "next_run_at": at(52200), "thread_id": "d1", "signed_in": true, "auth_source": "subscription",
                    "description": "Weekday morning briefing: open tasks, approvals waiting on someone, and the threads at work.",
                ],
                [
                    "id": "a2", "slug": "release-captain", "name": "Release captain", "channel_id": "c2", "runtime_kind": "harness", "harness": "codex",
                    "enabled": true, "status": "working", "thread_id": "d2", "signed_in": true,
                ],
                [
                    "id": "a3", "slug": "intake-counsel", "name": "Intake counsel", "channel_id": "c1", "runtime_kind": "helios", "enabled": false,
                    "status": "paused", "paused_reason": "Container failed to start", "consecutive_failures": 3,
                ],
                [
                    "id": "a4", "slug": "court-watch", "name": "Court watch", "channel_id": "c2", "runtime_kind": "helios", "enabled": true, "status": "idle",
                    "description": "Watches the docket and posts new filings.", "last_run_at": at(-7200),
                ],
                [
                    "id": "a5", "slug": "deal-desk", "name": "Deal desk", "channel_id": "c1", "runtime_kind": "harness", "harness": "claude-code",
                    "enabled": true, "status": "idle", "needs_sign_in_by": "p3", "signed_in": true,
                ],
            ],
        ],
        "GET /v1/routines": [
            "schema_version": 1,
            "routines": [
                [
                    "id": "a1", "name": "Chief of Staff", "channel_id": "c1", "owner_id": "p3", "enabled": true, "trigger_kind": "schedule",
                    "schedule_cron": "30 8 * * 1-5", "timezone": "UTC", "thread_mode": "reuse_thread", "daily_budget_cents": 2000, "daily_spent_cents": 342,
                    "next_run_at": at(52200), "last_run": ["at": at(-34200), "status": "completed"],
                    "triggers": [
                        [
                            "id": "t2", "routine_id": "a1", "kind": "event", "enabled": true, "event_type": "thread.added", "event_channel_id": "c1",
                            "created_at": at(-86400), "updated_at": at(-86400),
                        ],
                    ],
                ],
                ["id": "a2", "name": "Release captain", "channel_id": "c2", "owner_id": "p1", "enabled": true, "trigger_kind": "manual", "last_run": ["at": at(-240), "status": "running"]],
                ["id": "a3", "name": "Intake counsel", "channel_id": "c1", "owner_id": "p3", "enabled": false, "trigger_kind": "manual"],
                ["id": "a4", "name": "Court watch", "channel_id": "c2", "owner_id": "p2", "enabled": true, "trigger_kind": "manual"],
                ["id": "a5", "name": "Deal desk", "channel_id": "c1", "owner_id": "p3", "enabled": true, "trigger_kind": "manual"],
            ],
        ],
        "GET /v1/routines/a1/runs": [
            "schema_version": 1,
            "runs": [
                [
                    "id": "u1", "routine_id": "a1", "status": "completed", "started_at": at(-34200), "ended_at": at(-34164), "thread_id": "d1",
                    "summary": "Briefed on 4 open tasks and 2 approvals waiting.", "billing_source": "api_key", "cost_cents": 34, "trigger_source": "schedule",
                ],
                ["id": "u2", "routine_id": "a1", "status": "noop", "started_at": at(-120600), "ended_at": at(-120588), "thread_id": "d1", "trigger_source": "schedule"],
                [
                    "id": "u3", "routine_id": "a1", "status": "failed", "started_at": at(-207000), "ended_at": at(-206990), "thread_id": "d1",
                    "error": "The sandbox did not start in time.", "trigger_source": "schedule",
                ],
            ],
        ],
        "GET /v1/runners": [
            "schema_version": 1,
            "runners": [
                ["id": "local", "name": "This server", "kind": "local_incus", "status": "online", "local": true, "active_computers": 2, "max_computers": 8, "os": "linux", "arch": "amd64"],
                ["id": "n1", "name": "cloud-1", "kind": "cloud_incus", "status": "online", "active_computers": 3, "max_computers": 16, "os": "linux", "arch": "amd64"],
                [
                    "id": "n2", "name": "hetzner-2", "kind": "cloud_incus", "status": "draining", "active_computers": 1, "max_computers": 8, "os": "linux", "arch": "amd64",
                    "last_seen": at(-95),
                ],
                [
                    "id": "n3", "name": "Uday's MacBook Pro", "kind": "personal_mac", "status": "online", "active_computers": 1, "max_computers": 2, "os": "macOS", "arch": "arm64",
                    "owner_id": "p3",
                ],
            ],
        ],
        "GET /v1/skills": [
            "schema_version": 1,
            "skills": [
                [
                    "id": "s1", "slug": "release-notes", "name": "Release notes", "description": "Draft user-facing release notes from merged commits.",
                    "auto_attach": true, "version": 3, "updated_by": "p1", "updated_by_name": "Ada Lovelace", "updated_at": at(-3600),
                    "content_md": "# Release notes\n\nSummarize **user-visible** changes, newest first.\n\n- One line a change\n- Link the pull request\n",
                ],
                ["id": "s2", "slug": "house-style", "name": "House style", "description": "How Standard Applied writes: plain words, short sentences.", "auto_attach": false, "version": 1],
            ],
        ],
        "GET /v1/me/skills": [
            "schema_version": 1,
            "skills": [["id": "s3", "slug": "pr-checklist", "name": "PR checklist", "description": "Personal review checks before merging.", "auto_attach": false, "version": 1]],
        ],
        "GET /v1/me/connectors": ["schema_version": 1, "connectors": [] as [Any]],
        "GET /v1/connectors": [
            "schema_version": 1,
            "connectors": [
                ["id": "k1", "slug": "stripe", "name": "Company Stripe", "provider": "http_api", "scope": "company", "status": "connected"],
                ["id": "k2", "slug": "mail", "name": "Mail", "provider": "google_workspace", "scope": "company", "status": "needs_reauth"],
                ["id": "k3", "slug": "linear", "name": "Ops Linear", "provider": "http_api", "scope": "channel", "channel_id": "c2", "status": "connected"],
            ],
        ],
    ] }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let route = String(request.route.prefix { $0 != "?" })
        if route == "POST /v1/runners/enroll" { return await enrolment() }
        if let answer = await AgentDesk.answer(route, stand: agent) { return answer }
        if let answer = await SkillShots.answer(request) { return answer }
        guard let body = Self.bodies[route] else { throw .unexpected(route: request.route, status: 404) }
        return HTTPResponse(status: 200, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    /// An enrolment answered as the shot asks; one whose write is under way is never answered.
    private func enrolment() async -> HTTPResponse {
        if enroll == .busy { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } }
        let refused = enroll == .refused
        let body = try? JSONSerialization.data(withJSONObject: refused ? Self.refused : Self.enrolled)
        return HTTPResponse(status: refused ? 409 : 201, headers: ["seq": "2"], body: body ?? Data())
    }

    func open(_: HTTPRequest) async throws(SailError) -> HTTPStream {
        HTTPStream(status: 200, headers: ["content-type": "text/event-stream"], body: AsyncThrowingStream { _ in })
    }
}
