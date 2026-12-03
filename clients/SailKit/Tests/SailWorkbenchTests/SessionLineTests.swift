import Foundation
import SailAPI
import SailKitTestSupport
import SailWorkbench
import Testing

@Suite struct SessionLineTests {
    static let dock = Place.workspace(project: "harbor", name: "dock")

    static func listing(_ golden: String) throws -> RunnerSessions {
        let exchange = try Exchange(golden)
        return try Endpoint.sessions(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try exchange.body))
    }

    @Test func aPersonsLiveChatsAreNamedByTitleOverTheirAgentAndTheEndedOneIsLeftOut() throws {
        let listing = try Self.listing("workspace-sessions-chats")
        let lines = SessionLine.lines(listing, in: Self.dock, for: "uday"), first = try #require(listing.liveChats(for: "uday").first)
        #expect(lines.count == listing.liveChats(for: "uday").count + listing.live(for: "uday").count)
        #expect(lines.first == SessionLine(id: first.name, place: Self.dock, name: "hi", detail: "Claude Code · Chat", chat: first))
        #expect(lines.first?.spot == "dock · harbor")
        #expect(lines.first?.told.hasPrefix("Claude Code · Chat · started ") == true && lines.last?.told == lines.last?.detail)
        #expect(listing.chats.contains { !$0.live })
    }

    @Test func aTerminalIsNamedByItsAgentOrShellAndAnotherPersonsIsLeftOut() throws {
        let listing = try Self.listing("workspace-sessions")
        let lines = SessionLine.lines(listing, in: Self.dock, for: "uday")
        #expect(!lines.isEmpty && lines.allSatisfy { $0.chat == nil })
        #expect(lines.map(\.id) == listing.live(for: "uday").map(\.name))
        #expect(lines.allSatisfy { $0.detail == SessionLine.terminal })
        #expect(lines.map(\.name) == listing.live(for: "uday").map { $0.agent?.display ?? "Shell" })
        #expect(SessionLine.lines(listing, in: Self.dock, for: "nobody").isEmpty)
    }

    @Test func aChatNotYetTitledIsANewChat() {
        let agent = RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "stored")
        let shell = RunnerSession(name: "s1", live: true, attached: 0, writer: "", opener: "uday", command: [], agent: nil, createdAt: Date(timeIntervalSince1970: 0), endedReason: nil)
        let coded = RunnerSession(name: "s2", live: true, attached: 0, writer: "", opener: "uday", command: [], agent: agent, createdAt: Date(timeIntervalSince1970: 0), endedReason: nil)
        #expect(SessionLine.lines(RunnerSessions(sessions: [shell, coded]), in: Self.dock, for: "uday") == [
            SessionLine(id: "s1", place: Self.dock, name: "Shell", detail: "Terminal"), SessionLine(id: "s2", place: Self.dock, name: "Claude Code", detail: "Terminal"),
        ])
    }
}
