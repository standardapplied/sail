import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// What a channel is set up with as the server recorded it (WIRE.md 4zzd AE7), each part read as the type its own route answers; the
/// company's templates (4zzb); and a template assigned to a channel.
@Suite struct ChannelSetupWireTests {
    private let ops = "00000000-0000-7000-8000-000000000197"

    private func served(_ name: String, in folder: String = "wire-next") throws -> (RecordedServer, SailClient) {
        let server = RecordedServer([try Exchange(name, in: folder)])
        return (server, SailClient(transport: server, token: "tok"))
    }

    @Test func aChannelsSetupIsReadWholeAtOneCursor() async throws {
        let (server, client) = try served("channel-setup")
        let (setup, cursor) = try await client.read(.setup(channel: ops))
        #expect(await server.requests.first?.path == "/v1/channels/\(ops)/setup")
        #expect(cursor == Cursor(35) && setup.channelID == ops && setup.template == "ops-box")
        #expect(setup.environment.channelID == ops && setup.environment.setUp && setup.environment.repositories.map(\.path) == ["ops"])
        #expect(setup.environment.may == ChannelEnvironment.May(change: true, setUp: false, template: true))
        #expect(setup.environment.template?.state == .known(.unavailable))
        #expect(setup.agents.map(\.name) == ["Bob Ops", "Ops Morning Triage"])
        #expect(setup.agents.last?.triggers?.map(\.kind) == [.known(.schedule), .known(.event), .known(.webhook)])
        #expect(setup.skills.map(\.slug) == ["incident-runbook"] && setup.autoAttachedSkills.map(\.slug) == ["company-style"])
        #expect(setup.skills.allSatisfy { !$0.autoAttach } && setup.autoAttachedSkills.allSatisfy(\.autoAttach))
        #expect(setup.connectors.map(\.name) == ["Ops PagerDuty"] && setup.connectors.first?.status == .known(.connected))
    }

    @Test func aChannelWithNoTemplateNamesNone() async throws {
        let bare = try Exchange("channel-setup", in: "wire-next").altered(at: ["template"], to: nil)
        let setup = try await SailClient(transport: RecordedServer([bare]), token: "tok").send(.setup(channel: ops))
        #expect(setup.template == nil && setup.environment.setUp)
    }

    @Test func theCompanysTemplatesAreReadWithWhetherTheCallerMayChangeEach() async throws {
        let (_, client) = try served("templates", in: "wire")
        let (read, cursor) = try await client.read(.templates)
        #expect(cursor == Cursor(2))
        let listed = try #require(read.templates.first)
        #expect(read.templates.count == 1 && listed.slug == "backend" && listed.name == "Backend Services" && !listed.isDefault)
        #expect(listed.description == "Shared Java + Postgres engineering environment." && listed.channels.isEmpty && listed.tag == "6514c668f00d")
        #expect(listed.may == SandboxTemplate.May(change: true, template: true) && listed.template?.state == .known(.unavailable))
    }

    @Test func aTemplateAssignedAnswersTheChannelsEnvironmentAsItLeavesIt() async throws {
        let recorded = try Exchange("channel-template-assigned", in: "wire")
        let (server, client) = try served("channel-template-assigned", in: "wire")
        let channel = "00000000-0000-7000-8000-000000000196"
        let (assigned, cursor) = try await client.read(try .assignTemplate("backend", channel: channel))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == recorded.method && request.path == recorded.path)
        #expect(request.body.map { String(decoding: $0, as: UTF8.self) } == #"{"template":"backend"}"#)
        #expect(cursor == Cursor(7) && assigned.channelID == channel && assigned.template == "backend")
        #expect(assigned.environment.repositories.map(\.path) == ["backend"] && assigned.environment.may?.change == true)
    }
}
