import Foundation
import SailAPI
import Synchronization

/// The demo server's answers to a company agent's edit page (`-fake-agent-writes MODE`), in the shapes the server's goldens record
/// (`routine-get`, `routine-triggers`, `routine-grants`, `routine-created`, `routine-trigger-*-created`, `routine-grant-*`, and the
/// `refusal-routine-*` refusals): Deal Desk read whole, and every write answered as taken, its names and secret plainly made up.
///
/// - `ok`: every write taken. `slow`: a create never answered, for a frame of the check busy. `name-taken`: a create refused for its
///   slug. `bad-cron`: a schedule trigger refused for its cron. `conflict`: Deal Desk read again after someone else renamed it and
///   changed what it asks before.
public struct DemoAgentWrites: DemoScript {
    public enum Mode: String, Sendable {
        case ok, slow
        case nameTaken = "name-taken"
        case badCron = "bad-cron"
        case conflict
    }

    let mode: Mode
    private let reads = Reads()

    /// How many times Deal Desk was read, and the agent made here with its triggers and grants, shared by every copy of the script.
    private final class Reads: Sendable {
        let count = Mutex(0)
        let made = Mutex(Made())
    }

    private struct Made: Sendable {
        var settings: RoutineSettings?
        var triggers: [RoutineTrigger] = []
        var grants: [RoutineGrant] = []
    }

    public init(mode: Mode) {
        self.mode = mode
    }

    /// The agent the demo reads whole: Deal Desk, the Agents page's.
    static let deal = "00000000-0000-7000-8000-000000001203"
    /// What a new agent made here is known by.
    static let made = "00000000-0000-7000-8000-000000001290"
    static let instant = Date(timeIntervalSince1970: 1_798_000_000)

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path: Substring = request.path.split(separator: "?").first ?? Substring(request.path)
        let parts: [String] = path.split(separator: "/").map { (part: Substring) -> String in String(part) }
        guard parts.count >= 2, parts[1] == "routines" else { return nil }
        var body: [String: Any] = [:]
        if let data = request.body, let read = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { body = read }
        switch (request.method, parts.count) {
        case (.get, 3) where parts[2] == Self.deal: return Self.json(settings())
        case (.get, 4) where parts[2] == Self.deal && parts[3] == "triggers": return Self.json(RoutineTriggers(triggers: Self.triggers))
        case (.get, 4) where parts[2] == Self.deal && parts[3] == "grants": return Self.json(RoutineGrants(grants: Self.grants))
        case (.get, 3): return Self.json(reads.made.withLock { $0.settings } ?? made(body))
        case (.get, 4) where parts[3] == "triggers": return Self.json(RoutineTriggers(triggers: reads.made.withLock { $0.triggers }))
        case (.get, 4) where parts[3] == "grants": return Self.json(RoutineGrants(grants: reads.made.withLock { $0.grants }))
        case (.post, 2): return await created(body, goldens: goldens)
        case (.put, 3): return Self.json(changed(parts[2], body))
        case (.delete, _): return HTTPResponse(status: 204, headers: ["seq": "1"], body: Data())
        case (.post, 4) where parts[3] == "triggers": return trigger(parts[2], body, goldens: goldens)
        case (.put, 5) where parts[3] == "triggers": return Self.json(Self.rule(parts[4], routine: parts[2], body))
        case (.post, 4) where parts[3] == "grants":
            let granted = Self.grant(routine: parts[2], body)
            reads.made.withLock { $0.grants.append(granted) }
            return Self.json(granted)
        default: return nil
        }
    }

    /// Deal Desk as the server holds it; renamed and asking before everything once read again under `conflict`.
    private func settings() -> RoutineSettings {
        let read = reads.count.withLock { count -> Int in
            count += 1
            return count
        }
        let theirs = mode == .conflict && read > 1
        return RoutineSettings(
            id: Self.deal, slug: "deal-desk", name: theirs ? "Renewals Desk" : "Deal Desk", channelID: DemoCompany.recordedChannel, ownerID: DemoThreads.me,
            trigger: .known(.manual), prompt: "Review the renewals due this week and draft the follow-ups.", agent: "claude-code",
            threadMode: .known(.newThread), approvalPolicy: .known(theirs ? .askAll : .askOutbound), budgetCents: 400, dailyBudgetCents: 2000, enabled: true,
            instructions: "You keep every renewal moving. Start from the account's last two quotes.", updatedAt: Self.instant
        )
    }

    private static var triggers: [RoutineTrigger] {
        [
            RoutineTrigger(
                id: "trg_demo_schedule", routineID: deal, kind: .known(.schedule), scheduleCron: "0 9 * * 1-5", timezone: "America/Chicago",
                nextRunAt: Date().addingTimeInterval(20 * 3600), createdAt: instant, updatedAt: instant
            ),
            RoutineTrigger(
                id: "trg_demo_event", routineID: deal, kind: .known(.event), eventType: .known(.threadAdded), eventChannelID: DemoCompany.recordedChannel,
                createdAt: instant, updatedAt: instant
            ),
            RoutineTrigger(id: "trg_demo_webhook", routineID: deal, kind: .known(.webhook), hasWebhookSecret: true, createdAt: instant, updatedAt: instant),
        ]
    }

    private static var grants: [RoutineGrant] {
        [
            RoutineGrant(id: "grt_demo_1", routineID: deal, channelID: DemoCompany.id(1), channelName: "design", action: .known(.knowledgeRead)),
            RoutineGrant(id: "grt_demo_2", routineID: deal, channelID: DemoCompany.id(0), channelName: "infra", action: .known(.knowledgeRead)),
            RoutineGrant(id: "grt_demo_3", routineID: deal, channelID: DemoCompany.id(2), channelName: "release-notes", action: .known(.postMessage)),
        ]
    }

    private func created(_ body: [String: Any], goldens: DemoGoldens) async -> HTTPResponse {
        switch mode {
        case .slow:
            try? await Task.sleep(for: .seconds(3600))
            return Self.json(made(body))
        case .nameTaken:
            return (try? goldens.exchange("refusal-routine-slug-taken").response) ?? Self.json(made(body))
        case .ok, .badCron, .conflict:
            let settings = made(body)
            reads.made.withLock { $0 = Made(settings: settings) }
            return Self.json(settings, status: 201)
        }
    }

    /// A routine made of what a create sent.
    private func made(_ body: [String: Any]) -> RoutineSettings {
        RoutineSettings(
            id: Self.made, slug: body["slug"] as? String ?? "new-agent", name: body["name"] as? String ?? "New agent",
            channelID: body["channel_id"] as? String ?? DemoCompany.recordedChannel, ownerID: DemoThreads.me, trigger: .known(.manual),
            prompt: body["prompt"] as? String ?? "", agent: body["agent"] as? String, threadMode: (body["thread_mode"] as? String).map { Open(rawValue: $0) },
            approvalPolicy: (body["approval_policy"] as? String).map { Open(rawValue: $0) }, budgetCents: body["budget_cents"] as? Int,
            dailyBudgetCents: body["daily_budget_cents"] as? Int, enabled: true, runtimeKind: (body["runtime_kind"] as? String).map { Open(rawValue: $0) },
            instructions: body["instructions_md"] as? String, silentOnNoop: body["silent_on_noop"] as? Bool, updatedAt: Self.instant
        )
    }

    /// Deal Desk, or the agent made here, with what a change sent.
    private func changed(_ id: String, _ body: [String: Any]) -> RoutineSettings {
        let held = id == Self.deal ? settings() : made(body)
        return RoutineSettings(
            id: held.id, slug: held.slug, name: body["name"] as? String ?? held.name, channelID: body["channel_id"] as? String ?? held.channelID,
            ownerID: held.ownerID, trigger: held.trigger, prompt: body["prompt"] as? String ?? held.prompt, agent: body["agent"] as? String ?? held.agent,
            threadMode: held.threadMode, approvalPolicy: (body["approval_policy"] as? String).map { Open(rawValue: $0) } ?? held.approvalPolicy,
            budgetCents: body["budget_cents"] as? Int ?? held.budgetCents, dailyBudgetCents: body["daily_budget_cents"] as? Int ?? held.dailyBudgetCents,
            enabled: true, instructions: body["instructions_md"] as? String ?? held.instructions, updatedAt: Self.instant
        )
    }

    private func trigger(_ routine: String, _ body: [String: Any], goldens: DemoGoldens) -> HTTPResponse {
        if mode == .badCron, body["kind"] as? String == "schedule" {
            return (try? goldens.exchange("refusal-routine-trigger-bad-cron").response) ?? Self.json(Self.rule("trg_demo_new", routine: routine, body))
        }
        let id = "trg_demo_" + (body["kind"] as? String ?? "new")
        let made = Self.rule(id, routine: routine, body)
        reads.made.withLock { $0.triggers.append(made) }
        let secret = made.kind == .known(.webhook) ? WebhookSecret("whsec_demo_not_a_real_secret_0001") : nil
        return Self.json(TriggerMade(trigger: made, secret: secret), status: 201)
    }

    private static func rule(_ id: String, routine: String, _ body: [String: Any]) -> RoutineTrigger {
        let kind = Open<RoutineTrigger.Kind>(rawValue: body["kind"] as? String ?? "schedule")
        return RoutineTrigger(
            id: id, routineID: routine, kind: kind, enabled: body["enabled"] as? Bool ?? true, scheduleCron: body["schedule_cron"] as? String,
            timezone: body["timezone"] as? String, eventType: (body["event_type"] as? String).map { Open(rawValue: $0) },
            eventChannelID: body["event_channel_id"] as? String, eventStage: body["event_stage"] as? String,
            hasWebhookSecret: kind == .known(.webhook) ? true : nil, createdAt: instant, updatedAt: instant
        )
    }

    private static func grant(routine: String, _ body: [String: Any]) -> RoutineGrant {
        let channel = body["channel_id"] as? String ?? ""
        return RoutineGrant(id: "grt_demo_" + (body["action"] as? String ?? "") + "_" + channel.suffix(4), routineID: routine, channelID: channel, action: Open(rawValue: body["action"] as? String ?? ""))
    }

    private static func json(_ value: some Encodable, status: Int = 200) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        var body = (try? encoder.encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        body["schema_version"] = 1
        let data = (try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)) ?? Data()
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": "1"], body: data)
    }
}
