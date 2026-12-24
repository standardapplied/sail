import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// The note a turn writes when it closed on its owner's sign-in of the harness having ended (WIRE.md section 4u, K2c,
/// `wire-next/stream-message-added-signed-out`): its words are the server's, drawn as any note's; the line offers the person a sign-in
/// of that harness only in a thread of their own, whose turns run on their sign-in.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SignedOutNoteScreensTests {
    /// The recorded note, as message 3 of the recorded thread.
    private static func note() throws -> [String: Any] {
        let frame = try Goldens.object("wire-next/stream-message-added-signed-out.json")
        var object = try #require((frame["data"] as? [String: Any])?["object"] as? [String: Any])
        object["thread_id"] = threadID
        object["id"] = "\(threadID).3"
        object["seq"] = 3
        object["client_id"] = nil
        return object
    }

    /// The recorded thread, owned by `owner`, open with the note after its messages.
    private func open(owner: String?) async throws -> Bench {
        let bench = Bench()
        _ = try await bench.launch(at: 3)
        let signedOut = try Self.note()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 3) { thread in
            if let owner { thread["owner"] = owner }
        })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3) { page in
            page["messages"] = [signedOut] + (page["messages"] as? [[String: Any]] ?? [])
        })
        await bench.until { bench.store.thread != nil }
        return bench
    }

    @Test func theRecordedNoteNamesTheHarnessItsOwnerSignsInTo() throws {
        let data = try JSONSerialization.data(withJSONObject: try Self.note())
        let message = try SailJSON.decode(ChannelMessage.self, from: data, route: "GET /v1/threads/{t}/messages")
        #expect(message.signedOut == ChannelMessage.SignedOut(agent: "claude-code"))
        #expect(message.spawned == nil && message.woke == nil)
    }

    @Test func inTheirOwnThreadThePersonIsOfferedTheSignInInTheServersWords() async throws {
        let bench = try await open(owner: "fde_00000000000000000000000000000002")
        let lines = try #require(bench.store.threadScreen(now: Date())?.lines)
        let line = try #require(lines.first { $0.key == .message("\(threadID).3") })
        #expect(line.signIn == "claude-code")
        #expect(line.facts == .message(.line(try #require(try Self.note()["text"] as? String))), "drawn in the server's words, as the Mac draws it")
        #expect(lines.filter { $0.signIn != nil }.count == 1, "no other line offers a sign-in")
    }

    @Test func inSomeoneElsesThreadTheNoteOffersNothing() async throws {
        let bench = try await open(owner: nil)
        let lines = try #require(bench.store.threadScreen(now: Date())?.lines)
        #expect(lines.first { $0.key == .message("\(threadID).3") }?.signIn == nil, "only the thread's owner can mend its sign-in")
    }
}
