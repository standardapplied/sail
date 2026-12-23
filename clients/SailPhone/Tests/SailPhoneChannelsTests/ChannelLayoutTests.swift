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
        status: StatusGlyph? = nil
    ) -> ThreadRowFacts {
        let said: Status? = switch lead {
        case .needsYou?: Status(.needsYou, said: "Needs you")
        case .working?: Status(.working, said: "Working")
        case nil: status.map { Status($0, said: "Done") }
        }
        return ThreadRowFacts(
            key: .thread(id), row: TwoLineRow(title: "Title " + id, time: "1 h", detail: "Ada: words of " + id, new: new, status: said, keepsGlyphSlot: true),
            children: children, lead: lead, desk: desk, at: hours.map { now.addingTimeInterval(-$0 * 3600) }
        )
    }

    private func starting(_ id: String) -> ThreadRowFacts {
        ThreadRowFacts(key: .starting(ClientID(rawValue: id)), row: TwoLineRow(title: "New " + id, time: "", detail: "Starting", keepsGlyphSlot: true))
    }

    private func ids(_ items: [ChannelLayout.Item]) -> [String] {
        items.map(\.id)
    }

    @Test func theGroupsStandInOrderEachWithItsHeadAndCountAndRecentCountsNothing() {
        let rows = [thread("a"), thread("w1", lead: .working(by: "Codex")), thread("n", lead: .needsYou(by: "Claude Code")), thread("w2", lead: .working(by: nil))]
        let items = ChannelLayout(rows, more: false, now: now).items(earlierOpen: false)
        #expect(ids(items) == ["head.needsYou", "n", "head.working", "w1", "w2", "head.recent", "a"])
        #expect(items[0] == .head(.needsYou, count: 1) && items[2] == .head(.working, count: 2) && items[5] == .head(.recent, count: nil))
    }

    @Test func aGroupWithNothingInItHasNoHead() {
        let quiet = ChannelLayout([thread("a"), thread("b", new: true)], more: false, now: now).items(earlierOpen: false)
        #expect(ids(quiet) == ["head.recent", "a", "b"])
        let busy = ChannelLayout([thread("n", lead: .needsYou(by: nil))], more: false, now: now).items(earlierOpen: false)
        #expect(ids(busy) == ["head.needsYou", "n"])
        #expect(ChannelLayout([], more: false, now: now).items(earlierOpen: false).isEmpty)
    }

    @Test func aDeskIsPinnedFirstOnceWhateverItAsksAndSaysItOnItsOwnRow() {
        let rows = [thread("n", lead: .needsYou(by: nil)), thread("d", lead: .needsYou(by: "Claude Code"), desk: "Chief of Staff"), thread("r")]
        let items = ChannelLayout(rows, more: false, now: now).items(earlierOpen: false)
        #expect(ids(items) == ["d", "head.needsYou", "n", "head.recent", "r"])
        #expect(items[1] == .head(.needsYou, count: 1))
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
        #expect(ids(items) == ["head.needsYou", "n", "head.recent", "earlier"])
        #expect(ChannelLayout([thread("r1")], more: false, now: now).items(earlierOpen: false).allSatisfy { $0.id != "earlier" })
    }

    @Test func earlierOpenShowsItsThreadsInPlaceUnderIt() {
        let rows = [thread("r1"), thread("o1", hours: 24 * 30), thread("o2", hours: 24 * 31)]
        let layout = ChannelLayout(rows, more: false, now: now)
        #expect(ids(layout.items(earlierOpen: false)) == ["head.recent", "r1", "earlier"])
        #expect(ids(layout.items(earlierOpen: true)) == ["head.recent", "r1", "earlier", "o1", "o2"])
        #expect(layout.items(earlierOpen: true)[2] == .earlier(count: 2, open: true))
    }

    @Test func aThreadThatComesToNeedThePersonMovesOutOfWorkingAndKeepsItsId() {
        let before = ChannelLayout([thread("t", lead: .working(by: "Claude Code"))], more: false, now: now).items(earlierOpen: false)
        let after = ChannelLayout([thread("t", lead: .needsYou(by: "Claude Code"))], more: false, now: now).items(earlierOpen: false)
        #expect(ids(before) == ["head.working", "t"] && ids(after) == ["head.needsYou", "t"])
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
        #expect(layout.working.first { $0.id == Self.sweep }?.lead == .working(by: "Codex"))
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
        #expect(layout.pinned.first?.lead == .needsYou(by: "Claude Code"))
        #expect(!layout.needsYou.map(\.id).contains(DemoThreads.Known.chiefOfStaff))
        #expect(screen?.rows?.count { $0.row.title == "Chief of Staff" } == 1)
        session.stop()
    }
}
