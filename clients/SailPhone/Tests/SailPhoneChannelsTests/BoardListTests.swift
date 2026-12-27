import Foundation
import SailAPI
import SailDesign
import SailSession
import Testing
@testable import SailPhoneChannels

/// A channel's board on the phone as one list: a stage's head only where it holds a card, Done folded behind its count, each row's
/// second line only where it has something to say, the claimant's mark, the flare only for what waits on the person, and the next page
/// asked only where it can show.
struct BoardListTests {
    static let me = "fde_me", ada = "fde_ada", codex = "codex"
    static var said: TaskSaid {
        TaskSaid(
            me: me, name: { [ada: "Ada Lovelace", me: "Uday", codex: "Codex"][$0] ?? "Someone" }, isAgent: { $0 == codex },
            title: { ["t-tiers": "Price the tiers", "t-model": "Q4 board model"][$0] }
        )
    }

    static func card(
        _ id: String, _ stage: TaskStage, at seconds: Double = 0, needs: String = ChannelThread.BoardTask.nobody, accountable: String = ada,
        claimant: String? = nil, waits: [String] = [], blocked: [String] = [], title: String? = nil, restricted: Bool = false
    ) -> BoardCard {
        let task = ChannelThread.BoardTask(
            stage: .known(stage), stageAt: Date(timeIntervalSince1970: seconds), needs: needs, accountable: accountable,
            claimant: stage == .inProgress ? (claimant ?? ada) : nil, claimedAt: stage == .inProgress ? Date(timeIntervalSince1970: seconds) : nil, waitsFor: waits
        )
        let thread = ChannelThread(
            id: id, channelID: "c", title: title ?? "Title " + id, visibility: .known(restricted ? .restricted : .channel), owner: ada, participants: [ada, me],
            last: .init(seq: 1, author: ada, text: "words", at: Date(timeIntervalSince1970: 0)), lastReadSeq: 1,
            computer: .init(kind: .known(.none), state: .known(.none)), createdAt: Date(timeIntervalSince1970: 0), task: task
        )
        return BoardCard(thread: thread, blockedBy: blocked)
    }

    static func ids(_ list: BoardList) -> [String] {
        list.items.map(\.id)
    }

    @Test func eachStageWithCardsStandsUnderItsHeadAndAStageWithNoneIsNotDrawn() {
        let cards = [Self.card("r1", .ready), Self.card("p1", .inProgress), Self.card("p2", .inProgress), Self.card("v1", .inReview)]
        let list = BoardList(cards: cards, more: false, doneOpen: false, said: Self.said)
        #expect(Self.ids(list) == ["head.ready", "r1", "head.in_progress", "p1", "p2", "head.in_review", "v1"])
        let heads = list.items.compactMap { item -> Int? in if case let .head(_, count, _) = item { count } else { nil } }
        #expect(heads == [1, 2, 1])
        #expect(!list.pages)
    }

    /// Folded, Done's head says "Done" alone and its fold the count, so the count is said once; open, the head counts.
    @Test func doneIsFoldedBehindItsCountAndOpensInPlace() {
        let cards = [Self.card("r1", .ready), Self.card("d1", .done), Self.card("d2", .done)]
        let folded = BoardList(cards: cards, more: false, doneOpen: false, said: Self.said)
        #expect(Self.ids(folded) == ["head.ready", "r1", "head.done", "fold"])
        #expect(Array(folded.items.suffix(2)) == [.head(.done, count: nil, open: false), .fold(count: 2)])
        #expect(TaskWords.showDone(2) == "Show 2 done" && TaskWords.showDone(nil) == "Show done")
        let open = BoardList(cards: cards, more: false, doneOpen: true, said: Self.said)
        #expect(Self.ids(open) == ["head.ready", "r1", "head.done", "d1", "d2"])
        #expect(open.items.first { $0.id == "head.done" } == .head(.done, count: 2, open: true))
    }

    /// While pages are left, a stage's count is known only once a later stage's card is held; Done's never is, and the next page is
    /// asked only where what it brings can show: not behind Done's fold.
    @Test func countsAreSaidOnlyWhereKnownAndTheNextPageIsAskedOnlyWhereItCanShow() {
        let early = BoardList(cards: [Self.card("r1", .ready), Self.card("p1", .inProgress)], more: true, doneOpen: false, said: Self.said)
        let heads = early.items.filter { if case .head = $0 { true } else { false } }
        #expect(heads == [.head(.ready, count: 1, open: nil), .head(.inProgress, count: nil, open: nil)])
        #expect(early.pages)
        let inDone = BoardList(cards: [Self.card("r1", .ready), Self.card("d1", .done)], more: true, doneOpen: false, said: Self.said)
        #expect(Self.ids(inDone) == ["head.ready", "r1", "head.done", "fold"])
        #expect(inDone.items.last == .fold(count: nil))
        #expect(!inDone.pages, "behind the fold the next page shows nothing")
        let opened = BoardList(cards: [Self.card("r1", .ready), Self.card("d1", .done)], more: true, doneOpen: true, said: Self.said)
        #expect(opened.pages)
    }

    @Test func anEmptyBoardHasNoItems() {
        let list = BoardList(cards: [], more: false, doneOpen: false, said: Self.said)
        #expect(list.items.isEmpty && list.isEmpty)
        #expect(!BoardList(cards: [], more: true, doneOpen: false, said: Self.said).isEmpty, "a board with pages left is not yet empty")
    }

    /// A row says a second line only where it has something to say: whom it waits on (the person as "you"), what it waits for that is
    /// not done; never "nobody". Its mark is the claimant's while in progress (an agent's square, a person's disc), the accountable
    /// person's in review, none otherwise; the flare only where it waits on the person.
    @Test func aRowSaysOnlyWhatHasAValue() throws {
        let cards = [
            Self.card("r1", .ready, waits: ["t-tiers"], blocked: ["t-tiers"]),
            Self.card("r2", .ready),
            Self.card("r3", .ready, waits: ["t-tiers", "t-model", "t-x"], blocked: ["t-tiers", "t-model", "t-x"]),
            Self.card("r4", .ready, waits: ["t-x"], blocked: ["t-x"]),
            Self.card("r5", .ready, waits: ["t-tiers"], blocked: []),
            Self.card("p1", .inProgress, needs: Self.me, claimant: Self.codex),
            Self.card("p2", .inProgress, needs: Self.ada, claimant: Self.me),
            Self.card("v1", .inReview, accountable: Self.ada),
        ]
        let rows = BoardList(cards: cards, more: false, doneOpen: false, said: Self.said).items.compactMap { item -> BoardRowFacts? in
            if case let .card(row) = item { row } else { nil }
        }
        let details: [String?] = rows.map(\.detail)
        #expect(details == ["Waits for Price the tiers", nil, "Waits for Price the tiers and 2 more", "Waits for 1 task", nil, "Waiting on you", "Waiting on Ada", nil])
        let marks: [BoardRowFacts.Mark?] = rows.map(\.mark)
        #expect(marks == [nil, nil, nil, nil, nil, .agent("Codex"), .person("Uday"), .person("Ada Lovelace")])
        #expect(rows.map(\.needsYou) == [false, false, false, false, false, true, false, false])
        let both = BoardList(cards: [Self.card("x", .ready, needs: Self.me, waits: ["t-tiers"], blocked: ["t-tiers"])], more: false, doneOpen: false, said: Self.said)
        let row = try #require(both.items.compactMap { item -> BoardRowFacts? in if case let .card(row) = item { row } else { nil } }.first)
        #expect(row.detail == "Waiting on you · Waits for Price the tiers")
        #expect(row.spoken == "Title x, Waiting on you, Waits for Price the tiers, needs you")
        let spoken = rows.map(\.spoken).suffix(3)
        #expect(Array(spoken) == ["Title p1, Waiting on you, Codex holds it, needs you", "Title p2, Waiting on Ada, you hold it", "Title v1, Ada Lovelace reviews it"])
    }
}
