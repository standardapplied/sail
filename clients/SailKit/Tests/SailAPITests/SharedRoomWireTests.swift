import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The shared room's wire (WIRE.md section 4s, K1a to K1d), read from the server's recorded examples in `wire-next/`: a comment's
/// `directed`, a thread's `queue` and every agent of it, and the two routes that act on a queued agent.
@Suite struct SharedRoomWireTests {
    private static let thread = "00000000-0000-7000-8000-000000000061"
    private static let (ada, bob) = ("fde_00000000000000000000000000000001", "fde_00000000000000000000000000000002")

    private static func recorded(_ name: String) throws -> Exchange {
        try Exchange(name, in: "wire-next")
    }

    private static func read<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value {
        try SailJSON.decode(type, from: recorded(name).body, route: name)
    }

    /// Every key of the recorded answer `name` but its `schema_version`, as the model read from it writes it back.
    private static func keeps<Value: Codable>(_ type: Value.Type, _ name: String) throws -> Bool {
        let kept = try recorded(name).altered(at: ["schema_version"], to: nil)
        return try json(SailJSON.encode(read(type, name))) == json(kept.body)
    }

    @Test func aCommentSaysTheAgentsWereNotGivenItAndAnyOtherMessageSaysNothing() throws {
        let comment = try Self.read(PostAnswer.self, "message-posted-comment").message
        #expect(comment.directed == false && comment.isComment && comment.author == Self.bob && comment.text == "Could Close sit apart from Files?")
        #expect(try Self.keeps(PostAnswer.self, "message-posted-comment"), "the comment holds a key this client drops")
        let plain = try SailJSON.decode(PostAnswer.self, from: Exchange("message-posted", in: "wire").body, route: "message-posted").message
        #expect(plain.directed == nil && !plain.isComment)
        let given = ChannelMessage(id: "t.1", threadID: "t", seq: 1, author: Self.ada, at: .distantPast, kind: .known(.text), text: "go", directed: true)
        #expect(!given.isComment)
    }

    @Test func aThreadsQueueIsReadInTheOrderTheServerSendsItWithEveryAgentOfTheThread() throws {
        let thread = try Self.read(ChannelThread.self, "thread-queue-run-now")
        let at = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")
        #expect(thread.queue == [ChannelThread.Queued(agent: "codex", message: "\(Self.thread).3", author: Self.ada, textPreview: "<@codex> review when ready", at: at)])
        #expect(thread.agents?.map(\.id) == ["claude-code", "codex"] && thread.agent?.id == "codex" && thread.turn?.agent == "claude-code")
        #expect(try Self.keeps(ChannelThread.self, "thread-queue-run-now"), "the thread holds a key this client drops")
        let removed = try Self.read(ChannelThread.self, "thread-queue-removed")
        #expect(removed.queue == nil && removed.agents?.count == 2)
        #expect(try Self.keeps(ChannelThread.self, "thread-queue-removed"))
    }

    @Test func aThreadWithOneAgentNamesItAmongItsAgentsToo() throws {
        let thread = try SailJSON.decode(ChannelThread.self, from: Exchange("thread-turn-open", in: "wire").body, route: "thread-turn-open")
        let agent = try #require(thread.agent)
        #expect(thread.agents == [agent] && thread.queue == nil)
    }

    @Test func runNowAndRemoveAreSentAsRecordedUnderTheirClientIDs() throws {
        let run = try Self.recorded("thread-queue-run-now"), remove = try Self.recorded("thread-queue-removed")
        let ran = try Endpoint.runNow(agent: "codex", thread: Self.thread, clientID: ClientID(rawValue: "q-rn-1")).request
        #expect(ran.method.rawValue == run.method && ran.path == run.path)
        #expect(try json(ran.body) == json(run.requestBody))
        let removed = Endpoint.removeQueued(agent: "codex", thread: Self.thread, clientID: ClientID(rawValue: "q-rm-1")).request
        #expect(removed.method.rawValue == remove.method && removed.path == remove.path && removed.body == nil)
    }
}
