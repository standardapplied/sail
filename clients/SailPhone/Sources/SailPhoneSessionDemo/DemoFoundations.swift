import Foundation
import SailAPI

/// The demo server's foundations, for frames of Configure, its pages and a channel's Environment (`-fake-foundations MODE`,
/// `-fake-personal-skills none`, `-fake-environment MODE`): the company's computers (`GET /v1/runners`), skills (`GET /v1/skills`)
/// and the person's own (`GET /v1/me/skills`), integrations (`GET /v1/integrations`) and connectors (`GET /v1/connectors`), the day's
/// spend on the person's server, and every channel's Environment, in the shapes the server's goldens record (`runners`,
/// `runners-draining`, `skills`, `me-skills`, `integrations`, `connectors-list`, `me-server-paused-and-spend`, `environment`,
/// `stream-environment-changed-building`, `stream-environment-changed-editing`, `environment-not-set-up`), its names and numbers
/// plainly made up.
public struct DemoFoundations: DemoScript {
    /// What the lists hold: a company's worth; none; refused; never answered.
    public enum Mode: String, Sendable {
        case full, empty, failed, loading
    }

    /// Where every channel's Environment stands: its template current; building; being edited; its build failed; not set up; refused;
    /// never answered.
    public enum Environment: String, Sendable {
        case current, building, editing, failed
        case notSetUp = "not-set-up"
        case refused, loading
    }

    /// What the person's server says it spent today: as recorded (the person is answered as every other frame has them); $41.80 of
    /// a $120.00 cap; $41.80 with no cap.
    public enum Spend: String, Sendable {
        case recorded, capped, open
    }

    let mode: Mode
    /// The person has skills of their own (in a mode that lists any).
    let personal: Bool
    let environment: Environment
    let spend: Spend
    let company: DemoCompany

    public init(
        mode: Mode = .full, personal: Bool = true, environment: Environment = .current, spend: Spend = .recorded, company: DemoCompany = DemoCompany()
    ) {
        self.mode = mode
        self.personal = personal
        self.environment = environment
        self.spend = spend
        self.company = company
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        let parts = path.split(separator: "/").map(String.init)
        guard request.method == .get else { return nil }
        switch parts {
        case ["v1", "me"] where spend != .recorded:
            return try? spending(goldens)
        case ["v1", "runners"]:
            return await list { Runners(runners: mode == .empty ? [] : Self.runners) }
        case ["v1", "skills"]:
            return await list { Skills(skills: mode == .empty ? [] : Self.skills) }
        case ["v1", "me", "skills"]:
            return await list { Skills(skills: mode == .empty || !personal ? [] : Self.personalSkills) }
        case ["v1", "integrations"]:
            return await list { Integrations(integrations: mode == .empty ? [] : Self.integrations) }
        case ["v1", "connectors"]:
            return await list { Connectors(connectors: mode == .empty ? [] : Self.connectors) }
        case let route where route.count == 4 && route[1] == "channels" && route[3] == "environment":
            return await environment(of: route[2], goldens: goldens)
        default:
            return nil
        }
    }

    private func list(_ body: () -> some Encodable) async -> HTTPResponse {
        if mode == .loading { try? await Task.sleep(for: .seconds(3600)) }
        if mode == .failed { return Self.refused(503, code: "unavailable", "The server could not read its foundations. Try again in a moment.") }
        return Self.json(body())
    }

    /// Channel `id`'s Environment, as the recorded one stands in the state asked.
    private func environment(of id: String, goldens: DemoGoldens) async -> HTTPResponse? {
        switch environment {
        case .loading:
            try? await Task.sleep(for: .seconds(3600))
            return nil
        case .refused: return Self.refused(503, code: "unavailable", "The server could not read this Environment. Try again in a moment.")
        case .notSetUp: return try? Self.recorded(goldens.exchange("environment-not-set-up"), channel: id)
        case .current: return try? Self.recorded(goldens.exchange("environment"), channel: id) { Self.sized(&$0) }
        case .building: return try? Self.told(goldens, "environment-changed-building", channel: id)
        case .editing: return try? Self.told(goldens, "environment-changed-editing", channel: id)
        case .failed:
            return try? Self.recorded(goldens.exchange("environment"), channel: id) { body in
                Self.sized(&body)
                var template = body["template"] as? [String: Any] ?? [:]
                template["state"] = "failed"
                template["build"] = [
                    "by": "fde_00000000000000000000000000000001", "started_at": "2026-12-25T08:30:00.000Z", "ended_at": "2026-12-25T08:41:00.000Z",
                    "step": 11, "steps": 18, "step_names": [], "groups": [], "reason": "Cloning demo/pricing failed: the repository was not found.",
                ] as [String: Any]
                body["template"] = template
            }
        }
    }

    /// The person as the demo's company has them, its server having spent $41.80 today, against a cap where one is asked.
    private func spending(_ goldens: DemoGoldens) throws -> HTTPResponse {
        let whoami = try? goldens.exchange("whoami", in: "http").object()
        let me = try company.me(try goldens.exchange("me"), personName: (whoami?["display_name"] as? String) ?? "Uday")
        var body = try me.object()
        var server = body["server"] as? [String: Any] ?? [:]
        (server["daily_spent_cents"], server["daily_budget_cents"]) = (4180, spend == .capped ? 12000 : nil)
        body["server"] = server
        return try me.with(body: body).response
    }

    /// The recorded Environment as channel `channel`'s, with two repositories and the demo's size.
    private static func sized(_ body: inout [String: Any]) {
        body["repositories"] = [["path": "app", "url": "https://github.com/demo/app.git"], ["path": "pricing", "url": "https://github.com/demo/pricing.git"]]
        body["computer"] = ["cpu": 4, "memory": "8GB", "disk": "40GB"]
    }

    private static func recorded(_ exchange: DemoGoldens.Exchange, channel: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        var body = try exchange.object()
        body["channel_id"] = channel
        change(&body)
        return try exchange.with(body: body).response
    }

    /// An Environment a recorded event tells, answered as a read of channel `channel` with what the reader may do.
    private static func told(_ goldens: DemoGoldens, _ frame: String, channel: String) throws -> HTTPResponse {
        let told = try goldens.frame(frame)
        let data = try JSONSerialization.jsonObject(with: told.data) as? [String: Any] ?? [:]
        var body = data["object"] as? [String: Any] ?? [:]
        body["channel_id"] = channel
        body["may"] = ["change": true, "set_up": false, "template": false]
        body["schema_version"] = 1
        let bytes = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: bytes)
    }

    static let runners = [
        CompanyRunner(id: "run_demo_1", name: "cloud-eu-1", kind: .known(.cloud), status: .known(.online), activeComputers: 6, maxComputers: 16, os: "linux", arch: "amd64"),
        CompanyRunner(id: "run_demo_2", name: "cloud-us-2", kind: .known(.cloud), status: .known(.online), activeComputers: 2, maxComputers: 16, os: "linux", arch: "arm64"),
        CompanyRunner(id: "run_demo_3", name: "cloud-us-3", kind: .known(.cloud), status: .known(.draining), activeComputers: 1, maxComputers: 8, os: "linux", arch: "amd64"),
        CompanyRunner(id: "run_demo_4", name: "uday-macbook", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2, os: "macos", arch: "arm64"),
    ]

    static let skills = [
        Skill(id: "skill_demo_1", slug: "office-documents", name: "Office documents", description: "Word, Excel and PowerPoint files", autoAttach: true, content: """
        # Office documents

        Read and write .docx, .xlsx and .pptx files with the tools in `scripts/office`.

        - Keep the author's styles; never flatten a template.
        - Save a copy beside the original before you edit it.
        """, version: 4, updatedBy: "fde_00000000000000000000000000000001", updatedByName: "Ada Lovelace", updatedAt: Date(timeIntervalSinceNow: -86_400 * 3)),
        Skill(id: "skill_demo_2", slug: "release-notes", name: "Release notes", description: "Writes the changelog from merged work", autoAttach: false, content: "# Release notes\n\nSummarise user-visible changes, newest first.", version: 2),
        Skill(id: "skill_demo_3", slug: "tax", name: "North America tax rules", description: "Sales tax by state and province", autoAttach: false, content: "# Tax rules\n\nLook the rate up; never guess it.", version: 1),
        Skill(id: "skill_demo_4", slug: "brand-voice", name: "Brand voice", description: "How Harbor Works writes to customers", autoAttach: true, content: "# Brand voice\n\nPlain, warm, short.", version: 7),
        Skill(id: "skill_demo_5", slug: "incident-review", name: "Incident review", description: "Timeline, cause and follow-ups", autoAttach: false, content: "# Incident review\n\nTimeline first.", version: 1),
    ]

    /// The person's own: theirs alone, never attached by themselves.
    static let personalSkills = [
        Skill(
            id: "skill_demo_mine_1", slug: "pr-checklist", name: "PR checklist", description: "My checks before I merge", autoAttach: false,
            content: "# PR checklist\n\n- Tests pass.\n- Query plans read.\n- Wire unchanged.", version: 2, updatedBy: "fde_demo_me", updatedByName: "Uday",
            updatedAt: Date(timeIntervalSinceNow: -3600 * 5)
        ),
        Skill(id: "skill_demo_mine_2", slug: "standup-notes", name: "Standup notes", description: "Yesterday, today, blocked", autoAttach: false, content: "# Standup notes", version: 1),
    ]

    /// The company's connectors and those of two of the person's channels, one waiting for a sign-in again.
    static let connectors = [
        Connector(id: "con_demo_1", slug: "google", name: "Google Workspace", provider: .known(.googleWorkspace), scope: .known(.company), status: .known(.connected)),
        Connector(id: "con_demo_2", slug: "stripe", name: "Stripe", provider: .known(.httpAPI), scope: .known(.company), status: .known(.connected)),
        Connector(
            id: "con_demo_3", slug: "pricing", name: "Pricing API", provider: .known(.httpAPI), scope: .known(.channel), channelID: DemoCompany.recordedChannel,
            status: .known(.connected)
        ),
        Connector(
            id: "con_demo_4", slug: "sharepoint", name: "Ops SharePoint", provider: .known(.microsoft365), scope: .known(.channel), channelID: DemoCompany.id(0),
            status: .known(.needsReauth)
        ),
    ]

    static let integrations = [
        Integration(id: "int_demo_1", slug: "github", name: "GitHub", kind: .known(.mcpStdio), enabled: true),
        Integration(id: "int_demo_2", slug: "linear", name: "Linear", kind: .known(.mcpHTTP), enabled: true),
        Integration(id: "int_demo_3", slug: "sentry", name: "Sentry", kind: .known(.mcpHTTP), enabled: false),
    ]

    private static func json(_ value: some Encodable) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        let body = (try? encoder.encode(value)) ?? Data()
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: body)
    }

    private static func refused(_ status: Int, code: String, _ message: String) -> HTTPResponse {
        let body = #"{"error":{"code":"\#(code)","field_errors":[],"message":"\#(message)"},"schema_version":1}"#
        return HTTPResponse(status: status, headers: ["content-type": "application/json"], body: Data(body.utf8))
    }
}
