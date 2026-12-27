import Foundation
import SailAPI
import SailDesign
import SailSession
import Testing
@testable import SailPhoneChannels

/// A thread's task as its sheet says it and its line in the thread: the stage line, rows only where they hold a value, each with a way
/// to change it only for whom the server lets, one primary for each state, the rest in More, and the quiet line under the thread's bar.
struct TaskSheetTests {
    static let me = BoardListTests.me, ada = BoardListTests.ada, codex = BoardListTests.codex
    static var said: TaskSaid {
        BoardListTests.said
    }
    static let now = Date(timeIntervalSince1970: 7200)

    static func thread(
        _ stage: TaskStage, needs: String = ChannelThread.BoardTask.nobody, accountable: String = ada, claimant: String? = nil, waits: [String] = [],
        restricted: Bool = false
    ) -> ChannelThread {
        let card = BoardListTests.card(
            "t", stage, at: 0, needs: needs, accountable: accountable, claimant: claimant, waits: waits, title: "Draft the renewal quote", restricted: restricted
        )
        return card.thread
    }

    static func facts(_ thread: ChannelThread, waitedOn: Bool = false, blocked: Bool = false) throws -> TaskSheetFacts {
        try #require(TaskSheetFacts(thread: thread, me: me, now: now, waitedOn: waitedOn, blocked: blocked, said: said))
    }

    static func titles(_ buttons: [TaskSheetFacts.Action]) -> [String] {
        buttons.map(\.title)
    }

    @Test func aThreadOffTheBoardHasNoSheet() {
        let card = BoardListTests.card("t", .ready)
        let off = ChannelThread(
            id: card.thread.id, channelID: "c", title: "t", visibility: .known(.channel), owner: Self.ada, participants: [], last: card.thread.last, lastReadSeq: 1,
            computer: card.thread.computer, createdAt: card.thread.createdAt
        )
        #expect(TaskSheetFacts(thread: off, me: Self.me, now: Self.now, waitedOn: false, blocked: false, said: Self.said) == nil)
    }

    /// A ready task nobody holds: its stage alone, Accountable with a value, Waits for only where it waits, and Take it, the one primary,
    /// while the app does not know that what it waits for is not done (the server then says why it refuses, in place).
    @Test func aReadyTaskOffersTakeIt() throws {
        let facts = try Self.facts(Self.thread(.ready, waits: ["t-tiers"]))
        #expect(facts.title == "Draft the renewal quote" && facts.stage == .ready && facts.stageLine == "Ready")
        #expect(facts.rows.map(\.label) == ["Accountable", "Waits for"])
        #expect(facts.rows.map(\.value) == ["Ada Lovelace", "Price the tiers"])
        #expect(facts.rows.map(\.editable) == [false, false], "only the accountable person changes them")
        #expect(Self.titles(facts.buttons) == ["Take it"] && facts.buttons.map(\.weight) == [.primary])
        #expect(facts.quiet.isEmpty && facts.more.isEmpty)
        let plain = try Self.facts(Self.thread(.ready))
        #expect(plain.rows.map(\.label) == ["Accountable"], "no row says nobody or nothing")
    }

    /// A task the app knows waits for others not done offers no Take it, which the server always refuses: its Waits for row says why.
    @Test func aTaskKnownToWaitOffersNoTakeIt() throws {
        let waiting = try Self.facts(Self.thread(.ready, waits: ["t-tiers"]), blocked: true)
        #expect(waiting.buttons.isEmpty && waiting.quiet.isEmpty && waiting.more.isEmpty)
        #expect(waiting.rows.map(\.label) == ["Accountable", "Waits for"])
        let accountable = try Self.facts(Self.thread(.ready, accountable: Self.me, waits: ["t-tiers"]), blocked: true)
        #expect(accountable.buttons.isEmpty && accountable.more.map(\.title) == ["Done", "Wait on someone", "Take off the board", "Drop"])
    }

    /// On a restricted thread a task waits for nothing: what it waits for is offered to no one.
    @Test func aRestrictedThreadsTaskOffersNothingToWaitFor() throws {
        let facts = try Self.facts(Self.thread(.ready, accountable: Self.me, restricted: true))
        #expect(facts.more.map(\.title) == ["Done", "Wait on someone", "Take off the board", "Drop"])
    }

    /// The accountable person's ready task: the rows they may change carry a chevron; what they may do besides taking it is in More,
    /// dropping last; a field with no value is offered there, never drawn as an empty row.
    @Test func theAccountablePersonChangesTheRowsAndFindsTheRestInMore() throws {
        let facts = try Self.facts(Self.thread(.ready, accountable: Self.me))
        #expect(facts.rows.map(\.value) == ["You"] && facts.rows.map(\.editable) == [true])
        #expect(Self.titles(facts.buttons) == ["Take it"])
        #expect(facts.more.map(\.title) == ["Done", "Wait on someone", "Wait for a task", "Take off the board", "Drop"])
        #expect(facts.more.filter(\.confirms).map(\.title) == ["Take off the board", "Drop"], "taking it away is asked first")
        let waited = try Self.facts(Self.thread(.ready, accountable: Self.me), waitedOn: true)
        #expect(waited.more.map(\.title) == ["Done", "Wait on someone", "Wait for a task"], "nothing that waits on it is dropped")
    }

    /// A task the person holds: "you took it", Waiting on with its person, Send for review and Done, Give it back quiet.
    @Test func aTaskYouHoldOffersReviewAndDoneAndGivingItBack() throws {
        let facts = try Self.facts(Self.thread(.inProgress, needs: Self.ada, claimant: Self.me))
        #expect(facts.stageLine == "In progress · you took it 2 h ago")
        #expect(facts.rows.map(\.label) == ["Accountable", "Waiting on"])
        #expect(facts.rows.map(\.value) == ["Ada Lovelace", "Ada Lovelace"] && facts.rows.map(\.editable) == [false, true])
        #expect(facts.rows.map(\.mark) == [.person("Ada Lovelace"), .person("Ada Lovelace")])
        #expect(Self.titles(facts.buttons) == ["Send for review", "Done"] && facts.buttons.map(\.weight) == [.secondary, .primary])
        #expect(Self.titles(facts.quiet) == ["Give it back"])
        #expect(facts.more.isEmpty)
    }

    @Test func theAccountablePersonOnAnothersClaimTakesItOverQuietly() throws {
        let facts = try Self.facts(Self.thread(.inProgress, needs: Self.me, accountable: Self.me, claimant: Self.codex))
        #expect(facts.stageLine == "In progress · Codex took it 2 h ago")
        #expect(facts.rows.map(\.value) == ["You", "You"] && facts.rows.map(\.mark) == [nil, nil])
        #expect(facts.buttons.isEmpty && Self.titles(facts.quiet) == ["Take it over"])
        #expect(facts.more.map(\.title) == ["Send for review", "Done", "Back to ready", "Wait for a task", "Take off the board", "Drop"])
    }

    @Test func inReviewTheAccountablePersonClosesItOrSendsItBack() throws {
        let facts = try Self.facts(Self.thread(.inReview, accountable: Self.me))
        #expect(facts.stageLine == "In review")
        #expect(Self.titles(facts.buttons) == ["Back to ready", "Done"] && facts.buttons.map(\.weight) == [.secondary, .primary])
        let other = try Self.facts(Self.thread(.inReview))
        #expect(other.buttons.isEmpty && other.quiet.isEmpty && other.more.isEmpty, "anyone else may do nothing with it")
    }

    @Test func aDoneTaskIsReopenedQuietly() throws {
        let facts = try Self.facts(Self.thread(.done, accountable: Self.me))
        #expect(facts.stageLine == "Done" && facts.buttons.isEmpty && Self.titles(facts.quiet) == ["Reopen"])
        #expect(facts.more.map(\.title) == ["Wait for a task", "Take off the board", "Drop"], "a done task waits on nobody")
    }

    /// The line under the thread's bar: its stage, who holds it, whom it waits on; nothing that says nobody.
    @Test func theThreadsLineSaysTheStageTheClaimantAndTheWait() {
        let line = TaskLineFacts(Self.thread(.inProgress, needs: Self.me, claimant: Self.codex).task, me: Self.me, said: Self.said)
        #expect(line == TaskLineFacts(stage: .inProgress, lead: "In progress", parts: ["Codex", "waiting on you"]))
        #expect(line?.trail == "Codex · waiting on you" && line?.spoken == "In progress, Codex, waiting on you")
        let ready = TaskLineFacts(Self.thread(.ready).task, me: Self.me, said: Self.said)
        #expect(ready == TaskLineFacts(stage: .ready, lead: "Ready", parts: []) && ready?.trail == nil && ready?.spoken == "Ready")
        let mine = TaskLineFacts(Self.thread(.inProgress, needs: Self.ada, claimant: Self.me).task, me: Self.me, said: Self.said)
        #expect(mine?.trail == "you · waiting on Ada")
        #expect(TaskLineFacts(nil, me: Self.me, said: Self.said) == nil)
    }

    /// The thread's menu offers putting it on the board to anyone off it, and taking it off to the accountable person alone.
    @Test func theThreadsMenuOffersTheBoardWhereThePersonMay() {
        let off = BoardListTests.card("t", .ready)
        #expect(TaskWords.menuOffers(nil, me: Self.me) == [.addToBoard])
        #expect(TaskWords.menuOffers(Self.thread(.ready, accountable: Self.me).task, me: Self.me) == [.takeOff])
        #expect(TaskWords.menuOffers(off.thread.task, me: Self.me).isEmpty)
        #expect(TaskWords.title(.addToBoard) == "Add to board" && TaskWords.title(.takeOff) == "Take off the board")
    }

    /// A person's field picks among the people who act in the thread (the channel's, or a restricted thread's participants; the person
    /// first, as "You"), never an agent; whom it waits on can be cleared once it names someone; what it waits for picks among the
    /// channel's other channel-visible tasks, a dropped one listed only where the task already waits for it, so it can stop.
    @Test func eachPickerOffersWhatTheFieldMayBe() throws {
        let grace = "fde_grace"
        let members = [
            ChannelMenuTests.member(Self.ada, .person), ChannelMenuTests.member(Self.me, .person), ChannelMenuTests.member("gone", .person, left: true),
            ChannelMenuTests.member(Self.codex, .agent), ChannelMenuTests.member(grace, .person),
        ]
        let thread = Self.thread(.inProgress, needs: Self.ada, claimant: Self.me, waits: ["t2", "t5"])
        let people = TaskPickerFacts(edit: .needs, thread: thread, members: members, tasks: [], me: Self.me)
        #expect(people.choices.map(\.title) == ["You", "Name " + Self.ada, "Name " + grace] && people.choices.map(\.chosen) == [false, true, false])
        #expect(people.clears && !people.many)
        #expect(!TaskPickerFacts(edit: .accountable, thread: thread, members: members, tasks: [], me: Self.me).clears)
        let restricted = Self.thread(.inProgress, needs: Self.ada, claimant: Self.me, restricted: true)
        let participants = TaskPickerFacts(edit: .accountable, thread: restricted, members: members, tasks: [], me: Self.me)
        #expect(participants.choices.map(\.id) == [Self.me, Self.ada], "a restricted thread's people are its participants")
        let others = [
            BoardListTests.card("t", .ready).thread, BoardListTests.card("t2", .ready, title: "Price the tiers").thread,
            BoardListTests.card("t3", .dropped).thread, BoardListTests.card("t2", .ready).thread, BoardListTests.card("t4", .ready, restricted: true).thread,
            BoardListTests.card("t5", .dropped).thread,
        ]
        let waits = TaskPickerFacts(edit: .waitsFor, thread: thread, members: members, tasks: others, me: Self.me)
        #expect(waits.choices.map(\.id) == ["t2", "t5"] && waits.choices.map(\.chosen) == [true, true] && waits.many)
        #expect(TaskPickerFacts.toggled(["t2"], "t2").isEmpty && TaskPickerFacts.toggled(["t2"], "t4") == ["t2", "t4"])
    }
}
