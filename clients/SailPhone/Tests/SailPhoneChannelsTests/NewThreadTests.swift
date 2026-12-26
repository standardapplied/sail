import SailAPI
import SailChat
import SailSession
import SailTouchChat
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

@MainActor
struct NewThreadTests {
    private var page: String {
        SessionDrafts.newThread(in: Support.app)
    }

    private func isFailed(_ phase: NewThreadModel.Phase, maybeTaken: Bool) -> Bool {
        if case .failed(_, maybeTaken) = phase { true } else { false }
    }

    private func failedWords(_ phase: NewThreadModel.Phase) -> String? {
        if case let .failed(words, _) = phase { words } else { nil }
    }

    private func isMade(_ phase: NewThreadModel.Phase) -> Bool {
        if case .made = phase { true } else { false }
    }

    @Test func anAgentAskedForIsNamedBeforeTheWordsUnlessTheyNameIt() {
        #expect(NewThreadModel.words("hello", agent: nil) == "hello")
        #expect(NewThreadModel.words("hello", agent: "codex") == "<@codex> hello")
        let named = "ask <@codex> please"
        #expect(NewThreadModel.words(named, agent: "codex") == named)
        #expect(NewThreadModel.words("hi", agent: "claude-code") == "<@claude-code> hi")
    }

    @Test func nothingIsStartedBeforeAChannelIsChosenAndSendSaysWhy() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: nil)
        #expect(model.spec.canPost == false)
        #expect(model.unsendable == NewThreadWords.chooseFirst)
        model.start("words")
        #expect(model.started == nil && model.phase == .writing)
        model.choose(Support.app)
        #expect(model.spec.canPost && model.unsendable == nil)
        model.start("   ")
        #expect(model.started == nil)
        session.stop()
    }

    /// The words stay the page's draft while the start is on its way, and go once the channel holds the thread.
    @Test func aStartIsSendingThenMadeAndItsDraftIsKeptUntilThen() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil && session.store.threads[Support.app] != nil })
        model.choose(agent: "codex")
        model.start("Write the notes", title: "Notes")
        #expect(model.started != nil && model.busy)
        #expect(session.drafts.draft(for: page) == "Write the notes")
        #expect(model.held?.text == "<@codex> Write the notes")
        #expect(await Support.eventually { isMade(model.phase) })
        #expect(await Support.eventually { session.drafts.draft(for: page) == nil })
        session.stop()
    }

    /// A page out of sight never takes the store's one open thread from the page on screen; on top, it opens the thread made.
    @Test func aHiddenPageDoesNotTakeTheOpenThreadAndOnTopItOpensTheThreadMade() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        model.start("Write the notes")
        #expect(await Support.eventually { model.made != nil })
        let elsewhere = "00000000-0000-7000-8000-000000000701"
        session.store.open(thread: elsewhere)
        #expect(!model.wantsOpen(onTop: false))
        model.openMade(onTop: false)
        #expect(session.store.openThread == elsewhere)
        #expect(model.wantsOpen(onTop: true))
        model.openMade(onTop: true)
        #expect(session.store.openThread == model.made)
        #expect(await Support.eventually { model.madeIsRead })
        model.becameThread()
        #expect(session.starts.start(on: page) == nil && model.phase == .writing)
        session.stop()
    }

    /// The server refuses other refs under one client id: the same words and refs ask again under the first, other refs start anew.
    @Test func aStartIsAskedAgainOnlyWithTheSameRefs() async {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        let refs = [MessageRef(kind: .known(.skill), id: "sk_1", label: "Release notes")]
        wire.fail(true)
        let first = session.starts.start(page: page, channel: Support.app, words: "w", text: "Notes", agent: nil, mentions: [], refs: refs)
        #expect(first != nil && session.starts.start(on: page)?.refs == refs)
        #expect(await Support.eventually { session.store.starting(in: Support.app).first?.failed != nil })
        #expect(session.starts.start(page: page, channel: Support.app, words: "w", text: "Notes", agent: nil, mentions: [], refs: refs) == first)
        let other = session.starts.start(page: page, channel: Support.app, words: "w", text: "Notes", agent: nil, mentions: [], refs: [])
        #expect(other != nil && other != first)
        session.stop()
    }

    /// A start's draft is the composer's, its references kept, while the words sent say their labels and carry the refs.
    @Test func aStartKeepsItsDraftWithItsReferencesAndSendsTheirLabels() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        let refs = [MessageRef(kind: .known(.artifact), id: "art_1", label: "Model")]
        let draft = "Look at [Model](sail-ref:artifact/art_1?glyph=tablecells)"
        model.start(ComposerMessage(markdown: "Look at Model", refs: refs, draft: draft))
        #expect(session.drafts.draft(for: page) == draft)
        #expect(model.held?.text == "Look at Model" && model.held?.refs == refs)
        #expect(session.store.starting(in: Support.app).map(\.refs) == [refs])
        session.stop()
    }

    /// A page drawn again (the width changed, the fold opened) finds the start the one before it sent.
    @Test func aRebuiltPageFindsItsStart() async {
        let (session, _) = await Support.session()
        let first = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        first.choose(agent: "codex")
        first.start("Write the notes")
        let again = NewThreadModel(session: session, channel: Support.app)
        #expect(again.started != nil && again.started == first.started)
        #expect(again.agent == "codex" && again.busy)
        again.start("Write the notes")
        #expect(again.started == first.started, "a page drawn again sends nothing twice")
        #expect(await Support.eventually { isMade(again.phase) })
        session.stop()
    }

    @Test func anUnconfirmedStartHoldsThePageAndIsAskedAgainUnderTheSameClientID() async {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        wire.fail(true)
        model.start("Write the notes")
        let client = model.started
        #expect(await Support.eventually { isFailed(model.phase, maybeTaken: true) })
        #expect(model.busy && !model.spec.canPost, "nothing is chosen or written while it may have been made")
        model.choose(agent: "codex")
        #expect(model.agent == nil)
        wire.fail(false)
        model.again()
        #expect(model.started == client)
        #expect(await Support.eventually { model.made != nil })
        session.stop()
    }

    /// Let go to write again, the first start may still be made by the store; the page says so, and says when it was.
    @Test func anUnconfirmedStartLetGoIsDoubtedAndTheMakingOfItIsSaid() async {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        wire.fail(true)
        model.start("Write the notes")
        #expect(await Support.eventually { isFailed(model.phase, maybeTaken: true) })
        wire.fail(false)
        model.letGo()
        #expect(model.phase == .writing && !model.busy)
        #expect(model.note == .mayBeMade("app"))
        #expect(session.drafts.draft(for: page) == "Write the notes")
        #expect(await Support.eventually { model.note == .wasMade("app") })
        session.stop()
    }

    @Test func aRefusedStartGivesItsWordsBackAndTheSameWordsAskAgainUnderTheSameClientID() async throws {
        let (session, _) = await Support.session(flaky: Flaky(DemoServer(goldens: Support.goldens, scripts: [ThreadStartRefusals()])))
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        model.start("Write the notes")
        let client = model.started
        #expect(await Support.eventually { isFailed(model.phase, maybeTaken: false) })
        let refusal = try #require(failedWords(model.phase))
        #expect(refusal == "That person or agent is not available here.")
        #expect(model.spec.canPost && !model.busy, "the person may write again")
        #expect(session.drafts.draft(for: page) == "Write the notes")
        model.start("Write the notes")
        #expect(model.started == client)
        session.stop()
    }

    /// Back while the start is on its way, then a refusal: the words are the draft again, and the page opened again says why.
    @Test func backMidSendThenARefusalKeepsTheWordsForThePageOpenedAgain() async {
        let (session, _) = await Support.session(flaky: Flaky(DemoServer(goldens: Support.goldens, scripts: [ThreadStartRefusals()])))
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        model.start("Write the notes")
        session.starts.leave(page)
        #expect(await Support.eventually { session.starts.refusals[page] != nil })
        #expect(session.starts.start(on: page) == nil)
        #expect(session.drafts.draft(for: page) == "Write the notes")
        let reopened = NewThreadModel(session: session, channel: Support.app)
        #expect(reopened.phase == .writing)
        #expect(reopened.note == .refused("That person or agent is not available here."))
        reopened.start("Write the notes, please")
        #expect(reopened.note == nil)
        session.stop()
    }

    /// Back while the start is on its way, then made: its draft goes, and the page opened again is a new one.
    @Test func backMidSendThenMadeLetsTheStartAndItsDraftGo() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { session.store.members[Support.app] != nil })
        model.start("Write the notes")
        session.starts.leave(page)
        #expect(await Support.eventually { session.starts.start(on: page) == nil })
        #expect(session.drafts.draft(for: page) == nil)
        #expect(NewThreadModel(session: session, channel: Support.app).phase == .writing)
        session.stop()
    }

    /// The demo's channel lists two agents, an idle company agent and a paused one, which is not offered.
    @Test func theChannelsAgentsAreItsAgentsAndCompanyAgentsNotPaused() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { model.membersRead })
        #expect(model.agents.map(\.name) == ["Claude Code", "Codex", "Chief of Staff", "Revenue Counsel"], "a company agent Sail’s runtime runs is offered as any other")
        session.stop()
    }

    /// The demo's first channel answers with Claude Code by default.
    @Test func theDefaultAnswersUntilAnotherAgentIsAskedForAndTheEmptyPageSaysWho() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: nil)
        #expect(model.lede.title == NewThreadWords.start && model.lede.words == NewThreadWords.chooseChannel)
        model.choose(Support.app)
        #expect(await Support.eventually { model.membersRead })
        #expect(model.defaultAgent?.id == "claude-code" && model.answering?.id == "claude-code" && model.agent == nil)
        #expect(model.lede.title == "Start a thread in # app")
        #expect(model.lede.words == "Claude Code answers unless you mention someone else.")
        model.choose(agent: "codex")
        #expect(model.agent == "codex" && model.answering?.id == "codex")
        model.choose(agent: "claude-code")
        #expect(model.agent == nil, "the default asked for is the default")
        model.choose(agent: "nobody-here")
        #expect(model.agent == nil)
        session.stop()
    }

    @Test func anotherChannelLetsTheAgentAskedForGo() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: Support.app)
        session.store.open(channel: Support.app)
        #expect(await Support.eventually { model.membersRead })
        model.choose(agent: "codex")
        let other = session.store.me?.channels.first { $0.id != Support.app }?.id ?? ""
        model.choose(other)
        #expect(model.channel == other && model.agent == nil)
        session.stop()
    }
}

/// Who may answer, from members as the server lists them (WIRE.md 4w, 4zh).
@MainActor
struct NewThreadAgentTests {
    private func member(_ id: String, _ kind: Member.Kind, handle: String? = nil, left: Bool = false, status: CompanyRoutineAgent.Status? = nil) -> Member {
        Member(channelID: "c", kind: .known(kind), id: id, name: id.capitalized, handle: handle, left: left, status: status.map { .known($0) })
    }

    @Test func agentsAndCompanyAgentsAnswerButNotPeopleThoseWhoLeftOrPausedOnes() {
        let members = [
            member("ada", .person), member("codex", .agent), member("gone", .agent, left: true),
            member("r-1", .companyAgent, handle: "counsel", status: .idle), member("r-2", .companyAgent, handle: "triage", status: .paused),
        ]
        #expect(NewThreadModel.offered(members).map(\.id) == ["codex", "r-1"])
    }

    @Test func aCompanyAgentDefaultIsNamedByItsIdOrItsSlugPausedOrNot() {
        let members = [member("r-1", .companyAgent, handle: "counsel", status: .idle), member("r-2", .companyAgent, handle: "triage", status: .paused)]
        #expect(NewThreadModel.named(default: "r-1", in: members)?.id == "r-1")
        #expect(NewThreadModel.named(default: "counsel", in: members)?.id == "r-1")
        #expect(NewThreadModel.named(default: "triage", in: members)?.id == "r-2")
        #expect(NewThreadModel.named(default: "nobody", in: members) == nil)
        #expect(NewThreadModel.named(default: nil, in: members) == nil)
    }

    /// A channel whose default is a paused company agent (WIRE.md 4zj, P2): the server makes its thread with no agent, as recorded,
    /// and a new thread says so before it is sent.
    @Test func aPausedDefaultAnswersNothingAsTheServerMakesTheThreadWithNoAgent() throws {
        let exchange = try Support.goldens.exchange("thread-created-paused-default-agent", in: "wire")
        let thread = try Endpoint<ChannelThread>.thread(exchange.path).decode(HTTPResponse(status: exchange.status, body: exchange.body))
        #expect(thread.agent == nil && (thread.agents ?? []).isEmpty)
        let members = [member("r-2", .companyAgent, handle: "triage", status: .paused)]
        #expect(NewThreadModel.named(default: "triage", in: members)?.status == .known(.paused))
        #expect(NewThreadModel.offered(members).isEmpty)
        #expect(NewThreadWords.paused("Triage") == "Triage is paused, so no agent answers unless you mention one.")
    }

    @Test func anAgentNoLongerOfferedIsNotNamedAndTheDefaultAnswers() {
        let offered = [member("codex", .agent)]
        #expect(NewThreadModel.stillOffered("codex", in: offered) == "codex")
        #expect(NewThreadModel.stillOffered("antigravity", in: offered) == nil)
        #expect(NewThreadModel.stillOffered(nil, in: offered) == nil)
    }
}

@MainActor
struct NewThreadChannelTests {
    @Test func aChannelTheListNoLongerHoldsStartsNothingAndSaysSo() async {
        let (session, _) = await Support.session()
        let model = NewThreadModel(session: session, channel: "not-a-channel-of-the-person")
        #expect(model.channelGone && !model.spec.canPost && model.spec.notice != nil)
        #expect(model.unsendable == model.spec.notice)
        model.start("Write the notes")
        #expect(model.started == nil && model.phase == .writing)
        let held = NewThreadModel(session: session, channel: Support.app)
        #expect(!held.channelGone && held.spec.canPost)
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
