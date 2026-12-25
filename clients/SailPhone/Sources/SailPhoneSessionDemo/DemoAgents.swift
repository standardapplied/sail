import Foundation
import SailAPI

/// The demo server's company agents, for frames of the Agents page and an agent's page (`-fake-agents MODE`): the agents' list
/// (`GET /v1/company/agents`), the routines (`GET /v1/routines`), a routine's runs, and the writes (pause, resume, run now, holding
/// every agent) answered as taken; in the shapes the server's goldens record (`company-agents-harness-auth`,
/// `routines-with-triggers-and-spend`, `routine-runs-quiet`, `server-paused-and-spend`), its names and numbers plainly made up.
///
/// - `busy`: one of each: working, needing the person (signed out, paused after failures), scheduled, paused by a person, idle.
/// - `idle`: every agent at rest. `paused`: `busy` with every agent of the company held. `member`: `busy` seen by a member who owns
///   none of them. `empty`: no agents at all. `failed`: the agents' list refused. `loading`: never answered. `many`: 300 agents.
public struct DemoAgents: DemoScript {
    public enum Mode: String, Sendable {
        case busy, idle, paused, member, empty, failed, loading, many
        /// `busy`, the server refusing to hold every agent.
        case pauseFails = "pause-fails"
    }

    let mode: Mode
    let company: DemoCompany

    public init(mode: Mode, company: DemoCompany = DemoCompany()) {
        self.mode = mode
        self.company = company
    }

    /// The demo's agents, by id.
    public enum Known {
        public static let release = agent(1), chief = agent(2), deal = agent(3), engLead = agent(4), court = agent(5)
        public static let scout = agent(6), sweeper = agent(7), pricing = agent(8), outreach = agent(9), close = agent(10)

        static func agent(_ index: Int) -> String {
            "00000000-0000-7000-8000-" + String(format: "%012d", 1200 + index)
        }
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        let parts = path.split(separator: "/").map(String.init)
        switch (request.method, parts) {
        case (.get, ["v1", "company", "agents"]):
            if mode == .loading { try? await Task.sleep(for: .seconds(3600)) }
            if mode == .failed { return Self.refused(503, code: "unavailable", "The server could not read its agents. Try again in a moment.") }
            return Self.json(CompanyAgents(agents: harnesses, companyAgents: mode == .empty ? nil : agents(now: Date())))
        case (.get, ["v1", "routines"]):
            return Self.json(Routines(routines: mode == .empty ? [] : routines(now: Date())))
        case (.get, let route) where route.count == 4 && route[1] == "routines" && route[3] == "runs":
            return Self.json(RoutineRuns(runs: Self.runs(of: route[2], now: Date())), seq: false)
        case (.get, ["v1", "whoami"]) where mode == .member:
            return Self.json(Whoami(fde: "uday", name: "uday", displayName: "Uday", role: .known(.member), capabilities: [.known(.read), .known(.write)]), seq: false)
        case (.get, ["v1", "me"]) where mode == .paused:
            return try? held(goldens)
        case (.put, let route) where route.count == 3 && route[1] == "routines", (.post, let route) where route.count == 3 && route[1] == "routines":
            return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: Data(#"{"schema_version":1}"#.utf8))
        case (.patch, ["v1", "server"]) where mode == .pauseFails:
            return Self.refused(503, code: "unavailable", "The server could not save that just now. Try again in a moment.")
        case (.patch, ["v1", "server"]):
            return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: Data(#"{"id":"demo","schema_version":1}"#.utf8))
        default:
            return nil
        }
    }

    private var harnesses: [CompanyAgent] {
        let channels = [DemoCompany.recordedChannel]
        return [
            CompanyAgent(id: "claude-code", name: "Claude Code", harness: "claude-code", asksFirst: true, channels: channels, signedIn: true, authSource: .known(.subscription), signInFlow: .known(.pasteCode)),
            CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: channels, signedIn: false, signInFlow: .known(.deviceCode)),
            CompanyAgent(id: "antigravity", name: "Antigravity", harness: "antigravity", asksFirst: false, channels: channels, signedIn: true, authSource: .known(.apiKey), signInFlow: .known(.pasteCode)),
        ]
    }

    /// One company agent of the demo, as the agents' list says it.
    private struct Spec {
        let id: String
        let name: String
        let about: String?
        let harness: String?
        var status = CompanyRoutineAgent.Status.idle
        var enabled = true
        var next: TimeInterval?
        var desk: String?
        var why: String?
        var failures: Int?
        var waitsOnMe = false
        /// Another person, its owner, must sign in for its own runs.
        var waitsOnOwner = false
        var cron: String?
        var lastRun: (ChannelThread.Desk.Run.Status, TimeInterval)?
        var spent: Int?
        var budget: Int?
    }

    private func specs(now: Date) -> [Spec] {
        let idle = mode == .idle
        let desk = DemoThreads.Known.chiefOfStaff
        return [
            Spec(id: Known.release, name: "Release Captain", about: "Cuts the weekly release and writes its notes.", harness: "claude-code",
                 status: idle ? .idle : .working, desk: DemoThreads.Known.release, waitsOnOwner: !idle, cron: "0 16 * * 5",
                 lastRun: (idle ? .completed : .running, idle ? -86_400 : -240)),
            Spec(id: Known.chief, name: "Chief of Staff", about: "Weekday morning brief: open tasks, approvals, active threads.", harness: "claude-code",
                 next: 2 * 3600 + 600, desk: desk, cron: "30 8 * * 1-5", lastRun: (.completed, -22 * 3600)),
            Spec(id: Known.deal, name: "Deal Desk", about: "Watches renewals and drafts the follow-ups.", harness: "claude-code",
                 next: idle ? 5 * 3600 : nil, waitsOnMe: !idle, cron: "0 10 * * 1-5", lastRun: (.failed, -3 * 3600)),
            Spec(id: Known.engLead, name: "Eng Lead", about: "Watches CI and release pipelines.", harness: "claude-code",
                 status: idle ? .idle : .paused, enabled: idle, why: idle ? nil : "It could not reach GitHub.", failures: idle ? nil : 3, cron: "0 9 * * 1-5",
                 lastRun: (.failed, -5 * 3600)),
            Spec(id: Known.court, name: "Court Watch", about: "Checks the court dockets for the open matters.", harness: "codex",
                 status: idle ? .idle : .paused, enabled: idle, waitsOnOwner: !idle, cron: "0 7 * * *", lastRun: (.noop, -2 * 86_400)),
            Spec(id: Known.scout, name: "Research Scout", about: "Answers research questions when mentioned.", harness: nil, lastRun: (.completed, -3 * 86_400), spent: 0, budget: 500),
            Spec(id: Known.sweeper, name: "Inbox Sweeper", about: "Triages the shared inbox every two hours.", harness: nil,
                 next: idle ? 40 * 60 : -3 * 60, cron: "0 */2 * * *", lastRun: (.failed, -123 * 60), spent: 342, budget: 2000),
            Spec(id: Known.outreach, name: "Outreach Writer", about: "Drafts the weekly customer update.", harness: "claude-code",
                 next: 26 * 3600, waitsOnOwner: !idle, cron: "0 9 * * 1", lastRun: (.completed, -6 * 86_400)),
            Spec(id: Known.close, name: "Month-end Close", about: "Reconciles the books on the first of the month.", harness: nil,
                 next: 6 * 86_400, cron: "0 9 1 * *", lastRun: (.completed, -24 * 86_400), spent: 0, budget: 1000),
            Spec(id: Known.pricing, name: "Pricing Analyst", about: "Builds the pricing models the sales team asks for.", harness: nil,
                 status: idle ? .idle : .working, lastRun: (idle ? .completed : .running, idle ? -4 * 86_400 : -720), spent: 1180, budget: 5000),
        ]
    }

    private func agents(now: Date) -> [CompanyRoutineAgent] {
        guard mode != .many else {
            return (0 ..< 300).map { (index: Int) -> CompanyRoutineAgent in
                let name = String(format: "Demo agent %03d", index + 1)
                let works: Bool = index % 37 == 0
                let next: Date? = index % 3 == 0 ? now.addingTimeInterval(Double(index + 1) * 300) : nil
                return CompanyRoutineAgent(
                    id: Known.agent(100 + index), slug: "agent-\(index)", name: name, channelID: DemoCompany.recordedChannel,
                    runtimeKind: "helios", status: .known(works ? .working : .idle), nextRunAt: next
                )
            }
        }
        return specs(now: now).map { spec in
            CompanyRoutineAgent(
                id: spec.id, slug: spec.name.lowercased().replacingOccurrences(of: " ", with: "-"), name: spec.name, description: spec.about,
                channelID: DemoCompany.recordedChannel, runtimeKind: spec.harness == nil ? "helios" : "harness", harness: spec.harness, enabled: spec.enabled,
                status: .known(spec.status), lastRunAt: spec.lastRun.map { now.addingTimeInterval($0.1) }, threadID: spec.desk,
                nextRunAt: spec.enabled ? spec.next.map(now.addingTimeInterval) : nil, pausedReason: spec.why, consecutiveFailures: spec.failures,
                signedIn: spec.harness.map { _ in !spec.waitsOnMe }, authSource: spec.harness != nil && !spec.waitsOnMe ? .known(.subscription) : nil,
                needsSignInBy: spec.waitsOnMe ? DemoThreads.me : spec.waitsOnOwner ? DemoThreads.bob : nil
            )
        }
    }

    private func routines(now: Date) -> [Routine] {
        let owner = mode == .member ? DemoThreads.bob : DemoThreads.me
        guard mode != .many else { return [] }
        return specs(now: now).map { spec in
            let made = now.addingTimeInterval(-30 * 86_400)
            let triggers: [RoutineTrigger]? = spec.id == Known.chief ? [
                RoutineTrigger(
                    id: Known.agent(900), routineID: spec.id, kind: .known(.event), eventType: .known(.threadAdded), eventChannelID: DemoCompany.id(1),
                    createdAt: made, updatedAt: made
                ),
            ] : nil
            return Routine(
                id: spec.id, name: spec.name, channelID: DemoCompany.recordedChannel, trigger: .known(spec.cron == nil ? .manual : .schedule), schedule: spec.cron,
                timezone: "Europe/London", enabled: spec.enabled, ownerID: spec.waitsOnOwner ? DemoThreads.bob : owner, description: spec.about,
                threadMode: .known(spec.desk == nil ? .newThread : .reuseThread), threadID: spec.desk, triggers: triggers,
                lastRun: spec.lastRun.map { ChannelThread.Desk.Run(status: .known($0.0), at: now.addingTimeInterval($0.1)) },
                nextRunAt: spec.enabled ? spec.next.map(now.addingTimeInterval) : nil, dailyBudgetCents: spec.budget, dailySpentCents: spec.spent
            )
        }
    }

    /// Twenty runs of `routine`, newest first, a few of each result.
    static func runs(of routine: String, now: Date) -> [RoutineRun] {
        let helios = [Known.scout, Known.sweeper, Known.pricing].contains(routine)
        let pattern: [(ChannelThread.Desk.Run.Status, String?, TimeInterval)] = [
            (.completed, "Posted the morning brief: 3 approvals, 2 blocked tasks.", 48),
            (.noop, nil, 6),
            (.failed, "Container failed to start.", 12),
            (.completed, "Drafted 2 follow-ups for review.", 95),
            (.skippedPrecheck, "Skipped precheck: nothing new since the last run.", 1),
        ]
        return (0 ..< 20).map { index in
            let (status, summary, took) = pattern[index % pattern.count]
            let started = now.addingTimeInterval(-Double(index + 1) * 7200 - 300)
            return RoutineRun(
                id: Known.agent(2000 + index), routineID: routine, triggerSource: "schedule", threadID: DemoThreads.Known.chiefOfStaff, status: .known(status),
                billingSource: .known(helios ? .apiKey : .subscription), costCents: helios ? [34, 0, 0, 112, 0][index % 5] : nil,
                summary: status == .failed ? nil : summary, error: status == .failed ? summary : nil, startedAt: started, endedAt: started.addingTimeInterval(took)
            )
        }
    }

    /// The recorded person read as the demo's company, every agent of it held and the day's spend as the golden has it.
    private func held(_ goldens: DemoGoldens) throws -> HTTPResponse {
        let whoami = try? goldens.exchange("whoami", in: "http").object()
        let me = try company.me(try goldens.exchange("me"), personName: (whoami?["display_name"] as? String) ?? "Uday")
        var body = try me.object()
        var server = body["server"] as? [String: Any] ?? [:]
        (server["agents_paused"], server["daily_spent_cents"], server["daily_budget_cents"]) = (true, 1522, 10000)
        body["server"] = server
        return try me.with(body: body).response
    }

    private static func json(_ value: some Encodable, seq: Bool = true) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        let body = (try? encoder.encode(value)) ?? Data()
        return HTTPResponse(status: 200, headers: ["content-type": "application/json"].merging(seq ? ["seq": "1"] : [:]) { one, _ in one }, body: body)
    }

    private static func refused(_ status: Int, code: String, _ message: String) -> HTTPResponse {
        let body = #"{"error":{"code":"\#(code)","field_errors":[],"message":"\#(message)"},"schema_version":1}"#
        return HTTPResponse(status: status, headers: ["content-type": "application/json"], body: Data(body.utf8))
    }
}
