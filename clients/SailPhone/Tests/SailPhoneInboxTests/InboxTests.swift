import SailAPI
import SailChat
import SailDesign
import SailPanels
@testable import SailPhoneSession
import SailSession
import SwiftUI
import Testing
@testable import SailPhoneInbox
import SailTouchChat
@testable import SailPhoneSessionDemo

@MainActor
@Suite(.timeLimit(.minutes(1))) struct InboxTests {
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
        await Self.until(session) { session.store.me != nil }
        return session
    }

    /// Waits, with no clock, until `holds` after a change the session tells (at once where it holds already); the suite's time
    /// limit bounds it. A feed started before it has drawn the change by then, as it subscribed first.
    static func until(_ session: PhoneSession, _ holds: @escaping @MainActor () -> Bool) async {
        guard !holds() else { return }
        let waiting = Waiting()
        await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
            waiting.subscription = session.subscribe(to: SessionStore.Changed(rawValue: ~0)) { _ in
                guard let subscription = waiting.subscription, holds() else { return }
                subscription.cancel()
                waiting.subscription = nil
                held.resume()
            }
        }
    }

    /// The subscription a wait holds until what it waits for holds.
    private final class Waiting {
        var subscription: Subscription?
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

    /// The pull waits on a read that never lands (the store is not started); cancelled, it leaves.
    @Test func aPullToRefreshCancelledWhileItsReadIsPendingLeavesAtOnce() async {
        let feed = InboxFeed(session: session())
        let pull = Task { await feed.refresh() }
        while !feed.refreshing { await Task.yield() }
        pull.cancel()
        await pull.value
        #expect(!feed.refreshing)
    }

    @Test func aPullToRefreshEndsWhenTheNewReadLands() async {
        let session = await started()
        let feed = InboxFeed(session: session)
        feed.start()
        await Self.until(session) { !feed.panel.rows.isEmpty }
        let rows = feed.panel.rows.count
        #expect(rows > 0)
        await feed.refresh()
        #expect(feed.panel.rows.count == rows)
        #expect(session.store.inbox?.isRead == true)
    }

    /// Home's Show all asks for the open list: a feed showing Done turns to Open, a feed made after the ask shows Open, and an ask is
    /// honoured once, so the person may choose another list after it.
    @Test func theOpenListAskedForIsTheListShownWhenTheInboxIsMadeBeforeOrAfter() {
        let session = session()
        let shown = InboxFeed(session: session)
        shown.choose(.done)
        shown.follow(openListAsked: 1)
        #expect(shown.panel.tab == .open)
        shown.choose(.done)
        shown.follow(openListAsked: 1)
        #expect(shown.panel.tab == .done)
        let later = InboxFeed(session: session, launch: InboxLaunch(tab: .done))
        later.follow(openListAsked: 1)
        #expect(later.panel.tab == .open)
    }

    // MARK: Row facts

    private func facts(
        _ kind: InboxKind?, done: Bool = false, pending: Bool = false, outcome: WriteOutcome? = nil, unread: Bool = false, options: [Open<ChatDecision>]? = nil,
        settling: InboxWrite.Kind? = nil
    ) -> InboxRowFacts {
        InboxRowFacts(
            id: "i", channel: "c", thread: "t", kind: kind,
            line: InboxLine(kind: kind, thread: "Title", text: "Words", channel: "app", snoozed: nil, time: "9 min"),
            done: done, unread: unread, snoozes: done ? [] : Snooze.allCases, pending: pending, outcome: outcome,
            answers: InboxAnswer.offered(kind: kind, options: options), settling: settling
        )
    }

    @Test func aWriteIsDoneOnceItsRowLeavesOrStandsWithNothingSaidUnderIt() {
        #expect(InboxFeed.finished(["i"], in: []) == 1, "marked done, its row left the list")
        #expect(InboxFeed.finished(["i"], in: [facts(.waits)]) == 1, "answered, its row stays")
        #expect(InboxFeed.finished(["i"], in: [facts(.waits, pending: true)]) == 0, "still on its way")
        #expect(InboxFeed.finished(["i"], in: [facts(.waits, outcome: .refused("No."))]) == 0, "refused is not done")
        #expect(InboxFeed.finished([], in: [facts(.waits)]) == 0, "nothing was sent")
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

    /// A row's answers stand under it while one is on its way, as the thread's card holds its own: the one sent busy, none to press
    /// (nor in its menu, its swipe or VoiceOver's actions); refused, they are on again with the server's words under them.
    @Test func aRowHoldsTheAnswersOfItsAskInPlaceWhileOneIsOnItsWay() throws {
        let options: [Open<ChatDecision>] = [.known(.allow), .known(.deny)]
        let open = InboxRowLook(facts(.approval, options: options))
        #expect(open.answers.map(\.title) == ["Allow", "Don’t allow"] && open.shownAnswers == open.answers && open.holdsButtons)
        let allow = try #require(open.shownAnswers.first), deny = try #require(open.shownAnswers.last)
        #expect(!open.sends(allow) && !open.sends(deny))
        let sending = InboxRowLook(facts(.approval, pending: true, options: options, settling: .answer(.allow, ask: "t.2", thread: "t", clientID: ClientID())))
        #expect(sending.shownAnswers.map(\.title) == ["Allow", "Don’t allow"] && sending.answers.isEmpty && sending.pending && sending.holdsButtons)
        #expect(sending.sends(allow) && !sending.sends(deny))
        let refused = InboxRowLook(facts(.approval, outcome: .refused("Sam answered this already."), options: options))
        #expect(!refused.pending && refused.answers == refused.shownAnswers && !refused.sends(allow) && refused.note == .refused("Sam answered this already."))
        #expect(InboxRowLook(facts(.approval)).shownAnswers.isEmpty)
    }

    /// A row settled from its buttons keeps them while its write is on its way: Mark done busy, or Snooze where a snooze is; nothing
    /// offered elsewhere meanwhile. A row with no buttons is dimmed instead.
    @Test func aRowsActsStandInPlaceWhileOneIsOnItsWayAndOthersOfferNothing() {
        let done = InboxRowLook(facts(.waits, pending: true, settling: .done))
        #expect(done.pending && done.acts.isEmpty && done.swipe.firm == nil && done.swipe.snoozes.isEmpty)
        #expect(done.inline == [.done] && done.inlineSnoozes == Snooze.allCases.map(InboxAct.snooze) && done.holdsButtons)
        #expect(done.sends(.done) && !done.snoozing)
        let snoozing = InboxRowLook(facts(.limit, pending: true, settling: .snooze(.nextReply)))
        #expect(snoozing.snoozing && snoozing.sends(.snooze(.hour)) && !snoozing.sends(.done))
        let mention = InboxRowLook(facts(.mention, pending: true, settling: .done))
        #expect(!mention.holdsButtons && mention.inline.isEmpty)
    }

    @Test func anAnswersBusyWordsSayTheWorkOfWhatItDoesNotOfItsWords() throws {
        #expect([InboxAct.done, .reopen, .snooze(.hour)].map { (act: InboxAct) -> String in AnswerWords.busy(act) } == ["Marking done", "Reopening", "Snoozing"])
        #expect([ChatDecision.allow, .allowAlways, .deny, .answer].map { (decision: ChatDecision) -> String in CardButton.busy(decision) } == ["Allowing", "Allowing", "Denying", "Sending"])
        let post = ApprovalFacts.Asks.post(text: "Heads up."), plan = ApprovalFacts.Asks.plan([])
        #expect([ChatDecision.allow, .deny, .allowAlways].map { (decision: ChatDecision) -> String in AnswerWords.busy(decision, asks: post) } == ["Sending", "Denying", "Allowing"])
        #expect([ChatDecision.allow, .deny].map { (decision: ChatDecision) -> String in AnswerWords.busy(decision, asks: plan) } == ["Starting", "Declining"])
        let ask = try #require(InboxRowLook(try self.post()).ask)
        let busy = (ask.main + ask.more).map { (action: InboxAskAction) -> String in AnswerWords.busy(action.does, asks: ask.asks) }
        #expect(busy == ["Sending", "Sending", "Denying", "Allowing"], "Approve and send, Edit first, Deny, Always allow")
        #expect(AnswerWords.busy(.resume, asks: .paused(routine: "r1")) == "Resuming")
    }

    /// Snooze stands beside the answers of a permission or an answer a row gives itself, as it did before they were held in place.
    @Test func aRowThatAnswersItsAskInPlaceOffersSnoozeBesideTheAnswers() {
        let options: [Open<ChatDecision>] = [.known(.allow), .known(.deny)]
        let open = InboxRowLook(facts(.ask, options: options))
        #expect(open.shownAnswers.map(\.title) == ["Allow", "Don’t allow"] && open.inline.isEmpty)
        #expect(open.inlineSnoozes == Snooze.allCases.map(InboxAct.snooze))
        let sending = InboxRowLook(facts(.approval, pending: true, options: options, settling: .snooze(.nextReply)))
        #expect(sending.inlineSnoozes == Snooze.allCases.map(InboxAct.snooze) && sending.snoozing, "held in place while its snooze is on its way")
        #expect(InboxRowLook(facts(.mention)).inlineSnoozes.isEmpty, "nothing settled in place, no Snooze under it")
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

    // MARK: Rows that settle what they ask

    private func post(pending: Bool = false, outcome: WriteOutcome? = nil, settling: InboxWrite.Kind? = nil) throws -> InboxRowFacts {
        let approval = Approval(
            action: .known(.postMessage), routineName: "Chief of Staff", targetChannelName: "sales", text: "Friday works.",
            alwaysAllowScope: .init(kind: "channel_outbound_post", channelName: "sales")
        )
        let item = InboxItem(
            id: "i", kind: .known(.approval), threadID: "t", channelID: "c", message: "t.2", text: "Post?", options: [.known(.allow), .known(.allowAlways), .known(.deny)],
            at: Date(timeIntervalSince1970: 0), state: .known(.open), threadTitle: "Northwind renewal", approval: approval
        )
        let ask = try #require(InboxAsk(item, channel: "app"))
        return InboxRowFacts(
            id: "i", channel: "c", thread: "t", kind: .approval, line: InboxLine(kind: .approval, thread: "Northwind renewal", text: "Post?", channel: "app", snoozed: nil, time: "09:13"),
            unread: true, snoozes: Snooze.allCases, pending: pending, outcome: outcome, ask: ask, settling: settling
        )
    }

    @Test func aRowThatSettlesItsAskSaysTheQuestionWhoAndWhatAndOffersItsActions() throws {
        let row = InboxRowLook(try post())
        let ask = try #require(row.ask)
        #expect(ask.question == "Post in # sales?" && ask.byline == "Chief of Staff · Northwind renewal" && ask.words == "“Friday works.”")
        #expect(ask.main.map(\.title) == ["Approve and send", "Edit first"] && ask.main.map(\.primary) == [true, false])
        #expect(ask.more.map(\.title) == ["Deny", "Always allow in # sales"])
        #expect(ask.open && ask.sending == nil && row.asks && row.answers.isEmpty && row.inline.isEmpty)
        #expect(row.voice == "Post in # sales?, Chief of Staff · Northwind renewal, “Friday works.”, new, 09:13")
        #expect(InboxRowLook(facts(.agentPaused)).asks)
    }

    /// On its way, and once taken until the item leaves, every action is off and the one sent shows it; refused, they are on again
    /// and the server's words are said under the row.
    @Test func aRowsActionsAreOffWhileOneIsOnItsWayAndOnAgainOnceRefused() throws {
        let sending = InboxRowLook(try post(pending: true, settling: .answer(.allowAlways, ask: "t.2", thread: "t", clientID: ClientID())))
        #expect(sending.ask?.open == false && sending.ask?.sending?.title == "Always allow in # sales")
        #expect(sending.voice.hasSuffix(", pending, new, 09:13"))
        let edited = InboxRowLook(try post(pending: true, settling: .answer(.allowEdited("Friday."), ask: "t.2", thread: "t", clientID: ClientID())))
        #expect(edited.ask?.sending?.title == "Edit first")
        let refused = InboxRowLook(try post(outcome: .refused("This ask was already answered.")))
        #expect(refused.ask?.open == true && refused.ask?.sending == nil && refused.note == .refused("This ask was already answered."))
    }

    /// The demo's inbox, read through the session: a post, a plan and a paused agent settle themselves; an action pressed twice is
    /// sent once, and its row stays, its actions off, until the server takes the item out.
    @Test func theDemosAsksSettleThemselvesAndAnActionPressedTwiceIsSentOnce() async throws {
        let session = await started()
        let feed = InboxFeed(session: session)
        feed.start()
        await Self.until(session) { !feed.panel.rows.isEmpty }
        let asks = feed.panel.rows.compactMap(\.ask)
        #expect(asks.map(\.question) == ["Post in # sales?", "Start 3 sub-threads?", "Eng Lead is paused"])
        #expect(asks.map(\.words) == [
            "“@Jon the Northwind renewal is due Friday and the contract still shows last year's seats.”", "CTO questions, Insurance checks, October invoice",
            "3 runs failed in a row. It could not reach GitHub.",
        ])
        let plan = try #require(feed.panel.rows.first { $0.ask?.question == "Start 3 sub-threads?" })
        feed.settle(.answer(.allow), on: plan.id)
        feed.settle(.answer(.deny(nil)), on: plan.id)
        guard case let .answer(answer, ask, thread, _)? = session.store.inboxWrites[plan.id]?.kind else { Issue.record("no answer on its way"); return }
        #expect(answer == .allow && ask == "\(plan.thread).2" && thread == plan.thread, "the second press sent nothing in place of the first")
        await Self.until(session) { session.store.inboxWrites[plan.id]?.taken == true }
        let after = try #require(feed.panel.rows.first { $0.id == plan.id })
        #expect(after.pending && InboxRowLook(after).ask?.open == false && InboxRowLook(after).ask?.sending?.title == "Start")
    }

    /// A refusal is said on the row in the server's words, its actions on again; Edit first opens the post's words over the list.
    @Test func aRefusedActionIsSaidOnItsRowAndEditFirstOpensThePostsWords() async throws {
        let session = PhoneSession(client: SailClient(transport: DemoServer(goldens: Goldens.root, scripts: [InboxRefusals()]), token: "demo"))
        session.start()
        let feed = InboxFeed(session: session, launch: InboxLaunch(pressesFirst: true, editsFirst: true))
        feed.start()
        await Self.until(session) { feed.panel.rows.first?.outcome != nil }
        let first = try #require(feed.panel.rows.first)
        #expect(first.outcome == .refused("Sam answered this already.") && InboxRowLook(first).ask?.open == true)
        #expect(feed.editing == InboxFeed.Editing(
            row: first.id, question: "Post in # sales?", draft: "@Jon the Northwind renewal is due Friday and the contract still shows last year's seats."
        ))
    }

    /// Edit first's words the server refuses come back: the sheet, put away as they went, opens again holding them and says why in
    /// the server's words.
    @Test func editedWordsTheServerRefusesComeBackWithItsWhy() async throws {
        let session = PhoneSession(client: SailClient(transport: DemoServer(goldens: Goldens.root, scripts: [InboxRefusals()]), token: "demo"))
        session.start()
        let feed = InboxFeed(session: session)
        feed.start()
        await Self.until(session) { feed.panel.rows.contains { $0.ask?.question == "Post in # sales?" } }
        let post = try #require(feed.panel.rows.first { $0.ask?.question == "Post in # sales?" })
        let edit = try #require(post.ask?.actions.main.first { if case .edit = $0.does { true } else { false } })
        feed.act(edit.does, on: post)
        let editing = try #require(feed.editing)
        feed.send(edited: "Friday it is.", from: editing)
        #expect(feed.editing == nil, "put away while the words are on their way")
        await Self.until(session) { feed.editing != nil }
        #expect(feed.editing == InboxFeed.Editing(row: post.id, question: "Post in # sales?", draft: "Friday it is.", why: "Sam answered this already.", returned: 1))
    }

    /// Words for a row no longer listed do not go: the sheet opens again at once holding them, saying the item left.
    @Test func editedWordsForARowThatLeftComeBackAtOnce() {
        let feed = InboxFeed(session: session())
        feed.send(edited: "Friday it is.", from: InboxFeed.Editing(row: "gone", question: "Post in # sales?", draft: "Friday."))
        #expect(feed.editing == InboxFeed.Editing(row: "gone", question: "Post in # sales?", draft: "Friday it is.", why: InboxWords.editLeft, returned: 1))
    }

    @Test func aSectionsCountIsLeftOutWhileMorePagesAreLeft() {
        let panel = InboxPanelModel()
        panel.show(.items([facts(.ask), facts(.review)], more: true, failed: nil), count: 2)
        #expect(panel.sections.map { InboxSectionLook($0, more: true).head } == ["Needs you", "For review"])
        #expect(panel.sections.map { InboxSectionLook($0, more: false).head } == ["Needs you · 1", "For review · 1"])
    }

    // MARK: Where a thread shows

    @Test func aThreadChosenOverTheListIsTheShellsPageAndNeverOneThatTookTheOpenItemsPlace() {
        let feed = InboxFeed(session: session())
        var shown: [InboxThread?] = []
        feed.shows = { shown.append($0) }
        feed.panel.onChoose(thread, false)
        feed.panel.onChoose(other, true)
        feed.panel.onChoose(nil, true)
        #expect(shown == [thread])
    }

    @Test func aThreadChosenBesideTheListReplacesTheOneOpenAndNoneClearsIt() {
        let feed = InboxFeed(session: session())
        var shown: [InboxThread?] = []
        feed.shows = { shown.append($0) }
        feed.place(.split)
        feed.panel.onChoose(thread, false)
        feed.panel.onChoose(other, true)
        feed.panel.onChoose(nil, true)
        #expect(shown == [thread, other, nil])
    }
}

enum Goldens {
    static let root = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )
}
