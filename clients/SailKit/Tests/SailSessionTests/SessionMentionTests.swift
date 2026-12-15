import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What a post and a new thread name (WIRE.md section 4, "Mentions"): sent as recorded, the same under every send of one client id,
/// held on the person's own row while it is on its way, and every refusal of them said in the server's words.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionMentionTests {
    @Test func aPostSendsItsMentionsAsRecordedAndItsRetrySendsTheSame() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Check the build with Bob.", mentions: [bob, "codex"]))
        #expect(bench.store.outgoing.map(\.mentions) == [[bob, "codex"]])
        let first = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        let expected = try body(try #require(try Exchange("message-posted-mentions", in: "wire-next").requestBody), clientID: id.rawValue)
        #expect(try body(first.request.body) == expected)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(again.request.body == first.request.body)
    }

    @Test func aPostThatNamesNoOneSendsNoMentionsKey() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        bench.store.post("Tests are green.", mentions: [])
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(!(try body(post.request.body)).contains("\"mentions\"") && bench.store.outgoing.first?.mentions == [])
    }

    @Test func aNewThreadSendsItsMentionsAsRecordedAndItsRetrySendsTheSame() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Take a look at the failing test.", title: "Review build", mentions: ["claude-code"]))
        #expect(bench.store.starting(in: channelID).map(\.mentions) == [["claude-code"]])
        let first = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        let expected = try body(try #require(try Exchange("thread-created-agent", in: "wire-next").requestBody), clientID: id.rawValue, without: "visibility")
        #expect(try body(first.request.body) == expected)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/channels/\(channelID)/threads")
        #expect(again.request.body == first.request.body)
    }

    /// The recorded refusal of an unknown mention, and the three other `field_errors` and the conflict of another agent WIRE.md
    /// names, which no recorded example holds yet: built by hand as WIRE.md shapes them, each said on the post's row in the
    /// server's words.
    @Test(arguments: [
        Refused(status: 422, code: "invalid_request", field: "unknown", message: "That person or agent is not available here."),
        Refused(status: 422, code: "invalid_request", field: "duplicate", message: "Mention 'codex' is named twice."),
        Refused(status: 422, code: "invalid_request", field: "not_in_channel", message: "Mention 'fde_00000000000000000000000000000003' is not in this channel."),
        Refused(status: 422, code: "invalid_request", field: "too_many", message: "A message names at most 20 members and one agent."),
        Refused(status: 409, code: "conflict", field: nil, message: "Codex CLI already takes part in this thread."),
    ])
    func aRefusedMentionIsSaidOnThePostsRowInTheServersWords(_ refused: Refused) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Hello nobody.", mentions: ["fde_unknown"]))
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        if refused.field == "unknown" {
            post.answer(try Wire.answer("refusal-mention", in: "wire-next", seq: 9))
        } else {
            post.answer(HTTPResponse(status: refused.status, body: try refused.body()))
        }
        await bench.until { bench.store.outgoing.first?.failed != nil }
        let fields = refused.field.map { [FieldError(field: "mentions", message: $0)] } ?? []
        #expect(bench.store.outgoing.first?.failed == .refused(Refusal(code: .known(refused.status == 409 ? .conflict : .invalidRequest), message: refused.message, fieldErrors: fields)))
        let line = try #require(bench.store.threadScreen(now: ScreensTests.now)?.lines.last)
        #expect(line == ThreadLine(key: .mine(id), facts: .message(.mine(by: "Bob", at: "just now", text: "Hello nobody.", sending: .failed(refused.message), grouped: false))))
    }
}

struct Refused: Sendable, CustomTestStringConvertible {
    let status: Int
    let code: String
    let field: String?
    let message: String

    var testDescription: String {
        field ?? "\(status)"
    }

    /// The refusal's body as WIRE.md shapes it: the error's code and words, and its `field_errors` on `mentions` where it has one.
    func body() throws -> Data {
        var error: [String: Any] = ["code": code, "message": message]
        if let field { error["field_errors"] = [["field": "mentions", "message": field]] }
        return try JSONSerialization.data(withJSONObject: ["schema_version": 1, "error": error])
    }
}

/// A request's body as one line of JSON with its keys in order, under `clientID` where one is given and `without` a field the app
/// does not send: two bodies that say the same are the same line on macOS and on Linux, the arrays inside them too.
private func body(_ data: Data?, clientID: String? = nil, without field: String? = nil) throws -> String {
    var own = try #require(try JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])
    if let clientID { own["client_id"] = clientID }
    if let field { own[field] = nil }
    return String(decoding: try JSONSerialization.data(withJSONObject: own, options: [.sortedKeys]), as: UTF8.self)
}
