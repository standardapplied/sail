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

    /// The recorded thread, owned by `owner` and on `computer`'s kind where one is named, open with the note after its messages.
    private func open(owner: String?, computer: String? = nil) async throws -> Bench {
        let bench = Bench()
        _ = try await bench.launch(at: 3)
        let signedOut = try Self.note()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 3) { thread in
            if let owner { thread["owner"] = owner }
            if let computer { thread["computer"] = ["kind": computer, "state": "running"] }
        })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3) { page in
            page["messages"] = [signedOut] + (page["messages"] as? [[String: Any]] ?? [])
        })
        await bench.until { bench.store.thread != nil }
        return bench
    }

    /// The agents' list read for the screen, Claude Code said `signedIn` for the person (the recorded list, altered).
    private func agents(_ bench: Bench, claudeCode signedIn: Any) async throws {
        let token = bench.store.watchCompanyAgents()
        #expect(token > 0)
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-signed-in", in: "wire-next", seq: 3) { body in
            body["agents"] = (body["agents"] as? [[String: Any]] ?? []).map { agent in
                var agent = agent
                if agent["harness"] as? String == "claude-code" { (agent["signed_in"], agent["auth_source"]) = (signedIn, nil) }
                return agent
            }
        })
        await bench.until { bench.store.companyAgents?.list != nil }
    }

    private static let me = "fde_00000000000000000000000000000002"

    private func line(_ bench: Bench) throws -> ThreadLine? {
        try #require(bench.store.threadScreen(now: Date())?.lines).first { $0.key == .message("\(threadID).3") }
    }

    @Test func theRecordedNoteNamesTheHarnessItsOwnerSignsInTo() throws {
        let data = try JSONSerialization.data(withJSONObject: try Self.note())
        let message = try SailJSON.decode(ChannelMessage.self, from: data, route: "GET /v1/threads/{t}/messages")
        #expect(message.signedOut == ChannelMessage.SignedOut(agent: "claude-code", forPerson: "fde_00000000000000000000000000000001"))
        #expect(message.spawned == nil && message.woke == nil)
    }

    @Test func inTheirOwnThreadThePersonIsOfferedTheSignInWhileSignedOutInTheServersWords() async throws {
        let bench = try await open(owner: Self.me)
        #expect(bench.store.threadScreen(now: Date())?.asksSignIn == true, "the screen asks for the agents' list")
        #expect(try line(bench)?.signIn == nil, "before the list says, nothing is offered")
        try await agents(bench, claudeCode: false)
        let found = try #require(try line(bench))
        #expect(found.signIn == "claude-code")
        #expect(found.facts == .message(.line(try #require(try Self.note()["text"] as? String))), "drawn in the server's words, as the Mac draws it")
        #expect(try #require(bench.store.threadScreen(now: Date())?.lines).filter { $0.signIn != nil }.count == 1, "no other line offers a sign-in")
    }

    @Test func onceSignedInOrWhereTheListCannotSayTheOldNoteOffersNothing() async throws {
        let signedIn = try await open(owner: Self.me)
        try await agents(signedIn, claudeCode: true)
        #expect(try line(signedIn)?.signIn == nil, "signed in since: the old note loses Sign in")
        let unknown = try await open(owner: Self.me)
        try await agents(unknown, claudeCode: NSNull())
        #expect(try line(unknown)?.signIn == nil, "the server cannot say: nothing")
    }

    @Test func inSomeoneElsesThreadOrOnAMacTheNoteOffersNothing() async throws {
        let elsewhere = try await open(owner: nil)
        #expect(elsewhere.store.threadScreen(now: Date())?.asksSignIn == false)
        try await agents(elsewhere, claudeCode: false)
        #expect(try line(elsewhere)?.signIn == nil, "only the thread's owner can mend its sign-in")
        let mac = try await open(owner: Self.me, computer: "mac")
        try await agents(mac, claudeCode: false)
        #expect(try line(mac)?.signIn == nil, "the server makes no sign-in for a Mac's thread")
        #expect(mac.store.threadScreen(now: Date())?.asksSignIn == false)
    }
}
