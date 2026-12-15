import Foundation
import SailAPI
import SailDesign
import SailSession
@testable import SailShell
import Testing

/// Home's side panel's model alone, with no window and no store: each channel a disclosure row and its threads nested under it while
/// it shows open, as many as the person asked for and Show more, the notes in place of rows, which channels show open and how that
/// is kept, and what a click, the arrow keys and a note do.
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
        #expect(model.said(of: Self.app) == ["d", "b", "e", "a", "c", PanelWords.showMore])
        let urgent = (1 ... 7).map { thread("w\($0)", .working) } + [thread("n", .needsYou), thread("q", nil)]
        model.show(Self.entries, chosen: Self.app, open: nil, threads: [Self.app: .rows(urgent, more: false, failed: nil)])
        #expect(model.said(of: Self.app) == ["n"] + (1 ... 7).map { "w\($0)" } + [PanelWords.showMore])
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
}
