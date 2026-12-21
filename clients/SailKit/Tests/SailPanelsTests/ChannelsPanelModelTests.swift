import Foundation
import SailAPI
import SailDesign
import SailSession
@testable import SailPanels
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
        #expect(model.said(of: Self.app) == [PanelWords.loading] && model.note(Self.app)?.loading == true, "a skeleton, VoiceOver hearing Loading")
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: Self.rows(0)])
        #expect(model.said(of: Self.app) == [PanelWords.noThreads] && model.note(Self.app)?.loading == false)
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

    /// A channel's ⋯ is the approved menu (the gallery's S3.5): New thread, Rename, Mark all read, Notifications ▸ with the level
    /// in force checked; under Channel settings Add people, Environment, Pin to top or Unpin, Archive channel for an admin alone;
    /// Leave channel in the danger's ink; each telling what it does to that channel, the writes as the store's kinds.
    @Test func aChannelsMenuActsOnItsChannel() throws {
        let (model, _) = Self.model()
        var told: [String] = []
        model.onNewThreadIn = { told.append("new \($0)") }
        model.onAddPeople = { told.append("add \($0)") }
        model.onEnvironment = { told.append("environment \($0)") }
        model.onWrite = { kind, id in told.append("\(kind) \(id)") }
        model.onArchive = { told.append("archive? \($0)") }
        model.offer(newThreadOff: nil, createsChannels: true)
        let pinned = SidebarChannel(id: Self.web, name: "web", unread: false, agentsPaused: false, notifications: .needsYou, pinned: true)
        model.show([Self.entries[0], .channel(pinned)], chosen: Self.app, open: nil, threads: [Self.app: Self.rows(1), Self.web: Self.rows(1)])
        let web = model.menu(Self.web).compactMap(\.choice)
        #expect(web.map(\.id) == ["newThread", "rename", "readAll", "notifications", "addPeople", "environment", "pin", "leave"] && web.allSatisfy(\.enabled))
        #expect(web[6].title == PanelWords.unpin && web[7].destructive && web[1].shortcut == "F2" && web[2].shortcut == "⇧⌘A")
        #expect(web[3].submenu?.compactMap(\.choice).map(\.checked) == [false, true, false] && model.menu(Self.app).compactMap(\.choice)[6].title == PanelWords.pin)
        for item in ChannelsPanelModel.ChannelItem.allCases { model.act(item, on: Self.web) }
        #expect(told == [
            "new \(Self.web)", "readAll \(Self.web)", "notify(SailAPI.Channel.Notifications.all) \(Self.web)", "notify(SailAPI.Channel.Notifications.needsYou) \(Self.web)",
            "notify(SailAPI.Channel.Notifications.none) \(Self.web)", "add \(Self.web)", "environment \(Self.web)", "pin(false) \(Self.web)", "leave \(Self.web)",
        ], "Archive does nothing for one who is no admin")
        #expect(model.renaming == Self.web)
        model.admin = true
        #expect(model.menu(Self.web).compactMap(\.choice?.id).contains("archive"))
        told = []
        model.act(.archive, on: Self.web)
        #expect(told == ["archive? \(Self.web)"], "an admin is asked first")
        model.offer(newThreadOff: PanelWords.notReached, createsChannels: false)
        let off = model.menu(Self.web).compactMap(\.choice)
        #expect(off.filter { $0.id != "environment" && $0.id != "notifications" }.allSatisfy { $0.offBecause == PanelWords.notReached } && off[5].enabled)
    }

    /// Rename edits the name in its row: a name kept as it was, empty or no channel's asks nothing; another, trimmed, is asked.
    @Test func aRenameIsEditedInTheRowAndAskedOnlyForANewName() {
        let (model, _) = Self.model()
        var told: [ChannelWrite.Kind] = []
        model.onWrite = { kind, _ in told.append(kind) }
        model.offer(newThreadOff: nil, createsChannels: true)
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [:])
        model.beginRename(Self.web)
        #expect(model.renaming == Self.web)
        model.endRename(Self.web, "web")
        model.beginRename(Self.web)
        model.endRename(Self.web, nil)
        model.beginRename(Self.web)
        model.endRename(Self.web, "  ")
        model.beginRename(Self.web)
        model.endRename(Self.web, " platform ")
        #expect(told == [.rename("platform")] && model.renaming == nil)
        model.offer(newThreadOff: nil, createsChannels: false)
        model.beginRename(Self.web)
        #expect(model.renaming == nil, "nothing is renamed while Sail does not reach the server")
    }

    /// A write that failed is said under its channel as other rows say it: refused with Discard, not known with Ask again.
    @Test func aWriteThatFailedIsSaidUnderItsChannel() {
        let (model, _) = Self.model()
        let refused = SidebarChannel(id: Self.web, name: "web", unread: false, agentsPaused: false, outcome: .refused("Channel name 'taken' is already taken."))
        model.show([Self.entries[0], .channel(refused)], chosen: Self.app, open: nil, threads: [:])
        let note = model.lines.compactMap { if case let .note(note) = $0, note.id == ChannelsPanelModel.writeID(Self.web) { note } else { nil } }.first
        #expect(note?.words == "Channel name 'taken' is already taken." && note?.failed == true && note?.press == .letGo(Self.web) && note?.level == 0)
        let unknown = SidebarChannel(id: Self.web, name: "web", unread: false, agentsPaused: false, outcome: .unconfirmed("Not known"))
        model.show([Self.entries[0], .channel(unknown)], chosen: Self.app, open: nil, threads: [:])
        #expect(model.lines.contains { if case let .note(note) = $0 { note.press == .writeAgain(Self.web) } else { false } })
    }

    /// A thread not started offers Ask again, or Discard where nothing was made, each passed on under its client id; a thread the
    /// server holds offers Mark done, or Reopen once done, off while a mark of it is on its way.
    @Test func aThreadNotStartedOffersAskAgainOrDiscard() {
        let (model, _) = Self.model()
        var told: [ThreadRowFacts.Offer] = []
        model.onOffer = { _, offer in told.append(offer) }
        let sent = ClientID(rawValue: "s1"), row = TwoLineRow(title: "Draft", time: "", detail: "Not started", keepsGlyphSlot: true)
        let ask = ThreadRowFacts(key: .starting(sent), row: row, offer: .askAgain), drop = ThreadRowFacts(key: .starting(sent), row: row, offer: .discard)
        #expect(ChannelsPanelModel.menu(Self.thread("t1")).compactMap(\.choice?.id) == ["markDone"])
        var marked: [Bool] = []
        model.onMark = { _, done in marked.append(done) }
        model.act(.markDone, on: Self.thread("t1"))
        let done = ThreadRowFacts(key: .thread("t1"), row: Self.thread("t1").row, done: true), marking = ThreadRowFacts(key: .thread("t1"), row: Self.thread("t1").row, marking: .underWay)
        model.act(.reopen, on: done)
        model.act(.markDone, on: marking)
        #expect(marked == [true, false] && ChannelsPanelModel.menu(done).compactMap(\.choice?.id) == ["reopen"] && ChannelsPanelModel.menu(marking).first?.choice?.enabled == false)
        #expect(ChannelsPanelModel.menu(ask).compactMap(\.choice?.title) == [ThreadWords.askAgain] && ChannelsPanelModel.menu(drop).compactMap(\.choice).map(\.destructive) == [true])
        model.act(.askAgain, on: ask)
        model.act(.discard, on: ask)
        model.act(.discard, on: drop)
        #expect(told == [.askAgain, .discard], "an item the row does not offer does nothing")
    }

    /// A folded channel the server says needs the person (I19) carries the dot, whatever of its threads were read; open, or not
    /// needing, it does not.
    @Test func aFoldedChannelSaysItNeedsYou() {
        let (model, _) = Self.model()
        let needing = SidebarChannel(id: Self.web, name: "web", unread: false, agentsPaused: false, needsYou: true)
        model.show([Self.entries[0], .channel(needing)], chosen: Self.app, open: nil, threads: [:])
        #expect(model.needing == [Self.web])
        model.setOpen(Self.web, true)
        #expect(model.needing.isEmpty)
        model.setOpen(Self.web, false)
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [:])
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
