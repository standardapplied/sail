import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailSurface
import SailTerminal
import SailTerminalView
import SailTerminalWire
import Testing

/// A wait a test lets pass when it chooses: the clock an end's sentence and a told sentence wait on.
@MainActor final class HeldNaps {
    private var held: [CheckedContinuation<Void, Never>] = []

    var count: Int {
        held.count
    }

    func nap(_: Duration) async {
        await withCheckedContinuation { held.append($0) }
    }

    func pass() {
        let passing = held
        held = []
        passing.forEach { $0.resume() }
    }
}

/// The Terminals place's terminals over their life, on a host ``FakeRunnerDoor`` plays, in a window never ordered in: a new
/// terminal's text size and a pane that cannot be made; the launch's restore and what it keeps; New terminal while the host is
/// listed and after a listing failed; an end the host confirms, answers late or refuses, with End again and Close anyway; a shell
/// that exits by itself and one that ended otherwise; what the place tells and when; where the keys go.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalsLifeTests {
    init() {
        ExitWatch.install()
    }

    typealias Bench = TerminalsPlaceTests.Bench

    /// Bench's place with `count` terminals opened, each attached with nothing said over it.
    static func opened(_ count: Int, in bench: Bench) async throws -> [String] {
        try await bench.listed()
        var sessions: [String] = []
        for _ in 0 ..< count {
            sessions.append(try await bench.opened())
        }
        let attached = await Support.until(10) { bench.view.panes.values.allSatisfy { $0.attachedOnce && $0.status.says == nil } }
        try #require(attached, "the terminals did not attach: \(bench.view.panes.values.map { $0.status.says ?? "nothing said" })")
        return sessions
    }

    // MARK: New terminal

    /// A new terminal opens at the chosen terminal's text size, not the standard one.
    @Test func aNewTerminalTakesTheChosenTerminalsTextSize() async throws {
        let bench = try Bench()
        let first = try await Self.opened(1, in: bench)[0]
        let shown = try #require(bench.view.panes[first]).terminal
        shown.increaseFontSize(nil)
        shown.increaseFontSize(nil)
        try #require(shown.fontPoints > FontLadder.standard, "the text did not grow: \(shown.fontPoints)")
        let second = try await bench.opened()
        #expect(bench.view.panes[second]?.terminal.fontPoints == shown.fontPoints)
    }

    /// A pane that cannot be made leaves the list and the choice as they were, and says why in the place's banner for ten
    /// seconds, then goes.
    @Test func aPaneThatCannotBeMadeLeavesTheListAndTheChoice() async throws {
        let bench = try Bench()
        let sessions = try await Self.opened(3, in: bench)
        bench.view.choose(sessions[0])
        let naps = HeldNaps()
        bench.view.toldWait = { await naps.nap($0) }
        bench.view.makePane = { _, _, _ throws(ShellError) in throw .host("the terminal cannot start: no Metal device") }
        bench.view.newTerminal()
        #expect(bench.view.model.terminals.map(\.session) == sessions && bench.view.model.chosen == sessions[0] && bench.view.panes.count == 3)
        #expect(bench.view.bannerSays == "The terminal cannot start: no Metal device.")
        #expect(await Support.until { naps.count == 1 }, "its ten seconds never began")
        naps.pass()
        #expect(await Support.until { bench.view.bannerSays == nil }, "the sentence never went")
    }

    // MARK: The launch's listing

    /// At launch the host is listed: each kept terminal it still runs comes back in its kept place, attached without taking the
    /// keyboard and without a new session, its title kept, then every other session of this Mac's the app opened; the kept choice
    /// is chosen. What is kept is written back without the terminal the host no longer runs.
    @Test func theLaunchBringsBackWhatTheHostStillRunsAndForgetsTheRest() async throws {
        let bench = try Bench()
        bench.door.hold("mac-kept")
        bench.door.hold("mac-other")
        let kept = LocalTerminals.Kept(terminals: [
            LocalTerminals.Terminal(session: "mac-gone", folder: "/tmp"), LocalTerminals.Terminal(session: "mac-kept", folder: "/tmp", title: "vim"),
        ], chosen: "mac-kept")
        bench.defaults.set(try JSONEncoder().encode(kept), forKey: TerminalsView.keptKey)
        try await bench.listed()
        #expect(bench.view.model.terminals == [
            LocalTerminals.Terminal(session: "mac-kept", folder: "/tmp", title: "vim"), LocalTerminals.Terminal(session: "mac-other", folder: TerminalsPlaceTests.home),
        ])
        #expect(bench.view.model.chosen == "mac-kept" && bench.view.rows.map(\.title) == ["vim", LocalWords.home])
        #expect(await Support.until(10) { bench.door.attached("mac-kept") && bench.door.attached("mac-other") }, "the kept terminals never attached")
        #expect(bench.door.createsReceived == 0, "a kept terminal was opened again")
        let written = LocalTerminals.Kept(terminals: bench.view.model.terminals, chosen: "mac-kept")
        #expect(await Support.until { TerminalsView.stored(in: bench.defaults) == written }, "kept \(String(describing: TerminalsView.stored(in: bench.defaults)))")
    }

    /// A launch whose listing fails forgets nothing it kept, quitting too.
    @Test func aListingThatFailsForgetsNothingKept() async throws {
        let bench = try Bench()
        bench.door.refuseListing(with: HostRefusal(message: "Not now.", remedy: []))
        let kept = try JSONEncoder().encode(LocalTerminals.Kept(terminals: [LocalTerminals.Terminal(session: "mac-kept", folder: "/tmp")], chosen: "mac-kept"))
        bench.defaults.set(kept, forKey: TerminalsView.keptKey)
        bench.view.restore()
        try #require(await Support.until(10) { if case .failed = bench.view.listing { true } else { false } }, "the listing never failed: \(bench.view.listing)")
        bench.view.detachAll()
        #expect(bench.defaults.data(forKey: TerminalsView.keptKey) == kept)
    }

    /// New terminal pressed while the host is being listed opens once it is listed, beside what the listing brought back.
    @Test func newTerminalWhileTheHostIsListedOpensOnceItIs() async throws {
        let bench = try Bench()
        bench.door.hold("mac-kept")
        bench.door.holdSessionListings()
        bench.view.restore()
        bench.view.newTerminal()
        #expect(bench.view.listing == .listing && bench.view.model.terminals.isEmpty)
        bench.door.releaseSessionListings()
        #expect(await Support.until(10) { bench.view.model.terminals.count == 2 }, "\(bench.view.model.terminals)")
        #expect(bench.view.model.terminals.first?.session == "mac-kept" && bench.view.model.chosen == bench.view.model.terminals.last?.session)
    }

    /// New terminal after a listing failed lists the host again first, and opens once it answers; a failure says why in a sentence
    /// a person reads, the command offered to copy where there is one, with Try again.
    @Test func newTerminalAfterAFailedListingListsAgainThenOpens() async throws {
        let bench = try Bench()
        bench.door.refuseListing(with: HostRefusal(message: "Not now.", remedy: []))
        bench.view.restore()
        try #require(await Support.until(10) { if case .failed = bench.view.listing { true } else { false } }, "the listing never failed: \(bench.view.listing)")
        let saying = try #require(bench.view.saying)
        #expect(saying.title == TerminalsWords.unreached && saying.button == Said.tryAgain)
        bench.door.refuseListing(with: nil)
        bench.view.newTerminal()
        #expect(bench.view.listing == .listing)
        #expect(await Support.until(10) { bench.view.model.terminals.count == 1 }, "New terminal opened none: \(bench.view.listing)")
        #expect(bench.view.saying == nil && bench.view.failure == nil)
    }

    /// A host that cannot be talked to says so in the place: this Mac's terminal service, in words, no address, and the
    /// command that ends it offered to copy.
    @Test func aFailedListingSaysItsReasonAndOffersTheCommand() throws {
        let view = try ChannelsViewTests.terminals(.light)
        view.listed(.failure(.host(LocalHost.notAnswering(pid: 42), command: LocalHost.ending(42))))
        let failure = try #require(view.failure)
        view.layoutSubtreeIfNeeded()
        #expect(failure.accessibilityLabel() == TerminalsWords.unreached && failure.action?.title == Said.tryAgain)
        #expect(failure.said.command == "kill 42" && failure.said.string.contains("This Mac's terminal service is not answering. End it in Terminal with kill 42, then try again."))
        #expect(!failure.said.string.contains("terminal host") && !failure.said.string.contains(view.host.address.description))
    }

    // MARK: Ending

    /// An end the host confirms within the delay closes the terminal without a word.
    @Test func anEndTheHostConfirmsAtOnceIsNeverSaid() async throws {
        let bench = try Bench()
        let sessions = try await Self.opened(2, in: bench)
        let pane = try #require(bench.view.panes[sessions[1]])
        let naps = HeldNaps()
        pane.nap = { await naps.nap($0) }
        TerminalsAtADoor.close(sessions[1], in: bench.view, window: bench.window)
        #expect(await Support.until(10) { bench.view.panes[sessions[1]] == nil }, "the terminal never went")
        #expect(pane.status.says == nil && bench.view.model.terminals.map(\.session) == [sessions[0]])
        naps.pass()
        #expect(pane.status.says == nil, "answered within the delay: never said")
    }

    /// An end the host has not answered once the delay passes says the terminal is ending; answered, it goes.
    @Test func anEndStillUnansweredAfterTheDelayIsSaid() async throws {
        let bench = try Bench()
        defer { bench.door.releaseKills() }
        let session = try await Self.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session])
        let naps = HeldNaps()
        pane.nap = { await naps.nap($0) }
        bench.door.holdKills()
        TerminalsAtADoor.close(session, in: bench.view, window: bench.window)
        #expect(await Support.until(5) { naps.count == 1 }, "the delay never began")
        #expect(pane.status.says == nil)
        naps.pass()
        #expect(await Support.until(5) { pane.status.says == "Ending this terminal…" }, "the pane says \(pane.status.says ?? "nothing")")
        bench.door.releaseKills()
        #expect(await Support.until(10) { bench.view.panes[session] == nil })
    }

    /// An end the host refuses keeps the terminal, saying it may still run, with End again and Close anyway: End again, once the
    /// host allows it, ends it; Close anyway takes the terminal away and leaves its session running.
    @Test(arguments: [true, false])
    func anUnconfirmedEndOffersEndAgainAndCloseAnyway(endAgain: Bool) async throws {
        let bench = try Bench()
        let sessions = try await Self.opened(2, in: bench)
        let pane = try #require(bench.view.panes[sessions[1]])
        let words = "Session '\(pane.name)' is not yours."
        bench.door.refuseKills(saying: words)
        TerminalsAtADoor.close(sessions[1], in: bench.view, window: bench.window)
        #expect(await Support.until(10) { pane.status.offers == [TerminalsWords.endAgain, TerminalsWords.closeAnyway] }, "the pane says \(pane.status.says ?? "nothing")")
        #expect(pane.status.says == EndOutcome.mayStillRun(["This terminal"], [words], onThisMac: true) + " Close anyway leaves it there.")
        #expect(bench.view.panes[sessions[1]] === pane && bench.view.model.chosen == sessions[1] && bench.door.sessions.contains(pane.name))
        bench.door.refuseKills(saying: nil)
        #expect(pane.press(endAgain ? TerminalsWords.endAgain : TerminalsWords.closeAnyway))
        #expect(await Support.until(10) { bench.view.panes[sessions[1]] == nil }, "the terminal never went")
        #expect(bench.view.model.terminals.map(\.session) == [sessions[0]])
        #expect(await Support.until(10) { bench.door.sessions.contains(pane.name) != endAgain }, "the session at the host: \(bench.door.sessions)")
    }

    /// A shell that exits by itself takes its terminal away; one that ended otherwise stays, its row saying when and how, until
    /// it runs again.
    @Test func aShellThatExitsGoesAndOneThatEndedOtherwiseSaysSo() async throws {
        let bench = try Bench()
        let sessions = try await Self.opened(2, in: bench)
        bench.door.exit(sessions[0], saying: "exited(0)")
        #expect(await Support.until(10) { bench.view.panes[sessions[0]] == nil }, "the exited shell's terminal stayed")
        bench.door.exit(sessions[1], saying: "exited(3)")
        #expect(await Support.until(10) { bench.view.model.terminal(sessions[1])?.ended != nil }, "the ended terminal was never said ended")
        let detail = try #require(bench.view.rows.first?.detail)
        #expect(detail.hasPrefix("Ended ") && detail.hasSuffix(" · exit 3") && bench.view.panes[sessions[1]] != nil, "\(detail)")
        try #require(bench.view.panes[sessions[1]]).openAgain()
        #expect(await Support.until(10) { bench.view.model.terminal(sessions[1])?.ended == nil }, "running again, it still says it ended")
    }

    /// The terminal shown going, the next row of the side panel shows in its place, the Cloud's first after this Mac's last; with
    /// no row left, the place's empty state.
    @Test func theTerminalShownGivesWayToTheNextRowTheCloudsAfterThisMacs() async throws {
        let bench = try Bench()
        let sessions = try await Self.opened(2, in: bench)
        var shown: [String] = []
        bench.view.cloudOrder = { ["t1/s1"] }
        bench.view.onShowCloud = { shown.append($0) }
        bench.view.choose(sessions[1])
        bench.door.exit(sessions[1], saying: "exited(0)")
        #expect(await Support.until(10) { bench.view.panes[sessions[1]] == nil }, "the exited shell's terminal stayed")
        #expect(shown == ["t1/s1"], "it showed \(shown)")
        bench.view.cloudOrder = { [] }
        bench.view.choose(sessions[0])
        bench.door.exit(sessions[0], saying: "exited(0)")
        #expect(await Support.until(10) { bench.view.panes.isEmpty }, "the exited shell's terminal stayed")
        #expect(bench.view.shownID == nil && bench.view.model.terminals.isEmpty && shown == ["t1/s1"])
    }

    /// A title or folder report that changes nothing draws nothing; one that changes the list draws it once, and asks the disk
    /// about a folder only when a shell reports one; what is kept is written once, on the next turn, however many changes come in
    /// this one.
    @Test func aReportThatChangesNothingDrawsNothing() async throws {
        let bench = try Bench()
        let session = try await Self.opened(1, in: bench)[0]
        let pane = try #require(bench.view.panes[session])
        var told = 0, asked = 0
        bench.view.onChange = { told += 1 }
        bench.view.isFolder = { _ in
            asked += 1
            return true
        }
        pane.onEvent(pane, .screen(.workingDirectory("file:///Users/uday/src")))
        #expect(told == 1 && asked == 1 && bench.view.rows.first?.detail == "~/src")
        pane.onEvent(pane, .screen(.title("vim")))
        pane.onEvent(pane, .screen(.title("vim")))
        pane.onEvent(pane, .screen(.title("vim")))
        #expect(told == 2 && asked == 1 && bench.view.rows.first?.title == "vim", "told \(told) times, the disk asked \(asked) times")
        #expect(TerminalsView.stored(in: bench.defaults)?.terminals.first?.title != "vim", "written in the turn it changed")
        #expect(await Support.until { TerminalsView.stored(in: bench.defaults)?.terminals.first?.title == "vim" }, "never written")
    }

    /// An end is said as Ended and its time as the locale tells the time, then an exit's code unless it is 0, any other end as the
    /// host said it.
    @Test func anEndIsSaidWithItsTime() throws {
        let at = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 11, minute: 2)))
        let british = Locale(identifier: "en_GB")
        #expect(TerminalsView.said(.ended("exited(3)"), at: at, locale: british) == "Ended 11:02 · exit 3")
        #expect(TerminalsView.said(.ended("exited(0)"), at: at, locale: british) == "Ended 11:02")
        #expect(TerminalsView.said(.hostRestarted, at: at, locale: british) == "Ended 11:02 · the host restarted, which ends every session it held")
        let american = TerminalsView.said(.ended("exited(255)"), at: at, locale: Locale(identifier: "en_US"))
        #expect(american.hasPrefix("Ended 11:02") && american.hasSuffix("AM · exit 255"), "\(american)")
    }

    // MARK: What the place tells

    /// A sentence told while the place is hidden waits, unsaid and untimed, until it shows; then its ten seconds start.
    @Test func aToldSentenceWaitsForThePlaceAndTheNewerReplacesTheOlder() async throws {
        let view = try ChannelsViewTests.terminals(.light)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let naps = HeldNaps()
        view.toldWait = { await naps.nap($0) }
        view.isHidden = true
        view.tell("Another copy's terminals were handed over.")
        await Task.yield()
        #expect(view.bannerSays == nil && naps.count == 0, "said or timed while hidden")
        view.isHidden = false
        #expect(view.bannerSays == "Another copy's terminals were handed over.")
        #expect(await Support.until { naps.count == 1 }, "its ten seconds never began")
        naps.pass()
        #expect(await Support.until { view.bannerSays == nil }, "the sentence never went")
    }

    /// The older sentence's time leaves the newer said; the newer's own time hides it.
    @Test func theOlderSentencesTimeLeavesTheNewerSaid() async throws {
        let view = try ChannelsViewTests.terminals(.light)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        var naps: [HeldNaps] = []
        view.toldWait = { duration in
            let nap = HeldNaps()
            naps.append(nap)
            await nap.nap(duration)
        }
        view.tell("The older.")
        view.tell("The newer.")
        try #require(await Support.until { naps.count == 2 && naps.allSatisfy { $0.count == 1 } }, "the waits never began")
        naps[0].pass()
        await Task.yield()
        #expect(view.bannerSays == "The newer.")
        naps[1].pass()
        #expect(await Support.until { view.bannerSays == nil }, "the newer was never hidden")
    }

    // MARK: Keys

    /// The keys go to the chosen terminal where the place shows: after a close, the next terminal takes them; hidden, it takes
    /// none.
    @Test func theKeysGoToTheChosenTerminalOnlyWhereThePlaceShows() async throws {
        let bench = try Bench()
        let sessions = try await Self.opened(3, in: bench)
        bench.view.choose(sessions[1])
        #expect(bench.window.firstResponder === bench.view.panes[sessions[1]]?.terminal)
        bench.door.exit(sessions[1], saying: "exited(0)")
        #expect(await Support.until(10) { bench.view.panes[sessions[1]] == nil }, "the terminal never went")
        #expect(bench.view.model.chosen == sessions[2] && bench.window.firstResponder === bench.view.panes[sessions[2]]?.terminal)
        bench.window.makeFirstResponder(nil)
        bench.view.isHidden = true
        bench.view.choose(sessions[0])
        #expect(bench.window.firstResponder !== bench.view.panes[sessions[0]]?.terminal, "a hidden terminal took the keys")
    }
}
