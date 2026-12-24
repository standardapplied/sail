import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The company's own agents as a channel's members name them (WIRE.md 4w, "Mentionable Company Agents") and as the agents' list says
/// what each is doing (4ze), read from the server's recorded examples.
@Suite struct CompanyAgentMembersWireTests {
    private let channel = "00000000-0000-7000-8000-000000000085"

    @Test func aChannelsMembersNameItsCompanyAgentsByTheirRoutineAndWriteThemBackAsRecorded() async throws {
        let exchange = try Exchange("channel-members-company-agents", in: "wire-next")
        let server = RecordedServer([exchange])
        let list = try await SailClient(transport: server, token: "tok").send(.members(channel: channel))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        #expect(list.members.map(\.kind) == [.known(.person), .known(.agent), .known(.companyAgent)])
        let chief = try #require(list.members.last)
        #expect(chief == Member(
            channelID: channel, kind: .known(.companyAgent), id: "00000000-0000-7000-8000-000000000084", name: "Chief of Staff", handle: "chief-of-staff",
            left: false, harness: .known(.claudeCode), asksFirst: true, status: .known(.idle),
            nextRunAt: Date(timeIntervalSince1970: 1_796_025_600),
            signedIn: true, authSource: .known(.apiKey)
        ))
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(list)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.altered(at: ["schema_version"], to: nil).body) as? NSDictionary
        #expect(written == recorded, "the members hold a key this client drops")
    }

    @Test func theAgentsListSaysWhatEachCompanyAgentIsDoing() async throws {
        let exchange = try Exchange("company-agents", in: "wire")
        let body = try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.companyAgents)
        #expect(body.companyAgents == [CompanyRoutineAgent(
            id: "00000000-0000-7000-8000-000000000055", slug: "chief-of-staff", name: "Chief of Staff",
            description: "Weekday morning operational briefing covering open tasks, pending approvals, and active threads.",
            channelID: "00000000-0000-7000-8000-000000000053", runtimeKind: "harness", harness: "claude-code", enabled: true, status: .known(.idle),
            nextRunAt: Date(timeIntervalSince1970: 1_794_470_400),
            signedIn: false, needsSignInBy: "fde_00000000000000000000000000000001"
        )])
        let working = try exchange.altered(at: ["company_agents", 0, "status"], to: "working").altered(at: ["company_agents", 0, "last_run_at"], to: "2026-11-27T09:00:00.000Z")
        let read = try await SailClient(transport: RecordedServer([working]), token: "tok").send(.companyAgents)
        #expect(read.companyAgents?.first?.status == .known(.working) && read.companyAgents?.first?.lastRunAt != nil)
        let later = try exchange.altered(at: ["company_agents", 0, "status"], to: "sleeping")
        #expect(try await SailClient(transport: RecordedServer([later]), token: "tok").send(.companyAgents).companyAgents?.first?.status == .unknown("sleeping"))
    }

    /// An agent added to a thread from People and agents: the request as recorded, a harness by its name and a company agent by its
    /// slug, each answered with the thread that now holds it.
    @Test func anAgentIsAddedToAThreadAsRecorded() async throws {
        for (name, id, thread, held) in [
            ("thread-agent-added", "claude-code", "00000000-0000-7000-8000-000000000007", "claude-code"),
            ("thread-company-agent-added", "chief-of-staff", "00000000-0000-7000-8000-000000000088", "00000000-0000-7000-8000-000000000084"),
        ] {
            let exchange = try Exchange(name, in: "wire-next")
            let server = RecordedServer([exchange])
            let answered = try await SailClient(transport: server, token: "tok").send(.addAgent(id, thread: thread))
            let request = try #require(await server.requests.first)
            #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
            #expect(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary == JSONSerialization.jsonObject(with: exchange.requestBody ?? Data()) as? NSDictionary)
            #expect(answered.id == thread && answered.agents?.contains { $0.id == held } == true, "a slug is answered by its routine's id")
        }
    }

    @Test func aServerWithNoCompanyAgentsListsNone() async throws {
        let body = try await SailClient(transport: RecordedServer([try Exchange("company-agents-signed-in", in: "wire-next")]), token: "tok").send(.companyAgents)
        #expect(body.companyAgents == nil && body.agents.map(\.signedIn) == [false, true, true])
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(body)) as? [String: Any])
        #expect(written["company_agents"] == nil)
    }
}
