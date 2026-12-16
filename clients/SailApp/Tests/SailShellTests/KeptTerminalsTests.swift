import AppKit
import Foundation
import SailAPI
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
    /// on `clock`, in `holder`, which a test hides as a place going out of sight would.
    struct Kept {
        let bench: Bench
        let door: FakeRunnerDoor
        let terminal: ThreadTerminal
        let kept: KeptCloudPanes
        let clock: HeldClock
        let holder: NSView
        /// The sessions the door holds, as each listing lists them.
        let names: [String]
    }

    static func kept(holding sessions: [String]) async throws -> Kept {
        let (bench, door, _) = try await Computer.opened()
        sessions.forEach(door.hold)
        let clock = HeldClock()
        var machine = try #require(bench.view.pane.machine)
        machine.hiddenWait = { try await clock.sleep($0) }
        let terminal = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: bench.view.pane.sessionMemory, current: { true }, look: .light,
            mono: bench.view.pane.mono, titleFont: bench.view.pane.titleFont
        )
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        terminal.frame = holder.bounds
        holder.addSubview(terminal)
        terminal.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        return Kept(bench: bench, door: door, terminal: terminal, kept: machine.kept, clock: clock, holder: holder, names: sessions)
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
        #expect(await clock.sleeps.next() == .seconds(60))
        clock.advance(by: .seconds(59))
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
    /// opened by hand stays); a hidden session's is kept for when it shows.
    @Test func theFolderTheHostReadsIsToldAsTheShellsOwn() async throws {
        let kept = try await Self.kept(holding: ["app-a", "app-b"])
        try await Self.show("app-a", kept)
        var told = 0
        kept.terminal.onFolder = { told += 1 }
        kept.door.cwd("app-a", "/home/dev/workspace/x")
        #expect(await Support.until { told == 1 && kept.terminal.shownFolder == "/home/dev/workspace/x" })
        let a = try #require(kept.terminal.pane)
        a.onEvent(a, .screen(.workingDirectory("file://t-1/home/dev/workspace/y")))
        #expect(told == 2 && kept.terminal.shownFolder == "file://t-1/home/dev/workspace/y")
        kept.door.cwd("app-a", "/home/dev/workspace/y")
        kept.door.cwd("app-a", "/home/dev/workspace/y")
        a.onEvent(a, .screen(.workingDirectory("file://t-1/home/dev/workspace/y")))
        kept.door.print("app-a", "after\r\n")
        #expect(await Support.until { (try? a.session?.screen.text())?.contains("after") == true })
        #expect(told == 2, "the same folder again was told")
        kept.door.cwd("app-a", "/home/dev/workspace")
        #expect(await Support.until { told == 3 && kept.terminal.shownFolder == "/home/dev/workspace" })
        try await Self.show("app-b", kept)
        kept.door.cwd("app-a", "/home/dev/workspace/z")
        kept.door.print("app-a", "hidden\r\n")
        #expect(await Support.until { (try? a.session?.screen.text())?.contains("hidden") == true })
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

    /// A thread's drawer opened on a session Terminals keeps attached for this Mac takes it over: it is not open elsewhere, so the
    /// drawer attaches it (never another shell), and Terminals lets its pane go, saying so, attaching nothing back.
    @Test func theDrawerTakesOverAPaneThisMacKeeps() async throws {
        let kept = try await Self.kept(holding: ["app-a"])
        try await Self.show("app-a", kept)
        var machine = try #require(kept.bench.view.pane.machine)
        machine.kept = kept.kept
        let drawer = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: machine, memory: SessionMemory(defaults: Support.defaults()), current: { true }, look: .light,
            mono: kept.bench.view.pane.mono, titleFont: kept.bench.view.pane.titleFont
        )
        drawer.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        drawer.start()
        let listing = try await kept.bench.asked(Computer.sessions)
        Computer.list(listing, [Computer.row("app-a", attached: 1)])
        #expect(drawer.items.first?.row.detail == nil, "this Mac's own pane was said open elsewhere")
        let asked = try await kept.bench.asked(Computer.ticket)
        #expect(ThreadSessionsTests.body(asked) == #"{"session":"app-a"}"#)
        Computer.answer(asked, at: kept.door, attach: "app-a")
        #expect(await Support.until { drawer.pane?.attachedOnce == true && kept.door.left("app-a") == 1 })
        #expect(kept.terminal.panes.isEmpty && kept.terminal.saidTitle == ThreadWords.heldElsewhere && kept.door.attaches(to: "app-a") == 2)
        #expect(kept.kept.sessions.count == 1 && Self.tickets(kept.bench) == 2)
        drawer.end()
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
}
