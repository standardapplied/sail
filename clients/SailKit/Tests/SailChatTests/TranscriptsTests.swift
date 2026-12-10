import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

/// The chats the harnesses really wrote, as a server stored them (`Goldens/transcripts`, their
/// words made neutral, every id, field and order as logged), replayed as the app reads them: every
/// item read, every request waiting drawn as a card, every permission answered said on its call's
/// row or on its own, each ended turn's work folded into one line above its last words, and,
/// opened, the steps folded into the runs the person saw.
@Suite(.timeLimit(.minutes(1))) struct TranscriptsTests {
    /// Each transcript, the words of its runs of steps and the lines of its ended turns' work, in
    /// order, the times as the server stamped them.
    static let folds: [String: (runs: [String], worked: [String])] = [
        "antigravity-process-ended": ([], []),
        "antigravity-request-id-asked-again": ([], ["Worked for 8 s, 1 step"]),
        "antigravity-two-permissions": (["Ran 2 commands"], ["Worked for 55 s, 2 steps"]),
        "claude-code-read-allowed-then-limited": ([], []),
        "claude-code-signed-out": ([], []),
        "codex-full-access": (["Searched 2 times", "Ran 3 commands"], [
            "Worked for 13 s, 2 steps", "Worked for 2 s, 1 step", "Worked for 6 s, 1 step", "Worked for 11 s, 3 steps", "Worked for 5 s, 1 step", "Worked for 10 s, 1 step",
            "Worked for 8 s, 1 step",
        ]),
    ]

    /// The transcript `name` as one page, and the model that read it.
    static func replayed(_ name: String) throws -> (page: ChatPage, model: ChatModel) {
        let page = try page(Exchange(method: "GET", path: "/", status: 200, body: Data(Goldens.bytes("transcripts/\(name).json"))))
        var model = ChatModel()
        model.take(page.items, ended: page.ended)
        return (page, model)
    }

    /// The rows as the conversation draws them, every turn's work shut, or `opened`. Each
    /// transcript ends its turn or waits on the person, so no working line holds a row.
    static func places(_ model: ChatModel, opened: Bool = false) -> [ChatRuns.Place] {
        let shut = ChatRuns.places(model, holding: nil, open: [])
        guard opened else { return shut }
        return ChatRuns.places(model, holding: nil, open: [], turnsOpen: Set(shut.compactMap { worked($0)?.id }))
    }

    static func worked(_ place: ChatRuns.Place) -> ChatRuns.Worked? {
        if case let .worked(worked) = place { worked } else { nil }
    }

    /// The run a place begins, under the line of its turn's work where it stands there.
    static func run(_ place: ChatRuns.Place) -> ChatRuns.Run? {
        switch place {
        case let .run(run): run
        case let .worked(worked): run(worked.first)
        default: nil
        }
    }

    @Test func everyTranscriptIsReplayed() throws {
        #expect(try Goldens.names(in: "transcripts") == Self.folds.keys.sorted())
    }

    @Test(arguments: folds.keys.sorted())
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
        let shut = Self.places(model), places = Self.places(model, opened: true)
        for row in model.held {
            #expect(model.rows[row].kind.asks && shut[row] == .row && places[row] == .row, "the request at seq \(model.rows[row].id) waits unseen")
        }
        for (index, row) in model.rows.enumerated() {
            guard case let .request(request) = row.kind, case .answered? = request.closed, case let .permission(permission) = request.asked else { continue }
            let marked = model.rows.contains { $0.tool?.call.id == permission.call && $0.tool?.permission == request }
            #expect(places[index].takesRoom != marked, "the permission at seq \(row.id) is said \(marked ? "twice" : "nowhere")")
        }
        #expect(places.compactMap(Self.run).map(\.summary) == Self.folds[name]?.runs)
    }

    /// Each ended turn with steps is one line, "Worked for" its time, above its last words, which
    /// stay in sight with anything that failed; opened, its rows are drawn as they were, runs
    /// folded, only their steps and the permissions their calls' rows say taking no room.
    @Test(arguments: folds.keys.sorted())
    func anEndedTurnsWorkIsOneLineAboveItsLastWords(_ name: String) throws {
        let (_, model) = try Self.replayed(name)
        let shut = Self.places(model), lines = shut.compactMap(Self.worked)
        #expect(lines.map(\.words) == Self.folds[name]?.worked)
        for turn in model.turns {
            guard let line = turn.rows.first(where: { Self.worked(shut[$0]) != nil }) else { continue }
            let last = try #require(turn.rows.last { if case .text = model.rows[$0].kind { true } else { false } })
            let seen = turn.rows.filter { shut[$0].takesRoom }
            #expect(seen.contains(last) && line < last, "the turn's last words at seq \(model.rows[last].id) are not under its line")
            for index in seen where index != line && index != last {
                switch model.rows[index].kind {
                case let .tool(tool): #expect(tool.state == .failed, "a step at seq \(model.rows[index].id) is in sight")
                case .text: Issue.record("words before the last at seq \(model.rows[index].id) are in sight")
                default: break
                }
            }
        }
        let opened = Self.places(model, opened: true), runs = opened.compactMap(Self.run)
        let marked = model.rows.compactMap { $0.tool.flatMap(model.permissionRow) }
        let hidden = Set(runs.flatMap { $0.open ? [] : Array($0.rows.dropFirst()) } + marked)
        #expect(opened.indices.filter { !opened[$0].takesRoom } == hidden.sorted())
        #expect(opened.compactMap(Self.worked).allSatisfy(\.open) && opened.compactMap(Self.worked).map(\.words) == Self.folds[name]?.worked)
    }

    /// Antigravity's request ids restart with its process: the edit it asks to make in the second
    /// turn waits under the id its first turn's answered permission had, and is still a card; the
    /// answer that comes reaches it, not the first.
    @Test func aRequestAskedByAnAnsweredOnesIdIsStillACard() throws {
        var (_, model) = try Self.replayed("antigravity-request-id-asked-again")
        let first = try #require(model.row(8)), waiting = try #require(model.row(19))
        #expect(model.card(8)?.id == "1" && model.card(19)?.id == "1" && model.tool(7)?.permission == model.card(8))
        #expect(model.state == .needsYou && model.held == [waiting] && model.row(of: "1") == waiting)
        #expect(Self.places(model, opened: true)[first] == .folded)
        #expect(Self.places(model)[waiting] == .row && model.rows[waiting].kind.form == .card, "the card waiting for the person was folded away")
        let answered = #"{"ended": false, "items": [{"seq": 20, "at": "2026-12-07T00:25:00.000Z", "type": "answered", "request": "1", "decision": "allow", "by": "dana"}]}"#
        model.take(try page(Exchange(method: "GET", path: "/", status: 200, body: Data(answered.utf8))).items, ended: false)
        #expect(model.held.isEmpty && model.state == .working)
        #expect(model.tool(18)?.permission == model.card(19) && model.card(19)?.closed != nil && Self.places(model)[waiting] == .folded)
        #expect(model.tool(7)?.permission == model.card(8), "the answer reached the first turn's request")
    }
}
