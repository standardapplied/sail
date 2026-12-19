import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailVT
import Testing

/// The sound a test hears: how many times it played.
@MainActor final class HeardSound: AttentionSound {
    private(set) var plays = 0

    func play() {
        plays += 1
    }
}

/// The notifications a test reads: each posted, each withdrawn, and whether the system lets the app post.
@MainActor final class ReadNotices: AttentionNotices {
    var allows = true
    private(set) var posted: [AttentionNotice] = []
    private(set) var withdrawn: [String] = []

    func post(_ notice: AttentionNotice) async -> Bool {
        if allows { posted.append(notice) }
        return allows
    }

    func withdraw(_ terminal: String) {
        withdrawn.append(terminal)
    }
}

/// What every terminal the app holds asks of the person, heard in one place, over doors a test plays, in windows never ordered in:
/// a hidden terminal of this Mac's, a thread's terminal out of sight and a parked Cloud pane each mark their row, count on the rail
/// and clear as they are shown; the terminal looked at raises nothing, nor does replayed history; the sound, the notification and the
/// Dock's bounce, and the two settings; a notification's click shows its terminal.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalAlertsTests {
    init() {
        ExitWatch.install()
    }

    /// The alerts a test listens with: its sound and notices the test's, the app in front and every window key while `front`.
    @MainActor final class Heard {
        let alerts = TerminalAlerts(defaults: Support.defaults())
        let sound = HeardSound()
        let notices = ReadNotices()
        var front = true
        var bounces = 0

        init() {
            alerts.sound = sound
            alerts.notices = notices
            alerts.active = { [weak self] in self?.front ?? false }
            alerts.key = { _ in true }
            alerts.bounce = { [weak self] in self?.bounces += 1 }
        }

        /// Why `terminal` wants the person, in its row's words.
        func said(_ terminal: String) -> String? {
            alerts.attentions[terminal]?.said
        }
    }

    typealias Bench = TerminalsPlaceTests.Bench
    typealias Kept = KeptTerminalsTests.Kept

    /// This Mac's place heard by `heard`, with two terminals: the first hidden, the second chosen and shown.
    static func twoTerminals(_ heard: Heard) async throws -> (bench: Bench, hidden: String, shown: String) {
        let bench = try Bench()
        bench.view.alerts = heard.alerts
        let sessions = try await TerminalsLifeTests.opened(2, in: bench)
        try #require(bench.view.model.chosen == sessions[1] && bench.view.panes[sessions[0]]?.isHidden == true)
        return (bench, sessions[0], sessions[1])
    }

    /// The side panel's model over `bench`'s rows, reading `heard`.
    static func panel(_ bench: Bench, _ heard: Heard) -> TerminalsPanelModel {
        let panel = TerminalsPanelModel(defaults: Support.defaults())
        panel.alerts = heard.alerts
        panel.show(mac: "", bench.view.rows, chosen: bench.view.shownID)
        return panel
    }

    nonisolated static let bell = "\u{07}", note = "\u{1b}]777;notify;Build;done in 3s\u{07}", plainNote = "\u{1b}]9;Deploy finished\u{07}"
    /// The program titles its terminal `title` (OSC 2): told on the same path as what it asks, after it, so a test that sees the
    /// title knows what was printed before it was heard.
    nonisolated static func titled(_ title: String) -> String {
        "\u{1b}]2;\(title)\u{07}"
    }

    /// A program status report (OSC 7501) of `body`.
    nonisolated static func status(_ body: String) -> String {
        "\u{1b}]7501;\(body)\u{07}"
    }

    /// Each way a program asks, from a hidden terminal of this Mac's: its row leads with the needs-you glyph (the failed one for
    /// work that failed) over its program's mark and says what it wants at its end, the rail counts it, the sound plays once; the
    /// other terminal's row is as it was; shown, it wants the person no longer.
    @Test(arguments: [
        (Self.bell, "Wants you", StatusGlyph.needsYou), (Self.note, "Build", .needsYou), (Self.plainNote, "Deploy finished", .needsYou),
        (Self.status("state=blocked:kind=question:app=claude-code"), "Asked a question", .needsYou), (Self.status("state=blocked:kind=permission"), "Needs permission", .needsYou),
        (Self.status("state=done:app=codex"), "Finished", .needsYou), (Self.status("state=error"), "Failed", .failed),
    ])
    func aHiddenTerminalOfThisMacsMarksItsRowAndClearsWhenShown(_ printed: String, _ said: String, _ glyph: StatusGlyph) async throws {
        let heard = Heard()
        let (bench, hidden, shown) = try await Self.twoTerminals(heard)
        bench.door.print(hidden, printed)
        try #require(await Support.until { heard.said(hidden) == said }, "the hidden terminal's row says \(heard.said(hidden) ?? "nothing")")
        let panel = Self.panel(bench, heard)
        let rows = panel.rows
        let row = try #require(rows.first { $0.session == hidden }), other = try #require(rows.first { $0.session == shown })
        #expect(row.glyph(wanted: panel.wants(hidden)) == .status(glyph, said: glyph == .failed ? "Failed" : "Needs you"))
        #expect(row.accessory(wanted: panel.wants(hidden)) == .word(said))
        #expect(panel.wants(shown) == nil && other.glyph(wanted: nil) == other.glyph && other.accessory(wanted: nil) == .none)
        #expect(heard.alerts.count == 1 && heard.sound.plays == 1 && heard.notices.posted.isEmpty && heard.bounces == 0)
        bench.view.choose(hidden)
        #expect(await Support.until { heard.alerts.count == 0 && panel.wants(hidden) == nil }, "showing the terminal did not clear it")
        #expect(row.glyph(wanted: panel.wants(hidden)) == row.glyph)
    }

    /// The terminal the person is looking at raises nothing: no mark, no count, no sound.
    @Test func theTerminalLookedAtRaisesNothing() async throws {
        let heard = Heard()
        let (bench, _, shown) = try await Self.twoTerminals(heard)
        bench.door.print(shown, Self.bell + Self.note + Self.status("state=blocked:kind=question") + Self.titled("asked"))
        try #require(await Support.until { bench.view.rows.contains { $0.title == "asked" } }, "the title it set after asking was never told")
        #expect(heard.alerts.count == 0 && heard.sound.plays == 0)
    }

    /// The program saying it works again takes back what it asked; a bell stays until the terminal is shown.
    @Test func theProgramWorkingAgainTakesBackWhatItAsked() async throws {
        let heard = Heard()
        let (bench, hidden, _) = try await Self.twoTerminals(heard)
        bench.door.print(hidden, Self.status("state=blocked:kind=question:app=codex"))
        try #require(await Support.until { heard.said(hidden) == "Asked a question" })
        bench.door.print(hidden, Self.status("state=working:app=codex"))
        #expect(await Support.until { heard.alerts.count == 0 }, "working again did not take the question back")
        bench.door.print(hidden, Self.bell)
        try #require(await Support.until { heard.said(hidden) == "Wants you" })
        bench.door.print(hidden, Self.status("state=working:app=codex") + Self.titled("worked"))
        try #require(await Support.until { bench.view.rows.contains { $0.title == "worked" } }, "the title it set after working was never told")
        #expect(heard.said(hidden) == "Wants you", "working took a bell back")
    }

    /// Each split's row marks its own terminal: a split out of sight, one of its terminals asks, and only its row says so.
    @Test func eachSplitsRowMarksItsOwnTerminal() async throws {
        let heard = Heard()
        let bench = try Bench()
        bench.view.alerts = heard.alerts
        let first = try await TerminalsLifeTests.opened(1, in: bench)[0]
        let second = try await TerminalSplitsTests.split(bench, .sideBySide)
        let alone = try await bench.opened()
        try #require(await Support.until(10) { bench.view.panes[alone]?.attachedOnce == true })
        try #require(bench.view.shownSessions == [alone])
        bench.door.print(second, Self.status("state=blocked:kind=permission"))
        try #require(await Support.until { heard.said(second) == "Needs permission" })
        #expect(heard.said(first) == nil && heard.alerts.count == 1)
        bench.view.choose(first)
        #expect(await Support.until { heard.alerts.count == 0 }, "showing its split did not clear it")
    }

    /// A terminal closed while it wants the person is forgotten: the rail counts it no longer.
    @Test func aTerminalClosedIsForgotten() async throws {
        let heard = Heard()
        let (bench, hidden, _) = try await Self.twoTerminals(heard)
        bench.door.print(hidden, Self.bell)
        try #require(await Support.until { heard.alerts.count == 1 })
        TerminalsAtADoor.close(hidden, in: bench.view, window: bench.window)
        #expect(await Support.until { heard.alerts.count == 0 && bench.view.panes[hidden] == nil }, "a closed terminal still wants the person")
    }

    /// While the app is not in front a notification is posted, titled as the terminal's row and saying what it wants in the
    /// program's own words, and the Dock does not bounce; a bell and the notification after it sound once and leave one
    /// notification's words; shown, the notification is taken back.
    @Test func behindTheAppANotificationSaysWhichTerminalAndWhatItWants() async throws {
        let heard = Heard()
        let (bench, hidden, _) = try await Self.twoTerminals(heard)
        heard.front = false
        heard.alerts.title = { terminal in bench.view.rows.first { $0.session == terminal }?.title }
        let title = try #require(bench.view.rows.first { $0.session == hidden }?.title)
        bench.door.print(hidden, Self.bell + Self.status("state=blocked:kind=question:app=codex:msg=V2hpY2ggYnJhbmNoPw=="))
        try #require(await Support.until { heard.notices.posted.last?.body == "Which branch?" }, "posted \(heard.notices.posted)")
        #expect(heard.notices.posted.allSatisfy { $0.terminal == hidden && $0.title == title })
        #expect(heard.sound.plays == 1 && heard.bounces == 0)
        heard.front = true
        bench.view.choose(hidden)
        #expect(await Support.until { heard.notices.withdrawn.contains(hidden) && heard.alerts.count == 0 }, "showing it did not take its notification back")
    }

    /// Where the system lets no notification be posted, or the setting is off, the Dock bounces once instead and the row, the
    /// count and the sound are as ever; with the sound's setting off nothing plays. Both settings are kept on this Mac.
    @Test func withNoNotificationTheDockBouncesAndTheSettingsAreKept() async throws {
        let heard = Heard()
        let (bench, hidden, shown) = try await Self.twoTerminals(heard)
        heard.front = false
        heard.notices.allows = false
        bench.door.print(hidden, Self.bell)
        try #require(await Support.until { heard.bounces == 1 }, "a refused notification did not bounce the Dock")
        #expect(heard.notices.posted.isEmpty && heard.sound.plays == 1 && heard.alerts.count == 1)
        heard.notices.allows = true
        heard.alerts.notifies = false
        heard.alerts.sounds = false
        bench.door.print(shown, Self.note)
        try #require(await Support.until { heard.alerts.count == 2 })
        #expect(heard.bounces == 2 && heard.notices.posted.isEmpty && heard.sound.plays == 1)
        let defaults = Support.defaults()
        let fresh = TerminalAlerts(defaults: defaults)
        #expect(fresh.sounds && fresh.notifies, "a setting is not on until turned off")
        fresh.sounds = false
        fresh.notifies = false
        let again = TerminalAlerts(defaults: defaults)
        #expect(!again.sounds && !again.notifies)
    }

    /// A terminal in sight while the app is not in front is not looked at: it asks; the app coming to the front shows it to the
    /// person, and it wants them no longer.
    @Test func aTerminalInSightBehindTheAppAsksUntilTheAppComesForward() async throws {
        let heard = Heard()
        let (bench, _, shown) = try await Self.twoTerminals(heard)
        heard.front = false
        bench.door.print(shown, Self.status("state=done"))
        try #require(await Support.until { heard.said(shown) == "Finished" })
        heard.front = true
        heard.alerts.lookSoon()
        #expect(await Support.until { heard.alerts.count == 0 }, "the app coming forward did not clear the terminal in sight")
    }

    // MARK: Cloud sessions

    /// A thread's terminal heard by `heard`, in a window never ordered in, session `app-a` attached and shown.
    static func cloud(_ heard: Heard, holding sessions: [String] = ["app-a"]) async throws -> (kept: Kept, window: NSWindow, id: String) {
        let kept = try await KeptTerminalsTests.kept(holding: sessions, alerts: heard.alerts)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = kept.holder
        try await KeptTerminalsTests.show("app-a", kept)
        return (kept, window, CloudSession.id(thread: ThreadPaneTests.asking, session: "app-a"))
    }

    /// A Cloud row as the side panel lists `id`'s session.
    static func row(_ elsewhere: Bool = false) -> TerminalsPanelModel.CloudRow {
        TerminalsPanelModel.CloudRow(thread: ThreadPaneTests.asking, channel: "c", session: "app-a", given: nil, title: "Shell", elsewhere: elsewhere)
    }

    /// A thread's Terminal drawer out of sight (its thread left, its drawer shut): its session's program asks, its Cloud row is
    /// marked and the rail counts it; in sight again, it wants the person no longer. A row that says Open elsewhere keeps saying so.
    @Test func aThreadsTerminalOutOfSightMarksItsCloudRowAndClearsWhenShown() async throws {
        let heard = Heard()
        let (kept, window, id) = try await Self.cloud(heard)
        _ = window
        kept.holder.isHidden = true
        kept.door.print("app-a", Self.status("state=blocked:kind=question:app=claude-code"))
        try #require(await Support.until { heard.said(id) == "Asked a question" }, "the drawer's terminal says \(heard.said(id) ?? "nothing")")
        let wanted = heard.alerts.attentions[id]
        #expect(Self.row().glyph(wanted: wanted) == .status(.needsYou, said: "Needs you") && Self.row().accessory(wanted: wanted) == .word("Asked a question"))
        #expect(Self.row(true).accessory(wanted: wanted) == .word(ThreadWords.openElsewhere))
        #expect(Self.row().glyph(wanted: nil) == .mark(.line(.terminal), said: nil) && Self.row().accessory(wanted: nil) == .none)
        #expect(heard.alerts.count == 1 && heard.sound.plays == 1)
        kept.holder.isHidden = false
        #expect(await Support.until { heard.alerts.count == 0 }, "the drawer in sight again did not clear it")
    }

    /// A Cloud pane parked with the app (its terminal ended, lent to no one) is heard still; borrowed again and shown, it wants
    /// the person no longer.
    @Test func aParkedCloudPaneIsHeardAndClearsWhenBorrowedAndShown() async throws {
        let heard = Heard()
        let (kept, window, id) = try await Self.cloud(heard)
        _ = window
        let pane = try #require(kept.terminal.pane)
        kept.terminal.end()
        try #require(pane.superview == nil && kept.kept.pane(CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a")) === pane, "the pane was not parked")
        kept.door.print("app-a", Self.note)
        try #require(await Support.until { heard.said(id) == "Build" }, "a parked pane was not heard")
        #expect(heard.alerts.count == 1 && heard.sound.plays == 1)
        var machine = try #require(kept.bench.view.pane.machine)
        machine.panes = kept.kept
        machine.alerts = heard.alerts
        let again = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: kept.bench.view.pane.sessionMemory, holder: kept.bench.view.pane, current: { true },
            look: .light, mono: kept.bench.view.pane.mono, titleFont: kept.bench.view.pane.titleFont
        )
        again.frame = kept.holder.bounds
        kept.holder.addSubview(again)
        again.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        again.start()
        try #require(again.pane === pane && !pane.isHidden, "the parked pane was not borrowed")
        #expect(await Support.until { heard.alerts.count == 0 }, "the pane shown again did not clear it")
        again.end()
    }

    /// History replayed as a session attaches raises nothing, whatever it holds; what its program asks after it does.
    @Test func replayedHistoryRaisesNothing() async throws {
        let heard = Heard()
        heard.front = false
        let kept = try await KeptTerminalsTests.kept(holding: ["app-a"], alerts: heard.alerts)
        let history = Self.bell + Self.note + Self.status("state=blocked:kind=question:app=codex") + "history\r\n"
        kept.door.replayOnAttach("app-a", chunks: [Array(history.utf8)], every: 0, redraw: Array("drawn\r\n".utf8))
        try await KeptTerminalsTests.show("app-a", kept)
        let screen = try #require(kept.terminal.pane?.session?.screen)
        try #require(await Support.until { (try? screen.text())?.contains("history") == true }, "the history never reached the screen")
        kept.door.print("app-a", Self.bell)
        try #require(await Support.until { heard.notices.posted.count == 1 }, "what was asked after the history was not heard")
        #expect(heard.alerts.count == 1 && heard.sound.plays == 1 && heard.notices.posted.map(\.body) == ["Wants you"] && heard.bounces == 0, "history asked for the person too")
    }

    /// A Cloud pane let go or ended is forgotten.
    @Test func aCloudPaneEndedIsForgotten() async throws {
        let heard = Heard()
        let (kept, window, id) = try await Self.cloud(heard)
        _ = window
        kept.holder.isHidden = true
        kept.door.print("app-a", Self.bell)
        try #require(await Support.until { heard.said(id) != nil })
        kept.kept.end(CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a"))
        #expect(heard.alerts.count == 0)
    }

    // MARK: The shell

    /// The rail's Terminals counts the terminals that want the person, and a notification's click shows its terminal in
    /// Terminals, whose title is its row's.
    @Test func theRailCountsThemAndANotificationsClickShowsItsTerminal() async throws {
        let (shell, _, door) = try await TerminalsShellTests.shell()
        shell.alerts.sound = nil
        shell.alerts.bounce = {}
        shell.alerts.active = { false }
        let first = try await TerminalsShellTests.opened(shell), second = try await TerminalsShellTests.opened(shell)
        try #require(await Support.until(10) { shell.terminals.panes[first]?.attachedOnce == true && shell.terminals.panes[second]?.attachedOnce == true })
        shell.show(.home)
        door.print(first, Self.bell)
        door.print(second, Self.status("state=done"))
        try #require(await Support.until { shell.model.terminalsWanting == 2 }, "the rail counts \(shell.model.terminalsWanting)")
        #expect(shell.title(ofTerminal: first) == shell.terminals.rows.first { $0.session == first }?.title && shell.title(ofTerminal: "gone") == nil)
        shell.alerts.active = { true }
        shell.alerts.key = { _ in true }
        shell.showTerminal(first)
        #expect(shell.model.destination == .terminals && shell.terminals.model.chosen == first)
        #expect(await Support.until { shell.alerts.attentions[first] == nil }, "the terminal shown still wants the person")
        #expect(shell.model.terminalsWanting == 1 && shell.alerts.attentions[second] != nil, "showing one terminal cleared another, in sight only as Terminals came")
        shell.showTerminal("gone")
        #expect(shell.model.destination == .terminals)
    }
}
