import Foundation
import SailAPI
import Testing

/// The company's foundations Configure lists, read as the server writes them: no recorded example of any exists yet
/// (BACKEND-GAPS.md I12), so each body here is typed by hand from the server's own views of them and WIRE.md 4o and 4p, with the
/// fields Configure does not read left in, as the server sends them.
@Suite struct FoundationsTests {
    private static func decoded<Body>(_ endpoint: Endpoint<Body>, _ json: String) throws -> Body {
        try endpoint.decode(HTTPResponse(status: 200, body: Data(json.utf8)))
    }

    @Test func eachIsAPlainGet() {
        let requests = [Endpoint.routines.request, Endpoint.skills.request, Endpoint.integrations.request, Endpoint.runners.request]
        #expect(requests.map(\.route) == ["GET /v1/routines", "GET /v1/skills", "GET /v1/integrations", "GET /v1/runners"] && requests.allSatisfy { $0.body == nil })
    }

    @Test func routinesSayWhatWakesThem() throws {
        let body = try Self.decoded(.routines, """
        {"schema_version":1,"routines":[
          {"id":"r1","slug":"chief-of-staff","name":"Chief of Staff","description":null,"enabled":true,"trigger_kind":"schedule",
           "schedule_cron":"30 8 * * 1-5","timezone":"Europe/London","has_webhook_secret":false,"channel_id":"c1","owner_id":"fde_1",
           "agent":"claude-code","prompt":"Plan the day.","thread_mode":"new","thread_id":null,"budget_cents":200,"approval_policy":"ask_outbound",
           "next_run_at":"2026-12-16T08:30:00.000Z","last_run_at":null,"created_by":"sail","created_at":"2026-12-01T00:00:00.000Z","updated_at":"2026-12-01T00:00:00.000Z"},
          {"id":"r2","name":"Deploy hook","enabled":false,"trigger_kind":"webhook","schedule_cron":null,"timezone":null,"channel_id":"c2"},
          {"id":"r3","name":"Later","enabled":true,"trigger_kind":"on_merge","channel_id":"c2"}
        ]}
        """)
        #expect(body.routines == [
            Routine(id: "r1", name: "Chief of Staff", channelID: "c1", trigger: .known(.schedule), schedule: "30 8 * * 1-5", timezone: "Europe/London", enabled: true),
            Routine(id: "r2", name: "Deploy hook", channelID: "c2", trigger: .known(.webhook), enabled: false),
            Routine(id: "r3", name: "Later", channelID: "c2", trigger: .unknown("on_merge"), enabled: true),
        ])
    }

    @Test func skillsSayWhetherEveryChannelTakesThem() throws {
        let body = try Self.decoded(.skills, """
        {"schema_version":1,"skills":[
          {"id":"s1","slug":"house-style","name":"House style","description":"How we write.","version":3,"content_md":"# House style","content_sha256":"ab",
           "auto_attach":true,"created_by":"uday","updated_by":"uday","created_at":"2026-12-01T00:00:00.000Z","updated_at":"2026-12-02T00:00:00.000Z"},
          {"id":"s2","slug":"release","name":"Release","description":null,"auto_attach":false}
        ]}
        """)
        #expect(body.skills == [
            Skill(id: "s1", slug: "house-style", name: "House style", description: "How we write.", autoAttach: true),
            Skill(id: "s2", slug: "release", name: "Release", autoAttach: false),
        ])
    }

    @Test func integrationsSayHowTheyAreReachedAndNoSecret() throws {
        let body = try Self.decoded(.integrations, """
        {"schema_version":1,"integrations":[
          {"id":"i1","slug":"linear","name":"Linear","kind":"mcp_http","enabled":true,"transport":{"url":"https://mcp.linear.app/sse"},
           "secret_keys":["LINEAR_TOKEN"],"tool_policies":{}},
          {"id":"i2","slug":"files","name":"Files","kind":"mcp_stdio","enabled":false,"transport":{"command":["files-mcp"]},"secret_keys":[]},
          {"id":"i3","slug":"grpc","name":"Grpc","kind":"mcp_grpc","enabled":true}
        ]}
        """)
        #expect(body.integrations == [
            Integration(id: "i1", slug: "linear", name: "Linear", kind: .known(.mcpHTTP), enabled: true),
            Integration(id: "i2", slug: "files", name: "Files", kind: .known(.mcpStdio), enabled: false),
            Integration(id: "i3", slug: "grpc", name: "Grpc", kind: .unknown("mcp_grpc"), enabled: true),
        ])
    }

    @Test func runnersSayWhereAndHowFull() throws {
        let body = try Self.decoded(.runners, """
        {"schema_version":1,"runners":[
          {"id":"n1","name":"cloud-1","kind":"cloud_incus","status":"online","os":"linux","arch":"amd64","capabilities":["incus"],
           "active_computers":3,"max_computers":8,"last_seen_at":"2026-12-15T09:00:00.000Z","created_at":"2026-12-01T00:00:00.000Z"},
          {"id":"n2","name":"Uday's Mac","kind":"personal_mac","owner_id":"fde_1","status":"offline","capabilities":[],"active_computers":0,"max_computers":2,
           "created_at":"2026-12-01T00:00:00.000Z"}
        ]}
        """)
        #expect(body.runners == [
            CompanyRunner(id: "n1", name: "cloud-1", kind: .known(.cloud), status: .known(.online), activeComputers: 3, maxComputers: 8),
            CompanyRunner(id: "n2", name: "Uday's Mac", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2),
        ])
    }
}
