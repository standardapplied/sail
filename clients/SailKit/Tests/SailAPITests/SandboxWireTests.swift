import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// Sandboxes kept, stopped and placed (WIRE.md 4zza, 4zzb), as the server recorded them: the Terminals list in every state, a sandbox
/// kept, and what a start and a new thread name of the one they ask for.
@Suite struct SandboxWireTests {
    private let thread = "00000000-0000-7000-8000-000000000046", channel = "00000000-0000-7000-8000-000000000001"

    private func served(_ name: String, in folder: String) throws -> (RecordedServer, SailClient) {
        let server = RecordedServer([try Exchange(name, in: folder)])
        return (server, SailClient(transport: server, token: "tok"))
    }

    private func sent(_ server: RecordedServer) async throws -> NSDictionary? {
        let body = try #require(await server.requests.first?.body)
        return try JSONSerialization.jsonObject(with: body) as? NSDictionary
    }

    @Test func aKeptSandboxIsListedWithItsTemplateAndItsMachine() async throws {
        let (_, client) = try served("terminals-keep-alive", in: "wire-next")
        let listed = try #require(try await client.send(.terminals).terminals.first)
        #expect(listed.computer.state == .known(.running) && listed.kept && listed.templateName == "acme")
        #expect(listed.runnerID == "local" && listed.runnerKind == .known(.local) && listed.runnerName == "This server")
        #expect(listed.sessions.map(\.name) == ["app-claude", "app-shell", "app-held"])
        let again = try JSONDecoder().decode(ThreadTerminals.self, from: JSONEncoder().encode(listed))
        #expect(again == listed)
    }

    @Test func aStoppedSandboxIsListedWithNoSessionAndNotKeptWhereTheServerSaysNothing() async throws {
        let (_, client) = try served("terminals-stopped", in: "wire-next")
        let listed = try #require(try await client.send(.terminals).terminals.first)
        #expect(listed.computer.state == .known(.stopped) && !listed.kept && listed.sessions.isEmpty)
        #expect(listed.templateName == "acme" && listed.runnerName == "This server")
    }

    @Test func aServerThatSaysNothingOfItsTemplateOrMachineIsRead() async throws {
        var bare = try Exchange("terminals-keep-alive", in: "wire-next")
        for key in ["keep_alive", "template_name", "runner_id", "runner_kind", "runner_name"] { bare = try bare.altered(at: ["terminals", 0, key], to: nil) }
        let listed = try #require(try await SailClient(transport: RecordedServer([bare]), token: "tok").send(.terminals).terminals.first)
        #expect(!listed.kept && listed.templateName == nil && listed.runnerID == nil && listed.runnerKind == nil && listed.runnerName == nil)
    }

    @Test func aSandboxIsKeptAsRecorded() async throws {
        let recorded = try Exchange("thread-computer-patched", in: "wire-next")
        let (server, client) = try served("thread-computer-patched", in: "wire-next")
        let (computer, cursor) = try await client.read(try .keepComputer(thread, true))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == recorded.method && request.path == recorded.path)
        #expect(try await sent(server) == ["keep_alive": true])
        #expect(cursor == Cursor(20) && computer.keepAlive == true && computer.state == .known(.running) && computer.workspace == "t-00000046")
    }

    @Test func aSandboxKeptNoLongerSendsFalse() async throws {
        let letGo = try Exchange("thread-computer-patched", in: "wire-next").altered(at: ["keep_alive"], to: nil)
        let server = RecordedServer([letGo])
        let computer = try await SailClient(transport: server, token: "tok").send(try .keepComputer(thread, false))
        #expect(try await sent(server) == ["keep_alive": false] && computer.keepAlive == nil)
    }

    @Test func aStartNamesItsMachineAndWhetherItIsKeptOnlyWhereAsked() throws {
        let bare = try Endpoint.startComputer(thread).request
        #expect(bare.path == "/v1/threads/\(thread)/computer:start" && bare.body == nil)
        let placed = try #require(try Endpoint.startComputer(thread, on: "local", kept: true).request.body)
        #expect(try JSONSerialization.jsonObject(with: placed) as? NSDictionary == ["runner_id": "local", "keep_alive": true])
        let onOne = try #require(try Endpoint.startComputer(thread, on: "run_1").request.body)
        #expect(try JSONSerialization.jsonObject(with: onOne) as? NSDictionary == ["runner_id": "run_1"])
    }

    @Test func aThreadIsStartedWithAKeptSandboxOfATemplateOnAMachineAndNoAgent() async throws {
        let (server, client) = try served("thread-created", in: "wire")
        let made = try await client.send(try .startThread(
            channel: channel, clientID: ClientID(rawValue: "w-1"), title: "Billing", text: "Billing", visibility: .restricted, noAgent: true,
            sandbox: NewThreadSandbox(kept: true, template: "backend", runner: "local")
        ))
        #expect(try await sent(server) == [
            "client_id": "w-1", "title": "Billing", "text": "Billing", "visibility": "restricted", "agent": "none", "keep_alive": true,
            "template": "backend", "runner_id": "local",
        ])
        #expect(made.id == Wire.thread)
    }

    @Test func aThreadStartedWithNoSandboxOfItsOwnNamesNoneOfIt() throws {
        let plain = try #require(try Endpoint.startThread(channel: channel, clientID: ClientID(rawValue: "w-2"), text: "Hello").request.body)
        #expect(try JSONSerialization.jsonObject(with: plain) as? NSDictionary == ["client_id": "w-2", "text": "Hello"])
        let kept = try #require(try Endpoint.startThread(
            channel: channel, clientID: ClientID(rawValue: "w-3"), text: "Hello", sandbox: NewThreadSandbox(kept: false)
        ).request.body)
        #expect(try JSONSerialization.jsonObject(with: kept) as? NSDictionary == ["client_id": "w-3", "text": "Hello"])
    }
}
