import Foundation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailSession
import SailTouchChat
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

@MainActor
struct OlderFailureTests {
    @Test func aFailedReadOfOlderMessagesIsSaidInTheMacsWords() {
        #expect(ThreadModel.olderFailure(nil) == nil)
        let error = SailError.unreachable("the network is down")
        #expect(ThreadModel.olderFailure(error) == ThreadWords.unread + "\n" + error.description)
    }
}

struct ComposerSpecTests {
    private func channel(paused: Bool = false, agent: String? = nil) -> Channel {
        Channel(id: "c", name: "sail", agentsPaused: paused, defaultAgent: agent, unread: false)
    }

    private func agent(_ id: String, _ name: String, left: Bool = false) -> Member {
        Member(channelID: "c", kind: .known(.agent), id: id, name: name, left: left, asksFirst: false)
    }

    private func thread(agent: String? = nil) -> ChannelThread {
        let agents = agent.map { [ChannelThread.Agent(id: $0, forPerson: "me", direct: .known(.owner), directEffective: .known(.owner))] }
        return ChannelThread(
            id: "t", channelID: "c", title: "T", visibility: .known(.channel), owner: "me", participants: ["me"], last: .init(seq: 1, author: "me", text: "x", at: Date()),
            lastReadSeq: 1, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: Date(), agent: agents?.first, agents: agents
        )
    }

    @Test func theBoxSaysTheShortWordAndSpeaksTheFullOnes() {
        let spec = ThreadComposerSpec(placeholder: ThreadWords.message(agent: "Claude Code"), canPost: true, sendOrQueue: false, canInterrupt: false, notice: nil)
        let facts = ComposerFacts(spec)
        #expect(facts.placeholder == ThreadWords.compactMessage)
        #expect(facts.label == "Message Claude Code, or @ someone else")
    }

    /// W2: the person's own skills are offered where the server hands them to the agent: a thread they own and direct alone.
    @Test func yourOwnSkillsAreOfferedOnlyInAThreadYouOwnAndDirectAlone() {
        let mine = thread(agent: "claude-code")
        #expect(ReferenceFinder.offersPersonalSkills(in: mine, me: "me"))
        #expect(!ReferenceFinder.offersPersonalSkills(in: mine, me: "bob"), "another's thread")
        let shared = ChannelThread(
            id: "t", channelID: "c", title: "T", visibility: .known(.channel), owner: "me", participants: ["me"], last: .init(seq: 1, author: "me", text: "x", at: Date()),
            lastReadSeq: 1, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: Date(), direct: .known(.participants)
        )
        #expect(!ReferenceFinder.offersPersonalSkills(in: shared, me: "me"), "directed by its participants")
        #expect(!ReferenceFinder.offersPersonalSkills(in: nil, me: "me"), "not held yet")
    }

    @Test func aThreadNotReadYetSaysReply() {
        #expect(ThreadComposerSpec.placeholder(thread: nil, channel: nil, members: [], me: "me", commentsOnly: false) == ThreadWords.reply)
    }

    @Test func aThreadWithAnAgentSaysWhoHearsThePerson() {
        let words = ThreadComposerSpec.placeholder(thread: thread(agent: "claude-code"), channel: channel(), members: [agent("claude-code", "Claude Code")], me: "me", commentsOnly: false)
        #expect(words == ThreadWords.message(agent: "Claude Code"))
    }

    @Test func aReplyThatIsACommentNamesTheChannelNotTheAgent() {
        let words = ThreadComposerSpec.placeholder(thread: thread(agent: "claude-code"), channel: channel(), members: [agent("claude-code", "Claude Code")], me: "other", commentsOnly: true)
        #expect(words.hasPrefix("Message # sail") && !words.contains("Claude Code"))
    }

    @Test func aPausedChannelsAgentDoesNotHear() {
        let words = ThreadComposerSpec.placeholder(thread: thread(agent: "claude-code"), channel: channel(paused: true), members: [agent("claude-code", "Claude Code")], me: "me", commentsOnly: false)
        #expect(!words.contains("Claude Code"))
    }

    @Test func aThreadWithNoAgentSaysAtBringsOneWhereTheChannelOffersOne() {
        let offered = ThreadComposerSpec.placeholder(thread: thread(), channel: channel(), members: [agent("claude-code", "Claude Code")], me: "me", commentsOnly: false)
        #expect(offered == ThreadWords.message("sail", bringsAgent: true))
        let none = ThreadComposerSpec.placeholder(thread: thread(), channel: channel(), members: [], me: "me", commentsOnly: false)
        #expect(none == ThreadWords.message("sail"))
    }

    @Test func aNewThreadSaysWhoAnswersFirst() {
        #expect(ThreadComposerSpec.firstPlaceholder(channel: nil, members: []) == ThreadWords.firstMessage)
        let words = ThreadComposerSpec.firstPlaceholder(channel: channel(agent: "claude-code"), members: [agent("claude-code", "Claude Code")])
        #expect(words == ThreadWords.firstMessage("sail", agent: "Claude Code"))
        let left = ThreadComposerSpec.firstPlaceholder(channel: channel(agent: "claude-code"), members: [agent("claude-code", "Claude Code", left: true)])
        #expect(left == ThreadWords.firstMessage)
    }

    @Test func theMentionsAMessageNamesAreItsTokensIds() {
        #expect(ThreadComposerSpec.named(in: "hi \(MentionTokens.token("a")) and \(MentionTokens.token("b")) and \(MentionTokens.token("a"))") == ["a", "b"])
        #expect(ThreadComposerSpec.named(in: "no one").isEmpty)
    }

    @Test func theAtListOffersPeopleAndAgentsButNotThePersonOrThoseWhoLeft() {
        let people = [
            Member(channelID: "c", kind: .known(.person), id: "me", name: "Me", left: false),
            Member(channelID: "c", kind: .known(.person), id: "ada", name: "Ada", left: false),
            Member(channelID: "c", kind: .known(.person), id: "gone", name: "Gone", left: true),
            agent("claude-code", "Claude Code"),
        ]
        let picks = ThreadComposerSpec.mentions(people, me: "me")
        #expect(picks.map(\.id) == ["ada", "claude-code"] && picks.map(\.agent) == [false, true])
    }
}

@MainActor
struct ThreadModelTests {
    private func model(_ session: PhoneSession, id: String = Support.ship, drafts: SessionDrafts? = nil) -> ThreadModel {
        ThreadModel(session: session, id: id, drafts: drafts)
    }

    @Test func openingAThreadOpensItAndItsChannelAndGivesItsScreen() async {
        let (session, _) = await Support.session()
        let model = model(session)
        #expect(model.screen() == nil)
        model.open()
        #expect(await Support.eventually { model.screen() != nil })
        model.openChannel()
        #expect(await Support.eventually { session.store.openChannel == Support.app })
        #expect(model.screen()?.head?.title == "Ship terminal header")
        #expect(await Support.eventually { !model.members.isEmpty })
        session.stop()
    }

    @Test func aScreenOfAnotherThreadIsNotThisOnes() async {
        let (session, _) = await Support.session()
        let ship = model(session), release = model(session, id: Support.release)
        ship.open()
        #expect(await Support.eventually { ship.screen() != nil })
        #expect(release.screen() == nil)
        release.open()
        #expect(await Support.eventually { release.screen() != nil })
        #expect(ship.screen() == nil)
        // Coming back to the first opens it again.
        ship.open()
        #expect(await Support.eventually { ship.screen() != nil })
        session.stop()
    }

    @Test func theScreenCarriesTheDemoThreadsSubThreadsQueueAndAgents() async throws {
        let (session, _) = await Support.session()
        let model = model(session)
        model.open()
        #expect(await Support.eventually { model.screen() != nil })
        model.openChannel()
        #expect(await Support.eventually { !model.members.isEmpty })
        let screen = try #require(model.screen())
        #expect(screen.queue.map(\.agent) == ["codex"] && screen.queue[0].offers.contains(.runNow))
        #expect(screen.lines.contains { if case let .spawned(block) = $0.facts { block.rows.count == 2 } else { false } })
        #expect(screen.members?.agents.map(\.name).sorted() == ["Claude Code", "Codex"])
        #expect(screen.composer.canInterrupt)
        session.stop()
    }

    @Test func aPostIsSentAndItsDraftLetGo() async {
        let (session, _) = await Support.session()
        let drafts = SessionDrafts(defaults: nil, scope: { "s.p" })
        let model = model(session, id: Support.release, drafts: drafts)
        model.open()
        #expect(await Support.eventually { model.screen()?.composer.canPost == true })
        drafts.keep("on my way", for: Support.release)
        #expect(model.send("on my way", queueing: false))
        #expect(drafts.draft(for: Support.release) == nil)
        #expect(await Support.eventually { session.store.outgoing.isEmpty && session.store.messages.contains { $0.text == "on my way" } })
        session.stop()
    }

    @Test func aPostCarriesWhatItRefersToAndATryAgainSendsTheSame() async throws {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = model(session, id: Support.release)
        model.open()
        #expect(await Support.eventually { model.screen()?.composer.canPost == true })
        let refs = [MessageRef(kind: .known(.artifact), id: "art_demo_model", label: "Q1 board model")]
        wire.fail(true)
        #expect(model.send("Compare Q1 board model", queueing: false, refs: refs))
        #expect(session.store.outgoing.map(\.refs) == [refs])
        #expect(await Support.eventually { session.store.outgoing.first?.failed != nil })
        let posted = try #require(session.store.outgoing.first?.clientID)
        let mine = try #require(model.screen()?.lines.last { $0.key == .mine(posted) })
        #expect(mine.refs.map(\.ref) == refs, "a post that failed still shows what it refers to")
        wire.fail(false)
        session.store.retry(posted)
        #expect(await Support.eventually { session.store.outgoing.isEmpty })
        session.stop()
    }

    @Test func nothingIsSentOfNoWordsOrWhileTheThreadIsNotWritable() async {
        let (session, _) = await Support.session()
        let drafts = SessionDrafts(defaults: nil, scope: { "s.p" })
        let model = model(session, drafts: drafts)
        #expect(!model.send("   ", queueing: false))
        drafts.keep("kept", for: Support.ship)
        #expect(!model.send("words", queueing: false))
        #expect(drafts.draft(for: Support.ship) == "kept")
        session.stop()
    }

    @Test func aPostTheServerDidNotTakeShowsWhyAndIsSentAgainOnRequest() async throws {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let model = model(session, id: Support.release)
        model.open()
        #expect(await Support.eventually { model.screen()?.composer.canPost == true })
        wire.fail(true)
        model.send("are you there", queueing: false)
        #expect(await Support.eventually { session.store.outgoing.first?.failed != nil })
        let screen = try #require(model.screen())
        let mine = screen.lines.last { if case .message(.mine) = $0.facts { true } else { false } }
        guard case let .message(.mine(_, _, text, sending, _))? = mine?.facts else { Issue.record("no line of the post"); return }
        #expect(text == "are you there" && sending.why != nil)
        // Try again, with the network back: the same post is taken.
        wire.fail(false)
        let chat = model.chat(for: screen) { _ in }
        chat.actions.tryAgain(try #require(mine?.key))
        #expect(await Support.eventually { session.store.outgoing.isEmpty && session.store.messages.contains { $0.text == "are you there" } })
        session.stop()
    }

    @Test func theChatIsGivenWhatTheStoreAnswersToAndEachActionIsTheStoresCall() async throws {
        let (session, _) = await Support.session()
        let model = model(session)
        model.open()
        #expect(await Support.eventually { model.screen() != nil })
        model.openChannel()
        #expect(await Support.eventually { !model.members.isEmpty })
        var pushed: [String] = []
        let screen = try #require(model.screen())
        let chat = model.chat(for: screen) { pushed.append($0) }
        #expect(chat.thread == Support.ship && chat.working == "Claude Code" && chat.activity?.said == "Claude Code · Running the terminal suites · Codex is next" && chat.composer.canInterrupt)
        #expect(!chat.lines.contains { $0.key == .speaking })
        #expect(chat.mentions.candidates("").map(\.id).contains("codex") && !chat.mentions.candidates("").map(\.id).contains("fde_00000000000000000000000000000002"))
        #expect(!chat.mentions.candidates("").map(\.id).contains(DemoThreads.engLead), "a paused company agent is not offered: the server refuses it")
        chat.actions.inspect("child")
        #expect(pushed == ["child"])
        chat.actions.takeOver("other")
        #expect(pushed == ["child", "other"])
    }

    @Test func aSubThreadKnowsItsParent() async {
        let (session, _) = await Support.session()
        let model = model(session, id: DemoThreads.Known.driveSteps)
        model.open()
        #expect(await Support.eventually { model.screen() != nil })
        #expect(model.parent?.id == Support.ship)
        #expect(await Support.eventually { model.parent?.title == "Ship terminal header" || model.parent?.title == nil })
        session.stop()
    }

    @Test func doneIsMarkedAndTheThreadMayBeStopped() async {
        let (session, _) = await Support.session()
        let model = model(session, id: Support.release)
        model.open()
        #expect(await Support.eventually { model.screen() != nil })
        model.mark(done: true)
        #expect(await Support.eventually { session.store.me != nil })
        model.stop()
        session.stop()
    }
}

struct KeptTests {
    @Test func aScreenCoveredByASubThreadIsDrawnAsItWasAndOneNotCoveredIsNot() {
        let kept = Kept<Int>()
        #expect(kept.show(1, covered: false) == 1)
        // The sub-thread is on top: the store's open thread is its, so this has no live screen.
        #expect(kept.show(nil, covered: true) == 1)
        #expect(kept.show(nil, covered: true) == 1)
        // Back, and live again.
        #expect(kept.show(2, covered: false) == 2)
        #expect(kept.show(nil, covered: false) == nil)
        // Nothing kept from before it was let go.
        #expect(kept.show(nil, covered: true) == nil)
    }
}

@MainActor
struct MembersAddTests {
    @Test func anAddsStateIsWhatTheStoreSaysOfIt() {
        #expect(AddState(nil) == .none)
        #expect(AddState(.underWay) == .adding)
        #expect(AddState(.made("p")) == .added)
        #expect(AddState(.refused("Not yours to add.")) == .refused("Not yours to add."))
        #expect(AddState(.unconfirmed("No answer.")) == .unconfirmed("No answer."))
    }

    @Test func anAddTheServerDidNotAnswerCanBeAskedAgainAndTheCandidateLeavesOnceMembers() async throws {
        let wire = Flaky(DemoServer(goldens: Support.goldens))
        let (session, _) = await Support.session(flaky: wire)
        let store = session.store
        store.open(channel: Support.app)
        store.readCandidates(of: Support.app)
        #expect(await Support.eventually { if case .success(let people)? = store.addable(to: Support.app) { !people.isEmpty } else { false } })
        guard case let .success(people)? = store.addable(to: Support.app), let person = people.first else { Issue.record("no one to add"); return }
        wire.fail(true)
        let client = try #require(store.add(person.id, to: Support.app))
        #expect(await Support.eventually { if case .unconfirmed? = store.outcome(of: client) { true } else if case .refused? = store.outcome(of: client) { true } else { false } })
        #expect(AddState(store.outcome(of: client)) != .none)
        wire.fail(false)
        store.retry(client)
        #expect(await Support.eventually { AddState(store.outcome(of: client)) == .added || !(((try? store.addable(to: Support.app)?.get()) ?? []).contains { $0.id == person.id }) })
        session.stop()
    }
}
