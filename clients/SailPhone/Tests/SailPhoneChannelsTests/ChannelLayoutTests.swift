import Foundation
import SailAPI
import SailDesign
import SailPhoneSessionDemo
import SailSession
import Testing
@testable import SailPhoneChannels

/// A channel's page laid out by what its threads ask of the person: the pinned desk, the groups in order and each thread in one,
/// Recent's fold, and each row's words.
struct ChannelLayoutTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func thread(
        _ id: String, lead: ThreadRowFacts.Lead? = nil, new: Bool = false, hours: Double? = 1, desk: String? = nil, children: Int = 0,
        status: StatusGlyph? = nil, run: ChannelThread.Desk.Run? = nil, next: Date? = nil, last: LastLine? = nil
    ) -> ThreadRowFacts {
        let said: Status? = switch lead {
        case .needsYou?: Status(.needsYou, said: "Needs you")
        case .working?: Status(.working, said: "Working")
        case nil: status.map { Status($0, said: "Done") }
        }
        return ThreadRowFacts(
            key: .thread(id), row: TwoLineRow(title: "Title " + id, time: "1 h", detail: "Ada: words of " + id, new: new, status: said, keepsGlyphSlot: true),
            children: children, lead: lead, routine: desk.map { ChannelThread.Desk(id: "r", slug: "chief", name: $0, lastRun: run, nextRunAt: next) },
            at: hours.map { now.addingTimeInterval(-$0 * 3600) }, last: last
        )
    }

    private func starting(_ id: String) -> ThreadRowFacts {
        ThreadRowFacts(key: .starting(ClientID(rawValue: id)), row: TwoLineRow(title: "New " + id, time: "", detail: "Starting", keepsGlyphSlot: true))
    }

    private func ids(_ items: [ChannelLayout.Item]) -> [String] {
        items.map(\.id)
    }

    /// The groups are an order and nothing more (owner, 27 Dec): those that need the person, then those at work, then the rest, no
    /// head over any; each row says its own state.
    @Test func theGroupsStandInOrderWithNoHead() {
        let rows = [thread("a"), thread("w1", lead: .working(by: "Codex")), thread("n", lead: .needsYou(by: "Claude Code")), thread("w2", lead: .working(by: nil))]
        let items = ChannelLayout(rows, more: false, now: now).items(earlierOpen: false)
        #expect(ids(items) == ["n", "w1", "w2", "a"])
        let states = items.map { (item: ChannelLayout.Item) -> ChannelThreadLine.State? in if case let .thread(line) = item { line.state } else { nil } }
        #expect(states == [.needsYou, .working, .working, nil])
        #expect(ChannelLayout([], more: false, now: now).items(earlierOpen: false).isEmpty)
    }

    @Test func aDeskIsPinnedFirstOnceWhateverItAsksAndSaysItOnItsOwnRow() {
        let rows = [thread("n", lead: .needsYou(by: nil)), thread("d", lead: .needsYou(by: "Claude Code"), desk: "Chief of Staff"), thread("r")]
        let items = ChannelLayout(rows, more: false, now: now).items(earlierOpen: false)
        #expect(ids(items) == ["d", "n", "r"])
        guard case let .thread(desk) = items[0] else { Issue.record("not a thread"); return }
        #expect(desk.pinned && desk.title == "Chief of Staff" && desk.mark == .needsYou && desk.detail == "Claude Code is waiting on you")
    }

    @Test func aDeskAtRestLeadsWithThePinAndSaysItsLastLineOrNothingBeforeItsFirstRun() {
        let line = ChannelThreadLine(thread("d", desk: "Chief of Staff"), in: nil)
        #expect(line.mark == .pinned && line.detail == "Ada: words of d" && !line.strong)
        #expect(line.said == "Pinned, Chief of Staff, Ada: words of d, 1 h")
        let empty = ChannelThreadLine(thread("d", hours: nil, desk: "Chief of Staff"), in: nil)
        #expect(empty.detail == nil)
    }

    /// A desk at rest says where its routine stands, in place of its last line once read; something new written there is said
    /// first. Asking or working, it says that instead.
    @Test func aDeskAtRestSaysWhereItsRoutineStandsUnlessSomethingNewWasWritten() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_GB")
        let quiet = ChannelThread.Desk.Run(status: .known(.noop), at: now.addingTimeInterval(-3600))
        func desk(_ row: ThreadRowFacts) -> ChannelThreadLine? {
            guard case let .thread(line)? = ChannelLayout([row], more: false, now: now, calendar: calendar).items(earlierOpen: false).first else { return nil }
            return line
        }
        let checked = desk(thread("d", desk: "Chief of Staff", run: quiet, next: now.addingTimeInterval(7200)))
        #expect(checked?.detail == "Checked at 07:00, nothing to report" && checked?.said == "Pinned, Chief of Staff, Checked at 07:00, nothing to report, 1 h")
        #expect(desk(thread("d", hours: nil, desk: "Chief of Staff", next: now.addingTimeInterval(7200)))?.detail == "Next check at 10:00")
        #expect(desk(thread("d", new: true, desk: "Chief of Staff", run: quiet))?.detail == "Ada: words of d")
        #expect(desk(thread("d", new: true, hours: nil, desk: "Chief of Staff", run: quiet))?.detail == "Checked at 07:00, nothing to report")
        let asking = desk(thread("d", lead: .needsYou(by: "Claude Code", asks: "Start 3 sub-threads"), desk: "Chief of Staff", run: quiet))
        #expect(asking?.detail == "Claude Code · Start 3 sub-threads" && asking?.mark == .needsYou)
        #expect(desk(thread("d", lead: .working(by: "Claude Code", doing: "Reading the inbox"), desk: "Chief of Staff", run: quiet))?.detail == "Claude Code · Reading the inbox")
        #expect(ChannelLayout([thread("r")], more: false, now: now).routines.isEmpty)
    }

    @Test func aThreadBeingStartedStandsInRecentFirstAndNeverFolds() {
        let rows = [starting("s")] + (0 ..< 8).map { thread("r\($0)", hours: 24 * 30) }
        let layout = ChannelLayout(rows, more: false, now: now)
        #expect(layout.recent.map(\.id) == ["s"] && layout.earlier.count == 8)
        #expect(ChannelThreadLine(rows[0], in: .recent).detail == "Starting")
    }

    @Test func recentKeepsEveryUnreadThreadAndTheFirstFiveReadOnesOfTheLastSevenDays() {
        let rows = [
            thread("r1", hours: 1), thread("u1", new: true, hours: 2), thread("r2", hours: 3), thread("r3", hours: 4), thread("r4", hours: 5), thread("r5", hours: 6),
            thread("r6", hours: 7), thread("u2", new: true, hours: 24 * 40), thread("old", hours: 24 * 8), thread("blank", hours: nil),
        ]
        let layout = ChannelLayout(rows, more: false, now: now)
        #expect(layout.recent.map(\.id) == ["r1", "u1", "r2", "r3", "r4", "r5", "u2"])
        #expect(layout.earlier.map(\.id) == ["r6", "old", "blank"])
    }

    @Test func aReadThreadOlderThanSevenDaysFoldsThoughFewerThanFiveStay() {
        let layout = ChannelLayout([thread("r1", hours: 24 * 6.9), thread("r2", hours: 24 * 7.1)], more: false, now: now)
        #expect(layout.recent.map(\.id) == ["r1"] && layout.earlier.map(\.id) == ["r2"])
    }

    @Test func earlierCountsItsThreadsOnlyWhenEveryPageIsRead() {
        let rows = [thread("r1")] + (0 ..< 3).map { thread("o\($0)", hours: 24 * 30) }
        #expect(ChannelLayout(rows, more: false, now: now).items(earlierOpen: false).last == .earlier(count: 3, open: false))
        #expect(ChannelLayout(rows, more: true, now: now).items(earlierOpen: false).last == .earlier(count: nil, open: false))
    }

    @Test func earlierStandsWhileOlderPagesAreLeftThoughNothingHeldFolds() {
        let items = ChannelLayout([thread("n", lead: .needsYou(by: nil))], more: true, now: now).items(earlierOpen: false)
        #expect(ids(items) == ["n", "earlier"])
        #expect(ChannelLayout([thread("r1")], more: false, now: now).items(earlierOpen: false).allSatisfy { $0.id != "earlier" })
    }

    @Test func earlierOpenShowsItsThreadsInPlaceUnderIt() {
        let rows = [thread("r1"), thread("o1", hours: 24 * 30), thread("o2", hours: 24 * 31)]
        let layout = ChannelLayout(rows, more: false, now: now)
        #expect(ids(layout.items(earlierOpen: false)) == ["r1", "earlier"])
        #expect(ids(layout.items(earlierOpen: true)) == ["r1", "earlier", "o1", "o2"])
        #expect(layout.items(earlierOpen: true)[1] == .earlier(count: 2, open: true))
    }

    @Test func aThreadThatComesToNeedThePersonMovesOutOfWorkingAndKeepsItsId() {
        let before = ChannelLayout([thread("t", lead: .working(by: "Claude Code"))], more: false, now: now).items(earlierOpen: false)
        let after = ChannelLayout([thread("t", lead: .needsYou(by: "Claude Code"))], more: false, now: now).items(earlierOpen: false)
        #expect(ids(before) == ["t"] && ids(after) == ["t"])
    }

    @Test func aThousandThreadsFallEachIntoOneGroupInTheirOrder() {
        let rows = (0 ..< 1_000).map { index -> ThreadRowFacts in
            switch index % 10 {
            case 0: thread("t\(index)", lead: .needsYou(by: nil), hours: Double(index))
            case 1: thread("t\(index)", lead: .working(by: "Codex"), hours: Double(index))
            case 2: thread("t\(index)", new: true, hours: Double(index))
            case 3 where index == 3: thread("t\(index)", hours: Double(index), desk: "Chief of Staff")
            default: thread("t\(index)", hours: Double(index))
            }
        }
        let layout = ChannelLayout(rows, more: false, now: now)
        #expect(layout.pinned.map(\.id) == ["t3"])
        #expect(layout.needsYou.count == 100 && layout.working.count == 100)
        #expect(layout.recent.count == 100 + ChannelLayout.keptRead && layout.earlier.count == 1_000 - 1 - 300 - ChannelLayout.keptRead)
        let items = layout.items(earlierOpen: true)
        let threads = items.compactMap { item -> String? in if case let .thread(line) = item { line.id } else { nil } }
        #expect(Set(threads).count == 1_000 && threads.count == 1_000)
        #expect(Set(items.map(\.id)).count == items.count)
        let order = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        for group in [layout.needsYou, layout.working, layout.recent, layout.earlier] {
            #expect(group.map { order[$0.id] ?? 0 } == group.map { order[$0.id] ?? 0 }.sorted())
        }
    }

    @Test func eachRowSaysWhatItsGroupAsksAndAReadOneStandsOnOneLine() {
        #expect(ChannelThreadLine(thread("n", lead: .needsYou(by: "Claude Code")), in: .needsYou).detail == "Claude Code is waiting on you")
        #expect(ChannelThreadLine(thread("n", lead: .needsYou(by: nil)), in: .needsYou).detail == "Waiting on you")
        #expect(ChannelThreadLine(thread("w", lead: .working(by: "Codex")), in: .working).detail == "Codex is working")
        #expect(ChannelThreadLine(thread("w", lead: .working(by: nil)), in: .working).detail == "An agent is working")
        #expect(ChannelThreadLine(thread("u", new: true), in: .recent).detail == "Ada: words of u")
        #expect(ChannelThreadLine(thread("r"), in: .recent).detail == nil)
        #expect(ChannelThreadLine(thread("n", lead: .needsYou(by: nil)), in: .needsYou).strong)
        #expect(!ChannelThreadLine(thread("w", lead: .working(by: nil)), in: .working).strong)
        #expect(ChannelThreadLine(thread("u", new: true), in: .recent).strong && !ChannelThreadLine(thread("r"), in: .recent).strong)
    }

    /// The server's words for an ask of the person and a working agent's step lead its line, after the agent that asks or works;
    /// without them it says what it did before.
    @Test func aRowSaysWhatItsAskAsksAndTheStepItsAgentIsOnAfterWho() {
        let asks = ThreadRowFacts.Lead.needsYou(by: "Claude Code", asks: "Write current date into stamp.txt")
        #expect(ChannelThreadLine(thread("n", lead: asks), in: .needsYou).detail == "Claude Code · Write current date into stamp.txt")
        #expect(ChannelThreadLine(thread("n", lead: .needsYou(by: nil, asks: "Tag and publish")), in: .needsYou).detail == "Tag and publish")
        #expect(ChannelThreadLine(thread("w", lead: .working(by: "Codex", doing: "Print probe-ok")), in: .working).detail == "Codex · Print probe-ok")
        #expect(ChannelThreadLine(thread("w", lead: .working(by: nil, doing: "Print probe-ok")), in: .working).detail == "Print probe-ok")
        #expect(ChannelThreadLine(thread("w", lead: .working(by: "Codex", doing: "Print probe-ok")), in: .working).said == "Working, Title w, Codex · Print probe-ok, 1 h")
    }

    /// A step that changes changes its row's line alone: the row keeps its id and its place, and every other row is equal to
    /// what it was, so the list draws again only that one.
    @Test func aStepThatChangesRedrawsItsRowAloneInItsPlace() {
        let rows = { (doing: String) in
            [thread("n", lead: .needsYou(by: nil)), thread("w1", lead: .working(by: "Codex", doing: doing)), thread("w2", lead: .working(by: "Codex")), thread("r")]
        }
        let before = ChannelLayout(rows("Reading the logs"), more: false, now: now).items(earlierOpen: false)
        let after = ChannelLayout(rows("Running the tests"), more: false, now: now).items(earlierOpen: false)
        #expect(ids(before) == ids(after))
        let changed = zip(before, after).filter { $0 != $1 }.map(\.0.id)
        #expect(changed == ["w1"])
    }

    @Test func voiceOverReadsTheStateTheTitleTheLineAndTheTimeAsOne() {
        let working = ChannelThreadLine(thread("w", lead: .working(by: "Codex"), children: 2), in: .working)
        #expect(working.said == "Working, Title w, Codex is working, 2 sub-threads, 1 h")
        #expect(ChannelThreadLine(thread("u", new: true), in: .recent).said == "Unread, Title u, Ada: words of u, 1 h")
        #expect(ChannelThreadLine(thread("r", status: .done), in: .recent).said == "Done, Title r, 1 h")
    }
}

/// The demo company's first channel, read as its page reads it: a thread whose agent works on a page past the first stands in
/// Working before that page is read, and the desk is pinned.
@MainActor
struct ChannelPageReadTests {
    private static let sweep = "00000000-0000-7000-8000-000000000715"

    @Test func aThreadWorkingPastTheFirstPageIsInWorkingBeforeThatPageIsRead() async {
        let (session, _) = await Support.session()
        session.store.open(channel: Support.app, active: true)
        #expect(await Support.eventually { session.store.channelScreen(Support.app, now: Date())?.rows?.contains { $0.id == Self.sweep } == true })
        let screen = session.store.channelScreen(Support.app, now: Date())
        let layout = ChannelLayout(screen?.rows ?? [], more: screen?.more ?? false, now: Date())
        #expect(screen?.more == true)
        #expect(layout.working.map(\.id).contains(Self.sweep))
        #expect(layout.working.first { $0.id == Self.sweep }?.lead == .working(by: "Codex", doing: "Comparing the sweep with last night's"))
        #expect(layout.needsYou.map(\.id).contains(Support.release))
        #expect(layout.pinned.map(\.desk) == ["Chief of Staff"])
        session.stop()
    }

    /// The channel's one Chief of Staff thread is its desk, pinned, which asks the person to start sub-threads: it says it needs
    /// them on its own row, and stands in Needs you no second time.
    @Test func theDeskThatAsksThePersonIsPinnedOnceAndSaysItNeedsThem() async throws {
        let (session, _) = await Support.session()
        session.store.open(channel: Support.app, active: true)
        #expect(await Support.eventually { session.store.channelScreen(Support.app, now: Date())?.rows != nil })
        let screen = session.store.channelScreen(Support.app, now: Date())
        let layout = ChannelLayout(screen?.rows ?? [], more: screen?.more ?? false, now: Date())
        #expect(layout.pinned.map(\.id) == [DemoThreads.Known.chiefOfStaff])
        #expect(layout.pinned.first?.lead == .needsYou(by: "Claude Code", asks: "Start 3 sub-threads"))
        #expect(!layout.needsYou.map(\.id).contains(DemoThreads.Known.chiefOfStaff))
        #expect(screen?.rows?.count { $0.row.title == "Chief of Staff" } == 1)
        session.stop()
    }

    /// Read through the real store, each kind of row says the server's facts: the working agent's step, what the ask asks and
    /// who asks it, and a desk at rest where its routine stands.
    @Test func eachRowSaysTheServersFactsAsTheStoreReadsThem() async throws {
        let (session, _) = await Support.session()
        session.store.open(channel: Support.app, active: true)
        #expect(await Support.eventually { session.store.channelScreen(Support.app, now: Date())?.rows?.contains { $0.id == Self.sweep } == true })
        let now = Date()
        let layout = ChannelLayout(session.store.channelScreen(Support.app, now: now)?.rows ?? [], more: true, now: now)
        let lines = layout.items(earlierOpen: false).compactMap { item -> ChannelThreadLine? in if case let .thread(line) = item { line } else { nil } }
        #expect(lines.first { $0.id == DemoThreads.Known.shipHeader }?.detail == "Claude Code · Running the terminal suites")
        #expect(lines.first { $0.id == Support.release }?.detail == "Claude Code · Tag and publish 0.84.18")
        #expect(lines.first { $0.id == DemoThreads.Known.chiefOfStaff }?.detail == "Claude Code · Start 3 sub-threads")
        session.stop()

        let wire = Flaky(DemoServer(goldens: Support.goldens, deskAtRest: true))
        let (quiet, _) = await Support.session(flaky: wire)
        quiet.store.open(channel: Support.app, active: true)
        #expect(await Support.eventually { quiet.store.channelScreen(Support.app, now: Date())?.rows != nil })
        let rested = ChannelLayout(quiet.store.channelScreen(Support.app, now: now)?.rows ?? [], more: false, now: now)
        guard case let .thread(desk)? = rested.items(earlierOpen: false).first else { Issue.record("no desk"); return }
        // "Checked at 08:30" by day, "Checked yesterday at 23:50" just after midnight: the demo's run is minutes before the wall clock.
        #expect(desk.mark == .pinned && desk.detail?.hasPrefix("Checked ") == true && desk.detail?.hasSuffix(", nothing to report") == true)
        quiet.stop()
    }

    /// A desk whose routine checked quietly more than once since its last loud run folds them into its one line (WIRE.md 4zh, O1).
    @Test func aDesksRowFoldsTheQuietChecksSinceItsLastLoudRun() async throws {
        let wire = Flaky(DemoServer(goldens: Support.goldens, deskAtRest: true, quietFolds: true))
        let (session, _) = await Support.session(flaky: wire)
        session.store.open(channel: Support.app, active: true)
        #expect(await Support.eventually { session.store.channelScreen(Support.app, now: Date())?.rows != nil })
        let now = Date()
        let layout = ChannelLayout(session.store.channelScreen(Support.app, now: now)?.rows ?? [], more: false, now: now)
        guard case let .thread(desk)? = layout.items(earlierOpen: false).first else { Issue.record("no desk"); return }
        let since = try #require(session.store.threads[Support.app]?.first { $0.id == DemoThreads.Known.chiefOfStaff }?.routine?.quietBefore?.since)
        #expect(desk.mark == .pinned && desk.detail == "2 quiet checks since " + since.formatted(Date.FormatStyle().hour().minute()))
        session.stop()
    }

}

/// A row on its channel's page: its state, who wrote last and what, its mark.
extension ChannelLayoutTests {

    private static let mira = LastLine(author: "fde-mira", name: "Mira Kowalski", kind: .person, you: false, words: "Can we move this to 3 pm?")
    private static let codex = LastLine(author: "codex", name: "Codex", kind: .agent(harness: "codex"), you: false, words: "Reading the Q3 actuals")
    private static let mine = LastLine(author: "fde-me", name: "Uday Chandra", kind: .person, you: true, words: "Looks right, ship it")

    /// Its line says its state first, then what the state is about: what its ask of the person asks, the step its agent is on;
    /// else who wrote last (a person by their first name, an agent whole, the person "You", no one the members do not name yet) and
    /// the first line of what; no state at rest; one line where it holds no words.
    @Test func aRowsLineSaysItsStateThenWhatItIsAbout() {
        let asks = ThreadRowFacts.Lead.needsYou(by: "Claude Code", asks: "Tag and publish 0.84.18")
        let asking = ChannelThreadLine(thread("n", lead: asks, last: Self.mira), in: .needsYou)
        #expect(asking.state == .needsYou && asking.pageLine == "Claude Code: Tag and publish 0.84.18")
        let doing = ChannelThreadLine(thread("w", lead: .working(by: "Codex", doing: "Reading the Q3 actuals"), last: Self.mira), in: .working)
        #expect(doing.state == .working && doing.pageLine == "Codex: Reading the Q3 actuals")
        #expect(ChannelThreadLine(thread("s", lead: .working(by: nil, doing: "Running the suites")), in: .working).pageLine == "Running the suites")
        let waiting = ChannelThreadLine(thread("w2", lead: .working(by: "Codex"), last: Self.codex), in: .working)
        #expect(waiting.pageLine == "Codex: Reading the Q3 actuals", "no step said: the last message")
        let mentioned = ChannelThreadLine(thread("n2", lead: .needsYou(by: "Codex"), last: Self.mira), in: .needsYou)
        #expect(mentioned.pageLine == "Mira: Can we move this to 3 pm?", "no ask's words: the last message")
        let rest = ChannelThreadLine(thread("r", last: Self.mine), in: .recent)
        #expect(rest.state == nil && rest.pageLine == "You: Looks right, ship it")
        let stranger = LastLine(author: "fde-x", name: "", kind: .unknown, you: false, words: "Hello")
        #expect(ChannelThreadLine(thread("x", last: stranger), in: .recent).pageLine == "Hello")
        #expect(ChannelThreadLine(thread("e"), in: .recent).pageLine == nil, "no message, one line")
        let blank = LastLine(author: "fde-me", name: "Uday Chandra", kind: .person, you: true, words: "")
        #expect(ChannelThreadLine(thread("b", last: blank), in: .recent).pageLine == nil, "no words, one line")
        #expect(ChannelThreadLine(starting("s"), in: .recent).pageLine == "Starting")
    }

    /// A thread that neither needs the person nor is at work says whatever else its state says, in its own words: who it waits on,
    /// its channel's agents paused, its task's stage; on its line and to VoiceOver.
    @Test func aRowSaysItsOtherStatesInWords() {
        func row(_ id: String, _ status: Status) -> ChannelThreadLine {
            let facts = ThreadRowFacts(
                key: .thread(id), row: TwoLineRow(title: "Title " + id, time: "1 h", detail: "", status: status, keepsGlyphSlot: true), at: now, last: Self.mira
            )
            return ChannelThreadLine(facts, in: .recent)
        }
        let waiting = row("w", Status(.waiting, said: "Waits on Ada"))
        #expect(waiting.state == .other("Waits on Ada") && waiting.saidOnPage == "Waits on Ada, Title w, Mira: Can we move this to 3 pm?, 1 h")
        #expect(row("p", Status(.paused, said: "Paused")).state?.words == "Paused")
        #expect(row("t", Status(TaskStage.inReview)).state == .other(TaskStage.inReview.said))
    }

    /// Its mark is whoever wrote last, of their kind; a desk with no message, its routine's agent; nothing named, none.
    @Test func aRowLeadsWithItsLastAuthorsMark() {
        #expect(ChannelThreadLine(thread("w", last: Self.codex), in: .recent).author == .agent("Codex", harness: "codex"))
        #expect(ChannelThreadLine(thread("m", last: Self.mira), in: .recent).author == .person("Mira Kowalski"))
        #expect(ChannelThreadLine(thread("d", hours: nil, desk: "Chief of Staff"), in: nil).author == .companyAgent("Chief of Staff"))
        #expect(ChannelThreadLine(starting("s"), in: .recent, you: "Uday Chandra").author == .person("Uday Chandra"), "the person starts it")
        let blank = LastLine(author: "fde-me", name: "Uday Chandra", kind: .person, you: true, words: "")
        #expect(ChannelThreadLine(thread("b", last: blank), in: .recent).author == .person("Uday Chandra"), "no words, the author still leads")
    }

    @Test func voiceOverReadsARowOnItsPageAsOne() {
        let asking = ChannelThreadLine(thread("n", lead: .needsYou(by: "Codex"), new: true, children: 2, last: Self.mira), in: .needsYou)
        #expect(asking.saidOnPage == "Needs you, Unread, Title n, Mira: Can we move this to 3 pm?, 2 sub-threads, 1 h")
    }

    /// On a list of many channels (Home), where no last line is read, a row's line says what its state is about where the server
    /// says it, else its newest message as the row holds it; its state is said in words before it, never by a dot.
    @Test func aRowOnHomeSaysItsStateInWordsAndWhatItIsAbout() {
        let asking = ChannelThreadLine(thread("n", lead: .needsYou(by: "Claude Code", asks: "Tag it")), in: .recent, channel: "app")
        #expect(asking.state == .needsYou && asking.listLine == "Claude Code: Tag it")
        let waiting = ChannelThreadLine(thread("w", lead: .needsYou(by: "Claude Code")), in: .recent, channel: "app")
        #expect(waiting.listLine == "Ada: words of w", "no ask's words: the newest message")
        #expect(ChannelThreadLine(thread("u", new: true), in: .recent, channel: "app").listLine == "Ada: words of u")
        #expect(ChannelThreadLine(thread("r"), in: .recent, channel: "app", otherwise: "Ada: hi").listLine == "Ada: hi")
    }
}
