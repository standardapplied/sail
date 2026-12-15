import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let (running, shellOnly) = ("00000000-0000-7000-8000-000000000002", "00000000-0000-7000-8000-000000000003")
private let channel = "00000000-0000-7000-8000-000000000001"

private func served(_ exchange: Exchange) -> (RecordedServer, SailClient) {
    let server = RecordedServer([exchange])
    return (server, SailClient(transport: server, token: "tok"))
}

struct TerminalsTests {
    /// The caller's terminals as the server writes them (`GET /v1/terminals`; no golden is recorded yet, so this body is typed by
    /// hand from WIRE.md): a computer with an agent's session, one with a plain shell and a session another client holds, and none.
    @Test func theCallerListsTheirTerminalsAcrossThreads() async throws {
        let agent: [String: Any] = ["harness": "claude-code", "display": "Claude Code", "mode": "bypassPermissions", "login": "inside", "sign_in": false]
        let body: [String: Any] = [
            "schema_version": 1,
            "terminals": [
                [
                    "thread_id": running, "channel_id": channel, "title": "Fix the build", "computer": ["state": "running"],
                    "sessions": [["name": "app-90ee3572", "opener": "udaychandra", "attached": 0, "created_at": "2026-12-08T12:48:08.014Z", "command": ["claude"], "agent": agent]],
                ],
                [
                    "thread_id": shellOnly, "channel_id": channel, "title": "Shell", "computer": ["state": "running"],
                    "sessions": [
                        ["name": "app-shell", "opener": "udaychandra", "attached": 2, "created_at": "2026-12-08T09:00:00.000Z", "command": ["bash", "-l"], "agent": NSNull()],
                        ["name": "app-other", "opener": "ada", "attached": 1, "created_at": "2026-12-08T08:00:00.000Z", "command": ["bash"], "agent": NSNull()],
                    ],
                ],
            ],
        ]
        let (server, client) = served(Exchange(method: "GET", path: "/v1/terminals", status: 200, body: try JSONSerialization.data(withJSONObject: body)))
        let listed = try await client.send(.terminals)
        let opened = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-12-08T12:48:08.014Z")
        #expect(listed.terminals.map(\.threadID) == [running, shellOnly] && listed.terminals.map(\.title) == ["Fix the build", "Shell"])
        #expect(listed.terminals.first?.channelID == channel && listed.terminals.first?.computer.state == .known(.running))
        #expect(listed.terminals.first?.sessions == [ThreadSession(
            name: "app-90ee3572", opener: "udaychandra", attached: 0, createdAt: opened, command: ["claude"],
            agent: RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "bypassPermissions", login: "inside")
        )])
        let second = try #require(listed.terminals.last)
        #expect(second.sessions.map(\.agent) == [nil, nil] && second.sessions.map(\.opener) == ["udaychandra", "ada"] && second.sessions.map(\.attached) == [2, 1])
        let request = try #require(await server.requests.first)
        #expect(request.method == .get && request.path == "/v1/terminals" && request.body == nil)
        let rebuilt = ThreadTerminals(threadID: running, channelID: channel, title: "t", computer: .init(state: .known(.running)), sessions: [])
        #expect(Terminals(terminals: [rebuilt]).terminals == [rebuilt])
    }

    /// None running answers an empty list, not a refusal.
    @Test func noRunningComputerIsAnEmptyList() async throws {
        let body: [String: Any] = ["schema_version": 1, "terminals": [Any]()]
        let exchange = Exchange(method: "GET", path: "/v1/terminals", status: 200, body: try JSONSerialization.data(withJSONObject: body))
        let (_, client) = served(exchange)
        let none = try await client.send(.terminals)
        #expect(none.terminals.isEmpty)
    }

    /// A refusal is the server's words, kept as the neighbouring reads keep them.
    @Test func aRefusalIsKeptInTheServersWords() async throws {
        let body: [String: Any] = ["schema_version": 1, "error": ["code": "forbidden", "message": "Not yours.", "field_errors": [Any]()]]
        let (_, client) = served(Exchange(method: "GET", path: "/v1/terminals", status: 403, body: try JSONSerialization.data(withJSONObject: body)))
        await #expect(throws: SailError.refused(Refusal(code: .known(.forbidden), message: "Not yours."))) {
            try await client.send(.terminals)
        }
    }
}
