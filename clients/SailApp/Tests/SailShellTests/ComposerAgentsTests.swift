import AppKit
import Foundation
import SailAPI
import SailChat
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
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

    @Test func picksAreNamedOnceInTheOrderTheyFirstStand() {
        let text = "@Claude Code and @Bob, then @Ada and @Bob again"
        #expect(Mentions.named([ada, bob, claude], in: text).map(\.id) == [claude.id, bob.id, ada.id])
    }

    @Test func aLongerNameStandingIsTheLongersAloneAndTwoOfOneNameStandTogether() {
        #expect(Mentions.named([ada, lovelace], in: "@Ada Lovelace").map(\.id) == [lovelace.id])
        #expect(Mentions.named([ada, lovelace], in: "@Ada Lovelace and @Ada").map(\.id) == [lovelace.id, ada.id])
        #expect(Mentions.named([bob, otherBob], in: "@Bob").map(\.id) == [bob.id, otherBob.id])
    }

    @Test func onlyTheFirstAgentStandingIsNamed() {
        #expect(Mentions.named([codex, claude, bob], in: "@Claude Code @Bob @Codex CLI").map(\.id) == [claude.id, bob.id])
    }

    @Test func aRightToLeftNameStandsAsAnyOther() {
        let text = "مرحبا @أحمد، شكرا"
        #expect(Mentions.named([arabic], in: text).map(\.id) == [arabic.id])
        #expect(Mentions.standing([arabic], in: text).map(\.range) == [NSRange(location: 6, length: 5)])
    }

    @Test func aSendNamesAtMostTwentyAndTheAgentItBringsAfterThem() {
        let people = (1 ... 21).map { Mentions.Pick(id: "fde_p\($0)", name: "P\($0)") }
        let text = people.map(\.token).joined(separator: " ")
        #expect(Mentions.sent(people, in: text, bringing: nil) == people.prefix(20).map(\.id))
        #expect(Mentions.sent(people, in: text, bringing: claude.id) == people.prefix(19).map(\.id) + [claude.id])
        #expect(Mentions.sent([bob], in: "@Bob hi", bringing: claude.id) == [bob.id, claude.id])
        #expect(Mentions.sent([claude, bob], in: "@Claude Code @Bob", bringing: claude.id) == [claude.id, bob.id])
        #expect(Mentions.sent([bob], in: "hi", bringing: nil) == [])
    }

    @Test func theListFiltersByNameAndAnAgentsIdAndOffersOnlyTheAgentsItMay() {
        let candidates = [lovelace, bob, claude, codex]
        #expect(Mentions.listed(candidates, typed: "", named: [], room: 20, agents: nil).rows == candidates)
        #expect(Mentions.listed(candidates, typed: "LOVE", named: [], room: 20, agents: nil).rows == [lovelace])
        #expect(Mentions.listed([arabic, bob], typed: "أح", named: [], room: 20, agents: nil).rows == [arabic])
        #expect(Mentions.listed(candidates, typed: "clau", named: [], room: 20, agents: nil).rows == [claude])
        #expect(Mentions.listed(candidates, typed: "codex", named: [], room: 20, agents: [claude.id]).rows.isEmpty)
        #expect(Mentions.listed(candidates, typed: "", named: [], room: 20, agents: [claude.id]).rows == [lovelace, bob, claude])
    }

    @Test func aFullListOffersOnlyThoseAlreadyNamedAndSaysWhy() {
        let listed = Mentions.listed([lovelace, bob, claude], typed: "", named: [bob], room: 1, agents: nil)
        #expect(listed.rows == [bob] && listed.full)
        #expect(!Mentions.listed([lovelace, bob], typed: "", named: [bob], room: 2, agents: nil).full)
    }

    /// A pick made is not listed again: with the caret past the space after it nothing is listed, so Return sends, though a longer
    /// name holds it; what follows `@` that begins with a space lists nothing; a name typed with a space, not picked, is still
    /// listed; the keys start on the first row, and an `@` whose list Escape closed is not listed.
    @Test func aPickMadeIsNotListedAgainAndASpaceListsNothing() {
        let sam = Mentions.Pick(id: "fde_6", name: "Sam"), samLee = Mentions.Pick(id: "fde_7", name: "Sam Lee")
        func listing(_ text: String, picks: [Mentions.Pick] = [], dismissed: Int? = nil) -> Mentions.Listing? {
            let caret = NSRange(location: (text as NSString).length, length: 0)
            return Mentions.listing(in: text, selected: caret, picks: picks, candidates: [sam, samLee, bob], brings: nil, threadAgent: nil, dismissed: dismissed)
        }
        #expect(listing("@Sam") == Mentions.Listing(rows: [sam, samLee], full: false, replacing: NSRange(location: 0, length: 4), highlighted: 0))
        #expect(listing("hi @Sam ", picks: [sam]) == nil && listing("hi @Sam L", picks: [sam]) == nil)
        #expect(listing("@Sam", picks: [sam])?.rows == [sam, samLee], "against its end, the pick may still be swapped")
        #expect(listing("@Sam L")?.rows == [samLee] && listing("@Sam ")?.rows == [samLee])
        #expect(listing("@ ") == nil && listing("@ Sam") == nil && listing("hi @ ") == nil)
        #expect(listing("@Sa", dismissed: 0) == nil && listing("@Sa", dismissed: 1)?.rows == [sam, samLee])
        #expect(Mentions.listing(in: "@Sa", selected: NSRange(location: 1, length: 2), picks: [], candidates: [sam], brings: nil, threadAgent: nil, dismissed: nil) == nil)
    }

    /// An emoji against a mention is a boundary, before it or after it, as any other symbol: the mention stands and is named; a
    /// letter outside the first plane is not.
    @Test func anEmojiAgainstAMentionIsABoundary() {
        #expect(Mentions.named([ada], in: "@Ada🎉").map(\.id) == [ada.id] && Mentions.named([ada], in: "👍@Ada").map(\.id) == [ada.id])
        #expect(Mentions.named([ada], in: "👍🏽@Ada, 🚀").map(\.id) == [ada.id] && Mentions.standing([ada], in: "🎉@Ada").map(\.range) == [NSRange(location: 2, length: 4)])
        #expect(Mentions.typing(in: "🎉@Ad", caret: 5)?.typed == "Ad")
        #expect(Mentions.named([ada], in: "𠀀@Ada").isEmpty && Mentions.named([ada], in: "@Ada𠀀").isEmpty)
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

/// The agent chip's facts as a pure value: who may add an agent, which one it says, the channel's default and the person's choice.
@Suite struct AgentChoiceTests {
    private static let agents = [AgentChoice.Agent(id: "claude-code", name: "Claude Code"), AgentChoice.Agent(id: "codex", name: "Codex CLI")]
    private static let mine = AgentChoice.Thread(owner: "me", ownerName: "Ada", agent: nil, othersDirect: false)

    private static func of(_ agents: [AgentChoice.Agent]? = agents, thread: AgentChoice.Thread? = nil, remembered: AgentChoice.Remembered = .unset, mentioned: String? = nil) -> AgentChoice? {
        AgentChoice.of(agents: agents, thread: thread, me: "me", remembered: remembered, mentioned: mentioned)
    }

    @Test func nothingIsSaidWhileTheMembersAreNotRead() {
        #expect(Self.of(nil) == nil)
    }

    @Test func aNewThreadBringsTheFirstAgentUntilThePersonChooses() {
        #expect(Self.of() == AgentChoice(says: "Claude Code", tip: nil, agents: Self.agents, brings: "claude-code"))
        #expect(Self.of(thread: Self.mine) == AgentChoice(says: "Claude Code", tip: nil, agents: Self.agents, brings: "claude-code"))
    }

    @Test func theRememberedChoiceIsTheDefaultWhileTheChannelOffersIt() {
        #expect(Self.of(remembered: .agent("codex"))?.brings == "codex" && Self.of(remembered: .agent("codex"))?.says == "Codex CLI")
        #expect(Self.of(remembered: .agent("antigravity"))?.brings == "claude-code")
        #expect(Self.of(remembered: .none) == AgentChoice(says: AgentChoice.noAgent, tip: nil, agents: Self.agents, brings: nil))
        #expect(Self.of(remembered: .none)?.chooses == true)
    }

    @Test func aMentionedAgentIsTheOneBroughtWhereThePersonMayAddOne() {
        #expect(Self.of(remembered: .none, mentioned: "codex")?.brings == "codex")
        #expect(Self.of(mentioned: "antigravity")?.brings == "claude-code")
        let other = AgentChoice.Thread(owner: "ada", ownerName: "Ada", agent: nil, othersDirect: false)
        #expect(Self.of(thread: other, mentioned: "codex")?.brings == nil)
    }

    @Test func someoneElsesThreadOffersNoAgentAndSaysWhy() {
        let other = AgentChoice.Thread(owner: "ada", ownerName: "Ada", agent: nil, othersDirect: true)
        #expect(Self.of(thread: other) == AgentChoice(says: AgentChoice.noAgent, tip: AgentChoice.notOwner, agents: [], brings: nil))
        #expect(Self.of(thread: other)?.chooses == false)
    }

    @Test func aChannelThatOffersNoAgentsSaysSo() {
        #expect(Self.of([]) == AgentChoice(says: AgentChoice.noAgent, tip: AgentChoice.noneOffered, agents: [], brings: nil))
    }

    @Test func aThreadsAgentIsSaidWithWhoDirectsItAndBringsNothingMore() {
        func joined(owner: String, othersDirect: Bool, agent: String = "codex") -> AgentChoice? {
            Self.of(thread: AgentChoice.Thread(owner: owner, ownerName: "Ada", agent: agent, othersDirect: othersDirect), mentioned: "claude-code")
        }
        #expect(joined(owner: "me", othersDirect: false) == AgentChoice(says: "Codex CLI", tip: AgentChoice.youDirect, agents: [], brings: nil))
        #expect(joined(owner: "ada", othersDirect: false) == AgentChoice(says: "Codex CLI", tip: "Only Ada directs this agent", agents: [], brings: nil))
        #expect(joined(owner: "ada", othersDirect: true)?.tip == AgentChoice.othersDirect)
        #expect(joined(owner: "me", othersDirect: false, agent: "antigravity")?.says == "antigravity")
    }

    @Test func aChoiceIsKeptForItsPersonAndChannelOnThisMac() throws {
        let suite = "sail.tests.agents.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AgentMemory(defaults: defaults)
        let here = AgentMemory.key(server: "s", person: "p", channel: "c"), there = AgentMemory.key(server: "s", person: "p", channel: "d")
        #expect(memory.remembered(here) == .unset)
        memory.keep("codex", under: here)
        #expect(memory.remembered(here) == .agent("codex") && memory.remembered(there) == .unset)
        memory.keep(nil, under: here)
        #expect(memory.remembered(here) == .none)
        #expect(here != AgentMemory.key(server: "s", person: "q", channel: "c") && here != AgentMemory.key(server: "t", person: "p", channel: "c"))
    }
}

/// The composer of the thread pane over the store, in a window never ordered in: its agent chip, the `@` list through its field and
/// what a send names. The list's box is a window of its own, which no test here opens: each says what it shows in its place
/// (``ComposerAgents/present``), and the keys act on what the list shows.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ComposerAgentsTests {
    typealias Bench = ChannelsViewTests.Bench

    private static func memory() throws -> (AgentMemory, () -> Void) {
        let suite = "sail.tests.agents.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (AgentMemory(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
    }

    @Test func aNewThreadBringsInTheChannelsFirstAgentByItsMention() async throws {
        let bench = try Bench()
        let (memory, forget) = try Self.memory()
        defer { forget() }
        bench.view.pane.agents.memory = memory
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let composer = bench.view.pane.composer
        #expect(!composer.agent.isHidden && composer.agent.title == "Claude Code" && composer.agent.isEnabled && composer.agent.why == nil)
        composer.text = "Take a look at the failing test."
        composer.sendPressed()
        let start = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(try object(start.request.body)["mentions"] as? [String] == ["claude-code"])
    }

    @Test func noAgentChosenForTheChannelSendsNoMentions() async throws {
        let bench = try Bench()
        let (memory, forget) = try Self.memory()
        defer { forget() }
        bench.view.pane.agents.memory = memory
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        let me = try #require(bench.store.me)
        memory.keep(nil, under: AgentMemory.key(server: me.server.id, person: me.person.id, channel: Wire.channel))
        bench.view.channelsPanel.onNewThread()
        let composer = bench.view.pane.composer
        #expect(composer.agent.title == "No agent" && composer.agent.isEnabled)
        composer.text = "Ready to ship."
        composer.sendPressed()
        let start = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(try object(start.request.body)["mentions"] == nil)
    }

    /// A new thread refused at once, sent again naming the same, is the same thread under its client id; naming another (No Agent
    /// chosen since), it is another thread, under another.
    @Test func aRefusedNewThreadNamingOthersIsAnotherThread() async throws {
        let bench = try Bench()
        let (memory, forget) = try Self.memory()
        defer { forget() }
        bench.view.pane.agents.memory = memory
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada, members: ("channel-members-agents", "wire-next"))
        let (sent, first) = try await ThreadPaneTests.startLaunch(bench)
        first.answer(try ThreadPaneTests.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        bench.view.pane.composer.sendPressed()
        let same = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(same.request.body == first.request.body && bench.view.pane.starting?.sent == sent)
        let me = try #require(bench.store.me)
        memory.keep(nil, under: AgentMemory.key(server: me.server.id, person: me.person.id, channel: Wire.channel))
        same.answer(try ThreadPaneTests.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        #expect(bench.view.pane.composer.agent.title == "No agent")
        bench.view.pane.composer.sendPressed()
        let other = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        let body = try object(other.request.body)
        #expect(body["mentions"] == nil && body["client_id"] as? String != sent.rawValue && bench.store.pending.map(\.mentions) == [[]])
    }

    @Test func aChannelWithNoAgentsSaysSoAndSendsNone() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: ThreadPaneTests.ada)
        bench.view.channelsPanel.onNewThread()
        let composer = bench.view.pane.composer
        #expect(composer.agent.title == "No agent" && !composer.agent.isEnabled && composer.agent.why == AgentChoice.noneOffered)
    }

    /// Bob in Ada's thread with no agent: No Agent, why on hover; his pick of Ada is named, and nothing brings an agent in.
    @Test func someoneElsesThreadNamesThePeoplePickedAndNoAgent() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        try await ThreadPaneTests.open(bench)
        let pane = bench.view.pane, composer = pane.composer
        #expect(composer.agent.title == "No agent" && !composer.agent.isEnabled && composer.agent.why == AgentChoice.notOwner)
        composer.window?.makeFirstResponder(nil)
        composer.text = "Look, @Ad"
        pane.agents.pick(Mentions.Pick(id: ThreadPaneTests.ada, name: "Ada Lovelace"), replacing: NSRange(location: 6, length: 3))
        #expect(composer.text == "Look, @Ada Lovelace " && pane.mentioned[Wire.thread]?.map(\.id) == [ThreadPaneTests.ada])
        composer.text += "and @Ada Lovelace again"
        composer.sendPressed()
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada])
        #expect(bench.store.pending.first?.mentions == [ThreadPaneTests.ada] && pane.mentioned[Wire.thread] == nil && pane.agents.picks.isEmpty)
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
        #expect(agents.listing?.rows.map(\.name) == ["Ada Lovelace", "Claude Code"], "the text changed, the list is back, only the agent named offered")
        Self.key(Self.escape, in: composer)
        Self.key(Self.enter, in: composer)
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada, "claude-code"])
    }

    /// What is composed is kept as its Markdown and comes back styled: styles and a list made in a thread, another thread chosen
    /// and this one again, the composer shows them as they were, a mention under a style still in the medium weight; Send posts
    /// the Markdown and names whom the words mention.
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
        #expect(try object(post.request.body)["text"] as? String == markdown && object(post.request.body)["mentions"] as? [String] == [ThreadPaneTests.ada])
        #expect(composer.text.isEmpty && field.composed.lines == [ComposedText.Line(.paragraph)])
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
        let (memory, forget) = try Self.memory()
        defer { forget() }
        bench.view.pane.agents.memory = memory
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        let me = try #require(bench.store.me)
        memory.keep(nil, under: AgentMemory.key(server: me.server.id, person: me.person.id, channel: Wire.channel))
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
        let (memory, forget) = try Self.memory()
        defer { forget() }
        bench.view.pane.agents.memory = memory
        try await ThreadPaneTests.launch(bench, members: ("channel-members-agents", "wire-next"))
        let me = try #require(bench.store.me)
        memory.keep(nil, under: AgentMemory.key(server: me.server.id, person: me.person.id, channel: Wire.channel))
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
