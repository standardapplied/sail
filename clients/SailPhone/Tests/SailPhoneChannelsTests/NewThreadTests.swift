import SailAPI
import SailChat
import SailSession
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

@MainActor
struct NewThreadTests {
    @Test func anAgentAskedForIsNamedBeforeTheWordsUnlessTheyNameIt() {
        #expect(NewThreadModel.words("hello", agent: nil) == "hello")
        #expect(NewThreadModel.words("hello", agent: "codex") == "<@codex> hello")
        let named = "ask <@codex> please"
        #expect(NewThreadModel.words(named, agent: "codex") == named)
        #expect(NewThreadModel.words("hi", agent: "claude-code") == "<@claude-code> hi")
    }

    @Test func nothingIsStartedBeforeAChannelIsChosenOrWithoutWords() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: nil)
        #expect(model.spec.canPost == false)
        model.start("words", title: nil, agent: nil)
        #expect(model.started == nil && model.phase == .writing)
        model.choose(Support.app)
        #expect(model.spec.canPost)
        model.start("   ", title: nil, agent: nil)
        #expect(model.started == nil)
        session.stop()
    }

    @Test func aStartedThreadIsSendingThenOpensOnceTheChannelHoldsIt() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil && session.store.threads[Support.app] != nil })
        model.start("Write the notes", title: "Notes", agent: "codex")
        #expect(model.started != nil)
        #expect(await Support.eventually { if case .opened = model.phase { true } else { false } })
        session.stop()
    }

    @Test func aStartTheServerDidNotTakeSaysWhyAndIsAskedAgainUnderTheSameName() async {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        wire.fail(true)
        model.start("Write the notes", title: nil, agent: nil)
        let client = model.started
        #expect(await Support.eventually { if case .failed = model.phase { true } else { false } })
        wire.fail(false)
        model.again()
        #expect(model.started == client)
        #expect(await Support.eventually { if case .opened = model.phase { true } else { false } })
        session.stop()
    }

    @Test func aFailedStartLetGoLeavesThePageForWritingAgain() async {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        wire.fail(true)
        model.start("Write the notes", title: nil, agent: nil)
        #expect(await Support.eventually { if case .failed = model.phase { true } else { false } })
        model.discard()
        #expect(model.phase == .writing && model.started == nil)
        session.stop()
    }

    @Test func theChannelsAgentsAreItsMembersThatAreAgentsAndHaveNotLeft() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { model.agents.count == 2 })
        #expect(model.agents.map(\.id).sorted() == ["claude-code", "codex"])
        session.stop()
    }
}

@MainActor
struct NewThreadChannelTests {
    @Test func aChannelTheListNoLongerHoldsStartsNothingAndSaysSo() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: "not-a-channel-of-the-person")
        #expect(model.channelGone && !model.spec.canPost && model.spec.notice != nil)
        model.start("Write the notes", title: nil, agent: nil)
        #expect(model.started == nil && model.phase == .writing)
        let held = NewThreadModel(session: session, channel: Support.app)
        #expect(!held.channelGone && held.spec.canPost)
        session.stop()
    }

    @Test func aStartRefusedTwiceCanBeAskedAgainEachTimeAndThenWrittenAgain() async {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        wire.fail(true)
        model.start("Write the notes", title: nil, agent: nil)
        let client = model.started
        #expect(await Support.eventually { if case .failed = model.phase { true } else { false } })
        model.again()
        #expect(await Support.eventually { if case .failed = model.phase { true } else { false } })
        #expect(model.started == client)
        // Let go, written again: a start of its own, under a new name.
        model.discard()
        model.start("Write the notes", title: nil, agent: nil)
        #expect(model.started != nil && model.started != client)
        wire.fail(false)
        #expect(await Support.eventually { if case .opened = model.phase { true } else { false } })
        session.stop()
    }
}

struct ChannelPageTests {
    private func page(rows: [ThreadRowFacts]?, failed: SailError? = nil, more: Bool = false) -> ChannelPage {
        ChannelPage(rows: rows, failed: failed, next: more ? "page" : nil, people: 3, name: "sail")
    }

    @Test func aChannelNotReadIsLoadingAndOneThatFailedSaysWhy() {
        #expect(ChannelPage(nil, name: "sail").phase == .loading)
        #expect(page(rows: nil).phase == .loading)
        guard case let .failed(_, again) = page(rows: nil, failed: .unreachable("down")).phase else { Issue.record("not failed"); return }
        #expect(again)
    }

    @Test func aChannelWithNoThreadsIsEmptyUnlessOlderOnesAreLeftToRead() {
        #expect(page(rows: []).phase == .empty)
        #expect(page(rows: [], more: true).phase == .rows)
    }

    /// A next page whose rows were all held already draws nothing new, yet the spinner under Earlier asks the page after it: what
    /// it asks by moved on. A failed page asks nothing more until the person tries again.
    @Test func aPageThatDrawsNothingNewStillMovesThePagingOnAndAFailureStopsIt() {
        let row = ThreadRowFacts(key: .thread("t"), row: .init(title: "T", time: "", detail: ""))
        let before = ChannelPage(rows: [row], failed: nil, next: "MjU", people: 3, name: "sail")
        let after = ChannelPage(rows: [row], failed: nil, next: "NTA", people: 3, name: "sail")
        #expect(before.layout.items(earlierOpen: true) == after.layout.items(earlierOpen: true))
        #expect(before.paging == "MjU" && after.paging == "NTA")
        #expect(ChannelPage(rows: [row], failed: .unreachable("down"), next: "NTA", people: 3, name: "sail").paging == nil)
        #expect(ChannelPage(rows: [row], failed: nil, next: nil, people: 3, name: "sail").paging == nil)
    }

    @Test func aFailedLaterPageKeepsTheRowsAndSaysSo() {
        let row = ThreadRowFacts(key: .thread("t"), row: .init(title: "T", time: "", detail: ""))
        let held = page(rows: [row], failed: .unreachable("down"))
        #expect(held.phase == .rows && held.pageFailed && held.rows.count == 1)
        #expect(!page(rows: [row]).pageFailed)
    }
}
