import SailKitTestSupport
import Foundation
import SailAPI
import SailPanels
import SailPhoneShell
@testable import SailSession
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

@MainActor
struct FeedTests {
    private func feed(_ session: PhoneSession, defaults: UserDefaults? = nil, place: PhoneDestination = .inbox, chosen: Chosen = Chosen()) -> ChannelsFeed {
        ChannelsFeed(session: session, defaults: defaults ?? Support.defaults(), destination: place) { chosen.value = $0 }
    }

    final class Chosen {
        var value: PhoneDestination?
    }

    /// Found on the owner's iPhone, 23 Dec: Home came back from under a thread with a new feed, its lines were kept as equal, and
    /// they tapped the old feed's panel, which opened nothing.
    @Test func aLineOfAnotherPanelIsAnotherLineSoItsTapsReachThePanelShown() async throws {
        let (session, _) = await Support.session()
        let first = feed(session), second = feed(session)
        first.start()
        #expect(await Support.eventually { first.panel.lines.contains { $0.id == Support.ship } })
        let row = try #require(DrawerRow.rows(of: first.panel.lines, needing: first.panel.needing, expanded: first.panel.isExpanded, at: .home).first)
        #expect(DrawerLine(row: row, panel: first.panel) == DrawerLine(row: row, panel: first.panel))
        #expect(DrawerLine(row: row, panel: first.panel) != DrawerLine(row: row, panel: second.panel))
        #expect(first.serves(session))
        session.stop()
    }

    @Test func theSectionIsFedFromTheStoreAndShowsThreadsUnderChannelsOpen() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        feed.start()
        #expect(await Support.eventually { feed.panel.lines.contains { $0.id == Support.ship } })
        let lines = feed.panel.lines
        // A channel's row, then its threads under it, a sub-thread's count on the thread that holds them.
        #expect(lines.contains { if case .channel = $0 { true } else { false } })
        #expect(lines.compactMap(\.thread).first { $0.id == Support.ship }?.children == 2)
        session.stop()
    }

    @Test func aChangeThatLeavesTheRowsAsTheyWereDrawsNone() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        feed.start()
        #expect(await Support.eventually { feed.panel.lines.contains { $0.id == Support.ship } })
        await Support.settle(feed, session)
        let before = feed.shown
        // The store says threads changed, and nothing of what the panel shows did.
        session.store.onChange(.threads)
        session.store.onChange(.me)
        session.store.onChange(.connection)
        #expect(feed.shown == before)
        session.stop()
    }

    @Test func anAgentsWordsAndAThreadsMessagesNeverReachTheSection() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        feed.start()
        #expect(await Support.eventually { !feed.panel.lines.isEmpty })
        await Support.settle(feed, session)
        let before = feed.shown
        session.store.onChange(.spoken)
        session.store.onChange([.spoken, .messages])
        session.store.onChange(.terminals)
        session.store.onChange(.inbox)
        #expect(feed.shown == before)
        #expect(ChannelsFeed.kinds.isDisjoint(with: [.spoken, .messages, .inbox, .terminals, .board]))
        session.stop()
    }

    @Test func theFirstChannelsShowOpenOnceAndTheDecisionIsKept() async {
        let (session, _) = await Support.session()
        let defaults = Support.defaults()
        let first = feed(session, defaults: defaults)
        first.start()
        #expect(await Support.eventually { !first.panel.opened.isEmpty })
        let channels = session.store.me?.channels.count ?? 0
        #expect(first.panel.opened.count == min(ChannelsFeed.openAtFirst, channels))
        // The person folds one; a later launch does not open it again.
        let folded = first.panel.opened.first!
        first.panel.setOpen(folded, false)
        first.stop()
        let second = feed(session, defaults: defaults)
        second.start()
        #expect(await Support.eventually { !second.panel.lines.isEmpty })
        #expect(!second.panel.opened.contains(folded))
        session.stop()
    }

    @Test func theDecisionIsKeptUnderTheServerAndThePersonAndAnotherPersonStartsAgain() async throws {
        let (session, _) = await Support.session()
        let defaults = Support.defaults()
        let feed = feed(session, defaults: defaults)
        feed.start()
        #expect(await Support.eventually { !feed.panel.opened.isEmpty })
        let scope = try #require(session.scope)
        #expect(defaults.stringArray(forKey: ChannelsFeed.seededKey(scope: scope))?.isEmpty == false)
        #expect(defaults.stringArray(forKey: "phone.channels.seeded") == nil)
        #expect(defaults.stringArray(forKey: ChannelsFeed.seededKey(scope: "other.person")) == nil)
        #expect(ChannelsFeed.seededKey(scope: "a.b") != ChannelsFeed.seededKey(scope: "a.c"))
        session.stop()
    }

    @Test func aPlaceStandsForItsChannelAndItsThread() {
        let store = SessionStore(client: SailClient(transport: DemoServer(goldens: Support.goldens), token: "demo"))
        #expect(ChannelsFeed.chosen(for: .channel("c"), in: store) == (channel: "c", open: nil))
        #expect(ChannelsFeed.chosen(for: .home, in: store) == (channel: nil, open: nil))
        #expect(ChannelsFeed.chosen(for: .inbox, in: store) == (channel: nil, open: nil))
        #expect(ChannelsFeed.chosen(for: .terminal("t"), in: store) == (channel: nil, open: nil))
        #expect(ChannelsFeed.chosen(for: .subthread("t"), in: store) == (channel: nil, open: "t"))
        #expect(ChannelsFeed.chosen(for: .thread("t"), in: store) == (channel: nil, open: "t"))
    }

    @Test func manyEventsInOneTurnAreOneDraw() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        feed.start()
        #expect(await Support.eventually { feed.panel.lines.contains { $0.id == Support.ship } })
        await Support.settle(feed, session)
        let before = feed.drawn
        // A thread event for each of a thousand agents working, all in this one turn of the main queue.
        for _ in 0 ..< 1_000 { session.store.onChange([.threads, .thread]) }
        #expect(feed.drawn == before)
        await Turns.one()
        #expect(feed.drawn == before + 1)
        session.stop()
    }

    @Test func theFoldingStateIsReadFromTheDefaultsOnce() async {
        let (session, _) = await Support.session()
        let defaults = Support.defaults()
        let feed = feed(session, defaults: defaults)
        feed.start()
        #expect(await Support.eventually { !feed.panel.opened.isEmpty })
        // Changed under it behind its back: a draw does not read it again.
        defaults.set([String](), forKey: ChannelsFeed.seededKey(scope: session.scope!))
        let opened = feed.panel.opened
        session.store.onChange(.threads)
        await Task.yield()
        feed.draw(force: true)
        #expect(feed.panel.opened == opened)
        session.stop()
    }

    @Test func choosingARowSelectsItsDestination() async {
        let (session, _) = await Support.session()
        let chosen = Chosen()
        let feed = feed(session, chosen: chosen)
        feed.start()
        #expect(await Support.eventually { feed.panel.lines.contains { $0.id == Support.ship } })
        feed.panel.choose(Support.ship)
        #expect(chosen.value == .thread(Support.ship))
        feed.panel.choose(Support.app)
        #expect(chosen.value == .channel(Support.app))
        feed.panel.onNewThread()
        #expect(chosen.value == .newThread(channel: nil))
        feed.panel.onNewThreadIn(Support.app)
        #expect(chosen.value == .newThread(channel: Support.app))
        session.stop()
    }

    @Test func thePlaceChosenStandsInTheSection() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        feed.start()
        #expect(await Support.eventually { feed.panel.lines.contains { $0.id == Support.ship } })
        feed.place(.thread(Support.ship))
        #expect(feed.fed?.open == Support.ship)
        feed.place(.channel(Support.app))
        #expect(feed.fed?.chosen == Support.app && feed.fed?.open == nil)
        session.stop()
    }

    @Test func stoppingLetsGoOfTheStoresCallbackAndStartingTwiceListensOnce() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        let before = session.listening
        feed.start()
        feed.start()
        #expect(session.listening == before + 1)
        feed.stop()
        #expect(session.listening == before)
        session.stop()
    }

    @Test func aThreadsSubThreadsShowUnderItWhenItsFoldIsOpened() async {
        let (session, _) = await Support.session()
        let feed = feed(session)
        feed.start()
        #expect(await Support.eventually { feed.panel.lines.contains { $0.id == Support.ship } })
        feed.panel.setExpanded(Support.ship, true)
        #expect(await Support.eventually { feed.panel.lines.contains { if case .child = $0 { true } else { false } } })
        let kids = feed.panel.lines.compactMap { line -> ThreadRowFacts? in if case let .child(facts, _, parent, 2) = line, parent == Support.ship { facts } else { nil } }
        #expect(kids.map(\.row.title).sorted() == ["Drive steps", "Update the design spec"])
        #expect(kids.contains { AgentTag.letters($0.agent) == "CL" } && kids.contains { AgentTag.letters($0.agent) == "Cx" })
        feed.panel.setExpanded(Support.ship, false)
        #expect(!feed.panel.lines.contains { if case .child = $0 { true } else { false } })
        session.stop()
    }
}

extension Support {
    /// Returns once the feed has drawn what the store reads for it: nothing being read, every channel's threads it shows listed,
    /// and the draw a change asked for, queued on the main queue before this turn of it, made.
    static func settle(_ feed: ChannelsFeed, _ session: PhoneSession) async {
        let read = await eventually {
            session.store.connection == .live && session.store.reading == 0
                && feed.fed?.threads.values.allSatisfy { if case .rows = $0 { true } else { false } } == true
        }
        #expect(read, "the feed's reads never ended")
        await Turns.one()
    }
}
