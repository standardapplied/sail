import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

/// The chats the harnesses really wrote, as a server stored them (`Goldens/transcripts`, their
/// words made neutral, every id, field and order as logged), replayed as the app reads them: every
/// item read, every request waiting drawn as a card, every permission answered said on its call's
/// row or on its own, and the steps folded into the runs the person saw.
@Suite(.timeLimit(.minutes(1))) struct TranscriptsTests {
    /// Each transcript and the words of its runs of steps, in order.
    static let runs: [String: [String]] = [
        "antigravity-process-ended": [],
        "antigravity-request-id-asked-again": [],
        "antigravity-two-permissions": ["Ran 2 commands"],
        "claude-code-read-allowed-then-limited": [],
        "claude-code-signed-out": [],
        "codex-full-access": ["Searched 2 times", "Ran 3 commands"],
    ]

    /// The transcript `name` as one page, and the model that read it.
    static func replayed(_ name: String) throws -> (page: ChatPage, model: ChatModel) {
        let page = try page(Exchange(method: "GET", path: "/", status: 200, body: Data(Goldens.bytes("transcripts/\(name).json"))))
        var model = ChatModel()
        model.take(page.items, ended: page.ended)
        return (page, model)
    }

    /// The rows as the conversation draws them. Each transcript ends its turn or waits on the
    /// person, so no working line holds a row.
    static func places(_ model: ChatModel) -> [ChatRuns.Place] {
        ChatRuns.places(model, holding: nil, open: [])
    }

    @Test func everyTranscriptIsReplayed() throws {
        #expect(try Goldens.names(in: "transcripts") == Self.runs.keys.sorted())
    }

    @Test(arguments: runs.keys.sorted())
    func aTranscriptReadsWholeAndDrawsWhatItAsks(_ name: String) throws {
        let (page, model) = try Self.replayed(name)
        let unread = page.items.filter {
            switch $0.body {
            case .undecodable, .unknown: true
            default: false
            }
        }
        #expect(unread.isEmpty, "\(unread)")
        #expect(!model.turnOpen || model.state == .needsYou)
        let places = Self.places(model)
        for row in model.held {
            #expect(model.rows[row].kind.asks && places[row] == .row, "the request at seq \(model.rows[row].id) waits unseen")
        }
        for (index, row) in model.rows.enumerated() {
            guard case let .request(request) = row.kind, case .answered? = request.closed, case let .permission(permission) = request.asked else { continue }
            let marked = model.rows.contains { $0.tool?.call.id == permission.call && $0.tool?.permission == request }
            #expect(places[index].takesRoom != marked, "the permission at seq \(row.id) is said \(marked ? "twice" : "nowhere")")
        }
        #expect(places.compactMap { if case let .run(run) = $0 { run.summary } else { nil } } == Self.runs[name])
    }

    /// Antigravity's request ids restart with its process: the edit it asks to make in the second
    /// turn waits under the id its first turn's answered permission had, and is still a card; the
    /// answer that comes reaches it, not the first.
    @Test func aRequestAskedByAnAnsweredOnesIdIsStillACard() throws {
        var (_, model) = try Self.replayed("antigravity-request-id-asked-again")
        let first = try #require(model.row(8)), waiting = try #require(model.row(19))
        #expect(model.card(8)?.id == "1" && model.card(19)?.id == "1" && model.tool(7)?.permission == model.card(8))
        #expect(model.state == .needsYou && model.held == [waiting] && model.row(of: "1") == waiting)
        #expect(Self.places(model)[first] == .folded)
        #expect(Self.places(model)[waiting] == .row && model.rows[waiting].kind.form == .card, "the card waiting for the person was folded away")
        let answered = #"{"ended": false, "items": [{"seq": 20, "at": "2026-12-07T00:25:00.000Z", "type": "answered", "request": "1", "decision": "allow", "by": "dana"}]}"#
        model.take(try page(Exchange(method: "GET", path: "/", status: 200, body: Data(answered.utf8))).items, ended: false)
        #expect(model.held.isEmpty && model.state == .working)
        #expect(model.tool(18)?.permission == model.card(19) && model.card(19)?.closed != nil && Self.places(model)[waiting] == .folded)
        #expect(model.tool(7)?.permission == model.card(8), "the answer reached the first turn's request")
    }
}
