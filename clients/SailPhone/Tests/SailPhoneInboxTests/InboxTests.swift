import SailAPI
import SailDesign
import SailPanels
@testable import SailPhoneSession
import SailSession
import SwiftUI
import Testing
@testable import SailPhoneInbox

@MainActor
struct InboxTests {
    private let thread = InboxThread(item: "i1", channel: "c1", thread: "t1")
    private let other = InboxThread(item: "i2", channel: "c1", thread: "t2")

    private func session() -> PhoneSession {
        PhoneSession(client: SailClient(transport: DemoServer(goldens: Goldens.root), token: "demo"))
    }

    // MARK: Feed wiring

    @Test func anInboxChangeDrawsAndOtherKindsDoNot() {
        let session = session()
        let feed = InboxFeed(session: session)
        feed.start()
        let before = feed.draws
        session.store.onChange(.terminals)
        session.store.onChange([.spoken, .messages])
        #expect(feed.draws == before)
        session.store.onChange(.inbox)
        #expect(feed.draws == before + 1)
        session.store.onChange(.me)
        session.store.onChange(.connection)
        #expect(feed.draws == before + 3)
    }

    @Test func aFeedHearsNothingBeforeItStartsOrAfterItIsGone() {
        let session = session()
        var feed: InboxFeed? = InboxFeed(session: session)
        let draws = feed!.draws
        session.store.onChange(.inbox)
        #expect(feed!.draws == draws)
        feed!.start()
        #expect(session.listening == 1)
        feed = nil
        #expect(session.listening == 0)
    }

    private func started() async -> PhoneSession {
        let session = session()
        session.start()
        let end = ContinuousClock.now + .seconds(10)
        while session.store.me == nil, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
        return session
    }

    @Test func aFeedThatNeverStartedLeavesTheInboxTheStoreHolds() async {
        let session = await started()
        session.store.openInbox()
        #expect(session.store.inbox != nil)
        do { _ = InboxFeed(session: session) }
        #expect(session.store.inbox != nil, "a throwaway feed closed the inbox")
        var feed: InboxFeed? = InboxFeed(session: session)
        feed?.start()
        feed = nil
        #expect(session.store.inbox == nil, "a feed that started lets the inbox go with it")
    }

    @Test func aScreenMakesItsFeedOnce() {
        let held = HeldFeed()
        var made = 0
        let session = session()
        let first = held.feed { made += 1; return InboxFeed(session: session) }
        let second = held.feed { made += 1; return InboxFeed(session: session) }
        #expect(first === second && made == 1)
    }

    @Test func aPullToRefreshCancelledWhileItsReadIsPendingLeavesAtOnce() async {
        let feed = InboxFeed(session: session())
        let start = ContinuousClock.now
        let pull = Task { await feed.refresh() }
        try? await Task.sleep(for: .milliseconds(50))
        pull.cancel()
        await pull.value
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func aPullToRefreshEndsWhenTheNewReadLands() async {
        let session = await started()
        let feed = InboxFeed(session: session)
        feed.start()
        let end = ContinuousClock.now + .seconds(10)
        while feed.panel.rows.isEmpty, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
        let rows = feed.panel.rows.count
        #expect(rows > 0)
        await feed.refresh()
        #expect(feed.panel.rows.count == rows)
        #expect(session.store.inbox?.isRead == true)
    }

    // MARK: Row facts

    private func facts(_ kind: InboxKind?, done: Bool = false, pending: Bool = false, outcome: WriteOutcome? = nil, unread: Bool = false, options: [Open<ChatDecision>]? = nil) -> InboxRowFacts {
        InboxRowFacts(
            id: "i", channel: "c", thread: "t", kind: kind,
            line: InboxLine(kind: kind, thread: "Title", text: "Words", channel: "app", snoozed: nil, time: "9 min"),
            done: done, unread: unread, snoozes: done ? [] : Snooze.allCases, pending: pending, outcome: outcome,
            answers: InboxAnswer.offered(kind: kind, options: options)
        )
    }

    @Test func aRowReadsTheModelsWords() {
        let row = InboxRowLook(facts(.review, unread: true))
        #expect(row.title == "Title")
        #expect(row.detail == "# app · Words")
        #expect(row.time == "9 min")
        #expect(row.unread)
        #expect(!row.asks)
    }

    @Test func onlyWhatAsksThePersonFlares() {
        #expect(InboxRowLook(facts(.ask)).asks)
        #expect(InboxRowLook(facts(.approval)).asks)
        #expect(InboxRowLook(facts(.waits)).asks)
        #expect(!InboxRowLook(facts(.mention)).asks)
        #expect(!InboxRowLook(facts(.limit)).asks)
    }

    @Test func buttonsUnderARowAreOnlyForWhatCanBeSettledThere() {
        #expect(InboxRowLook(facts(.waits)).inline == [.done])
        #expect(InboxRowLook(facts(.limit)).inline == [.done])
        #expect(InboxRowLook(facts(.ask)).inline.isEmpty)
        #expect(InboxRowLook(facts(.review)).inline.isEmpty)
    }

    @Test func swipingOffersTheFirmActAndTheSnoozes() {
        let open = InboxRowLook(facts(.review))
        #expect(open.swipe.firm == .done)
        #expect(open.swipe.snoozes == Snooze.allCases.map(InboxAct.snooze))
        let ask = InboxRowLook(facts(.ask))
        #expect(ask.swipe.firm == nil)
        #expect(!ask.swipe.snoozes.isEmpty)
        let done = InboxRowLook(facts(.review, done: true))
        #expect(done.swipe.firm == .reopen)
        #expect(done.swipe.snoozes.isEmpty)
    }

    @Test func aRowCarriesTheAnswersOfItsAskAndLosesThemWhilePending() {
        let options: [Open<ChatDecision>] = [.known(.allow), .known(.deny)]
        #expect(InboxRowLook(facts(.approval, options: options)).answers.map(\.title) == ["Allow", "Don’t allow"])
        #expect(InboxRowLook(facts(.approval, pending: true, options: options)).answers.isEmpty)
        #expect(InboxRowLook(facts(.approval)).answers.isEmpty)
    }

    @Test func aRowWithAWriteUnderWayOffersNothing() {
        let row = InboxRowLook(facts(.waits, pending: true))
        #expect(row.pending)
        #expect(row.acts.isEmpty && row.inline.isEmpty && row.swipe.firm == nil && row.swipe.snoozes.isEmpty)
    }

    @Test func aFailedWriteIsSaidWithWhatToDoAboutIt() {
        let refused = InboxRowLook(facts(.review, outcome: .refused("Not yours")))
        #expect(refused.note == .refused("Not yours"))
        #expect(refused.note?.words == "Not yours")
        #expect(refused.note?.resolution == "Discard")
        let unknown = InboxRowLook(facts(.review, outcome: .unconfirmed))
        #expect(unknown.note?.resolution == "Ask again")
        #expect(unknown.note?.words == "\(InboxWords.notConfirmed). \(InboxWords.notKnown)")
        #expect(InboxRowLook(facts(.review)).note == nil)
    }

    @Test func aSectionsCountIsLeftOutWhileMorePagesAreLeft() {
        let panel = InboxPanelModel()
        panel.show(.items([facts(.ask), facts(.review)], more: true, failed: nil), count: 2)
        #expect(panel.sections.map { InboxSectionLook($0, more: true).head } == ["Needs you", "For review"])
        #expect(panel.sections.map { InboxSectionLook($0, more: false).head } == ["Needs you · 1", "For review · 1"])
    }

    // MARK: Selection by size class

    @Test func theSizeClassChoosesWhereAThreadShows() {
        #expect(InboxPlacement(width: 390) == .push)
        #expect(InboxPlacement(width: 454) == .push)
        #expect(InboxPlacement(width: 640) == .split)
    }

    @Test func aThreadIsShownBesideTheListOnlyInARegularWidth() {
        var selection = InboxSelection(open: thread)
        #expect(selection.detail == nil)
        selection.placement = .split
        #expect(selection.detail == thread)
    }

    @Test func aThreadChosenInACompactWidthIsPushedAndNeverOneThatTookTheOpenItemsPlace() {
        let feed = InboxFeed(session: session())
        var pushed: [InboxThread] = []
        feed.pushes = { pushed.append($0) }
        feed.panel.onChoose(thread, false)
        feed.panel.onChoose(other, true)
        #expect(pushed == [thread])
        #expect(feed.selection.detail == nil)
    }

    @Test func aThreadChosenInARegularWidthShowsBesideTheListAndALaterCompactWidthLetsItGo() {
        let feed = InboxFeed(session: session())
        var pushed: [InboxThread] = []
        feed.pushes = { pushed.append($0) }
        feed.place(.split)
        feed.panel.onChoose(thread, false)
        feed.panel.onChoose(other, true)
        #expect(feed.selection.detail == other && pushed.isEmpty)
        feed.place(.push)
        #expect(feed.selection.open == nil)
    }

    @Test func theLaunchNamesTheTabAndWhetherToOpen() {
        let launch = InboxLaunch(arguments: ["-fake", "-inbox-tab", "done", "-inbox-open"])
        #expect(launch.tab == .done && launch.opensFirst)
        #expect(InboxLaunch(arguments: []) == InboxLaunch(arguments: ["-inbox-tab", "nonsense"]))
    }
}

enum Goldens {
    static let root = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )
}
