import Foundation
import SailAPI
import SailPanels
import SailShell

/// A company agent's form drawn for its frames, over the shots' control plane: a new agent's form as it opens, filled, refused
/// under a field (with what to do) and over the form, and its write under way; an agent's form with its triggers and grants, a trigger of each kind
/// being entered and one of its own opened, Advanced open, another person's change told; and a webhook a save made, shown once.
@MainActor
enum AgentShots {
    /// Where the form stands in a shot.
    enum Stand: Equatable, Sendable {
        case empty, filled, refused, refusedForm, busy, webhook
        case refusedTrigger
        case edit, advanced
        case entering(RoutineTrigger.Kind)
        case weekly, cron
        case opened(String)
    }

    private static func scene(_ name: String, _ stand: Stand, tall: Double? = nil) -> Shots.Scene {
        let new = [Stand.empty, .filled, .refused, .refusedForm, .busy, .webhook].contains(stand)
        return .configure(.agents, name, admin: true, open: new ? .new : .edit(ConfigureShots.chief), stand: .agent(stand), tall: tall)
    }

    static let scenes = [
        Shots.Scene.configure(.agents, "list", admin: true, tall: 900), Shots.Scene.configure(.agents, "list-member", tall: 900),
        scene("new", .empty, tall: 1040), scene("new-filled", .filled, tall: 1360), scene("new-refused", .refused, tall: 1360),
        scene("new-refused-form", .refusedForm, tall: 1360), scene("new-busy", .busy, tall: 1360), scene("webhook", .webhook),
        scene("edit", .edit, tall: 1560), scene("edit-trigger-refused", .refusedTrigger, tall: 1600), scene("edit-advanced", .advanced, tall: 2040),
        scene("trigger-schedule", .entering(.schedule), tall: 1900), scene("trigger-event", .entering(.event), tall: 1860),
        scene("trigger-webhook", .entering(.webhook), tall: 1700), scene("trigger-manual", .entering(.manual), tall: 1700),
        scene("trigger-weekly", .weekly, tall: 1860), scene("trigger-cron", .cron, tall: 1860), scene("trigger-own", .opened("own"), tall: 1860), scene("trigger-saved-webhook", .opened("t3"), tall: 1700),
    ]

    /// The form put where `stand` says, through what the person would do.
    static func put(_ pages: ConfigurePages, at stand: Stand) async {
        let edit = pages.agents.editing
        edit.server = { URL(string: "https://sail.standardapplied.com") }
        await ConfigureShots.until { edit.form != nil }
        switch stand {
        case .empty, .edit: break
        case .advanced: edit.advanced = true
        case .refusedTrigger:
            edit.turn(trigger: "t2", on: false)
            edit.submit()
            await edit.saving?.value
        case let .entering(kind):
            edit.enter(trigger: nil)
            edit.pick(kind)
        case let .opened(row): edit.enter(trigger: row)
        case .weekly, .cron:
            edit.enter(trigger: nil)
            edit.entry?.draft.preset = stand == .weekly ? .weekly : .custom
            edit.entry?.draft.cron = "0 9 1 *"
            edit.entry?.time = "25:00"
            edit.entry?.draft.zone = stand == .weekly ? "Chicago" : "UTC"
        case .filled, .refused, .refusedForm, .busy, .webhook:
            fill(edit, webhook: stand == .webhook)
            guard stand != .filled else { return }
            edit.submit()
            if stand == .busy { return await ConfigureShots.until { edit.form?.saving == true } }
            await edit.saving?.value
        }
    }

    private static func fill(_ edit: ConfigureAgentEdit, webhook: Bool) {
        edit.values.name = "Deal desk"
        edit.values.channelID = "c1"
        edit.values.instructions = "You keep every renewal moving.\nStart from the account's last two quotes, and never promise a discount."
        edit.values.prompt = "Review the renewals due this week and draft the follow-ups."
        edit.type(.daily, "20")
        if webhook {
            edit.enter(trigger: nil)
            edit.pick(.webhook)
            edit.takeEntry()
            return
        }
        edit.enter(trigger: nil)
        edit.takeEntry()
        edit.enter(trigger: nil)
        edit.pick(.event)
        edit.takeEntry()
        edit.grant(.knowledgeRead, in: "c2", true)
        edit.grant(.postMessage, in: "c2", true)
    }

}

/// What the shots' control plane answers an agent's form with: the agent read whole, its triggers and its grants, and a create and a
/// webhook's create as the shot's stand says.
enum AgentDesk {
    /// The agent a save makes here.
    static let made = "a9"

    private static var routine: [String: Any] { [
        "schema_version": 1, "id": "a1", "slug": "chief-of-staff", "name": "Chief of Staff", "channel_id": "c1", "channel_name": "sail", "owner_id": "p3",
        "created_by": "p3", "created_at": ConfigureDesk.at(-864_000), "updated_at": ConfigureDesk.at(-86400), "enabled": true, "trigger_kind": "schedule",
        "schedule_cron": "30 8 * * 1-5", "timezone": "America/Chicago", "thread_mode": "reuse_thread", "daily_budget_cents": 2000, "daily_spent_cents": 342,
        "budget_cents": 250, "approval_policy": "ask_outbound", "runtime_kind": "harness", "agent": "claude-code", "has_webhook_secret": false,
        "next_run_at": ConfigureDesk.at(52200), "prompt": "Brief the channel on open tasks, approvals waiting on someone, and the threads at work.",
        "instructions_md": "You are the chief of staff for this channel.\nLead with what is blocked, name who it waits on, and keep it under ten lines.",
        "precheck_command": "test -s /tmp/briefing-queue", "silent_on_noop": true,
    ] }

    private static var triggers: [[String: Any]] { [
        [
            "id": "t2", "routine_id": "a1", "kind": "event", "enabled": true, "event_type": "task.changed", "event_stage": "in_review", "event_channel_id": "c1",
            "created_at": ConfigureDesk.at(-86400), "updated_at": ConfigureDesk.at(-86400),
        ],
        ["id": "t3", "routine_id": "a1", "kind": "webhook", "enabled": false, "has_webhook_secret": true, "created_at": ConfigureDesk.at(-86400), "updated_at": ConfigureDesk.at(-86400)],
    ] }

    private static var grants: [[String: Any]] { [
        ["id": "g1", "routine_id": "a1", "channel_id": "c2", "channel_name": "infra", "action": "knowledge_read", "granted_by": "p3", "created_at": ConfigureDesk.at(-86400)],
        ["id": "g2", "routine_id": "a1", "channel_id": "c2", "channel_name": "infra", "action": "post_message", "granted_by": "p3", "created_at": ConfigureDesk.at(-86400)],
    ] }

    private static func refusal(_ code: String, _ message: String, field: String? = nil, remedy: String? = nil) -> [String: Any] {
        let fields = field.map { [["field": $0, "message": message].merging(remedy.map { ["remedy": $0] } ?? [:]) { _, new in new }] } ?? []
        return ["schema_version": 1, "error": ["code": code, "message": message, "field_errors": fields] as [String: Any]]
    }

    /// The answer to `route` where it is one of the form's own, as `stand` says; nil for any other route. A create whose write is
    /// under way in its shot is never answered.
    static func answer(_ route: String, stand: AgentShots.Stand?) async -> HTTPResponse? {
        let (status, body): (Int, [String: Any])
        switch route {
        case "GET /v1/routines/a1": (status, body) = (200, routine)
        case "GET /v1/routines/a1/triggers": (status, body) = (200, ["schema_version": 1, "triggers": triggers])
        case "GET /v1/routines/a1/grants": (status, body) = (200, ["schema_version": 1, "grants": grants])
        case "POST /v1/routines":
            switch stand {
            case .busy:
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                return nil
            case .refused: (status, body) = (409, refusal("conflict", "Agent slug 'deal-desk' already exists.", field: "slug", remedy: "Try 'deal-desk-2'."))
            case .refusedForm: (status, body) = (403, refusal("forbidden", "Only a member of # sail may make an agent at home there."))
            default:
                var made = routine
                made.merge(["id": Self.made, "slug": "deal-desk", "name": "Deal desk", "trigger_kind": "manual"]) { _, new in new }
                made["schedule_cron"] = nil
                (status, body) = (201, made)
            }
        case "PUT /v1/routines/a1/triggers/t2":
            (status, body) = (422, refusal("invalid_request", "You are not a member of the channel this trigger watches.", field: "event_channel_id", remedy: "Join # sail, or pick a channel you are in."))
        case "POST /v1/routines/a9/triggers":
            (status, body) = (201, [
                "schema_version": 1, "id": "t9", "routine_id": Self.made, "kind": "webhook", "enabled": true, "has_webhook_secret": true,
                "created_at": ConfigureDesk.at(0), "updated_at": ConfigureDesk.at(0), "webhook_secret": "whsec_shown0once0in0this0shot0only0",
            ])
        default: return nil
        }
        return HTTPResponse(status: status, headers: ["seq": "3"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }
}
