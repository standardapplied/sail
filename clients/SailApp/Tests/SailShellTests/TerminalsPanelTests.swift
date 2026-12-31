import AppKit
import Foundation
import SailAPI
import SailKitTestSupport
import SailDesign
import SailRenderer
import SailSession
import SailTerminal
@testable import SailPanels
@testable import SailShell
import Testing

/// Terminals' side panel's model with no view and no window, over the recorded `GET /v1/terminals` and the session title's
/// `PATCH`: the Cloud's running computers under their heads, loading, none and refused; signed out, none; read again on a computer's
/// change and on signing in or out, never otherwise; and a row renamed in place, this Mac's by its name and a Cloud session's by its
/// title, shown at once and taken back where refused.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalsPanelTests {
    static let thread = "00000000-0000-7000-8000-000000000046", channel = "00000000-0000-7000-8000-000000000047"
    static let patch = "PATCH /v1/threads/\(thread)/terminal/sessions/"

    static func id(_ session: String) -> String {
        "\(thread)/\(session)"
    }

    /// The model reaching `transport`, the recorded channel called app.
    static func panel(_ transport: any Transport) -> TerminalsPanelModel {
        let panel = TerminalsPanelModel(defaults: Support.defaults())
        panel.cloud.reach = { SailClient(transport: transport, token: "tok") }
        panel.cloud.channelName = { $0 == channel ? "app" : nil }
        return panel
    }

    static func recorded(_ names: String...) throws -> RecordedServer {
        RecordedServer(try names.map { try Exchange($0, in: "wire") })
    }

    /// A Cloud session's row as the kit lists it, a shell unless it was named.
    static func row(thread: String = "t", channel: String = "c", session: String, given: String? = nil, elsewhere: Bool = false) -> CloudTerminalsModel.Row {
        CloudTerminalsModel.Row(
            thread: thread, channel: channel, session: session, given: given, title: given ?? "Shell", runs: "Shell", elsewhere: elsewhere, createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// The panel's Cloud rows read: their titles, by computer.
    static func listed(_ panel: TerminalsPanelModel) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: panel.cloud.sandboxes.map { ($0.said, $0.rows.map(\.listedTitle)) })
    }

    /// The first read says it loads; then each running computer under `# channel / thread` and a row a session, by the title its
    /// owner gave it, else what it runs, one another client holds said so.
    @Test func theCloudsComputersAreListedUnderTheirThreads() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        let read = panel.refresh()
        #expect(panel.cloud.state == .loading)
        await read?.value
        #expect(Self.listed(panel) == ["# app › Fix the flaky upload test": ["API server", "Shell", "Shell"]])
        #expect(["app-claude", "app-shell", "app-held"].map { panel.cloud.row(Self.id($0))?.elsewhere } == [false, false, true])
        #expect(panel.cloud.row(Self.id("app-claude"))?.given == "API server" && panel.cloud.row(Self.id("app-shell"))?.given == nil)
    }

    /// A Cloud thread's sub-head shows the thread's state as the listing sends it (`thread_state`), the glyph its row shows for the
    /// same state; quiet, or a state this app does not know, none.
    @Test func aCloudThreadsSubHeadShowsItsState() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        #expect(panel.cloud.sandboxes.map(\.status) == [nil], "the recorded thread is quiet")
        let glyphs = ThreadTerminals.State.allCases.map { CloudTerminalsModel.status(.known($0))?.glyph }
        #expect(glyphs == [nil, .working, .needsYou, .waiting, .paused, .done])
        #expect(CloudTerminalsModel.status(.unknown("blocked")) == nil && CloudTerminalsModel.status(nil) == nil)
    }

    /// A Cloud thread's sub-head's `+` opens a new terminal in that thread in place: the main surface shows the thread's terminal,
    /// which asks the server for a new session (`open: true`), answered as recorded.
    @Test func aCloudThreadsPlusOpensANewTerminalInPlace() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view, client = SailClient(transport: bench.desk, token: "tok")
        view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        view.show(.terminals)
        let group = CloudTerminalsModel.Group(
            id: Wire.thread, title: "Launch checklist", channel: "app", channelID: Wire.channel, rows: [], status: nil, sandbox: .known(.running), kept: false, template: nil, host: nil,
            busy: nil, refusal: nil
        )
        view.terminalsPanel.onNewSession(group)
        #expect(view.destination == .terminals && view.terminals.cloud?.thread == Wire.thread && view.terminals.cloudTerminal != nil)
        let asked = try await bench.asked("POST /v1/threads/\(Wire.thread)/terminal:ticket")
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == #"{"open":true}"#)
        asked.answer(try Wire.answer("thread-terminal-ticket-open", seq: 15))
    }

    /// None running lists no computer; a refusal says the server's words; no one signed in, no Cloud and nothing asked.
    @Test func noneRefusedAndSignedOutAreSaid() async throws {
        let empty = Self.panel(try Self.recorded("terminals-empty"))
        await empty.refresh()?.value
        #expect(empty.cloud.state == .listed([]))
        let refused = Self.panel(try Self.recorded("refusal-terminals-forbidden"))
        await refused.refresh()?.value
        #expect(refused.cloud.state == .failed("This credential acts for no person. Use a credential bound to a person."))
        let out = TerminalsPanelModel(defaults: Support.defaults())
        #expect(out.refresh() == nil && out.cloud.state == .signedOut)
    }

    /// A computer's change reads them again, and so do a change of its terminal sessions (`terminal.sessions.changed`) and of the
    /// connection (signed in or out, or back after a break); any other change asks nothing. Signed out, the rows go, and a rename
    /// under way with them.
    @Test func itReadsAgainOnAComputersChangeItsSessionsAndTheConnections() async throws {
        let server = try Self.recorded("terminals")
        let panel = Self.panel(server)
        await panel.refresh()?.value
        #expect(panel.told([.threads, .thread, .messages, .routines, .runners]) == nil && panel.told(.me) == nil)
        await panel.told(.computers)?.value
        await panel.told(.terminals)?.value
        await panel.told(.connection)?.value
        #expect(await server.requests.count == 4)
        panel.beginRename(Self.id("app-shell"))
        panel.cloud.reach = { nil }
        #expect(panel.told(.connection) == nil && panel.cloud.state == .signedOut && panel.renaming == nil)
    }

    /// A read asked before a title was answered, answering after it, does not put the old title back; a read asked after it is
    /// the server's word.
    @Test func aReadAskedBeforeATitleWasAnsweredDoesNotUndoIt() async throws {
        let answer = try Exchange("thread-terminal-session-renamed", in: "wire").altered(at: ["session"], to: "app-shell").altered(at: ["title"], to: "Build")
        let titled = Exchange(method: "PATCH", path: "/v1/threads/\(Self.thread)/terminal/sessions/app-shell", status: 200, body: answer.body)
        let held = Held(RecordedServer([try Exchange("terminals", in: "wire"), titled]), holding: "GET /v1/terminals", after: 1)
        let panel = Self.panel(held)
        await panel.refresh()?.value
        let late = panel.refresh()
        await held.arrived(during: late)
        panel.beginRename(Self.id("app-shell"))
        await panel.endRename(Self.id("app-shell"), typed: "Build")?.value
        held.release()
        await late?.value
        #expect(panel.cloud.row(Self.id("app-shell"))?.listedTitle == "Build")
        await panel.refresh()?.value
        #expect(panel.cloud.row(Self.id("app-shell"))?.listedTitle == "Shell", "a read asked after the answer is the server's word")
    }

    /// A Cloud session renamed shows its title at once, sends it trimmed, and keeps the server's answer.
    @Test func aCloudSessionsTitleShowsAtOnceAndIsSent() async throws {
        let answer = try Exchange("thread-terminal-session-renamed", in: "wire").altered(at: ["session"], to: "app-shell").altered(at: ["title"], to: "Build")
        let held = Held(try Self.recorded("terminals"), holding: "/app-shell", then: answer)
        let panel = Self.panel(held)
        await panel.refresh()?.value
        panel.beginRename(Self.id("app-shell"))
        #expect(panel.renaming == Self.id("app-shell"))
        let sending = panel.endRename(Self.id("app-shell"), typed: "  Build ")
        await held.arrived(during: sending)
        #expect(panel.renaming == nil && Self.listed(panel).values.first == ["API server", "Build", "Shell"])
        held.release()
        await sending?.value
        #expect(panel.cloud.row(Self.id("app-shell"))?.given == "Build" && held.routes.last == Self.patch + "app-shell")
    }

    /// The second of two shells nobody named, which this Mac lists as Shell and the kit counts as Shell 2, renamed Shell 2: sent, as it
    /// is not what its row showed.
    @Test func aShellNamedByTheNumberItsRowDoesNotShowIsSent() async throws {
        let answer = try Exchange("thread-terminal-session-renamed", in: "wire").altered(at: ["session"], to: "app-shell").altered(at: ["title"], to: "Shell 2")
        let titled = Exchange(method: "PATCH", path: "/v1/threads/\(Self.thread)/terminal/sessions/app-shell", status: 200, body: answer.body)
        let panel = Self.panel(RecordedServer([try Exchange("terminals", in: "wire"), titled])), shell = Self.id("app-shell")
        await panel.refresh()?.value
        #expect(panel.cloud.row(shell)?.listedTitle == "Shell" && panel.cloud.row(shell)?.title == "Shell 2")
        panel.beginRename(shell)
        #expect(panel.endRename(shell, typed: "Shell") == nil)
        panel.beginRename(shell)
        await panel.endRename(shell, typed: "Shell 2")?.value
        #expect(panel.cloud.row(shell)?.given == "Shell 2" && panel.cloud.row(shell)?.listedTitle == "Shell 2")
    }

    /// Refused, the title read is shown again and the refusal said under its row, until the next rename begins.
    @Test func aRefusedTitleIsTakenBackAndSaid() async throws {
        let refusal = try Exchange("refusal-terminals-forbidden", in: "wire")
        let server = RecordedServer([try Exchange("terminals", in: "wire"), Exchange(method: "PATCH", path: "/v1/threads/\(Self.thread)/terminal/sessions/app-claude", status: 403, body: refusal.body)])
        let panel = Self.panel(server)
        await panel.refresh()?.value
        panel.beginRename(Self.id("app-claude"))
        await panel.endRename(Self.id("app-claude"), typed: "Build")?.value
        #expect(panel.cloud.row(Self.id("app-claude"))?.listedTitle == "API server")
        #expect(panel.cloud.refused == CloudTerminalsModel.Refused(row: Self.id("app-claude"), why: "This credential acts for no person. Use a credential bound to a person."))
        panel.beginRename(Self.id("app-claude"))
        #expect(panel.cloud.refused == nil)
    }

    /// Escape keeps the title and sends nothing; a title unchanged sends nothing; nothing typed clears the title, sent as null, the
    /// row then said by what it runs.
    @Test func escapeKeepsAndNothingTypedClears() async throws {
        let cleared = try Exchange("thread-terminal-session-renamed", in: "wire").altered(at: ["title"], to: nil)
        let server = RecordedServer([try Exchange("terminals", in: "wire"), cleared])
        let panel = Self.panel(server)
        await panel.refresh()?.value
        let claude = Self.id("app-claude")
        panel.beginRename(claude)
        #expect(panel.endRename(claude, typed: nil) == nil && panel.renaming == nil)
        panel.beginRename(claude)
        #expect(panel.endRename(claude, typed: " API server ") == nil)
        #expect(panel.endRename(claude, typed: "Build") == nil, "a rename not begun ends nothing")
        panel.beginRename(claude)
        await panel.endRename(claude, typed: "  ")?.value
        let sent = try #require(await server.requests.last)
        let body = try #require(sent.body)
        #expect(sent.method == .patch && String(decoding: body, as: UTF8.self) == #"{"title":null}"#)
        #expect(panel.cloud.row(claude)?.listedTitle == "Claude Code" && panel.cloud.row(claude)?.given == nil)
    }

    /// One of this Mac's terminals renamed is named as typed by its place, and nothing is sent.
    @Test func thisMacsTerminalIsNamedByItsPlace() async throws {
        let server = try Self.recorded("terminals")
        let panel = Self.panel(server)
        var named: [String] = []
        panel.onRename = { named.append("\($0): \($1)") }
        panel.show(mac: "Ada's Mac", [LocalTerminals.Row(session: "mac-a", title: "Home", detail: "")], chosen: "mac-a")
        panel.beginRename("mac-a")
        #expect(panel.endRename("mac-a", typed: " sail ") == nil)
        let asked = await server.requests
        #expect(named == ["mac-a:  sail "] && panel.renaming == nil && asked.isEmpty)
    }

    /// A rename ended with the title its row shows, as the keys going elsewhere with nothing typed ends it, names nothing: a
    /// terminal said by its folder and its number ("Home", "Home 2") keeps no such name, which would stand over its folder and
    /// its program from then on and leave the next "Home" unnumbered; a Cloud session said by what it runs is sent no title.
    @Test func aTitleKeptAsItStandsNamesNothing() async throws {
        let server = try Self.recorded("terminals")
        let panel = Self.panel(server)
        await panel.refresh()?.value
        var named: [String] = []
        panel.onRename = { named.append("\($0): \($1)") }
        panel.show(mac: "Ada's Mac", [LocalTerminals.Row(session: "mac-a", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-b", title: "Home 2", detail: "")], chosen: "mac-a")
        panel.beginRename("mac-a")
        #expect(panel.endRename("mac-a", typed: "Home") == nil && panel.renaming == nil)
        panel.beginRename("mac-b")
        #expect(panel.endRename("mac-b", typed: " Home 2 ") == nil && panel.renaming == nil)
        #expect(named == [], "a title kept as it stands became its terminal's name")
        panel.beginRename("mac-b")
        _ = panel.endRename("mac-b", typed: "Home")
        #expect(named == ["mac-b: Home"], "a title typed is its name")
        let shell = Self.id("app-shell")
        try #require(panel.cloud.row(shell)?.given == nil && panel.cloud.row(shell)?.listedTitle == "Shell")
        panel.beginRename(shell)
        #expect(panel.endRename(shell, typed: "Shell") == nil && panel.renaming == nil)
        let asked = await server.requests
        #expect(asked.map(\.method) == [.get], "what a session runs was sent as its title")
    }

    /// A click acts on its first click at once: one of this Mac's chosen, a Cloud session opened; a double-click then renames only
    /// the row its first click was on, a Cloud row's too.
    @Test func theFirstClickActsAtOnceAndADoubleClickRenamesTheRowItChose() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        var acted: [String] = []
        panel.onChoose = { session, _ in acted.append("chose \(session)") }
        panel.onOpen = { row, _ in acted.append("opened \(row.session)") }
        panel.show(mac: "Ada's Mac", [LocalTerminals.Row(session: "mac-a", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-b", title: "sail", detail: "")], chosen: "mac-a")
        panel.clicked("mac-b", count: 2)
        #expect(panel.renaming == nil, "a double-click renames only the chosen row")
        panel.clicked("mac-a", count: 1)
        panel.clicked("mac-a", count: 2)
        #expect(acted == ["chose mac-a"] && panel.renaming == "mac-a")
        _ = panel.endRename("mac-a", typed: nil)
        let claude = Self.id("app-claude")
        panel.clicked(claude, count: 2)
        #expect(panel.renaming == nil)
        panel.clicked(claude, count: 1)
        #expect(acted == ["chose mac-a", "opened app-claude"])
        panel.clicked(claude, count: 2)
        #expect(panel.renaming == claude)
    }

    /// Only the row whose terminal the main surface shows is chosen: this Mac's, or the Cloud session's once it shows; a Cloud row
    /// clicked is not chosen by its click alone, only once the main surface says it shows it; with none shown, no row is.
    @Test func onlyTheRowTheMainSurfaceShowsIsChosen() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        let mac = [LocalTerminals.Row(session: "mac-a", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-b", title: "sail", detail: "")]
        panel.show(mac: "Ada's Mac", mac, chosen: "mac-a")
        let ids = mac.map(\.session) + ["app-claude", "app-shell", "app-held"].map(Self.id)
        #expect(ids.filter(panel.isChosen) == ["mac-a"])
        panel.clicked(Self.id("app-claude"), count: 1)
        #expect(ids.filter(panel.isChosen) == ["mac-a"])
        panel.show(mac: "Ada's Mac", mac, chosen: Self.id("app-claude"))
        #expect(ids.filter(panel.isChosen) == [Self.id("app-claude")])
        panel.show(mac: "Ada's Mac", mac, chosen: nil)
        #expect(ids.filter(panel.isChosen).isEmpty)
    }

    /// A row's right-click menu: Rename for every row; for one of this Mac's, Split Right, Split Down and Close too, each passed on
    /// for that row; a Cloud row offers nothing it cannot do, and a split or a Close of a Cloud row does nothing.
    @Test func aRowsMenuOffersWhatItsRowCanDo() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        var closed: [String] = [], split: [String] = []
        panel.onClose = { closed.append($0) }
        panel.onSplit = { split.append("\($0) \($1)") }
        panel.show(mac: "Mac", [LocalTerminals.Row(session: "mac-1", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-2", title: "sail", detail: "")], chosen: "mac-1")
        let ids = { (id: String) in panel.menu(id).compactMap(\.choice?.id) }
        typealias Item = TerminalsPanelModel.RowItem
        #expect(ids("mac-1") == [Item.rename, .splitRight, .splitDown, .close].map(\.rawValue))
        let rows: [Bool] = panel.menu("mac-1").map { item in item.choice != nil }
        #expect(rows == [true, false, true, true, false, true], "Rename, a separator, the splits, a separator, Close")
        #expect(ids(Self.id("app-claude")) == [Item.rename.rawValue])
        panel.act(.close, on: Self.id("app-claude"))
        panel.act(.splitRight, on: Self.id("app-claude"))
        panel.act(.splitDown, on: Self.id("app-claude"))
        #expect(closed.isEmpty && split.isEmpty, "a Cloud session was closed or split")
        panel.act(.close, on: "mac-2")
        panel.act(.splitRight, on: "mac-2")
        panel.act(.splitDown, on: "mac-1")
        let wanted: [String] = ["mac-2 \(SplitLayout.Axis.sideBySide)", "mac-1 \(SplitLayout.Axis.stacked)"]
        #expect(closed == ["mac-2"] && split == wanted)
        panel.act(.rename, on: Self.id("app-claude"))
        #expect(panel.renaming == Self.id("app-claude"))
    }

    /// The splits' keys are said on every This Mac row, as a split chooses its row first; Rename's (F2) and Close's (⌘W) only on the
    /// chosen row's menu, where they act on it; none on a Cloud row's.
    @Test func aRowsMenuSaysAKeyOnlyWhereItActsOnThatRow() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        panel.show(mac: "Mac", [LocalTerminals.Row(session: "mac-1", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-2", title: "sail", detail: "")], chosen: "mac-1")
        let keys = { (id: String) in panel.menu(id).compactMap(\.choice).map { "\($0.title) \($0.shortcut ?? "-")" } }
        #expect(keys("mac-1") == ["Rename F2", "Split right ⌘D", "Split down ⇧⌘D", "Close ⌘W"])
        #expect(keys("mac-2") == ["Rename -", "Split right ⌘D", "Split down ⇧⌘D", "Close -"])
        #expect(keys(Self.id("app-claude")) == ["Rename -"])
    }

    /// File ▸ Rename Terminal and the header's double-click rename the row chosen, where there is one that can be: this Mac's
    /// chosen terminal, or a Cloud session the listing holds; no row chosen, or one the listing does not hold, none.
    @Test func theRowChosenCanBeRenamedWhereItsRowIsListed() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        #expect(panel.renamable == nil)
        panel.show(mac: "Mac", [LocalTerminals.Row(session: "mac-1", title: "Home", detail: "")], chosen: "mac-1")
        #expect(panel.renamable == "mac-1")
        panel.show(mac: "Mac", [LocalTerminals.Row(session: "mac-1", title: "Home", detail: "")], chosen: Self.id("app-claude"))
        #expect(panel.renamable == nil, "a Cloud session not listed yet has no row to rename")
        await panel.refresh()?.value
        #expect(panel.renamable == Self.id("app-claude"))
        panel.show(mac: "Mac", [], chosen: nil)
        #expect(panel.renamable == nil)
    }

    /// This Mac's `+` opens a menu of two rows: New terminal, saying its key (⌘T), and New terminal in folder…, saying none; each
    /// does what it says. Why a folder chosen made no terminal is said under This Mac's rows while the place says it.
    @Test func thisMacsPlusOffersANewTerminalAndOneInAFolder() {
        let panel = TerminalsPanelModel(defaults: Support.defaults())
        var asked: [String] = []
        panel.onNewTerminal = { asked.append("plain") }
        panel.onNewTerminalInFolder = { asked.append("in folder") }
        let rows = panel.newMenu.compactMap(\.choice)
        #expect(rows.map(\.title) == [TerminalsWords.newTerminal, TerminalsWords.newTerminalInFolder])
        #expect(rows.map(\.shortcut) == [Keys.said(.newTerminal), nil] && Keys.said(.newTerminal) == "⌘T")
        #expect(rows.map(\.id) == [ShellIDs.newTerminalItem, ShellIDs.newTerminalInFolderItem])
        for id in rows.map(\.id) {
            TerminalsPanelModel.NewItem(rawValue: id).map(panel.new)
        }
        #expect(asked == ["plain", "in folder"])
        panel.show(mac: "Mac", [], chosen: nil, note: "~/notes.txt is not a folder.")
        #expect(panel.macNote == "~/notes.txt is not a folder.")
        panel.show(mac: "Mac", [], chosen: nil)
        #expect(panel.macNote == nil)
    }

    /// A Cloud row says after its title only Open elsewhere, where another client holds it: never what it runs, renamed or not; a
    /// computer's head is `# channel › thread`, and the main surface's header says where the session is and its title.
    @Test func aCloudRowSaysWhatInformsUnderItsTitle() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        let rows = ["app-claude", "app-shell", "app-held"].map { panel.cloud.row(Self.id($0)) }
        #expect(rows.map { $0?.listedTitle } == ["API server", "Shell", "Shell"] && rows.map { $0?.listedDetail } == [nil, nil, ThreadWords.openElsewhere])
        #expect(rows.map { $0?.program } == [ProgramMark(.claudeCode, said: "Claude Code"), .shell, ProgramMark(.codex, said: "Codex")], "a row's mark is not what runs in it")
        let held = Self.row(session: "s", given: "API server", elsewhere: true)
        #expect(held.listedDetail == ThreadWords.openElsewhere, "a renamed row held elsewhere says other than Open elsewhere alone")
        let words = panel.words(of: Self.id("app-claude"))
        #expect(words?.channel == "# app" && words?.thread == "Fix the flaky upload test" && words?.session == "API server" && words?.program.family == .claudeCode)
        #expect(panel.words(of: Self.id("gone")) == nil)
    }

    /// A Cloud row shows the program its host reports in front: the listing's, else what it was launched as; an attached pane's
    /// report at once, over a read asked before it and under one asked after; the shell reported, its launch's mark again.
    @Test func aCloudRowFollowsTheProgramItsHostReports() async throws {
        let panel = Self.panel(try Self.recorded("terminals", "terminals", "terminals"))
        await panel.refresh()?.value
        let shell = Self.id("app-shell"), claude = Self.id("app-claude")
        #expect(panel.cloud.row(shell)?.program == .shell && panel.cloud.row(claude)?.program.family == .claudeCode)
        let stale = panel.refresh()
        panel.cloud.ran("vim", "", thread: Self.thread, session: "app-shell")
        panel.cloud.ran("python3", "", thread: Self.thread, session: "app-claude")
        #expect(panel.cloud.row(shell)?.program == ProgramMark(.editor, said: "vim") && panel.cloud.row(claude)?.program.family == .runtime)
        await stale?.value
        #expect(panel.cloud.row(shell)?.program.family == .editor, "a read asked before the report took its place")
        panel.cloud.ran("", "", thread: Self.thread, session: "app-claude")
        #expect(panel.cloud.row(claude)?.program.family == .claudeCode, "the shell reported did not give back the launch's mark")
        await panel.refresh()?.value
        #expect(panel.cloud.row(shell)?.program == .shell, "a read asked after the report did not take its place")
    }

    /// A section folded by its head drops its rows from the walk of the arrow keys and stays folded on this Mac; opened, they come
    /// back. The keys reaching a Cloud row open its session, the keys left with the list.
    @Test func aFoldedSectionIsKeptOnThisMacAndTheKeysWalkWhatShows() async throws {
        let defaults = Support.defaults()
        let panel = TerminalsPanelModel(defaults: defaults)
        panel.cloud.reach = { SailClient(transport: try! Self.recorded("terminals"), token: "tok") }
        panel.cloud.channelName = { $0 == Self.channel ? "app" : nil }
        await panel.refresh()?.value
        panel.show(mac: "Ada's Mac", [LocalTerminals.Row(session: "mac-a", title: "Home", detail: "")], chosen: "mac-a")
        let cloud = ["app-claude", "app-shell", "app-held"].map(Self.id)
        #expect(panel.walked == ["mac-a"] + cloud)
        panel.fold(.cloud)
        #expect(panel.walked == ["mac-a"] && TerminalsPanelModel(defaults: defaults).folded == [.cloud])
        panel.fold(.mac)
        panel.fold(.cloud)
        #expect(panel.walked == cloud && TerminalsPanelModel(defaults: defaults).folded == [.mac])
        var opened: [(String, Bool)] = []
        panel.onOpen = { opened.append(($0.session, $1)) }
        panel.walk(to: cloud[1])
        #expect(opened.map(\.0) == ["app-shell"] && opened.map(\.1) == [true])
    }

    /// A Cloud session chosen opens in Terminals' main surface on the thread's terminal, which lists the thread's sessions to attach
    /// it as the Terminal drawer does: Terminals stays chosen, its row is the one chosen and the place is the session's. Open thread
    /// goes to its thread in Home; this Mac's terminal chosen again shows in its place.
    @Test func aCloudRowOpensItsSessionInPlace() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view, client = SailClient(transport: bench.desk, token: "tok")
        view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        view.show(.terminals)
        try #require(view.terminalsChosen)
        var places: [WindowPlace?] = []
        view.onPlace = { places.append(view.place) }
        let row = Self.row(thread: Wire.thread, channel: Wire.channel, session: "app-held", elsewhere: true)
        view.terminalsPanel.onOpen(row, false)
        #expect(view.destination == .terminals && view.place == .cloudTerminal(row.place) && places == [.cloudTerminal(row.place)], "\(places)")
        #expect(view.terminals.cloud == row.place && view.terminalsPanel.chosen == row.id && view.terminals.shownID == row.id)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)/terminal/sessions")
        view.terminals.choose("mac-none")
        #expect(view.terminals.cloud == nil && view.place == .terminals(view.terminals.model.chosen) && view.terminalsPanel.chosen != row.id)
        view.terminalsPanel.onOpen(row, false)
        view.terminals.onOpenThread(row.place)
        #expect(view.destination == .home && view.place == .channel(Wire.channel, part: .threads, thread: Wire.thread))
        #expect(view.terminals.cloud == nil && view.terminals.cloudTerminal == nil, "the thread's session is left attached in Terminals beside its drawer")
    }

    /// A Cloud session no longer listed (it ended, or Back reached it after it did) is said ended, and nothing else is opened in its
    /// place: no ticket of the thread's own choice, which would start a stopped computer. The person signed out, or another store
    /// taking the place of this one, lets the Cloud session go.
    @Test func aSessionNoLongerListedIsSaidEndedAndASignOutLetsItGo() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view, client = SailClient(transport: bench.desk, token: "tok")
        view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        view.show(.terminals)
        let gone = CloudSession(thread: Wire.thread, channel: Wire.channel, session: "app-gone")
        view.openTerminal(gone)
        let terminal = try #require(view.terminals.cloudTerminal)
        try await bench.asked("GET /v1/threads/\(Wire.thread)/terminal/sessions").answer(try Wire.answer("thread-terminal-sessions", seq: 0))
        await terminal.asking?.value
        #expect(terminal.saidTitle == ThreadWords.sessionEnded && terminal.pane == nil)
        #expect(terminal.said?.body == ThreadWords.chosenSessionEndedBody && terminal.said?.action?.title == ThreadWords.newTerminal, "it offers what works where one session was chosen")
        view.store = nil
        #expect(view.terminals.cloud == nil && view.terminals.cloudTerminal == nil && view.place == .terminals(view.terminals.model.chosen))
    }

    /// Files beside a Cloud session: its header's Files shows its thread's Files there, the ones a thread's Files drawer holds, which
    /// ask the thread's files ticket; shown is kept on this Mac, and pressed again puts them away. Nothing of it leaves Terminals.
    @Test func filesStandBesideACloudSessionAndStayShownOnThisMac() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view, client = SailClient(transport: bench.desk, token: "tok")
        view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        view.show(.terminals)
        let session = CloudSession(thread: Wire.thread, channel: Wire.channel, session: "app-held")
        view.openTerminal(session)
        #expect(!view.terminals.filesBeside && view.terminals.cloudFiles == nil && view.terminals.header.files == false)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)/terminal/sessions")
        view.terminals.toggleFiles()
        #expect(view.terminals.filesBeside && view.terminals.cloudFiles?.thread == Wire.thread && view.terminals.header.files == true && view.terminals.header.opensThread)
        #expect(!view.terminals.header.splits, "a Cloud session's header offers no split and no Close: Files and Open thread only")
        _ = try await bench.asked("POST /v1/threads/\(Wire.thread)/files:ticket")
        #expect(view.destination == .terminals && view.place == .cloudTerminal(session))
        view.terminals.choose("mac-none")
        #expect(view.terminals.cloudFiles?.isHidden == true && !view.terminals.filesBeside, "this Mac's terminal chosen leaves the Cloud session's Files over it")
        view.openTerminal(session)
        #expect(view.terminals.filesBeside && view.terminals.cloudFiles?.isHidden == false)
        let kept = Support.defaults()
        kept.set(true, forKey: TerminalsView.filesKey)
        #expect(try ChannelsViewTests.terminals(.light, defaults: kept).filesShown, "whether the Files show is not read back on this Mac")
        view.terminals.toggleFiles()
        #expect(!view.terminals.filesBeside && view.terminals.cloudFiles?.isHidden == true && view.terminals.header.files == false)
        view.terminals.endCloud()
        #expect(view.terminals.cloudFiles == nil)
    }
}
