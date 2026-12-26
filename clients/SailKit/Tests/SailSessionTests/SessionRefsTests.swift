import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What a post and a new thread refer to (WIRE.md section 4zg): sent as recorded, the same under every send of one client id (the
/// server refuses other refs under it), and drawn under the person's own row while it is on its way.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionRefsTests {
    private let posted = [
        MessageRef(kind: .known(.thread), id: "00000000-0000-7000-8000-000000000112", label: "Review Q1 model"),
        MessageRef(kind: .known(.artifact), id: "art_q1_model", label: "q1-model.xlsx"),
    ]

    @Test func aPostSendsItsRefsAsRecordedAndItsRetrySendsTheSame() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Cross-check against the baseline thread.", when: .afterThisStep, refs: posted))
        #expect(bench.store.outgoing.map(\.refs) == [posted])
        let first = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        let expected = try body(try #require(try Exchange("message-refs-post", in: "wire").requestBody), clientID: id.rawValue)
        #expect(try body(first.request.body) == expected)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(again.request.body == first.request.body)
    }

    @Test func aPostThatRefersToNothingSendsNoRefsKey() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        bench.store.post("Tests are green.")
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(!(try body(post.request.body)).contains("\"refs\"") && bench.store.outgoing.map(\.refs) == [[]])
    }

    @Test func aNewThreadSendsItsRefsAsRecordedAndItsRetrySendsTheSame() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let refs = [
            MessageRef(kind: .known(.file), id: "src/App.java", label: "App.java"), MessageRef(kind: .known(.skill), id: "office-tools", label: "Office Tools"),
        ]
        let id = try #require(bench.store.startThread(in: channelID, text: "Please review the Q1 model and rollout spec.", title: "Review Q1 model", refs: refs))
        #expect(bench.store.starting(in: channelID).map(\.refs) == [refs])
        let first = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        // The recording asked for no agent and a channel thread, which the store's start leaves to the server's defaults.
        let recorded = try #require(try Exchange("message-refs-create-thread", in: "wire").requestBody)
        #expect(try body(first.request.body) == body(recorded, clientID: id.rawValue, without: ["visibility", "agent"]))
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        #expect(again.request.body == first.request.body)
    }

    @Test func aPostOnItsWayShowsWhatItRefersTo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Cross-check against the baseline thread.", refs: posted))
        _ = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        let line = try #require(bench.store.threadScreen(now: ScreensTests.now)?.lines.last)
        #expect(line.key == .mine(id))
        #expect(line.refs.map(\.ref) == posted)
    }
}

/// A request's body as one line of JSON with its keys in order, under `clientID` where one is given and `without` the fields the
/// store does not send.
private func body(_ data: Data?, clientID: String? = nil, without fields: [String] = []) throws -> String {
    var own = try #require(try JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])
    if let clientID { own["client_id"] = clientID }
    for field in fields { own[field] = nil }
    return String(decoding: try JSONSerialization.data(withJSONObject: own, options: [.sortedKeys]), as: UTF8.self)
}
