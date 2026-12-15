import AppKit
import Foundation
import SailAPI
import SailKitTestSupport
import SailSession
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
        let panel = TerminalsPanelModel()
        panel.reach = { SailClient(transport: transport, token: "tok") }
        panel.channelName = { $0 == channel ? "app" : nil }
        return panel
    }

    static func recorded(_ names: String...) throws -> RecordedServer {
        RecordedServer(try names.map { try Exchange($0, in: "wire") })
    }

    /// The panel's Cloud rows read: their titles, by computer.
    static func listed(_ panel: TerminalsPanelModel) -> [String: [String]] {
        guard case let .listed(groups) = panel.cloud else { return [:] }
        return Dictionary(uniqueKeysWithValues: groups.map { ($0.said, $0.rows.map(\.title)) })
    }

    /// The first read says it loads; then each running computer under `# channel / thread` and a row a session, by the title its
    /// owner gave it, else what it runs, one another client holds said so.
    @Test func theCloudsComputersAreListedUnderTheirThreads() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        let read = panel.refresh()
        #expect(panel.cloud == .loading)
        await read?.value
        #expect(Self.listed(panel) == ["# app / Fix the flaky upload test": ["API server", "Shell", "Shell"]])
        #expect(["app-claude", "app-shell", "app-held"].map { panel.cloudRow(Self.id($0))?.elsewhere } == [false, false, true])
        #expect(panel.cloudRow(Self.id("app-claude"))?.given == "API server" && panel.cloudRow(Self.id("app-shell"))?.given == nil)
    }

    /// None running lists no computer; a refusal says the server's words; no one signed in, no Cloud and nothing asked.
    @Test func noneRefusedAndSignedOutAreSaid() async throws {
        let empty = Self.panel(try Self.recorded("terminals-empty"))
        await empty.refresh()?.value
        #expect(empty.cloud == .listed([]))
        let refused = Self.panel(try Self.recorded("refusal-terminals-forbidden"))
        await refused.refresh()?.value
        #expect(refused.cloud == .failed("This credential acts for no person. Use a credential bound to a person."))
        let out = TerminalsPanelModel()
        #expect(out.refresh() == nil && out.cloud == .signedOut)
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
        panel.reach = { nil }
        #expect(panel.told(.connection) == nil && panel.cloud == .signedOut && panel.renaming == nil)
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
        #expect(panel.cloudRow(Self.id("app-shell"))?.title == "Build")
        await panel.refresh()?.value
        #expect(panel.cloudRow(Self.id("app-shell"))?.title == "Shell", "a read asked after the answer is the server's word")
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
        #expect(panel.cloudRow(Self.id("app-shell"))?.given == "Build" && held.routes.last == Self.patch + "app-shell")
    }

    /// Refused, the title read is shown again and the refusal said under its row, until the next rename begins.
    @Test func aRefusedTitleIsTakenBackAndSaid() async throws {
        let refusal = try Exchange("refusal-terminals-forbidden", in: "wire")
        let server = RecordedServer([try Exchange("terminals", in: "wire"), Exchange(method: "PATCH", path: "/v1/threads/\(Self.thread)/terminal/sessions/app-claude", status: 403, body: refusal.body)])
        let panel = Self.panel(server)
        await panel.refresh()?.value
        panel.beginRename(Self.id("app-claude"))
        await panel.endRename(Self.id("app-claude"), typed: "Build")?.value
        #expect(panel.cloudRow(Self.id("app-claude"))?.title == "API server")
        #expect(panel.refused == TerminalsPanelModel.Refused(row: Self.id("app-claude"), why: "This credential acts for no person. Use a credential bound to a person."))
        panel.beginRename(Self.id("app-claude"))
        #expect(panel.refused == nil)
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
        #expect(panel.cloudRow(claude)?.title == "Claude Code" && panel.cloudRow(claude)?.given == nil)
    }

    /// One of this Mac's terminals renamed is named as typed by its place, and nothing is sent.
    @Test func thisMacsTerminalIsNamedByItsPlace() async throws {
        let server = try Self.recorded("terminals")
        let panel = Self.panel(server)
        var named: [String] = []
        panel.onRename = { named.append("\($0): \($1)") }
        panel.show(mac: "Ada's Mac", [LocalTerminals.Row(session: "mac-a", title: "Home", detail: "Your home folder")], chosen: "mac-a")
        panel.beginRename("mac-a")
        #expect(panel.endRename("mac-a", typed: " sail ") == nil)
        let asked = await server.requests
        #expect(named == ["mac-a:  sail "] && panel.renaming == nil && asked.isEmpty)
    }

    /// A click acts on its first click at once: one of this Mac's chosen, a Cloud session's thread's Terminal asked for; a
    /// double-click then renames only the row its first click was on.
    @Test func theFirstClickActsAtOnceAndADoubleClickRenamesTheRowItChose() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        var acted: [String] = []
        panel.onChoose = { session, _ in acted.append("chose \(session)") }
        panel.onOpen = { acted.append("opened \($0.session)") }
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

    /// Only the row whose terminal the main surface shows is chosen, one of this Mac's: a Cloud row opened, which opens in its
    /// thread, is not, nor once Terminals shows again with this Mac's terminal in its main surface; with none there, no row is.
    @Test func onlyTheRowTheMainSurfaceShowsIsChosen() async throws {
        let panel = Self.panel(try Self.recorded("terminals"))
        await panel.refresh()?.value
        let mac = [LocalTerminals.Row(session: "mac-a", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-b", title: "sail", detail: "")]
        panel.show(mac: "Ada's Mac", mac, chosen: "mac-a")
        let ids = mac.map(\.session) + ["app-claude", "app-shell", "app-held"].map(Self.id)
        #expect(ids.filter(panel.isChosen) == ["mac-a"])
        panel.clicked(Self.id("app-claude"), count: 1)
        #expect(ids.filter(panel.isChosen) == ["mac-a"])
        panel.show(mac: "Ada's Mac", mac, chosen: "mac-a")
        #expect(ids.filter(panel.isChosen) == ["mac-a"])
        panel.show(mac: "Ada's Mac", mac, chosen: nil)
        #expect(ids.filter(panel.isChosen).isEmpty)
    }

    /// A Cloud session chosen leaves Terminals for its thread in its channel's threads and asks the thread's Terminal drawer for
    /// that session; once the thread is read, the drawer is open.
    @Test func aCloudRowOpensItsThreadsTerminalDrawerOnItsSession() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view
        view.show(.terminals)
        try #require(view.terminalsChosen)
        let row = TerminalsPanelModel.CloudRow(thread: Wire.thread, channel: Wire.channel, session: "app-held", given: nil, title: "Shell", elsewhere: true)
        view.terminalsPanel.onOpen(row)
        #expect(view.destination == .home && view.place == .channel(Wire.channel, part: .threads, thread: Wire.thread))
        #expect(view.pane.chosenSession?.thread == Wire.thread && view.pane.chosenSession?.session == "app-held")
        let owner = try #require(bench.store.me?.person.id)
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 0) { $0["owner"] = owner })
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0))
        await bench.until { view.pane.header != nil }
        #expect(view.pane.drawers == [.terminal])
    }
}
