import Foundation
import SailAPI
import SailDesign
import SailSession
@testable import SailShell
import Testing

/// Home's side panel's model alone, with no window and no store: each channel's row and its threads nested under it while it shows
/// open, as many as the person asked for and Show N more, the notes in place of rows, which channels show open and how that is kept,
/// what a click, the arrow keys, a note and a row's menu do, and which folded channels carry the needs-you dot.
@MainActor
@Suite struct ChannelsPanelModelTests {
    static let app = "c-app", web = "c-web"

    static let entries: [SidebarEntry] = [
        .channel(SidebarChannel(id: app, name: "app", unread: true, agentsPaused: false)),
        .channel(SidebarChannel(id: web, name: "web", unread: false, agentsPaused: false)),
    ]

    static func thread(_ id: String, new: Bool = false) -> ThreadRowFacts {
        ThreadRowFacts(key: .thread(id), row: TwoLineRow(title: "Thread \(id)", time: "", detail: "", new: new, keepsGlyphSlot: true))
    }

    static func rows(_ count: Int, more: Bool = false, failed: SailError? = nil) -> ChannelThreads {
        .rows((1 ... max(count, 1)).prefix(count).map { thread("t\($0)") }, more: more, failed: failed)
    }

    /// A model kept in a defaults domain of its own, and what it told.
    final class Told {
        var chosen: [String] = [], opened: [ThreadRowFacts.Key] = [], more: [String] = [], again: [ChannelsPanelModel.Note.Press] = [], listed = 0
    }

    static func model(_ defaults: UserDefaults = Support.defaults()) -> (ChannelsPanelModel, Told) {
        let model = ChannelsPanelModel(defaults: defaults), told = Told()
        model.onChoose = { told.chosen.append($0) }
        model.onOpen = { key, _ in told.opened.append(key) }
        model.onMore = { told.more.append($0) }
        model.onAgain = { told.again.append($0) }
        model.onOpened = { told.listed += 1 }
        return (model, told)
    }

    /// The chosen channel shows open at first, its threads under it newest first; another shows closed; the keys walk channels and
    /// threads, and stand on the chosen channel until a thread is open.
    @Test func theChosenChannelShowsItsThreadsUnderIt() {
        let (model, told) = Self.model()
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(2), Self.web: Self.rows(1)])
        #expect(model.lines.map(\.id) == [Self.app, "t1", "t2", Self.web])
        #expect(model.opened == [Self.app] && told.listed == 1 && model.walked == [Self.app, "t1", "t2", Self.web] && model.keyed == Self.app)
        #expect(model.said(of: Self.app) == ["Thread t1", "Thread t2"] && model.said(of: Self.web).isEmpty)
        model.show(open: "t2")
        #expect(model.keyed == "t2" && model.open == "t2" && told.listed == 1)
        model.choose("t1")
        model.choose(Self.web)
        #expect(told.opened == [.thread("t1")] && told.chosen == [Self.web])
    }

    /// No more than ``ChannelsPanelModel/cap`` threads show at first, then Show more: pressed, more of those held show without a
    /// read; once all held show and the server has older ones, it reads them; with none left, Show more goes.
    @Test func showMoreShowsWhatIsHeldThenReadsOlder() throws {
        let (model, told) = Self.model()
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(7, more: true)])
        #expect(model.said(of: Self.app) == ["Thread t1", "Thread t2", "Thread t3", "Thread t4", "Thread t5", PanelWords.showMore])
        model.press(try #require(model.note(Self.app)))
        #expect(model.said(of: Self.app).count == 8 && told.more == [Self.app], "seven held of ten wanted, and older ones left: a read")
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(9, more: false)])
        #expect(model.said(of: Self.app) == (1 ... 9).map { "Thread t\($0)" })
        let (fewer, none) = Self.model()
        fewer.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(7)])
        fewer.press(try #require(fewer.note(Self.app)))
        #expect(fewer.said(of: Self.app).count == 7 && none.more.isEmpty, "all held shown, none read")
    }

    /// Those that need the person first, then those whose agent is working, then the rest, each newest first; the cap never hides
    /// one that needs the person or runs.
    @Test func needsYouAndRunningComeFirstAndAreNeverHidden() {
        let (model, _) = Self.model()
        let thread = { (id: String, glyph: StatusGlyph?) in
            ThreadRowFacts(key: .thread(id), row: TwoLineRow(title: id, time: "", detail: "", status: glyph.map { Status($0, said: "") }, keepsGlyphSlot: true))
        }
        let rows = [thread("a", nil), thread("b", .working), thread("c", .waiting), thread("d", .needsYou), thread("e", .working), thread("f", nil)]
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: .rows(rows, more: false, failed: nil)])
        #expect(model.said(of: Self.app) == ["d", "b", "e", "a", "c", PanelWords.showMore(1)])
        let urgent = (1 ... 7).map { thread("w\($0)", .working) } + [thread("n", .needsYou), thread("q", nil)]
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: .rows(urgent, more: false, failed: nil)])
        #expect(model.said(of: Self.app) == ["n"] + (1 ... 7).map { "w\($0)" } + [PanelWords.showMore(1)])
    }

    /// In place of rows: loading, none, the read failed (Try Again asks it again), or a later page failed, rows kept, which asks again.
    @Test func eachChannelSaysWhatItsThreadsAre() throws {
        let (model, told) = Self.model()
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [:])
        #expect(model.said(of: Self.app) == [PanelWords.loading])
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(0)])
        #expect(model.said(of: Self.app) == [PanelWords.noThreads])
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: .failed(.unreachable("gone"))])
        let failed = try #require(model.note(Self.app))
        #expect(failed.words == PanelWords.cannotList && failed.failed && failed.action == Said.tryAgain)
        model.press(failed)
        #expect(told.again == [.again(Self.app)])
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(1, more: true, failed: .unreachable("gone"))])
        #expect(model.said(of: Self.app) == ["Thread t1", PanelWords.readFailed])
        model.press(try #require(model.note(Self.app)))
        #expect(told.more == [Self.app])
    }

    /// Where the person could not be read, one note stands in place of every channel's threads.
    @Test func aNoticeStandsInPlaceOfEveryChannelsThreads() {
        let (model, _) = Self.model()
        let notice = ChannelsPanelModel.Note(ChannelsPanelModel.noticeID, PanelWords.cannotList, failed: true, press: .tryAgain, action: Said.tryAgain)
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(2)], notice: notice)
        #expect(model.lines.map(\.id) == [ChannelsPanelModel.noticeID, Self.app, Self.web] && model.said(of: Self.app) == [PanelWords.cannotList])
    }

    /// A channel opened or closed by the person stays so, kept on this Mac; the channel of the thread open cannot be closed; ← on a
    /// thread goes to its channel, → and ← open and close the channel the keys stand on.
    @Test func whichChannelsShowOpenIsKept() {
        let defaults = Support.defaults()
        let (model, told) = Self.model(defaults)
        let threads: [String: ChannelThreads] = [Self.app: Self.rows(1), Self.web: Self.rows(1)]
        model.show(Self.entries, chosen: Self.app, open: "t1", threads: threads)
        model.setOpen(Self.app, false)
        #expect(model.opened == [Self.app], "the open thread's channel stays open")
        model.fold(false)
        #expect(told.chosen == [Self.app], "← on a thread goes to its channel")
        model.setOpen(Self.web, true)
        #expect(model.opened == [Self.app, Self.web] && told.listed == 2)
        model.show(Self.entries, chosen: Self.app, open: nil, threads: threads)
        model.fold(false)
        #expect(model.opened == [Self.web])
        model.fold(true)
        #expect(model.opened == [Self.app, Self.web])
        model.fold(false)
        let (again, _) = Self.model(defaults)
        again.show(Self.entries, chosen: Self.web, open: nil, threads: threads)
        #expect(again.opened == [Self.web], "kept on this Mac: app closed, web open")
    }

    /// A channel being created shows closed and is not walked, nor chosen.
    @Test func aChannelBeingCreatedIsNotWalked() {
        let (model, told) = Self.model()
        model.show(Self.entries + [.creating(ClientID(rawValue: "new"), name: "launch", unconfirmed: false)], chosen: Self.app, open: nil, threads: [:])
        #expect(model.rows.last == ChannelsPanelModel.Row(id: "new", row: ChannelRow(name: "launch", pending: true)) && !model.walked.contains("new"))
        model.choose("new")
        #expect(told.chosen.isEmpty)
    }

    /// Show more says how many more it shows where the threads held are all the channel has, and no number where the server has
    /// older ones.
    @Test func showMoreSaysHowManyWhereItIsKnown() {
        let (model, _) = Self.model()
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(8)])
        #expect(model.said(of: Self.app).last == PanelWords.showMore(3) && PanelWords.showMore(3) != PanelWords.showMore(2))
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(8, more: true)])
        #expect(model.said(of: Self.app).last == PanelWords.showMore)
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(5)])
        #expect(model.said(of: Self.app).count == 5, "nothing hidden, nothing more to read: no line")
    }

    /// A channel's ⋯ offers New thread, Show or Hide threads, Add people and Environment, each telling what it does to that channel;
    /// New thread and Add people are off with why while Sail does not reach the server.
    @Test func aChannelsMenuActsOnItsChannel() throws {
        let (model, _) = Self.model()
        var told: [String] = []
        model.onNewThreadIn = { told.append("new \($0)") }
        model.onAddPeople = { told.append("add \($0)") }
        model.onEnvironment = { told.append("environment \($0)") }
        model.offer(newThreadOff: nil, createsChannels: true)
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(1), Self.web: Self.rows(1)])
        let web = model.menu(Self.web).compactMap(\.choice)
        #expect(web.map(\.id) == ChannelsPanelModel.ChannelItem.allCases.map(\.rawValue) && web[1].title == PanelWords.showThreads && web.allSatisfy(\.enabled))
        #expect(model.menu(Self.app).compactMap(\.choice?.title)[1] == PanelWords.hideThreads)
        for item in ChannelsPanelModel.ChannelItem.allCases { model.act(item, on: Self.web) }
        #expect(told == ["new \(Self.web)", "add \(Self.web)", "environment \(Self.web)"] && model.opened == [Self.app, Self.web])
        model.offer(newThreadOff: PanelWords.notReached, createsChannels: false)
        let off = model.menu(Self.web).compactMap(\.choice)
        #expect(off[0].offBecause == PanelWords.notReached && off[2].offBecause == PanelWords.notReached && off[1].enabled && off[3].enabled)
        model.offer(newThreadOff: PanelWords.chooseAChannel, createsChannels: true)
        #expect(model.menu(Self.web).compactMap(\.choice)[0].enabled && model.rowActionOff == nil, "New thread in a channel chooses that channel itself")
    }

    /// A thread not started offers Ask again, or Discard where nothing was made, each passed on under its client id; a thread the
    /// server holds offers nothing.
    @Test func aThreadNotStartedOffersAskAgainOrDiscard() {
        let (model, _) = Self.model()
        var told: [ThreadRowFacts.Offer] = []
        model.onOffer = { _, offer in told.append(offer) }
        let sent = ClientID(rawValue: "s1"), row = TwoLineRow(title: "Draft", time: "", detail: "Not started", keepsGlyphSlot: true)
        let ask = ThreadRowFacts(key: .starting(sent), row: row, offer: .askAgain), drop = ThreadRowFacts(key: .starting(sent), row: row, offer: .discard)
        #expect(ChannelsPanelModel.menu(Self.thread("t1")).isEmpty)
        #expect(ChannelsPanelModel.menu(ask).compactMap(\.choice?.title) == [ThreadWords.askAgain] && ChannelsPanelModel.menu(drop).compactMap(\.choice).map(\.destructive) == [true])
        model.act(.askAgain, on: ask)
        model.act(.discard, on: ask)
        model.act(.discard, on: drop)
        #expect(told == [.askAgain, .discard], "an item the row does not offer does nothing")
    }

    /// A folded channel holding a thread that needs the person carries the dot; open, or holding none, it does not.
    @Test func aFoldedChannelSaysItNeedsYou() {
        let (model, _) = Self.model()
        let needs = ThreadRowFacts(key: .thread("n"), row: TwoLineRow(title: "n", time: "", detail: "", status: Status(.needsYou, said: ""), keepsGlyphSlot: true))
        let threads: [String: ChannelThreads] = [Self.app: .rows([needs], more: false, failed: nil), Self.web: .rows([needs], more: false, failed: nil)]
        model.show(Self.entries, chosen: Self.app, open: nil, threads: threads)
        #expect(model.needing == [Self.web])
        model.setOpen(Self.web, true)
        #expect(model.needing.isEmpty)
        model.show(Self.entries, chosen: Self.web, open: nil, threads: [Self.app: Self.rows(1), Self.web: .rows([needs], more: false, failed: nil)])
        #expect(model.needing.isEmpty)
    }

    /// The Channels section folded stays so, kept on this Mac.
    @Test func theChannelsSectionsFoldIsKept() {
        let defaults = Support.defaults()
        let (model, _) = Self.model(defaults)
        #expect(!model.channelsFolded)
        model.channelsFolded = true
        #expect(Self.model(defaults).0.channelsFolded)
    }
}
