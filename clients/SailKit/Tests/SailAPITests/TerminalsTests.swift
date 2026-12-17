import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let (thread, channel) = ("00000000-0000-7000-8000-000000000046", "00000000-0000-7000-8000-000000000047")

private func served(_ exchange: Exchange) -> (RecordedServer, SailClient) {
    let server = RecordedServer([exchange])
    return (server, SailClient(transport: server, token: "tok"))
}

/// The caller's terminals across their running thread computers (`GET /v1/terminals`) and a session's title
/// (`PATCH /v1/threads/{t}/terminal/sessions/{session}`), as the server recorded them.
struct TerminalsTests {
    /// One running computer's sessions, newest first: an agent's the owner titled, a plain shell, and one another client holds.
    @Test func theCallerListsTheirTerminalsAcrossThreads() async throws {
        let (server, client) = served(try Exchange("terminals", in: "wire"))
        let listed = try await client.send(.terminals)
        let opened = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-27T09:00:00.000Z")
        let computer = try #require(listed.terminals.first)
        #expect(listed.terminals.count == 1 && computer.threadID == thread && computer.channelID == channel && computer.title == "Fix the flaky upload test")
        #expect(computer.computer.state == .known(.running))
        #expect(computer.sessions.first == ThreadSession(
            name: "app-claude", opener: "sam", attached: 0, createdAt: opened, command: ["claude"],
            agent: RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "inside"), title: "API server"
        ))
        #expect(computer.sessions.map(\.name) == ["app-claude", "app-shell", "app-held"] && computer.sessions.map(\.title) == ["API server", nil, nil])
        #expect(computer.sessions.map(\.attached) == [0, 0, 1])
        #expect(computer.sessions.map(\.program) == [nil, nil, ForegroundProgram(argv0: "node", argv1: "codex")])
        let request = try #require(await server.requests.first)
        #expect(request.method == .get && request.path == "/v1/terminals" && request.body == nil)
    }

    /// None running answers an empty list, not a refusal.
    @Test func noRunningComputerIsAnEmptyList() async throws {
        let (_, client) = served(try Exchange("terminals-empty", in: "wire"))
        #expect(try await client.send(.terminals).terminals.isEmpty)
    }

    /// A credential that acts for no person is refused, in the server's words.
    @Test func aRefusalIsKeptInTheServersWords() async throws {
        let (_, client) = served(try Exchange("refusal-terminals-forbidden", in: "wire"))
        await #expect(throws: SailError.refused(Refusal(code: .known(.forbidden), message: "This credential acts for no person.", action: "Use a credential bound to a person."))) {
            try await client.send(.terminals)
        }
    }

    /// A title is sent as recorded and answered with the session and its title; a title cleared is sent as null, which the server
    /// requires, and answered with no title.
    @Test func aSessionIsTitledAndItsTitleCleared() async throws {
        let recorded = try Exchange("thread-terminal-session-renamed", in: "wire")
        let (server, client) = served(recorded)
        #expect(try await client.send(try .titleSession("app-claude", thread: thread, title: "API server")) == SessionTitled(session: "app-claude", title: "API server"))
        let sent = try #require(await server.requests.first)
        #expect(sent.method == .patch && sent.path == "/v1/threads/\(thread)/terminal/sessions/app-claude")
        #expect(try JSONSerialization.jsonObject(with: try #require(sent.body)) as? NSDictionary == ["title": "API server"])
        let (clearing, cleared) = served(try recorded.altered(at: ["title"], to: nil))
        #expect(try await cleared.send(try .titleSession("app-claude", thread: thread, title: nil)) == SessionTitled(session: "app-claude", title: nil))
        let body = try #require(await clearing.requests.first?.body)
        #expect(String(decoding: body, as: UTF8.self) == #"{"title":null}"#)
    }
}
