import AppKit
import Foundation
import SailAPI
import SailChat
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import Testing

private let ada = Mentions.Pick(id: "fde_1", name: "Ada")
private let lovelace = Mentions.Pick(id: "fde_2", name: "Ada Lovelace")
private let bob = Mentions.Pick(id: "fde_3", name: "Bob")
private let otherBob = Mentions.Pick(id: "fde_4", name: "Bob")
private let claude = Mentions.Pick(id: "claude-code", name: "Claude Code", agent: true)
private let codex = Mentions.Pick(id: "codex", name: "Codex CLI", agent: true)
private let arabic = Mentions.Pick(id: "fde_5", name: "أحمد")

/// The `@` mentions of the composer's text as pure functions: where an `@` is being typed, which picks still stand, what a send names
/// and what the list offers.
@Suite struct MentionsTests {
    @Test(arguments: [
        ("@", 1, 0, ""),
        ("@Bo", 3, 0, "Bo"),
        ("hi @Bo", 6, 3, "Bo"),
        ("hi @Ada Lo", 10, 3, "Ada Lo"),
        ("(@Bo", 4, 1, "Bo"),
        ("hi\n@Bo", 6, 3, "Bo"),
        ("مرحبا @أح", 9, 6, "أح"),
        ("hi @Bo there", 6, 3, "Bo"),
    ])
    func anAtThatStartsAWordIsTypedToTheCaret(_ text: String, _ caret: Int, _ at: Int, _ typed: String) throws {
        let typing = try #require(Mentions.typing(in: text, caret: caret))
        #expect(typing.at == at && typing.typed == typed)
    }

    @Test(arguments: [("ada@x", 5), ("@@x", 3), ("@Bo\nx", 5), ("hi", 2), ("", 0), ("@Bo", 0), ("_@Bo", 4), ("@Bo", 9)])
    func noAtIsTypedInsideAWordOrBeforeTheCaretsLine(_ text: String, _ caret: Int) {
        #expect(Mentions.typing(in: text, caret: caret) == nil)
    }

    @Test func anAtFurtherThanAnyNameIsNotLookedFor() {
        let text = "@" + String(repeating: "a", count: Mentions.reach)
        #expect(Mentions.typing(in: text, caret: Mentions.reach) != nil && Mentions.typing(in: text, caret: Mentions.reach + 1) == nil)
    }

    @Test func aPickStandsOnlyWhereItsNameIsAWordOfItsOwn() {
        let picks = [bob]
        #expect(Mentions.named(picks, in: "@Bob, look").map(\.id) == [bob.id])
        #expect(Mentions.named(picks, in: "(@Bob)").map(\.id) == [bob.id])
        #expect(Mentions.named(picks, in: "@Bobby look").isEmpty)
        #expect(Mentions.named(picks, in: "x@Bob").isEmpty)
        #expect(Mentions.named(picks, in: "@Bob_x").isEmpty)
        #expect(Mentions.named(picks, in: "Bob was picked, then his @ deleted").isEmpty)
        #expect(Mentions.standing(picks, in: "hi @Bob").map(\.range) == [NSRange(location: 3, length: 4)])
    }

    /// What a send writes as an id: each standing mention the send names, where it stands; a name two picked members share is
    /// left as words, and so is one past the most a message names.
    @Test func aSendWritesEachStandingMentionItNamesAsItsMembersId() {
        let ada = Mentions.Pick(id: "ada", name: "Ada Lovelace"), codex = Mentions.Pick(id: "codex", name: "Codex", agent: true)
        let written = Mentions.written([ada, codex, bob], in: "@Codex ask @Ada Lovelace, then @Codex again; Bob is not named")
        #expect(written.map(\.id) == ["codex", "ada", "codex"] && written.map(\.range) == [NSRange(location: 0, length: 6), NSRange(location: 11, length: 13), NSRange(location: 31, length: 6)])
        let twin = Mentions.Pick(id: "ada-2", name: "Ada Lovelace")
        #expect(Mentions.written([ada, twin, codex], in: "@Ada Lovelace and @Codex").map(\.id) == ["codex"], "a name two members share was written as one of them")
        #expect(Mentions.sent([ada, twin, codex], in: "@Ada Lovelace and @Codex") == ["ada", "ada-2", "codex"])
        let many = (0 ... Mentions.most).map { Mentions.Pick(id: "p\($0)", name: "P\($0)x") }
        let text = many.map(\.token).joined(separator: " ")
        #expect(Mentions.written(many, in: text).map(\.id) == Mentions.sent(many, in: text) && Mentions.sent(many, in: text).count == Mentions.most)
    }

    /// The composer's words as they are sent: a mention is a run of its own that names its member, in the style it stands in;
    /// one in code, in a line of it or a block, is code's words.
    @Test func theWordsSentCarryEachMentionAsARunOfItsOwn() {
        let text = NSMutableAttributedString(string: "ask @Codex and @Codex\n@Codex")
        text.addAttribute(ComposerStyle.strong, value: true, range: NSRange(location: 0, length: 10))
        text.addAttribute(ComposerStyle.code, value: true, range: NSRange(location: 15, length: 6))
        text.addAttribute(ComposerStyle.kind, value: ComposedText.Kind.code.boxed, range: NSRange(location: 22, length: 6))
        let mentions = [15, 4, 22].sorted().map { (range: NSRange(location: $0, length: 6), id: "codex") }
        let composed = ComposerStyle.composed(text, last: .paragraph, mentions: mentions)
        #expect(composed.lines == [
            ComposedText.Line(.paragraph, [ComposedText.Span("ask ", strong: true), ComposedText.Span("@Codex", strong: true, mention: "codex"), ComposedText.Span(" and "), ComposedText.Span("@Codex", code: true)]),
            ComposedText.Line(.code, "@Codex"),
        ])
        #expect(composed.markdown == "**ask <@codex>** and `@Codex`\n\n```\n@Codex\n```")
        #expect(ComposerStyle.composed(text, last: .paragraph) == ComposerStyle.composed(text, last: .paragraph, mentions: []))
    }

    /// The one shape a draft is kept in: its Markdown, a mention as its name, and its picks. A message as it was sent comes back
    /// in that shape, each id it carries as its pick's name, written as the composer writes those words; an id no pick names,
    /// and a token the person typed, stay as they were.
    @Test func aDraftHoldsItsWordsWithNamesAndItsPicksAndASentMessageComesBackAsOne() {
        let ada = Mentions.Pick(id: "ada", name: "Ada Lovelace"), star = Mentions.Pick(id: "s", name: "*Star*")
        #expect(Mentions.Draft() == Mentions.Draft(markdown: "", picks: []))
        let again = Mentions.Draft(sent: "**<@ada>** see <@s>, <@gone> and \\<@ada>", picks: [ada, star])
        #expect(again == Mentions.Draft(markdown: "**@Ada Lovelace** see @\\*Star\\*, <@gone> and \\<@ada>", picks: [ada, star]))
        let read = ComposedText(markdown: again.markdown)
        #expect(read.lines.map(\.text) == ["@Ada Lovelace see @*Star*, <@gone> and <@ada>"])
        #expect(Mentions.named(again.picks, in: read.lines[0].text).map(\.id) == ["ada", "s"], "the picks do not stand in the words shown again")
        #expect(Mentions.Draft(sent: "no one named", picks: []).markdown == "no one named")
    }

    @Test func picksAreNamedOnceInTheOrderTheyFirstStand() {
        let text = "@Claude Code and @Bob, then @Ada and @Bob again"
        #expect(Mentions.named([ada, bob, claude], in: text).map(\.id) == [claude.id, bob.id, ada.id])
    }

    @Test func aLongerNameStandingIsTheLongersAloneAndTwoOfOneNameStandTogether() {
        #expect(Mentions.named([ada, lovelace], in: "@Ada Lovelace").map(\.id) == [lovelace.id])
        #expect(Mentions.named([ada, lovelace], in: "@Ada Lovelace and @Ada").map(\.id) == [lovelace.id, ada.id])
        #expect(Mentions.named([bob, otherBob], in: "@Bob").map(\.id) == [bob.id, otherBob.id])
    }

    @Test func severalAgentsStandingAreNamedInTheOrderTheyStand() {
        #expect(Mentions.named([codex, claude, bob], in: "@Claude Code @Bob @Codex CLI").map(\.id) == [claude.id, bob.id, codex.id])
    }

    @Test func aRightToLeftNameStandsAsAnyOther() {
        let text = "مرحبا @أحمد، شكرا"
        #expect(Mentions.named([arabic], in: text).map(\.id) == [arabic.id])
        #expect(Mentions.standing([arabic], in: text).map(\.range) == [NSRange(location: 6, length: 5)])
    }

    @Test func aSendNamesThoseStandingAndNoOneElseAtMostTwenty() {
        let people = (1 ... 21).map { Mentions.Pick(id: "fde_p\($0)", name: "P\($0)") }
        let text = people.map(\.token).joined(separator: " ")
        #expect(Mentions.sent(people, in: text) == people.prefix(20).map(\.id))
        #expect(Mentions.sent([bob, claude, codex], in: "@Codex CLI and @Bob, then @Claude Code") == [codex.id, bob.id, claude.id])
        #expect(Mentions.sent([bob, claude], in: "@Bob hi") == [bob.id])
        #expect(Mentions.sent([bob, claude], in: "hi") == [])
    }

    @Test func theListFiltersByNameAndAnAgentsIdAndOffersOnlyTheAgentsItMay() {
        let candidates = [lovelace, bob, claude, codex]
        #expect(Mentions.listed(candidates, typed: "", named: [], agents: nil).rows == candidates)
        #expect(Mentions.listed(candidates, typed: "LOVE", named: [], agents: nil).rows == [lovelace])
        #expect(Mentions.listed([arabic, bob], typed: "أح", named: [], agents: nil).rows == [arabic])
        #expect(Mentions.listed(candidates, typed: "clau", named: [], agents: nil).rows == [claude])
        #expect(Mentions.listed(candidates, typed: "codex", named: [], agents: [claude.id]).rows.isEmpty)
        #expect(Mentions.listed(candidates, typed: "", named: [], agents: [claude.id]).rows == [lovelace, bob, claude])
    }

    @Test func aFullListOffersOnlyThoseAlreadyNamedAndSaysWhy() {
        let people = (1 ... Mentions.most).map { Mentions.Pick(id: "fde_p\($0)", name: "P\($0)") }
        let listed = Mentions.listed([lovelace] + people + [claude], typed: "", named: people, agents: nil)
        #expect(listed.rows == people && listed.full)
        #expect(!Mentions.listed([lovelace, bob], typed: "", named: [bob], agents: nil).full)
    }

    /// A pick made is not listed again: with the caret past the space after it nothing is listed, so Return sends, though a longer
    /// name holds it; what follows `@` that begins with a space lists nothing; a name typed with a space, not picked, is still
    /// listed; the keys start on the first row, and an `@` whose list Escape closed is not listed.
    @Test func aPickMadeIsNotListedAgainAndASpaceListsNothing() {
        let sam = Mentions.Pick(id: "fde_6", name: "Sam"), samLee = Mentions.Pick(id: "fde_7", name: "Sam Lee")
        func listing(_ text: String, picks: [Mentions.Pick] = [], dismissed: Int? = nil) -> Mentions.Listing? {
            let caret = NSRange(location: (text as NSString).length, length: 0)
            return Mentions.listing(in: text, selected: caret, picks: picks, candidates: [sam, samLee, bob], agents: nil, dismissed: dismissed)
        }
        #expect(listing("@Sam") == Mentions.Listing(rows: [sam, samLee], full: false, replacing: NSRange(location: 0, length: 4), highlighted: 0))
        #expect(listing("hi @Sam ", picks: [sam]) == nil && listing("hi @Sam L", picks: [sam]) == nil)
        #expect(listing("@Sam", picks: [sam])?.rows == [sam, samLee], "against its end, the pick may still be swapped")
        #expect(listing("@Sam L")?.rows == [samLee] && listing("@Sam ")?.rows == [samLee])
        #expect(listing("@ ") == nil && listing("@ Sam") == nil && listing("hi @ ") == nil)
        #expect(listing("@Sa", dismissed: 0) == nil && listing("@Sa", dismissed: 1)?.rows == [sam, samLee])
        #expect(Mentions.listing(in: "@Sa", selected: NSRange(location: 1, length: 2), picks: [], candidates: [sam], agents: nil, dismissed: nil) == nil)
    }

    /// An emoji against a mention is a boundary, before it or after it, as any other symbol: the mention stands and is named; a
    /// letter outside the first plane is not.
    @Test func anEmojiAgainstAMentionIsABoundary() {
        #expect(Mentions.named([ada], in: "@Ada🎉").map(\.id) == [ada.id] && Mentions.named([ada], in: "👍@Ada").map(\.id) == [ada.id])
        #expect(Mentions.named([ada], in: "👍🏽@Ada, 🚀").map(\.id) == [ada.id] && Mentions.standing([ada], in: "🎉@Ada").map(\.range) == [NSRange(location: 2, length: 4)])
        #expect(Mentions.typing(in: "🎉@Ad", caret: 5)?.typed == "Ad")
        #expect(Mentions.named([ada], in: "𠀀@Ada").isEmpty && Mentions.named([ada], in: "@Ada𠀀").isEmpty)
    }

    /// An agent named does not narrow the list: the others are still offered, and of the agents only those it is told.
    @Test func theListOffersTheOtherAgentsOnceOneIsNamedAndOnlyTheAgentsItIsTold() {
        func rows(_ text: String, agents: Set<String>?) -> [Mentions.Pick]? {
            let caret = NSRange(location: (text as NSString).length, length: 0)
            return Mentions.listing(in: text, selected: caret, picks: [claude], candidates: [bob, claude, codex], agents: agents, dismissed: nil)?.rows
        }
        #expect(rows("@Claude Code and @", agents: nil) == [bob, claude, codex])
        #expect(rows("@Claude Code and @", agents: [claude.id]) == [bob, claude])
        #expect(rows("@", agents: []) == [bob])
    }

    @Test func theCandidatesAreTheMembersButMeAndThoseWhoLeftAsListed() {
        let members = [
            Member(channelID: "c", kind: .known(.person), id: "fde_1", name: "Ada", left: false),
            Member(channelID: "c", kind: .known(.person), id: "fde_2", name: "Bob", left: false),
            Member(channelID: "c", kind: .known(.person), id: "fde_3", name: "Cy", left: true),
            Member(channelID: "c", kind: .known(.agent), id: "codex", name: "Codex CLI", left: false),
        ]
        #expect(Mentions.candidates(members, me: "fde_2") == [Mentions.Pick(id: "fde_1", name: "Ada"), Mentions.Pick(id: "codex", name: "Codex CLI", agent: true)])
    }
}

/// Who may name which agents in a thread, as a pure value: which the `@` list offers, and whether a mention adds one.
@Suite struct AgentReachTests {
    private static func reach(_ thread: AgentReach.Thread?) -> AgentReach {
        AgentReach(thread: thread, me: "me")
    }

    @Test func aNewThreadAndOnesOwnOfferEveryAgentAndTakeAnyNamed() {
        for thread in [nil, AgentReach.Thread(owner: "me"), AgentReach.Thread(owner: "me", agents: ["codex"])] {
            #expect(Self.reach(thread).listed == nil && Self.reach(thread).takes("claude-code", asksFirst: false))
        }
    }

    /// In a thread of someone else's whose agents only its owner directs, the list offers the agents that take part and no other.
    @Test func someoneElsesThreadOffersOnlyTheAgentsThatTakePart() {
        let reach = Self.reach(AgentReach.Thread(owner: "ada", agents: ["codex", "claude-code"]))
        #expect(reach.listed == ["codex", "claude-code"] && reach.takes("codex", asksFirst: false) && !reach.takes("antigravity", asksFirst: true))
    }

    /// With no agent in it, someone else's thread offers every agent, and takes none the person names: only its owner adds one.
    @Test func someoneElsesThreadWithNoAgentOffersEveryAgentAndTakesNone() {
        let reach = Self.reach(AgentReach.Thread(owner: "ada"))
        #expect(reach.listed == nil && !reach.takes("claude-code", asksFirst: true) && !reach.takes("codex", asksFirst: false))
    }

    /// Where the people who post direct a thread's agents, the list offers every agent, and one named is added only where it asks
    /// before it acts; one that takes part already is taken as it is.
    @Test func aThreadWhosePeopleDirectOffersEveryAgentAndTakesThoseThatAskFirst() {
        let reach = Self.reach(AgentReach.Thread(owner: "ada", agents: ["codex"], othersDirect: true))
        #expect(reach.listed == nil && reach.takes("claude-code", asksFirst: true) && !reach.takes("antigravity", asksFirst: false) && reach.takes("codex", asksFirst: false))
        #expect(Self.reach(AgentReach.Thread(owner: "ada", othersDirect: true)).takes("claude-code", asksFirst: true))
    }

    /// A thread's facts are read from the thread: every agent that takes part, the active one alone where the server lists no
    /// others, and who directs from the thread's own `direct`.
    @Test func aThreadsFactsAreItsOwnerItsAgentsAndWhoDirects() throws {
        func agent(_ id: String) -> ChannelThread.Agent {
            ChannelThread.Agent(id: id, forPerson: "ada", direct: .known(.participants), directEffective: .known(.owner))
        }
        func thread(direct: ChannelThread.Agent.Direct?, agent active: ChannelThread.Agent? = nil, agents: [ChannelThread.Agent]? = nil) -> ChannelThread {
            ChannelThread(
                id: "t", channelID: "c", title: "", visibility: .known(.channel), owner: "ada", participants: [], last: .init(seq: 1, author: "ada", text: "", at: Date()),
                lastReadSeq: nil, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: Date(), direct: direct.map { .known($0) }, agent: active, agents: agents
            )
        }
        #expect(AgentReach.Thread(thread(direct: .owner)) == AgentReach.Thread(owner: "ada"))
        #expect(AgentReach.Thread(thread(direct: .participants, agent: agent("codex"), agents: [agent("codex"), agent("claude-code")])) == AgentReach.Thread(owner: "ada", agents: ["codex", "claude-code"], othersDirect: true))
        #expect(AgentReach.Thread(thread(direct: nil, agent: agent("codex"))) == AgentReach.Thread(owner: "ada", agents: ["codex"], othersDirect: true))
    }
}

/// The composer of the thread pane over the store, in a window never ordered in: the `@` list through its field, what a send
/// names, what its placeholder says of who hears, and its toolbar. The list's box is a window of its own, which no test here opens: each says what it shows in its place
/// (``ComposerAgents/present``), and the keys act on what the list shows.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ComposerAgentsTests {
    typealias Bench = ChannelsViewTests.Bench

    /// The composer's toolbar holds `@`, `Aa`, Stop and Send, and no other button.
    @Test func theToolbarHoldsMentionFormatsStopAndSendAlone() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let composer = bench.view.pane.composer
        let buttons = composer.box.subviews.compactMap { $0 as? SailButton }
        #expect(buttons.count == 4 && Set(buttons.map(ObjectIdentifier.init)) == Set([composer.mention, composer.formats, composer.stop, composer.send].map(ObjectIdentifier.init)))
    }

    /// A plain first message names no one and no agent: the server attaches the channel's default itself.
    @Test func aPlainFirstMessageSendsNoMentionsAndNoAgent() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let composer = bench.view.pane.composer
        composer.text = "Ready to ship."
        composer.sendPressed()
        let start = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        let body = try object(start.request.body)
        #expect(body["mentions"] == nil && body["agent"] == nil && Set(body.keys) == ["client_id", "text"])
    }

    /// Two agents and a person named in a first message are sent in the order they stand, as the recorded new thread names its
    /// one (`wire-next/thread-created-agent`): `mentions`, and no `agent`.
    @Test func aFirstMessageNamingTwoAgentsSendsBothInTheOrderTheyStand() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane, composer = pane.composer
        pane.agents.present = { _ in }
        try #require(KeyHolder.isFirst(composer.field))
        var offered: [[String]] = []
        for name in ["Codex", "Bob", "Claude"] {
            Self.type("@", in: composer)
            offered.append(pane.agents.listing?.rows.map(\.name) ?? [])
            Self.type(name, in: composer)
            Self.key(Self.enter, in: composer)
        }
        #expect(offered == Array(repeating: ["Bob", "Claude Code", "Codex CLI", "Antigravity CLI"], count: 3), "an agent named narrowed the list")
        try #require(composer.text == "@Codex CLI @Bob @Claude Code ")
        composer.sendPressed()
        let start = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        let body = try object(start.request.body), recorded = try object(try Exchange("thread-created-agent", in: "wire-next").requestBody)
        #expect(body["mentions"] as? [String] == ["codex", ThreadPaneTests.bob, "claude-code"] && body["agent"] == nil)
        #expect(Set(body.keys).isSubset(of: Set(recorded.keys)), "a new thread sends a key the recorded one does not: \(body.keys.sorted())")
    }

    /// A new thread refused at once, sent again naming the same, is the same thread under its client id; naming another, it is
    /// another thread, under another.
    @Test func aRefusedNewThreadNamingOthersIsAnotherThread() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        let (sent, first) = try await ThreadPaneTests.startLaunch(bench)
        first.answer(try ThreadPaneTests.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        let pane = bench.view.pane, composer = pane.composer
        composer.sendPressed()
        let same = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(same.request.body == first.request.body && pane.starting?.sent == sent)
        same.answer(try ThreadPaneTests.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        pane.agents.present = { _ in }
        try #require(bench.window.makeFirstResponder(composer.field))
        composer.field.setSelectedRange(NSRange(location: 0, length: 0))
        Self.type("@Codex", in: composer)
        Self.key(Self.enter, in: composer)
        composer.sendPressed()
        let other = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        let body = try object(other.request.body)
        #expect(body["mentions"] as? [String] == ["codex"] && body["client_id"] as? String != sent.rawValue)
    }

    /// Who hears a plain message is said by the placeholder: in a thread whose agent the person directs, the agent by the name
    /// the channel's members give it; to one whose reply is a comment, the channel, as in a thread with no agent.
    @Test func aThreadsPlaceholderNamesItsAgentToWhoDirectsIt() async throws {
        let agents = (name: "channel-members-agents", folder: "wire-next")
        let directs = try Bench()
        try await ThreadPaneTests.launch(directs, as: ThreadPaneTests.ada, channel: ThreadPaneTests.agents, page: "channel-threads-ask", members: agents)
        try await ThreadPaneTests.open(directs, ThreadPaneTests.turn, thread: "thread-turn-open", messages: "thread-messages-turn", at: 9, ThreadPaneTests.turnOpen)
        #expect(directs.view.pane.composer.placeholder.stringValue == "Message Claude Code, or @ someone else")
        let comments = try Bench()
        try await ThreadPaneTests.launch(comments, as: ThreadPaneTests.bob, channel: ThreadPaneTests.agents, page: "channel-threads-ask", members: agents)
        try await ThreadPaneTests.open(comments, ThreadPaneTests.turn, thread: "thread-turn-open", messages: "thread-messages-turn", at: 9, ThreadPaneTests.turnOpen)
        #expect(comments.view.pane.composer.placeholder.stringValue == "Message # agents" && comments.view.pane.composerLine == ThreadWords.commentsOnly)
        let none = try Bench()
        try await ThreadPaneTests.launch(none, members: agents)
        try await ThreadPaneTests.open(none)
        #expect(none.view.pane.composer.placeholder.stringValue == "Message # app")
    }

    /// A new thread's placeholder says the channel's default agent answers, by the name the channel's members give it, as the
    /// channel's change, the one everyone in it is sent, sets it; with none, one the channel does not offer, or the channel's
    /// agents paused, it says what it said before.
    @Test func aNewThreadsPlaceholderSaysTheChannelsDefaultAgentAnswers() async throws {
        let bench = try Bench()
        let stream = try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let placeholder = bench.view.pane.composer.placeholder
        #expect(placeholder.stringValue == "Write the first message")
        func changed(_ id: Int, defaultAgent: String?, paused: Bool = false) throws -> [UInt8] {
            try Wire.frame("channel-changed", id: id) { data in
                var object = data["object"] as? [String: Any] ?? [:]
                for personal in ["unread", "read_up_to", "needs_you", "notifications", "pinned"] { object[personal] = nil }
                object["default_agent"] = defaultAgent
                object["agents_paused"] = paused
                data["object"] = object
            }
        }
        stream.write(try changed(21, defaultAgent: "codex"))
        await bench.until { bench.store.me?.channels.first?.defaultAgent == "codex" }
        #expect(placeholder.stringValue == "Message # app. Codex CLI answers, or @ someone else")
        stream.write(try changed(24, defaultAgent: "codex", paused: true))
        await bench.until { bench.store.me?.channels.first?.agentsPaused == true }
        #expect(placeholder.stringValue == "Write the first message")
        stream.write(try changed(25, defaultAgent: "gone"))
        await bench.until { bench.store.me?.channels.first?.defaultAgent == "gone" }
        #expect(placeholder.stringValue == "Write the first message")
        stream.write(try changed(26, defaultAgent: nil))
        await bench.until { bench.store.me?.channels.first?.defaultAgent == nil }
        #expect(placeholder.stringValue == "Write the first message")
    }

    /// A thread no agent takes part in, of a channel with no default agent, tells no one who answers: its owner, whose `@`
    /// brings an agent in, is told so by the placeholder; not where the channel offers no agent, has a default agent or has its
    /// agents paused, and not someone whose mention would add none.
    @Test(arguments: [true, false]) func aThreadNobodyAnswersSaysAnAtBringsAnAgentIn(owner: Bool) async throws {
        let bench = try Bench()
        let stream = try await ThreadPaneTests.launch(bench, as: owner ? ThreadPaneTests.ada : ThreadPaneTests.bob, members: ("channel-members-agents", "wire-next"))
        try await ThreadPaneTests.open(bench)
        let placeholder = bench.view.pane.composer.placeholder
        try #require(bench.store.thread?.agent == nil && bench.store.thread?.owner == ThreadPaneTests.ada)
        #expect(placeholder.stringValue == (owner ? "Message # app, or @ an agent to bring one in" : "Message # app"))
        func changed(_ id: Int, defaultAgent: String?, paused: Bool = false) throws -> [UInt8] {
            try Wire.frame("channel-changed", id: id) { data in
                var object = data["object"] as? [String: Any] ?? [:]
                for personal in ["unread", "read_up_to", "needs_you", "notifications", "pinned"] { object[personal] = nil }
                (object["default_agent"], object["agents_paused"]) = (defaultAgent, paused)
                data["object"] = object
            }
        }
        stream.write(try changed(21, defaultAgent: "codex"))
        await bench.until { bench.store.me?.channels.first?.defaultAgent == "codex" }
        #expect(placeholder.stringValue == "Message # app")
        stream.write(try changed(22, defaultAgent: nil, paused: true))
        await bench.until { bench.store.me?.channels.first?.agentsPaused == true }
        #expect(placeholder.stringValue == "Message # app")
        stream.write(try changed(23, defaultAgent: nil))
        await bench.until { bench.store.me?.channels.first?.agentsPaused == false }
        #expect(placeholder.stringValue == (owner ? "Message # app, or @ an agent to bring one in" : "Message # app"))
    }

    /// A channel that offers no agent says nothing of bringing one in.
    @Test func aThreadOfAChannelWithNoAgentSaysOnlyItsChannel() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada)
        try await ThreadPaneTests.open(bench)
        #expect(bench.view.pane.composer.placeholder.stringValue == "Message # app")
    }

    /// Bob in Ada's thread with no agent: his pick of Ada is named, and nothing brings an agent in.
    @Test func someoneElsesThreadNamesThePeoplePickedAndNoAgent() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane, composer = pane.composer
        composer.window?.makeFirstResponder(nil)
        composer.text = "Look, @Ad"
        pane.agents.pick(Mentions.Pick(id: ThreadPaneTests.ada, name: "Ada Lovelace"), replacing: NSRange(location: 6, length: 3))
        #expect(composer.text == "Look, @Ada Lovelace " && pane.mentioned[Wire.thread]?.map(\.id) == [ThreadPaneTests.ada])
        composer.text += "and @Ada Lovelace again"
        composer.sendPressed()
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada])
        #expect(try object(post.request.body)["text"] as? String == "Look, <@\(ThreadPaneTests.ada)> and <@\(ThreadPaneTests.ada)> again", "each standing mention is sent as its member's id")
        #expect(bench.store.pending.first?.mentions == [ThreadPaneTests.ada] && pane.mentioned[Wire.thread] == nil && pane.agents.picks.isEmpty)
    }

    /// Bob in Ada's thread with no agent may name one, and the line above the composer says why it is not added, in the server's
    /// words, for as long as the agent stands in his words; what he sends still names it, a comment.
    @Test func anAgentNamedInSomeoneElsesThreadIsSaidNotAddedWhileItStands() async throws {
        let (bench, pane) = try await Self.writing()
        let composer = pane.composer
        #expect(pane.composerLine.isEmpty)
        Self.type("@Ada", in: composer)
        Self.key(Self.enter, in: composer)
        #expect(pane.composerLine.isEmpty, "a person named said an agent is not added")
        Self.type("ask @Claude", in: composer)
        Self.key(Self.enter, in: composer)
        #expect(pane.composerLine == ThreadWords.ownerAddsAgents)
        composer.field.deleteBackward(nil)
        composer.field.deleteBackward(nil)
        #expect(pane.composerLine.isEmpty, "the line stayed after the agent's name was cut: \(composer.text)")
        Self.type("e ", in: composer)
        try #require(pane.composerLine == ThreadWords.ownerAddsAgents)
        composer.sendPressed()
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada, "claude-code"])
        #expect(pane.composerLine.isEmpty, "the line stayed over the emptied composer")
    }

    /// A pick whose name is deleted from the text before Send is not named.
    @Test func aPickDeletedFromTheTextIsNotNamed() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane, composer = pane.composer
        composer.window?.makeFirstResponder(nil)
        composer.text = "@"
        pane.agents.pick(Mentions.Pick(id: ThreadPaneTests.ada, name: "Ada Lovelace"), replacing: NSRange(location: 0, length: 1))
        composer.text = "Never mind."
        composer.sendPressed()
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] == nil)
    }

    /// A mention stands in the medium weight, and the letters around it in the body's.
    @Test func aMentionStandsInTheMediumWeight() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane, composer = pane.composer
        composer.window?.makeFirstResponder(nil)
        composer.text = "hi @"
        pane.agents.pick(Mentions.Pick(id: ThreadPaneTests.ada, name: "Ada Lovelace"), replacing: NSRange(location: 3, length: 1))
        let storage = try #require(composer.field.textStorage)
        let font = { (index: Int) in storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont }
        let (medium, body) = (NSFont.interface(.body.weighted(.medium)), NSFont.interface(.body))
        #expect(font(0) == body && font(3) == medium && font(15) == medium && font(16) == body)
        composer.text = "hi @Ada Lovelacex"
        #expect(font(3) == body && font(16) == body)
    }
}

extension ComposerAgentsTests {
    /// `text` typed into the composer's field at its caret, as a person's keys put it.
    static func type(_ text: String, in composer: ComposerView) {
        composer.field.insertText(text, replacementRange: composer.field.selectedRange())
    }

    /// A key of the composer's field, by the command AppKit makes of it.
    static func key(_ command: Selector, in composer: ComposerView) {
        composer.field.doCommand(by: command)
    }

    static let down = #selector(NSResponder.moveDown(_:)), up = #selector(NSResponder.moveUp(_:)), enter = #selector(NSResponder.insertNewline(_:))
    static let tab = #selector(NSResponder.insertTab(_:)), escape = #selector(NSResponder.cancelOperation(_:))

    /// Bob in Ada's thread of the agents' members, the composer's field holding the keys, the `@` list told to show nothing.
    static func writing() async throws -> (Bench, ThreadPane) {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane
        pane.agents.present = { _ in }
        try #require(bench.window.makeFirstResponder(pane.composer.field))
        return (bench, pane)
    }

    /// Through the composer's field: `@` lists the channel's members but the person, the keys on the first; ↓ and ↑ move round
    /// them; what is typed narrows them; Return picks the row the keys are on, a space after it, and lists nothing more, Tab too;
    /// Escape closes the list, which stays closed as the caret moves and comes back as the text changes; Return with no list sends,
    /// naming those picked.
    @Test func theListsKeysThroughTheComposersField() async throws {
        let (bench, pane) = try await Self.writing()
        let composer = pane.composer, agents = pane.agents
        var shown: [[String]?] = []
        agents.present = { shown.append($0?.rows.map(\.name)) }
        let all = ["Ada Lovelace", "Claude Code", "Codex CLI", "Antigravity CLI"]
        Self.type("@", in: composer)
        #expect(agents.listing?.rows.map(\.name) == all && agents.listing?.highlighted == 0 && shown == [all])
        Self.key(Self.down, in: composer)
        Self.key(Self.down, in: composer)
        #expect(agents.listing?.highlighted == 2 && composer.text == "@")
        for _ in 0 ..< 3 {
            Self.key(Self.up, in: composer)
        }
        #expect(agents.listing?.highlighted == 3, "↑ from the first goes round to the last")
        Self.key(Self.down, in: composer)
        #expect(agents.listing?.highlighted == 0, "↓ from the last goes round to the first")
        Self.type("Ad", in: composer)
        #expect(agents.listing?.rows.map(\.name) == ["Ada Lovelace"] && agents.listing?.highlighted == 0)
        Self.key(Self.enter, in: composer)
        #expect(composer.text == "@Ada Lovelace " && agents.listing == nil && shown.last == .some(nil) && agents.picks.map(\.id) == [ThreadPaneTests.ada])
        #expect(bench.store.pending.isEmpty, "the Return that picked sent")
        Self.type("and @Cla", in: composer)
        #expect(agents.listing?.rows.map(\.name) == ["Claude Code"])
        Self.key(Self.tab, in: composer)
        #expect(composer.text == "@Ada Lovelace and @Claude Code " && agents.listing == nil && agents.picks.map(\.id) == [ThreadPaneTests.ada, "claude-code"])
        Self.type("@", in: composer)
        try #require(agents.listing != nil)
        Self.key(Self.escape, in: composer)
        #expect(agents.listing == nil && composer.text == "@Ada Lovelace and @Claude Code @")
        composer.field.moveLeft(nil)
        composer.field.moveRight(nil)
        #expect(agents.listing == nil, "the list Escape closed came back as the caret moved")
        Self.type("A", in: composer)
        #expect(agents.listing?.rows.map(\.name) == ["Ada Lovelace", "Claude Code", "Antigravity CLI"], "the text changed, the list is back, every name that holds what is typed offered")
        Self.key(Self.escape, in: composer)
        Self.key(Self.enter, in: composer)
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada, "claude-code"])
    }

    /// What is composed is kept as its Markdown and comes back styled: styles and a list made in a thread, another thread chosen
    /// and this one again, the composer shows them as they were, a mention under a style still in the medium weight; the draft
    /// holds the mention as its name and its pick, and Send posts the Markdown with the mention as its member's id (WIRE.md
    /// section 4s, K1h) and names whom the words mention.
    @Test func aStyledDraftComesBackStyledAndIsSentAsMarkdown() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next")) {
            $0["threads"] = [try? ChannelsViewTests.row(Wire.thread, "Launch checklist", activity: 7), try? ChannelsViewTests.row("t-other", "Other", activity: 3)].compactMap(\.self)
        }
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane, composer = pane.composer, field = composer.field
        pane.agents.present = { _ in }
        try #require(bench.window.makeFirstResponder(field))
        Self.type("@Ad", in: composer)
        Self.key(Self.enter, in: composer)
        try await ComposerFieldTests.type("see **this**", in: composer)
        try #require(field.string == "@Ada Lovelace see this", "\(field.string)")
        field.setSelectedRange(NSRange(location: 0, length: 13))
        composer.format(.italic)
        composer.format(.bulletedList)
        let lines = [ComposedText.Line(.bullet, [ComposedText.Span("@Ada Lovelace", emphasis: true), ComposedText.Span(" see "), ComposedText.Span("this", strong: true)])]
        let markdown = "- *@Ada Lovelace* see **this**"
        #expect(field.composed.lines == lines && pane.drafts[Wire.thread] == markdown)
        bench.view.channelsPanel.choose("t-other")
        _ = try await bench.asked("GET /v1/threads/t-other")
        #expect(field.composed.lines == [ComposedText.Line(.paragraph)] && pane.drafts[Wire.thread] == markdown)
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(field.composed.lines == lines && field.string == "@Ada Lovelace see this" && pane.agents.picks.map(\.id) == [ThreadPaneTests.ada])
        let mention = try #require(field.textStorage?.attribute(.font, at: 1, effectiveRange: nil) as? NSFont)
        #expect(mention == NSFont.interface(.body.weighted(.medium)).stressed(strong: false, emphasis: true), "the mention is not in the medium weight: \(mention)")
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 8))
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 8))
        await bench.until { bench.store.writable }
        composer.sendPressed()
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["text"] as? String == "- *<@\(ThreadPaneTests.ada)>* see **this**" && object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada])
        #expect(composer.text.isEmpty && field.composed.lines == [ComposedText.Line(.paragraph)] && pane.mentioned[Wire.thread] == nil)
    }

    /// A draft's picks come back with it: picked in a thread, another thread chosen and this one again, the composer holds the
    /// words and whom they name, and Send names them.
    @Test func aThreadsDraftKeepsItsPicks() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next")) {
            $0["threads"] = [try? ChannelsViewTests.row(Wire.thread, "Launch checklist", activity: 7), try? ChannelsViewTests.row("t-other", "Other", activity: 3)].compactMap(\.self)
        }
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane, composer = pane.composer
        pane.agents.present = { _ in }
        try #require(bench.window.makeFirstResponder(composer.field))
        Self.type("Look, @Ad", in: composer)
        Self.key(Self.enter, in: composer)
        try #require(composer.text == "Look, @Ada Lovelace " && pane.agents.picks.map(\.id) == [ThreadPaneTests.ada])
        bench.view.channelsPanel.choose("t-other")
        _ = try await bench.asked("GET /v1/threads/t-other")
        #expect(pane.agents.picks.isEmpty && composer.text.isEmpty)
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(composer.text == "Look, @Ada Lovelace " && pane.agents.picks.map(\.id) == [ThreadPaneTests.ada])
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 8))
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 8))
        await bench.until { bench.store.writable }
        composer.sendPressed()
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada])
    }

    /// A new thread's draft keeps its picks too: a thread chosen meanwhile, New Thread again holds the words and whom they name.
    @Test func aNewThreadsDraftKeepsItsPicks() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane, composer = pane.composer
        pane.agents.present = { _ in }
        try #require(pane.showing == .composing(channel: Wire.channel, sent: nil) && KeyHolder.isFirst(composer.field))
        Self.type("@Codex", in: composer)
        Self.key(Self.enter, in: composer)
        try #require(composer.text == "@Codex CLI " && pane.agents.picks.map(\.id) == ["codex"])
        bench.view.channelsPanel.choose(Wire.thread)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        #expect(pane.agents.picks.isEmpty)
        bench.view.channelsPanel.onNewThread()
        #expect(composer.text == "@Codex CLI " && pane.agents.picks.map(\.id) == ["codex"])
        Self.type("look", in: composer)
        composer.sendPressed()
        let start = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(try object(start.request.body)["mentions"] as? [String] == ["codex"])
    }

    /// A refused new thread written again from its row names whom it was sent naming, never the channel's draft's picks: Ada named,
    /// refused; Codex added and sent as another new thread, refused too; another thread chosen and that row again, Send asks
    /// again under its own client id, naming both.
    @Test func aRefusedNewThreadFromItsRowNamesWhomItWasSentNaming() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane, composer = pane.composer
        pane.agents.present = { _ in }
        Self.type("@Ad", in: composer)
        Self.key(Self.enter, in: composer)
        Self.type("hi", in: composer)
        composer.sendPressed()
        try await bench.asked("POST /v1/channels/\(Wire.channel)/threads").answer(try ThreadPaneTests.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        try #require(bench.window.makeFirstResponder(composer.field))
        Self.type(" @Codex", in: composer)
        Self.key(Self.enter, in: composer)
        try #require(composer.text == "@Ada Lovelace hi @Codex CLI ")
        composer.sendPressed()
        let first = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        let sent = try #require(pane.starting?.sent)
        #expect(try object(first.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada, "codex"])
        first.answer(try ThreadPaneTests.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first { $0.clientID == sent }?.failed != nil }
        bench.view.channelsPanel.choose(Wire.thread)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        bench.view.channelsPanel.choose(sent.rawValue)
        #expect(pane.showing == .composing(channel: Wire.channel, sent: sent) && pane.agents.picks.map(\.id) == [ThreadPaneTests.ada, "codex"])
        composer.sendPressed()
        let again = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(try again.request.body == first.request.body && object(again.request.body)["client_id"] as? String == sent.rawValue)
    }
}

private func object(_ data: Data?) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any] ?? [:]
}
