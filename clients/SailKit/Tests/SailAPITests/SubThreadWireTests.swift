import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// A thread's sub-threads on the wire (WIRE.md sections 4r and 4s), read from the server's recorded examples (`wire-next/`): the
/// page of them, the fields a sub-thread and its parent carry, and the note of one's start.
@Suite struct SubThreadWireTests {
    private static let parent = "00000000-0000-7000-8000-000000000061", child = "00000000-0000-7000-8000-000000000063"

    @Test func aThreadsSubThreadsAreAskedAsRecordedAndEachSaysItsParentAndItsDepth() async throws {
        let exchange = try Exchange("thread-children", in: "wire-next")
        let server = RecordedServer([exchange])
        let page = try await SailClient(transport: server, token: "tok").send(.children(thread: Self.parent, limit: 50))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        let read = try #require(page.threads.first)
        #expect(page.threads.count == 1 && page.next == nil)
        #expect(read.id == Self.child && read.parentThreadID == Self.parent && read.spawnDepth == 1 && read.turn?.agent == "claude-code")
        #expect(read.childrenCount == nil && read.childrenRunning == nil)
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(page)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.altered(at: ["schema_version"], to: nil).body) as? NSDictionary
        #expect(written == recorded, "the page holds a key this client drops")
    }

    @Test func theNextPageOfSubThreadsIsAskedAfterThePageBeforeIt() throws {
        let next = Endpoint.children(thread: Self.parent, before: "children.MQ", limit: 50).request
        #expect(next.method == .get && next.path == "/v1/threads/\(Self.parent)/children?before=children.MQ&limit=50")
    }

    /// No recorded example holds a thread with sub-threads of its own: the recorded sub-thread is given the two counts as the
    /// contract names them.
    @Test func aThreadSaysHowManySubThreadsItHasAndHowManyRun() async throws {
        let counted = try Exchange("thread-children", in: "wire-next").altered(at: ["threads", 0, "children_count"], to: 3).altered(at: ["threads", 0, "children_running"], to: 1)
        let page = try await SailClient(transport: RecordedServer([counted]), token: "tok").send(.children(thread: Self.parent, limit: 50))
        let read = try #require(page.threads.first)
        #expect(read.childrenCount == 3 && read.childrenRunning == 1)
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(read)) as? [String: Any])
        #expect(written["children_count"] as? Int == 3 && written["children_running"] as? Int == 1)
    }

    @Test func theNoteOfASubThreadStartedNamesItAndOtherMessagesNameNone() async throws {
        let exchange = try Exchange("thread-messages-after", in: "wire-next")
        let served = Exchange(method: "GET", path: "/v1/threads/\(Self.parent)/messages?limit=50", status: 200, body: exchange.body)
        let page = try await SailClient(transport: RecordedServer([served]), token: "tok").send(.messages(thread: Self.parent, limit: 50))
        let note = try #require(page.messages.first { $0.kind == .known(.note) })
        #expect(note.spawned == ChannelMessage.Spawned(thread: Self.child, title: "Drive steps", agent: "claude-code"))
        #expect(note.text == "Started sub-thread: Drive steps")
        #expect(page.messages.filter { $0.kind != .known(.note) }.allSatisfy { $0.spawned == nil })
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(note)) as? NSDictionary
        let body = try #require(try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any])
        let recorded = try #require((body["messages"] as? [[String: Any]])?.first { $0["kind"] as? String == "note" })
        #expect(written == recorded as NSDictionary, "the note holds a key this client drops")
    }

    @Test func aNoteWithAnotherReasonOrOfNoSubThreadNamesNone() {
        let at = Date(timeIntervalSince1970: 0)
        let other = ChannelMessage(id: "t.1", threadID: "t", seq: 1, author: "sail", at: at, kind: .known(.note), text: "A note")
        let named = ChannelMessage(id: "t.2", threadID: "t", seq: 2, author: "sail", at: at, kind: .known(.note), spawned: .init(thread: "c", title: "Child"))
        #expect(other.spawned == nil && named.spawned == ChannelMessage.Spawned(thread: "c", title: "Child") && named.reason == ChannelMessage.Spawned.reason)
    }
}
