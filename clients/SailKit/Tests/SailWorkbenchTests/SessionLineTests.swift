import Foundation
import SailAPI
import SailKitTestSupport
import SailWorkbench
import Testing

@Suite struct SessionLineTests {
    static func listing(_ golden: String) throws -> RunnerSessions {
        let exchange = try Exchange(golden)
        return try Endpoint.sessions(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try exchange.body))
    }

    @Test func aPersonsLiveChatsAreNamedByTitleOverTheirAgentAndTheEndedOneIsLeftOut() throws {
        let listing = try Self.listing("workspace-sessions-chats")
        let lines = SessionLine.lines(listing, for: "uday")
        #expect(lines.count == listing.liveChats(for: "uday").count + listing.live(for: "uday").count)
        #expect(lines.first == SessionLine(name: "hi", detail: "Claude Code · Chat"))
        #expect(listing.chats.contains { !$0.live })
    }

    @Test func aTerminalIsNamedByItsAgentOrShellAndAnotherPersonsIsLeftOut() throws {
        let listing = try Self.listing("workspace-sessions")
        let lines = SessionLine.lines(listing, for: "uday")
        #expect(!lines.isEmpty)
        #expect(lines.allSatisfy { $0.detail == SessionLine.terminal })
        #expect(lines.map(\.name) == listing.live(for: "uday").map { $0.agent?.display ?? "Shell" })
        #expect(SessionLine.lines(listing, for: "nobody").isEmpty)
    }

    @Test func aChatNotYetTitledIsANewChat() {
        let agent = RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "stored")
        let shell = RunnerSession(name: "s1", live: true, attached: 0, writer: "", opener: "uday", command: [], agent: nil, createdAt: Date(timeIntervalSince1970: 0), endedReason: nil)
        let coded = RunnerSession(name: "s2", live: true, attached: 0, writer: "", opener: "uday", command: [], agent: agent, createdAt: Date(timeIntervalSince1970: 0), endedReason: nil)
        #expect(SessionLine.lines(RunnerSessions(sessions: [shell, coded]), for: "uday") == [
            SessionLine(name: "Shell", detail: "Terminal"), SessionLine(name: "Claude Code", detail: "Terminal"),
        ])
    }
}
