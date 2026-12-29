import AppKit
import Foundation
import SailAPI
import SailTerminalWire
import SailKitTestSupport
import SailLook
import SailRenderer
import SailSession
@testable import SailShell
import SailTerminal
@testable import SailTerminalView
import Testing

/// Terminals kept attached while hidden, over the store and a runner's door a test plays, in no window: a Cloud session shown again
/// asks nothing and is the same session and screen; at most six Cloud panes are kept, the least recent let go; a memory warning lets
/// every hidden one go; a hidden Cloud pane is parked at its host; a hidden terminal lets its drawing go after a minute, on a clock
/// the test holds; signing out lets every Cloud pane go; one that ended or whose computer stopped meanwhile is never attached by a
/// ticket that would start it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct KeptTerminalsTests {
    typealias Bench = ChannelsViewTests.Bench
    typealias Computer = ThreadComputerTests

    /// A thread's terminal of the asking thread on its running computer, the door holding `sessions` live, its hidden panes waiting
    /// on `clock`, in `holder`, which a test hides as a place going out of sight would; its panes heard by `alerts`, where given.
    struct Kept {
        let bench: Bench
        let door: FakeRunnerDoor
        let terminal: ThreadTerminal
        let kept: CloudPanes
        let clock: HeldClock
        let holder: NSView
        /// The sessions the door holds, as each listing lists them.
        let names: [String]
    }

    static func kept(holding sessions: [String], holder: (any ThreadTerminalHolder)? = nil, alerts: TerminalAlerts? = nil) async throws -> Kept {
        let (bench, door, _) = try await Computer.opened()
        sessions.forEach(door.hold)
        let clock = HeldClock()
        var machine = try #require(bench.view.pane.machine)
        machine.hiddenWait = { try await clock.sleep($0) }
        machine.alerts = alerts
        let terminal = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: bench.view.pane.sessionMemory, holder: holder ?? bench.view.pane, current: { true }, look: .light,
            mono: bench.view.pane.mono, titleFont: bench.view.pane.titleFont
        )
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        terminal.frame = holder.bounds
        holder.addSubview(terminal)
        terminal.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        return Kept(bench: bench, door: door, terminal: terminal, kept: machine.panes, clock: clock, holder: holder, names: sessions)
    }

    /// Session `name` chosen and attached: the sessions listed first, as a choice by name always lists them, then its ticket.
    static func show(_ name: String, _ kept: Kept) async throws {
        kept.terminal.attach(name)
        try await attaches(name, kept)
    }

    /// The listing and then the ticket `name`'s attach asks, answered.
    static func attaches(_ name: String, _ kept: Kept) async throws {
        Computer.list(try await kept.bench.asked(Computer.sessions), kept.names.map { Computer.row($0) })
        let asked = try await kept.bench.asked(Computer.ticket)
        #expect(ThreadSessionsTests.body(asked) == #"{"session":"\#(name)"}"#)
        Computer.answer(asked, at: kept.door, attach: name)
        try #require(await Support.until { kept.terminal.pane?.name == name && kept.terminal.pane?.attachedOnce == true }, "\(name) did not attach")
    }

    static func tickets(_ bench: Bench) -> Int {
        Computer.requests(bench).filter { $0 == Computer.ticket }.count
    }

    /// Show A, show B, show A: two tickets in all, A the same pane, session and screen, attached once, never replayed again; output
    /// that reached A while hidden is on its screen.
    @Test func aSessionShownAgainAsksNothingAndKeepsItsScreen() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        let a = try #require(kept.terminal.pane), session = try #require(a.session), screen = session.screen
        try await Self.show("app-b", kept)
        #expect(a.isHidden && kept.door.attached("app-a"))
        kept.door.print("app-a", "while hidden\r\n")
        #expect(await Support.until { (try? screen.text())?.contains("while hidden") == true }, "hidden output was not parsed")
        let before = Computer.requests(kept.bench)
        kept.terminal.attach("app-a")
        #expect(kept.terminal.pane === a && a.session === session && a.session?.screen === screen && !a.isHidden)
        #expect(Computer.requests(kept.bench) == before && Self.tickets(kept.bench) == 2)
        #expect(kept.door.attaches(to: "app-a") == 1 && kept.door.left("app-a") == 0 && a.attaches == 1)
        #expect(kept.terminal.panes["app-b"]?.isHidden == true && kept.door.left("app-b") == 0)
        #expect(kept.kept.sessions.map(\.session) == ["app-a", "app-b"])
    }

    /// Seven sessions shown in turn: the six most recent are kept, the first let go, detached at the door and living on; shown
    /// again it is attached anew, and the least recent then goes.
    @Test func theSeventhLetsTheLeastRecentGo() async throws {
        let names = (1 ... 7).map { "app-\($0)" }
        let kept = try await Self.kept(holding: names)
        try await Self.show(names[0], kept)
        for name in names.dropFirst() {
            try await Self.show(name, kept)
        }
        #expect(await Support.until { kept.door.left("app-1") == 1 })
        #expect(kept.terminal.panes.keys.sorted() == Array(names.dropFirst()) && kept.kept.sessions.count == KeptTerminals.cloudPanes)
        #expect(names.dropFirst().allSatisfy { kept.door.left($0) == 0 } && kept.door.sessions.contains("app-1"))
        try await Self.show("app-1", kept)
        #expect(kept.door.attaches(to: "app-1") == 2 && Self.tickets(kept.bench) == 8)
        #expect(await Support.until { kept.door.left("app-2") == 1 } && kept.terminal.panes["app-2"] == nil)
    }

    /// A memory warning lets every pane out of sight go and keeps the one shown; with the terminal out of sight, that one too,
    /// attached again as the terminal comes back into sight, by its session's ticket.
    @Test func aMemoryWarningLetsEveryHiddenPaneGo() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        try await Self.show("app-b", kept)
        kept.kept.relieve()
        #expect(await Support.until { kept.door.left("app-a") == 1 })
        #expect(kept.terminal.panes.keys.sorted() == ["app-b"] && kept.door.left("app-b") == 0)
        kept.holder.isHidden = true
        kept.kept.relieve()
        #expect(await Support.until { kept.door.left("app-b") == 1 } && kept.terminal.panes.isEmpty && kept.kept.sessions.isEmpty)
        #expect(Self.tickets(kept.bench) == 2, "nothing is asked out of sight")
        kept.holder.isHidden = false
        try await Self.attaches("app-b", kept)
    }

    /// A terminal hidden a minute lets its atlases and drawables go, its screen kept, and makes them again as it shows; shown
    /// before the minute is out, it lets nothing go.
    @Test func aHiddenTerminalLetsItsDrawingGoAfterAMinute() async throws {
        let clock = HeldClock()
        let view = try TerminalView(fonts: try TerminalFonts(directory: LookTests.fonts))
        view.whileHidden.wait = { try await clock.sleep($0) }
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        view.frame = holder.bounds
        holder.addSubview(view)
        let size = try #require(view.metalLayer?.drawableSize)
        holder.isHidden = true
        #expect(await clock.sleeps.next() == KeptTerminals.drawingKept)
        holder.isHidden = false
        #expect(await Support.until { clock.sleeping == 0 })
        holder.isHidden = true
        #expect(await clock.sleeps.next() == KeptTerminals.drawingKept)
        clock.advance(by: KeptTerminals.drawingKept - .seconds(1))
        #expect(!view.drawingLetGo && view.renderer.holdsAtlases)
        clock.advance(by: .seconds(1))
        #expect(await Support.until { view.drawingLetGo })
        #expect(!view.renderer.holdsAtlases && view.metalLayer?.drawableSize == CGSize(width: 1, height: 1))
        holder.isHidden = false
        #expect(!view.drawingLetGo && view.metalLayer?.drawableSize == size)
    }

    /// What the shell of the session shown says of its folder is told, for the Files beside it to follow; a hidden session's is
    /// kept for when it shows again, and told then.
    @Test func theShownSessionsFolderIsTold() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        var told = 0
        kept.terminal.onFolder = { told += 1 }
        let a = try #require(kept.terminal.pane)
        a.onEvent(a, .screen(.workingDirectory("file://t-1/home/dev/workspace/x")))
        #expect(told == 1 && kept.terminal.shownFolder == "file://t-1/home/dev/workspace/x")
        try await Self.show("app-b", kept)
        let b = try #require(kept.terminal.pane)
        b.onEvent(b, .screen(.workingDirectory("file://t-1/home/dev/workspace/y")))
        a.onEvent(a, .screen(.workingDirectory("file://t-1/home/dev/workspace/z")))
        #expect(told == 2 && kept.terminal.shownFolder == "file://t-1/home/dev/workspace/y", "a hidden session's folder was told")
        kept.terminal.attach("app-a")
        #expect(told == 3 && kept.terminal.shownFolder == "file://t-1/home/dev/workspace/z")
    }

    /// The folder a Cloud host reads its shell to be in (SAILPT10 `Cwd`) is told as the shell's own word is, for the Files beside
    /// it to follow: the later of the two stands; the same folder again, as either says it, tells nothing (so a folder the person
    /// opened by hand stays); a hidden session's is kept for when it shows. The host's frames reach the screen on the session's
    /// reader thread and the terminal on the main actor after, so a screen that holds what was printed says nothing of the folder:
    /// a program named after it, told the terminal in the order sent, is the mark that the folder was heard.
    @Test func theFolderTheHostReadsIsToldAsTheShellsOwn() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        var told = 0
        kept.terminal.onFolder = { told += 1 }
        var programs: [String] = []
        kept.terminal.onProgram = { _, argv0, _ in programs.append(argv0) }
        kept.door.cwd("app-a", "/home/dev/workspace/x")
        #expect(await Support.until { told == 1 && kept.terminal.shownFolder == "/home/dev/workspace/x" })
        let a = try #require(kept.terminal.pane)
        a.onEvent(a, .screen(.workingDirectory("file://t-1/home/dev/workspace/y")))
        #expect(told == 2 && kept.terminal.shownFolder == "file://t-1/home/dev/workspace/y")
        kept.door.cwd("app-a", "/home/dev/workspace/y")
        kept.door.cwd("app-a", "/home/dev/workspace/y")
        a.onEvent(a, .screen(.workingDirectory("file://t-1/home/dev/workspace/y")))
        kept.door.program("app-a", "after")
        #expect(await Support.until { programs.last == "after" })
        #expect(told == 2, "the same folder again was told")
        kept.door.cwd("app-a", "/home/dev/workspace")
        #expect(await Support.until { told == 3 && kept.terminal.shownFolder == "/home/dev/workspace" })
        try await Self.show("app-b", kept)
        kept.door.cwd("app-a", "/home/dev/workspace/z")
        kept.door.program("app-a", "hidden")
        #expect(await Support.until { programs.last == "hidden" })
        #expect(kept.terminal.shownFolder == nil && told == 3, "a hidden session's folder was told")
        kept.terminal.attach("app-a")
        #expect(told == 4 && kept.terminal.shownFolder == "/home/dev/workspace/z")
    }

    /// A Cloud host from before `Cwd` tells no folder: a shell that says none is followed nowhere, and what it prints changes nothing.
    @Test func aHostThatTellsNoFolderLeavesItWhereItOpened() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        var told = 0
        kept.terminal.onFolder = { told += 1 }
        let a = try #require(kept.terminal.pane)
        kept.door.print("app-a", "cd elsewhere\r\n")
        #expect(await Support.until { (try? a.session?.screen.text())?.contains("cd elsewhere") == true })
        #expect(told == 0 && kept.terminal.shownFolder == nil && a.session?.state.cwd == nil)
    }

    /// A session whose program exits (`exit` typed, an agent run directly that finished) closes: its pane goes from the terminal
    /// and the app, nothing said in its place, what holds the terminal told to close it; a hidden one's exit lets it go unsaid.
    @Test func aSessionWhoseProgramExitsCloses() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        var closed: [String] = []
        kept.terminal.onClosed = { closed.append($0) }
        try await Self.show("app-a", kept)
        try await Self.show("app-b", kept)
        kept.door.exit("app-a", saying: "exited(0)")
        #expect(await Support.until { kept.kept.pane(CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a")) == nil }, "the hidden exited pane was kept")
        #expect(closed.isEmpty && kept.terminal.pane?.name == "app-b" && kept.terminal.panes["app-a"] == nil)
        kept.door.exit("app-b", saying: "exited(0)")
        #expect(await Support.until { closed == ["app-b"] }, "the terminal was told \(closed)")
        #expect(kept.terminal.pane == nil && kept.terminal.panes.isEmpty && kept.terminal.said == nil && kept.kept.sessions.isEmpty)
    }

    /// A session borrowed away whose program then ends where it shows closes the terminal it was borrowed from too, as that
    /// terminal comes back into sight: it says no "session ended", it closes.
    @Test func aSessionThatEndedWhereItWasBorrowedClosesWhereItCameFrom() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        var closed: [String] = []
        kept.terminal.onClosed = { closed.append($0) }
        try await Self.show("app-a", kept)
        let bench = kept.bench.view.pane, machine = try #require(bench.machine)
        let other = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: bench.sessionMemory, holder: bench, current: { true }, look: .light, mono: bench.mono,
            titleFont: bench.titleFont
        )
        kept.terminal.isHidden = true
        other.attach("app-a")
        #expect(other.pane?.name == "app-a" && kept.terminal.pane == nil, "the session was not borrowed")
        kept.door.exit("app-a", saying: "exited(0)")
        #expect(await Support.until { other.pane == nil }, "the borrower kept the exited session")
        kept.terminal.isHidden = false
        kept.terminal.resume()
        Computer.list(try await kept.bench.asked(Computer.sessions), [])
        #expect(await Support.until { closed == ["app-a"] }, "the terminal it came from was told \(closed), saying \(kept.terminal.saidTitle ?? "nothing")")
        other.end()
    }

    /// A session that ended while hidden shows its end as it is chosen, offering Open again, and nothing is asked.
    @Test func aSessionEndedWhileHiddenShowsItsEnd() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        let a = try #require(kept.terminal.pane)
        try await Self.show("app-b", kept)
        kept.door.exit("app-a", saying: "Claude Code exited.")
        #expect(await Support.until { a.status.offers == [RunnerLine.openAgain] })
        let before = Computer.requests(kept.bench)
        kept.terminal.attach("app-a")
        #expect(kept.terminal.pane === a && !a.isHidden && a.status.offers == [RunnerLine.openAgain] && Computer.requests(kept.bench) == before)
    }

    /// The session shown, let go out of sight while its computer stopped unheard (the store still saying running), is listed as the
    /// terminal comes back into sight: the listing finds no session, so it is said ended, and no ticket is asked, which would start
    /// the computer.
    @Test func aPaneLetGoOnAStoppedComputerIsNotStartedAgain() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        try await Self.show("app-b", kept)
        kept.holder.isHidden = true
        kept.kept.relieve()
        #expect(await Support.until { kept.door.left("app-a") == 1 && kept.door.left("app-b") == 1 })
        kept.holder.isHidden = false
        let body: [String: Any] = ["computer": ["state": "stopped"], "sessions": [], "schema_version": 1]
        try await kept.bench.asked(Computer.sessions).answer(HTTPResponse(status: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: body)))
        #expect(await Support.until { kept.terminal.saidTitle == ThreadWords.sessionEnded })
        #expect(Self.tickets(kept.bench) == 2 && kept.terminal.pane == nil)
    }

    /// A Cloud pane is wired whole, as every pane: files dropped on it go to what holds its terminal, to upload into its session; a
    /// ⌘-clicked path goes there too, with the folder its shell is in; its menu has the edit commands; a refusal is said in it.
    @Test func aCloudPanesDropPathAndMenuGoWhereItsTerminalStands() async throws {
        let spy = TerminalHolderSpy()
        let kept = try await Self.kept(holding: ["app-a"], holder: spy)
        try await Self.show("app-a", kept)
        let pane = try #require(kept.terminal.pane)
        #expect(await Support.until { pane.status.says == nil }, "\(pane.status.says ?? "")")
        pane.onEvent(pane, .screen(.workingDirectory("file://t-1/home/dev/workspace/src")))
        pane.terminal.onLink("error in lib/tide.ts:12:3 here", 12)
        #expect(spy.opened.map(\.path) == ["lib/tide.ts"] && spy.opened.first?.cwd == "/home/dev/workspace/src", "\(spy.opened)")
        #expect(pane.terminal.linkIn("error in lib/tide.ts:12:3 here", 12) != nil)
        let file = try FilesDropTests.scratch("a.txt", [1])
        #expect(pane.take(TerminalDropTests.files([file.path]), dropped: true))
        #expect(spy.uploads.map(\.sources) == [[file.path]] && spy.uploads.first?.target == .session("app-a"), "\(spy.uploads)")
        #expect(pane.terminal.contextMenu()?.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Copy", "Paste", "Select all"])
        pane.onRefused("Nothing on the clipboard can be pasted here.")
        #expect(pane.status.says == "Nothing on the clipboard can be pasted here.")
    }

    /// A thread's Files are the app's one for the thread: borrowed by Terminals from the thread's pane they move there, the same
    /// Files, their holder Terminals; given back they are parked, out of every view, not ended, and borrowed again as they were; past
    /// the cap the least recent parked ones end; signing out leaves the ones held to their holder, ended as it gives them back.
    @Test func aThreadsFilesAreBorrowedParkedAndEndedOnlyPastTheCap() async throws {
        let kept = try await Self.kept(holding: [])
        let machine = try #require(kept.bench.view.pane.machine), pane = kept.bench.view.pane, terminals = kept.bench.view.terminals
        func made(_ thread: String) -> ThreadFiles {
            let files = ThreadFiles(
                thread: thread, machine: machine, holder: pane, current: { true }, look: .light, mono: pane.mono,
                titleFont: pane.titleFont
            )
            machine.keptFiles.keep(files)
            return files
        }
        let first = made("thread-1")
        kept.holder.addSubview(first)
        #expect(machine.keptFiles.borrow("thread-1", by: terminals) === first && first.holder === terminals)
        machine.keptFiles.giveBack(first, by: pane)
        #expect(first.superview != nil, "Files another holder borrowed were given back by the one before")
        machine.keptFiles.giveBack(first, by: terminals)
        #expect(first.superview == nil && first.isHidden && !first.ended && first.holder == nil)
        #expect(machine.keptFiles.borrow("thread-1", by: pane) === first)
        machine.keptFiles.giveBack(first, by: pane)
        let others = (2 ... CloudFiles.cap + 1).map { made("thread-\($0)") }
        #expect(first.ended && others.allSatisfy { !$0.ended }, "the least recent parked Files did not end past the cap")
        #expect(machine.keptFiles.borrow("thread-1", by: pane) == nil)
        machine.keptFiles.endAll()
        #expect(others.allSatisfy { !$0.ended }, "Files their holder holds were ended under it")
        others.forEach { machine.keptFiles.giveBack($0, by: pane) }
        #expect(others.allSatisfy { $0.ended }, "Files given back after a sign-out were parked")
    }

    /// Files held out of sight, as Terminals holds each thread's it showed, end past the cap as parked ones do, their holder told
    /// first, so it makes or borrows the thread's Files again as they next show rather than standing ended ones beside the terminal.
    @Test func filesHeldOutOfSightEndPastTheCapTellingTheirHolder() async throws {
        let kept = try await Self.kept(holding: [])
        let machine = try #require(kept.bench.view.pane.machine), pane = kept.bench.view.pane
        let holder = FilesSpy(), away = NSView(frame: kept.holder.bounds)
        away.isHidden = true
        let held = (1 ... CloudFiles.cap + 1).map { index in
            let files = ThreadFiles(thread: "thread-\(index)", machine: machine, holder: holder, current: { true }, look: .light, mono: pane.mono, titleFont: pane.titleFont)
            away.addSubview(files)
            machine.keptFiles.keep(files)
            return files
        }
        #expect(held[0].ended && holder.taken == [held[0]], "the least recent Files ended under their holder, untold")
        #expect(held.dropFirst().allSatisfy { !$0.ended })
    }

    /// A thread's drawer opened on a session Terminals shows borrows the app's one pane of it: no ticket, no second attach, the
    /// same pane and screen; Terminals' terminal is told and shows nothing in its place; chosen again there, it borrows the pane back,
    /// the drawer told. One attachment throughout, never said open elsewhere.
    @Test func theDrawerBorrowsThePaneTerminalsShowsAndGivesItBack() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let pane = try #require(kept.terminal.pane)
        var machine = try #require(kept.bench.view.pane.machine)
        machine.panes = kept.kept
        let drawer = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: SessionMemory(defaults: Support.defaults()), holder: kept.bench.view.pane, current: { true }, look: .light,
            mono: kept.bench.view.pane.mono, titleFont: kept.bench.view.pane.titleFont
        )
        drawer.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        drawer.start()
        Computer.list(try await kept.bench.asked(Computer.sessions), [Computer.row("app-a", attached: 1)])
        #expect(await Support.until { drawer.pane === pane }, "the drawer did not borrow the kept pane")
        #expect(drawer.items.first?.row.detail == nil, "this app's own pane was said open elsewhere")
        #expect(kept.terminal.pane == nil && kept.terminal.panes.isEmpty && pane.superview === drawer)
        #expect(Self.tickets(kept.bench) == 1 && kept.door.attaches(to: "app-a") == 1 && kept.door.left("app-a") == 0)
        kept.terminal.attach("app-a")
        #expect(kept.terminal.pane === pane && pane.superview === kept.terminal && drawer.pane == nil && drawer.panes.isEmpty)
        #expect(Self.tickets(kept.bench) == 1 && kept.door.attaches(to: "app-a") == 1 && kept.door.left("app-a") == 0 && pane.attaches == 1)
        drawer.end()
        #expect(kept.terminal.pane === pane, "ending a terminal that lent the pane on took it")
    }

    /// A terminal that ends gives its panes back, still attached: parked, out of every view, kept; a terminal made again for the
    /// thread borrows the one it showed at once, nothing asked but the listing, no ticket and no replay.
    @Test func aTerminalEndedAndMadeAgainBorrowsItsSessionAtOnce() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let pane = try #require(kept.terminal.pane)
        kept.terminal.end()
        #expect(pane.superview == nil && pane.isHidden && kept.kept.pane(CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a")) === pane)
        #expect(await Support.until { kept.door.shown("app-a").last == false }, "a pane given back was not parked at the door")
        let again = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: try #require(kept.bench.view.pane.machine), memory: kept.bench.view.pane.sessionMemory, holder: kept.bench.view.pane, current: { true },
            look: .light, mono: kept.bench.view.pane.mono, titleFont: kept.bench.view.pane.titleFont
        )
        again.frame = kept.holder.bounds
        kept.holder.addSubview(again)
        again.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        again.start()
        #expect(again.pane === pane && !pane.isHidden && pane.superview === again, "the session was not shown at once from the kept pane")
        #expect(Self.tickets(kept.bench) == 1 && kept.door.attaches(to: "app-a") == 1 && kept.door.left("app-a") == 0)
        again.end()
    }

    /// A hidden Cloud pane is parked at the door and shown again as it shows; one whose ticket is answered after its terminal
    /// went out of sight attaches parked.
    @Test func aHiddenPaneIsParkedAtTheDoor() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        try await Self.show("app-b", kept)
        #expect(await Support.until { kept.door.shown("app-a") == [true, false] })
        kept.terminal.attach("app-a")
        #expect(await Support.until { kept.door.shown("app-a") == [true, false, true] && kept.door.shown("app-b") == [true, false] })
        kept.holder.isHidden = true
        #expect(await Support.until { kept.door.shown("app-a") == [true, false, true, false] })
        kept.holder.isHidden = false
        #expect(await Support.until { kept.door.shown("app-a") == [true, false, true, false, true] && kept.door.shown("app-b") == [true, false] })
    }

    /// The hosted drive's flash (18 Dec): a pane shown, hidden and shown again before its host answered any of it, at a door that
    /// parks keyboards as the host does. The keyboard given back for the first show, the second park's release and the keyboard
    /// given back again arrive after, in that order: at none of them, nor as it is shown, does it say no one holds the keyboard,
    /// which it does say once someone else took and left it.
    @Test func aPaneShownHiddenAndShownAgainAheadOfItsHostNeverSaysNoOneHoldsTheKeyboard() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        kept.door.parksKeyboards = true
        try await Self.show("app-a", kept)
        let pane = try #require(kept.terminal.pane)
        #expect(await Support.until { pane.keyboard.yours })
        kept.holder.isHidden = true
        #expect(await Support.until { pane.keyboard.free })
        var heard = 0, said: [String] = []
        let wiring = pane.wiring
        pane.wire(PaneWiring(
            onEvent: { pane, event in
                wiring.onEvent(pane, event)
                guard case .writerChanged = event else { return }
                heard += 1
                if let says = pane.status.says { said.append(says) }
            },
            onSignIn: wiring.onSignIn, onClose: wiring.onClose, onOpenAgain: wiring.onOpenAgain, onDrop: wiring.onDrop, onRefused: wiring.onRefused,
            menu: wiring.menu, openPath: wiring.openPath
        ))
        kept.holder.isHidden = false
        kept.holder.isHidden = true
        kept.holder.isHidden = false
        #expect(pane.status.says == nil, "shown again, it said \(pane.status.says ?? "") of a keyboard on its way back")
        #expect(await Support.until { heard == 3 } && pane.keyboard.yours)
        #expect(said.isEmpty && pane.status.says == nil, "it said \(said) as its host's answers arrived")
        kept.door.takeKeyboard("app-a", by: "grace")
        kept.door.leaveKeyboard("app-a")
        #expect(await Support.until { pane.status.says == "No one holds the keyboard." && pane.status.offers == [Keyboard.take] })
    }

    /// The first time a Cloud terminal's keyboard goes free while its pane is seen, the pane says no one holds it, with Take
    /// keyboard, with no other word from its host first.
    @Test func theFirstFreeKeyboardIsSaid() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let pane = try #require(kept.terminal.pane)
        #expect(await Support.until { pane.keyboard.yours })
        #expect(pane.status.says == nil)
        kept.door.leaveKeyboard("app-a")
        #expect(await Support.until { pane.status.says == "No one holds the keyboard." && pane.status.offers == [Keyboard.take] }, "the first free was not said: \(pane.status.says ?? "nothing")")
    }

    @Test func aPaneOpenedOutOfSightAttachesParked() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        kept.terminal.attach("app-a")
        Computer.list(try await kept.bench.asked(Computer.sessions), [Computer.row("app-a")])
        let asked = try await kept.bench.asked(Computer.ticket)
        kept.holder.isHidden = true
        Computer.answer(asked, at: kept.door, attach: "app-a")
        #expect(await Support.until { kept.door.attached("app-a") })
        #expect(kept.door.shown("app-a") == [false])
    }

    /// Terminals keeps each thread's terminal it showed: back to the first thread's session asks no ticket and shows its pane as it
    /// was; signing out lets every Cloud pane go, detached at the door.
    @Test func terminalsKeepsEachThreadAndASignOutLetsAllGo() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view, client = SailClient(transport: bench.desk, token: "tok"), door = try FakeRunnerDoor(person: "ada")
        door.hold("app-a")
        door.hold("app-b")
        view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        view.show(.terminals)
        let other = "00000000-0000-7000-8000-0000000000f2"
        let a = CloudSession(thread: Wire.thread, channel: Wire.channel, session: "app-a"), b = CloudSession(thread: other, channel: Wire.channel, session: "app-b")
        var unanswered: [StreamDesk.Asked] = []
        for session in [a, b] {
            view.openTerminal(session)
            while true {
                let asked = try #require(await bench.desk.asked.next())
                if asked.line == "GET /v1/threads/\(session.thread)/terminal/sessions" {
                    Computer.list(asked, [Computer.row(session.session)])
                } else if asked.line == "POST /v1/threads/\(session.thread)/terminal:ticket" {
                    Computer.answer(asked, at: door, attach: session.session)
                    break
                } else {
                    unanswered.append(asked)
                }
            }
            try #require(await Support.until { view.terminals.cloudTerminal?.pane?.name == session.session && view.terminals.cloudTerminal?.pane?.attachedOnce == true })
        }
        let first = try #require(view.terminals.cloudTerminals[Wire.thread]?.pane)
        #expect(view.terminals.cloudTerminals.count == 2 && view.terminals.cloudTerminals[Wire.thread]?.isHidden == true)
        let tickets = Computer.requests(bench).filter { $0.hasSuffix("/terminal:ticket") }.count
        view.openTerminal(a)
        #expect(view.terminals.cloudTerminal?.pane === first && view.terminals.cloudTerminals[other]?.isHidden == true && view.terminals.cloud == a)
        #expect(Computer.requests(bench).filter { $0.hasSuffix("/terminal:ticket") }.count == tickets && door.attaches(to: "app-a") == 1)
        view.store = nil
        #expect(view.terminals.cloudTerminals.isEmpty && view.terminals.cloud == nil)
        #expect(await Support.until { door.left("app-a") == 1 && door.left("app-b") == 1 })
        withExtendedLifetime(unanswered) {}
    }

    /// Terminals keeps six Cloud sessions across threads, two in each of three: back to the first asks nothing and attaches nothing
    /// again, each attached once and none left; a seventh, of a fourth thread, lets go of the least recently shown alone.
    @Test func terminalsKeepsSixSessionsAcrossThreads() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let view = bench.view, client = SailClient(transport: bench.desk, token: "tok"), door = try FakeRunnerDoor(person: "ada")
        view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        view.show(.terminals)
        let threads = [Wire.thread] + (2 ... 4).map { "00000000-0000-7000-8000-0000000000f\($0)" }
        let sessions = (0 ..< 7).map { CloudSession(thread: threads[$0 / 2], channel: Wire.channel, session: "app-\($0 + 1)") }
        sessions.forEach { door.hold($0.session) }
        var unanswered: [StreamDesk.Asked] = []
        func open(_ session: CloudSession) async throws {
            view.openTerminal(session)
            while true {
                let asked = try #require(await bench.desk.asked.next())
                if asked.line == "GET /v1/threads/\(session.thread)/terminal/sessions" {
                    Computer.list(asked, sessions.filter { $0.thread == session.thread }.map { Computer.row($0.session) })
                } else if asked.line == "POST /v1/threads/\(session.thread)/terminal:ticket" {
                    Computer.answer(asked, at: door, attach: session.session)
                    break
                } else {
                    unanswered.append(asked)
                }
            }
            try #require(await Support.until { view.terminals.cloudTerminal?.pane?.name == session.session && view.terminals.cloudTerminal?.pane?.attachedOnce == true })
        }
        for session in sessions.prefix(6) {
            try await open(session)
        }
        let first = try #require(view.terminals.cloudTerminals[Wire.thread]?.panes["app-1"])
        let tickets = Computer.requests(bench).filter { $0.hasSuffix("/terminal:ticket") }.count
        for session in sessions.prefix(6) {
            view.openTerminal(session)
            #expect(view.terminals.cloudTerminal?.pane?.name == session.session && view.terminals.cloud == session, "\(session.session) was not shown at once")
        }
        view.openTerminal(try #require(sessions.first))
        #expect(view.terminals.cloudTerminal?.pane === first)
        #expect(Computer.requests(bench).filter { $0.hasSuffix("/terminal:ticket") }.count == tickets, "a kept session asked a ticket")
        #expect(sessions.prefix(6).allSatisfy { door.attaches(to: $0.session) == 1 && door.left($0.session) == 0 })
        try await open(try #require(sessions.dropFirst(6).first))
        #expect(await Support.until { door.left("app-2") == 1 }, "the least recently shown was not let go")
        #expect(sessions.prefix(7).filter { $0.session != "app-2" }.allSatisfy { door.attaches(to: $0.session) == 1 && door.left($0.session) == 0 })
        #expect(view.terminals.machine?.panes.sessions.count == KeptTerminals.cloudPanes)
        view.store = nil
        withExtendedLifetime(unanswered) {}
    }

    /// A thread opened again shows at once what was held of it, its computer as it was then: a `none` held from before its computer
    /// was made is no word that the computer is gone, and ends no Cloud pane of the thread kept elsewhere; the thread's read, which
    /// says it runs, keeps it as it was, attached once.
    @Test func aThreadShownAgainFromWhatWasHeldEndsNoPaneOfIts() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        let bench = kept.bench, asking = ThreadPaneTests.asking
        func reopen(computer: [String: Any]) async throws {
            bench.view.channelsPanel.choose(asking)
            try await bench.asked("GET /v1/threads/\(asking)").answer(try Wire.answer("thread-ask-open", seq: 30) { $0["computer"] = computer })
            try await bench.asked("GET /v1/threads/\(asking)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 30, ThreadPaneTests.askOpen))
            await bench.until { bench.store.thread?.id == asking && bench.store.writable }
        }
        try await Computer.turn(bench, computer: ["kind": "workspace", "state": "running"])
        try await reopen(computer: ["kind": "none", "state": "none"])
        try await Computer.turn(bench, computer: ["kind": "workspace", "state": "running"])
        try await Self.show("app-a", kept)
        let key = CloudPanes.Key(thread: asking, session: "app-a"), pane = try #require(kept.kept.pane(key))
        bench.view.channelsPanel.choose(asking)
        await bench.until { bench.store.thread?.id == asking }
        #expect(bench.store.thread?.computer.state == .known(.none) && !bench.store.writable, "the thread was not shown from what was held of it")
        #expect(kept.kept.pane(key) === pane && kept.terminal.pane === pane, "a computer held from before ended the thread's pane")
        try await bench.asked("GET /v1/threads/\(asking)").answer(try Wire.answer("thread-ask-open", seq: 31) { $0["computer"] = ["kind": "workspace", "state": "running"] })
        try await bench.asked("GET /v1/threads/\(asking)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 31, ThreadPaneTests.askOpen))
        await bench.until { bench.store.writable }
        #expect(kept.kept.pane(key) === pane && kept.door.attaches(to: "app-a") == 1 && kept.door.left("app-a") == 0 && pane.attaches == 1)
    }

    /// A pane given back is parked attached; its connection lost, it stays parked and reconnects on the thread's one watch, and it
    /// is ended as soon as its session ends. The pane hears its session's events in order, so once it heard the new attach, it has
    /// heard the loss before it: kept then, the loss did not end it.
    @Test func aParkedPaneReconnectsAndIsEndedOnlyAsItsSessionEnds() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let key = CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a"), pane = try #require(kept.kept.pane(key))
        kept.terminal.end()
        #expect(kept.kept.pane(key) != nil && kept.door.left("app-a") == 0, "the pane given back was not parked")
        kept.door.cut("app-a")
        #expect(await Support.until { pane.session?.state.phase != .attached })
        pane.reconnect()
        Computer.answer(try await kept.bench.asked(Computer.ticket), at: kept.door, attach: "app-a")
        #expect(await Support.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(kept.kept.pane(key) === pane, "a parked pane reconnecting was ended")
        kept.door.exit("app-a", saying: "exited(0)")
        #expect(await Support.until { kept.kept.pane(key) == nil }, "the parked pane outlived its session")
    }

    /// A pane reconnecting (a wake, a network blip) is lent as it is: the place it moves to shows the same pane and screen, and
    /// that pane attaches the session again, once, never let go and replayed whole by a second attachment.
    @Test func aReconnectingPaneIsLentAsItIsAndAttachesAgainOnce() async throws {
        let kept = try await Self.kept(holding: ["app-b"])
        try await Self.show("app-b", kept)
        let key = CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-b"), pane = try #require(kept.kept.pane(key))
        let screen = try #require(pane.session?.screen)
        kept.door.cut("app-b")
        #expect(await Support.until { pane.session?.state.phase != .attached })
        let other = Spy()
        #expect(kept.kept.borrow(key, by: other) === pane, "a pane reconnecting was not lent")
        #expect(kept.terminal.panes["app-b"] == nil && other.letGo.isEmpty, "the borrower before still holds it, or the pane was let go")
        pane.reconnect()
        Computer.answer(try await kept.bench.asked(Computer.ticket), at: kept.door, attach: "app-b")
        #expect(await Support.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(kept.door.attaches(to: "app-b") == 2 && kept.door.left("app-b") == 1, "the door saw \(kept.door.attaches(to: "app-b")) attaches")
        #expect(kept.kept.pane(key) === pane && pane.session?.screen === screen, "another pane or screen took its place")
    }

    /// A reconnect waiting for the thread's computer to run, begun where the pane showed, wakes when the store's word reaches
    /// another terminal of the thread that borrowed the pane meanwhile: the thread has one watch, whichever place tells it.
    @Test func aReconnectWaitWakesWhenAnotherTerminalOfTheThreadIsToldTheComputerRuns() async throws {
        let kept = try await Self.kept(holding: ["app-b"])
        try await Self.show("app-b", kept)
        let key = CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-b"), pane = try #require(kept.kept.pane(key))
        let stopped = Date(timeIntervalSince1970: 1_000)
        kept.terminal.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.stopped), since: stopped))
        kept.door.cut("app-b")
        #expect(await Support.until { pane.session?.state.phase != .attached })
        pane.reconnect()
        #expect(await Support.until { kept.terminal.watch.waits }, "the reconnect did not wait for the computer")
        let bench = kept.bench.view.pane, machine = try #require(bench.machine)
        let other = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: bench.sessionMemory, holder: bench, current: { true }, look: .light, mono: bench.mono,
            titleFont: bench.titleFont
        )
        #expect(machine.panes.borrow(key, by: other) === pane && other.watch === kept.terminal.watch)
        kept.terminal.end()
        other.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: stopped.addingTimeInterval(60)))
        Computer.answer(try await kept.bench.asked(Computer.ticket), at: kept.door, attach: "app-b")
        #expect(await Support.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(kept.door.attaches(to: "app-b") == 2 && machine.panes.pane(key) === pane)
        other.end()
    }

    /// A thread gone, or its computer: every pane of its sessions the app keeps is detached and forgotten, lent or parked.
    @Test func aThreadGoneEndsEveryPaneOfIts() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        try await Self.show("app-b", kept)
        kept.terminal.end()
        kept.kept.end(thread: "another thread")
        #expect(kept.kept.sessions.count == 2)
        kept.kept.end(thread: ThreadPaneTests.asking)
        #expect(kept.kept.sessions.isEmpty)
        #expect(await Support.until { kept.door.left("app-a") == 1 && kept.door.left("app-b") == 1 })
    }

    /// A borrower that records what it was told.
    @MainActor final class Spy: PaneBorrower {
        var taken: [TerminalPane] = [], letGo: [String] = []
        func paneTaken(_ pane: TerminalPane) { taken.append(pane) }
        func paneLetGo(_ session: String) { letGo.append(session) }
        func paneEnded(_ session: String) { letGo.append(session) }
    }

    /// A holder of Files that records what it was told.
    @MainActor final class FilesSpy: ThreadFilesHolder {
        var filesRoots: [String: FileName] = [:]
        var taken: [ThreadFiles] = []
        func startComputer() {}
        func pasteTarget() -> (@MainActor (String) -> Void)? { nil }
        func filesClosedFile(_: FilesBeside) {}
        func filesDismissed() {}
        func filesTaken(_ files: ThreadFiles) { taken.append(files) }
        func filesStandingChanged(_: FilesBeside) {}
    }

    /// Files borrowed by another holder tell the one before, which acts on them no more; they end only as the ones kept, never
    /// another thread's kept since under the same thread; a thread gone ends its Files, their holder told.
    @Test func aThreadsFilesTellTheHolderBeforeAndEndByWhatTheyAre() async throws {
        let kept = try await Self.kept(holding: [])
        let machine = try #require(kept.bench.view.pane.machine), pane = kept.bench.view.pane
        let one = FilesSpy(), two = FilesSpy()
        func made(_ holder: FilesSpy) -> ThreadFiles {
            ThreadFiles(thread: "thread-1", machine: machine, holder: holder, current: { true }, look: .light, mono: pane.mono, titleFont: pane.titleFont)
        }
        let files = made(one)
        machine.keptFiles.keep(files)
        #expect(machine.keptFiles.borrow("thread-1", by: one) === files && one.taken.isEmpty, "its own holder was told it lost them")
        #expect(machine.keptFiles.borrow("thread-1", by: two) === files && one.taken == [files] && files.holder === two)
        files.keep("Kept for its owner.")
        #expect(machine.keptFiles.borrow("thread-1", by: one) == nil && files.holder === two, "Files kept past their thread were lent")
        let stray = made(one)
        machine.keptFiles.end(stray)
        #expect(stray.ended && !files.ended, "another Files of the thread ended the ones kept")
        machine.keptFiles.end(thread: "thread-1")
        #expect(files.ended && two.taken == [files] && machine.keptFiles.borrow("thread-1", by: one) == nil)
    }

    /// A terminal freed without being ended leaves no pane lent to no one: the app reclaims each it borrowed, parked and still
    /// attached, free for the next borrower.
    @Test func aTerminalFreedUnendedHasItsPanesReclaimed() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        let machine = try #require(kept.bench.view.pane.machine), key = CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a")
        weak var gone: ThreadTerminal?
        do {
            let made = ThreadTerminal(
                thread: ThreadPaneTests.asking, machine: machine, memory: kept.bench.view.pane.sessionMemory, holder: kept.bench.view.pane, current: { true },
                look: .light, mono: kept.bench.view.pane.mono, titleFont: kept.bench.view.pane.titleFont
            )
            made.frame = kept.holder.bounds
            kept.holder.addSubview(made)
            made.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
            made.attach("app-a")
            Computer.list(try await kept.bench.asked(Computer.sessions), [Computer.row("app-a")])
            Computer.answer(try await kept.bench.asked(Computer.ticket), at: kept.door, attach: "app-a")
            try #require(await Support.until { made.pane?.attachedOnce == true }, "app-a did not attach")
            made.removeFromSuperview()
            gone = made
        }
        #expect(await Support.until { gone == nil }, "the terminal was not freed")
        let pane = try #require(kept.kept.pane(key))
        #expect(pane.superview == nil && pane.isHidden && kept.door.left("app-a") == 0, "the pane of a terminal freed unended was not parked")
        let spy = Spy()
        #expect(kept.kept.borrow(key, by: spy) === pane && spy.taken.isEmpty)
    }

    /// A give-back by one that does not borrow the pane leaves it where it is, shown by its borrower.
    @Test func onlyItsBorrowerGivesAPaneBack() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let key = CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a"), pane = try #require(kept.kept.pane(key))
        kept.kept.giveBack(key, by: Spy())
        #expect(pane.superview === kept.terminal && !pane.isHidden && kept.terminal.pane === pane, "a give-back by another parked the pane")
        kept.kept.giveBack(key, by: kept.terminal)
        #expect(pane.superview == nil && pane.isHidden && kept.door.left("app-a") == 0)
    }

    /// A terminal out of sight never takes a pane off the screen the person looks at: it leaves the session there, asks nothing,
    /// and takes it back as it comes into sight.
    @Test func aTerminalOutOfSightTakesNoPaneOffScreen() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let machine = try #require(kept.bench.view.pane.machine), pane = try #require(kept.terminal.pane)
        let away = NSView(frame: kept.holder.bounds)
        away.isHidden = true
        let other = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: kept.bench.view.pane.sessionMemory, holder: kept.bench.view.pane, current: { true },
            look: .light, mono: kept.bench.view.pane.mono, titleFont: kept.bench.view.pane.titleFont
        )
        other.frame = away.bounds
        away.addSubview(other)
        other.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        let tickets = Self.tickets(kept.bench)
        other.start()
        #expect(kept.terminal.pane === pane && pane.superview === kept.terminal && other.pane == nil, "a terminal out of sight took the pane on screen")
        #expect(Self.tickets(kept.bench) == tickets && kept.door.attaches(to: "app-a") == 1)
        kept.holder.isHidden = true
        away.isHidden = false
        other.arrived()
        #expect(await Support.until { other.pane === pane } && kept.door.attaches(to: "app-a") == 1, "back in sight, it did not take the session back")
        other.end()
    }

    /// A thread or computer gone ends its sessions' panes and tells the terminal still holding one, which lets it go for good.
    @Test func aPaneEndedByTheAppIsLetGoByItsBorrower() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        kept.kept.end(thread: ThreadPaneTests.asking)
        #expect(kept.terminal.pane == nil && kept.terminal.panes.isEmpty, "the terminal kept a pane the app ended")
        #expect(await Support.until { kept.door.left("app-a") == 1 })
    }

    /// A pane let go out from under the terminal showing it (here one that holds its session no more) is not attached again at once: the terminal takes it back only as it
    /// next comes into sight, so a place switching to the session never races a second attach. What it asks then is all it asked:
    /// an ask made at once would have reached the desk first.
    @Test func aPaneLetGoIsNotAttachedAgainAtOnce() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        let key = CloudPanes.Key(thread: ThreadPaneTests.asking, session: "app-a"), pane = try #require(kept.kept.pane(key))
        pane.detach()
        #expect(await Support.until { !CloudPanes.holdsItsSession(pane) })
        let asked = Computer.requests(kept.bench).count
        #expect(kept.kept.borrow(key, by: Spy()) == nil && kept.terminal.pane == nil)
        #expect(kept.terminal.asking == nil, "the terminal asked again at once")
        kept.holder.isHidden = true
        kept.holder.isHidden = false
        try await Self.attaches("app-a", kept)
        let since = Array(Computer.requests(kept.bench).dropFirst(asked))
        #expect(since == [Computer.sessions, Computer.ticket], "the terminal asked again at once: \(since)")
    }
}
