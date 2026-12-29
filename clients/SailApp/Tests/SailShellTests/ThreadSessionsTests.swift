import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
@testable import SailShell
import SailRenderer
import SailTerminal
import Testing

/// The owner's Terminal drawer reaching every live session of theirs in the thread's computer, an agent's among them, over the store
/// and a runner's door a test plays, in a window never ordered in (``ThreadComputerTests``): which session opening attaches to, what
/// the header and the session menu say, what choosing another asks, and that no answer opens anything once it is no longer wanted.
/// Its menu is never popped up here (that would order a window in): its rows are read and chosen through the terminal's own seam.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadSessionsTests {
    typealias Bench = ChannelsViewTests.Bench
    typealias Computer = ThreadComputerTests
    /// When the tests say it is: three hours and a minute after the agent's session was opened.
    static let now = Date(timeIntervalSince1970: 1_796_626_088.014 + 3 * 3600 + 60)
    /// The live session the 0.82.8 app started, as the server lists it, and two shells.
    static let claude = Computer.row("app-90ee3572", harness: "claude-code", created: "2026-12-07T06:48:08.014Z")
    static let shell = Computer.row("app-shell", created: "2026-12-07T03:00:00.000Z")
    static let held = Computer.row("app-held", created: "2026-12-07T02:00:00.000Z", attached: 1)

    /// The asking thread opened as Ada, its clock at ``now``, and the door holding `sessions` live.
    static func opened(holding sessions: [String] = []) async throws -> (bench: Bench, door: FakeRunnerDoor) {
        let (bench, door, _) = try await Computer.opened()
        bench.view.pane.now = { Self.now }
        for session in sessions {
            door.hold(session)
        }
        return (bench, door)
    }

    /// What the thread's terminal ticket `asked` sent.
    static func body(_ asked: StreamDesk.Asked) -> String {
        String(decoding: asked.request.body ?? Data(), as: UTF8.self)
    }

    /// The Terminal drawer's header: the session it says, and its name on hover.
    static func header(_ bench: Bench) -> (said: String, name: String?)? {
        bench.view.pane.drawerHeaders[.terminal]?.session
    }

    /// The session menu's rows as it says them: each title, its note after it, a check before the one shown.
    static func menu(_ terminal: ThreadTerminal) -> [String] {
        terminal.items.map { item in
            (item.row.current == true ? "✓ " : "") + item.row.title + (item.row.detail.map { " (\($0))" } ?? "") + (item.divided ? " apart" : "")
        }
    }

    /// The person's one live session is an agent's: opening attaches to it by the thread's ticket naming it, never making a shell;
    /// the header says it by its harness and age, its name on hover.
    @Test func oneAgentSessionIsAttachedNotANewShell() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572"])
        try Computer.press(bench, .terminal)
        let asked = try await Computer.opening(bench, listing: [Self.claude])
        #expect(Self.body(asked) == #"{"session":"app-90ee3572"}"#)
        Computer.answer(asked, at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(terminal.pane?.name == "app-90ee3572" && door.createsReceived == 0 && door.sessions == ["app-90ee3572"])
        #expect(Self.header(bench)?.said == "Claude Code" && Self.header(bench)?.name == "app-90ee3572")
        #expect(Computer.requests(bench).filter { $0.hasPrefix("GET /v1/projects") || $0.hasPrefix("POST /v1/terminal/") }.isEmpty)
    }

    /// Several live: the newest is attached; the menu lists them newest first as a person reads them, the one shown checked, one
    /// another client holds noted, then New terminal apart, and no session's name.
    @Test func severalAttachTheNewestAndTheMenuListsThemAll() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572", "app-shell", "app-held"])
        try Computer.press(bench, .terminal)
        let asked = try await Computer.opening(bench, listing: [Self.claude, Self.shell, Self.held])
        #expect(Self.body(asked) == #"{"session":"app-90ee3572"}"#)
        Computer.answer(asked, at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        #expect(Self.menu(terminal) == ["✓ Claude Code · 3 h", "Shell · 6 h", "Shell · 7 h (Open elsewhere)", "New terminal apart"])
    }

    /// Choosing another session hides the one shown, kept attached, and attaches the chosen by the thread's ticket; choosing New
    /// terminal asks the thread for a new shell; choosing the one shown asks nothing.
    @Test func choosingAnotherHidesTheOneShownAndAttachesIt() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572", "app-shell"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude, Self.shell]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        try #require(await Support.until { terminal.pane?.attachedOnce == true })
        let first = try #require(terminal.pane)
        let before = Computer.requests(bench).count
        terminal.chose(0)
        #expect(Computer.requests(bench).count == before && terminal.pane === first)
        terminal.chose(1)
        let asked = try await bench.asked(Computer.ticket)
        #expect(Self.body(asked) == #"{"session":"app-shell"}"# && terminal.pane == nil && terminal.saidTitle == RunnerLine.connecting(to: "this thread’s sandbox"))
        #expect(first.isHidden && terminal.panes["app-90ee3572"] === first && door.left("app-90ee3572") == 0, "the one shown was not kept attached")
        Computer.answer(asked, at: door, attach: "app-shell")
        #expect(await Support.until { terminal.pane?.name == "app-shell" && terminal.pane?.attachedOnce == true })
        #expect(Self.header(bench)?.said == "Shell")
        terminal.chose(2)
        #expect(Self.body(try await bench.asked(Computer.ticket)) == #"{"open":true}"#)
    }

    /// A session that ended between its listing and its choice says so in the pane's place, with Try again, which lists again and
    /// opens as opening the drawer does.
    @Test func aSessionEndedBeforeItsChoiceSaysSo() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude, Self.shell]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        terminal.chose(1)
        try await bench.asked(Computer.ticket).answer(try Wire.answer("refusal-not-found-session", in: "http", seq: 0))
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.saidTitle == ThreadWords.sessionEnded && terminal.said?.body == ThreadWords.sessionEndedBody)
        let again = try #require(terminal.said?.action)
        #expect(again.title == Said.tryAgain)
        let tickets = Computer.requests(bench).filter { $0 == Computer.ticket }.count
        again.press()
        Computer.list(try await bench.asked(Computer.sessions), [Self.claude])
        #expect(await Support.until { terminal.pane?.name == "app-90ee3572" && terminal.pane?.isHidden == false }, "the kept session was not shown again")
        #expect(Computer.requests(bench).filter { $0 == Computer.ticket }.count == tickets && door.attaches(to: "app-90ee3572") == 1, "the kept pane was attached again")
    }

    /// The session the person last had open in this thread on this Mac is attached again by the thread's terminal opened again,
    /// though another is newer.
    @Test func theRememberedSessionIsOpenedAgain() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572", "app-shell"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude, Self.shell]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        terminal.chose(1)
        Computer.answer(try await bench.asked(Computer.ticket), at: door, attach: "app-shell")
        #expect(await Support.until { terminal.pane?.name == "app-shell" && terminal.pane?.attachedOnce == true })
        let made = ThreadTerminal(
            thread: ThreadPaneTests.asking, machine: try #require(bench.view.pane.machine), memory: bench.view.pane.sessionMemory, holder: bench.view.pane, current: { true }, look: .light,
            mono: bench.view.pane.mono, titleFont: bench.view.pane.titleFont
        )
        let shell = try #require(terminal.pane)
        made.told(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running)))
        made.start()
        #expect(made.pane === shell && terminal.pane == nil, "the remembered session's kept pane was not borrowed at once")
        Computer.list(try await bench.asked(Computer.sessions), [Self.claude, Self.shell])
        #expect(Computer.requests(bench).filter { $0 == Computer.ticket }.count == 2 && door.attaches(to: "app-shell") == 1)
        made.end()
    }

    /// Another person signed in while the sessions were listed: no ticket is asked, nothing opens, and it says so with Try again.
    @Test func aSignInChangedWhileListingOpensNothing() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572"])
        let client = SailClient(transport: bench.desk, token: "tok"), who = ThreadComputerTests.SignedIn()
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (who.handle, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        try Computer.press(bench, .terminal)
        let listing = try await bench.asked(Computer.sessions)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        who.handle = "bob"
        Computer.list(listing, [Self.claude])
        await terminal.asking?.value
        #expect(terminal.pane == nil && door.attaches(to: "app-90ee3572") == 0 && !Computer.requests(bench).contains(Computer.ticket))
        #expect(terminal.saidTitle == "Sail can’t open this thread’s terminal" && terminal.said?.action?.title == Said.tryAgain)
    }

    /// A slower earlier answer never replaces a later choice: a session chosen, then another before the first's ticket is answered,
    /// opens the second alone; the first's answer, held behind the desk until the second opened, then opens nothing.
    @Test func aSlowAnswerIsOvertakenByALaterChoice() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572", "app-shell", "app-held"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude, Self.shell, Self.held]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        bench.desk.deaf.withLock { $0 = true }
        terminal.chose(1)
        let slow = try await bench.asked(Computer.ticket), slowAsk = try #require(terminal.asking)
        terminal.chose(2)
        let later = try await bench.asked(Computer.ticket)
        #expect(Self.body(slow) == #"{"session":"app-shell"}"# && Self.body(later) == #"{"session":"app-held"}"#)
        Computer.answer(later, at: door, attach: "app-held")
        #expect(await Support.until { terminal.pane?.name == "app-held" && terminal.pane?.attachedOnce == true })
        let opened = terminal.pane
        Computer.answer(slow, at: door, attach: "app-shell")
        await slowAsk.value
        #expect(terminal.pane === opened && terminal.saidTitle == nil && terminal.panes["app-shell"] == nil, "the slower answer was taken")
        #expect(terminal.subviews.filter { ($0 as? TerminalPane)?.isHidden == false }.count == 1)
        #expect(door.attaches(to: "app-shell") == 0)
    }

    /// A stopped computer's Terminal asks the thread's ticket alone, which starts it, listing nothing; the computer told running
    /// lists the sessions, the header saying the shell it opened by what it runs alone and the menu its age.
    @Test func aStoppedComputerAsksTheTicketThenListsOnceItRuns() async throws {
        let (bench, door, stream) = try await Computer.opened()
        bench.view.pane.now = { Self.now }
        try await Computer.turn(bench, computer: ["kind": "workspace", "state": "stopped"])
        try Computer.press(bench, .terminal)
        let asked = try await bench.asked(Computer.turnTicket)
        #expect(Self.body(asked) == "{}")
        Computer.answer(asked, at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        #expect(Self.header(bench)?.said == ThreadWords.shell && Self.header(bench)?.name == "app-new")
        stream.write(try Computer.changed("running", id: 24))
        Computer.list(try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)/terminal/sessions"), [Computer.row("app-new", created: "2026-12-07T09:48:00.000Z", attached: 1)])
        #expect(await Support.until { terminal.current?.name == "app-new" }, "listed \(terminal.sessions.map(\.name))")
        #expect(Self.header(bench)?.said == ThreadWords.shell && Self.menu(terminal) == ["✓ Shell · 1 min", "New terminal apart"])
    }

    /// The person's memory of the asking thread's session on this Mac.
    static func remembered(_ bench: Bench, as person: String = "ada") -> String? {
        bench.view.pane.sessionMemory.remembered(thread: ThreadPaneTests.asking, person: person)
    }

    /// A session remembered that a running computer's listing no longer holds is forgotten, and the newest no client holds is opened.
    @Test func aRememberedSessionThatEndedIsForgottenAndTheNewestFreeOpens() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-shell"])
        bench.view.pane.sessionMemory.keep("app-gone", thread: ThreadPaneTests.asking, person: "ada")
        try Computer.press(bench, .terminal)
        let asked = try await Computer.opening(bench, listing: [Self.held, Self.shell])
        #expect(Self.body(asked) == #"{"session":"app-shell"}"# && Self.remembered(bench) == nil)
        Computer.answer(asked, at: door, attach: "app-shell")
        #expect(await Support.until { Self.remembered(bench) == "app-shell" })
    }

    /// The session remembered, held by another client, is passed over for the newest no client holds.
    @Test func aRememberedSessionHeldElsewhereIsPassedOver() async throws {
        let (bench, _) = try await Self.opened()
        bench.view.pane.sessionMemory.keep("app-held", thread: ThreadPaneTests.asking, person: "ada")
        try Computer.press(bench, .terminal)
        #expect(Self.body(try await Computer.opening(bench, listing: [Self.held, Self.shell])) == #"{"session":"app-shell"}"#)
        #expect(Self.remembered(bench) == "app-held")
    }

    /// Another person's session remembered for the thread on this Mac is not Ada's: she opens her newest.
    @Test func anotherPersonsRememberedSessionIsNotUsed() async throws {
        let (bench, _) = try await Self.opened()
        bench.view.pane.sessionMemory.keep("app-shell", thread: ThreadPaneTests.asking, person: "bob")
        try Computer.press(bench, .terminal)
        #expect(Self.body(try await Computer.opening(bench, listing: [Self.claude, Self.shell])) == #"{"session":"app-90ee3572"}"#)
    }

    /// Every live session held by another client: nothing is opened and no ticket asked, no shell made; it says so in the pane's place
    /// with New terminal, and the header offers the menu, which lists them; New terminal asks the thread for a new shell.
    @Test func everySessionHeldElsewhereOpensNothing() async throws {
        let (bench, _) = try await Self.opened()
        let elsewhere = Computer.row("app-claude-held", harness: "claude-code", created: "2026-12-07T06:48:08.014Z", attached: 2)
        try Computer.press(bench, .terminal)
        Computer.list(try await bench.asked(Computer.sessions), [elsewhere, Self.held])
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.saidTitle == ThreadWords.heldElsewhere && terminal.said?.body == ThreadWords.heldElsewhereBody)
        #expect(!Computer.requests(bench).contains(Computer.ticket) && Self.header(bench)?.said == ThreadWords.chooseSession && Self.header(bench)?.name == nil)
        #expect(Self.menu(terminal) == ["Claude Code · 3 h (Open elsewhere)", "Shell · 7 h (Open elsewhere)", "New terminal apart"])
        let new = try #require(terminal.said?.action)
        #expect(terminal.said?.action != nil && new.title == ThreadWords.newTerminal)
        new.press()
        #expect(Self.body(try await bench.asked(Computer.ticket)) == #"{"open":true}"#)
    }

    /// A listing that fails opens nothing, asks no ticket and does not ask again by itself; Try again lists again and opens.
    @Test func aFailedListingAsksNoTicketAndTryAgainListsAgain() async throws {
        let (bench, _) = try await Self.opened()
        try Computer.press(bench, .terminal)
        try await bench.asked(Computer.sessions).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        let before = Computer.requests(bench)
        #expect(terminal.pane == nil && terminal.saidTitle == "Sail can’t open this thread’s terminal" && !before.contains(Computer.ticket))
        await Task.yield()
        #expect(Computer.requests(bench) == before)
        try #require(terminal.said?.action).press()
        #expect(Self.body(try await Computer.opening(bench, listing: [])) == "{}")
    }

    /// A listing that says the computer does not run, though the store held it running, takes the thread's ticket naming none, as a
    /// stopped computer's Terminal does, whatever it lists, and forgets nothing.
    @Test func aListingThatSaysStoppedTakesThePlainTicket() async throws {
        let (bench, _) = try await Self.opened()
        bench.view.pane.sessionMemory.keep("app-shell", thread: ThreadPaneTests.asking, person: "ada")
        try Computer.press(bench, .terminal)
        let body: [String: Any] = ["computer": ["state": "stopped"], "sessions": [Self.claude], "schema_version": 1]
        try await bench.asked(Computer.sessions).answer(HTTPResponse(status: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: body)))
        #expect(Self.body(try await bench.asked(Computer.ticket)) == "{}" && Self.remembered(bench) == "app-shell")
    }

    /// The sessions are listed again as the pane's session ends and as the session menu opens.
    @Test func theSessionsAreListedAgainAsTheSessionEndsAndTheMenuOpens() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        terminal.openSessions(from: SailButton(ThreadWords.chooseSession, kind: .quiet, look: .light, target: nil, action: nil))
        Computer.list(try await bench.asked(Computer.sessions), [Self.claude, Self.shell])
        #expect(await Support.until { terminal.sessions.count == 2 })
        door.exit("app-90ee3572", saying: "Claude Code exited.")
        Computer.list(try await bench.asked(Computer.sessions), [Self.shell])
        #expect(await Support.until { terminal.sessions.map(\.name) == ["app-shell"] })
    }

    /// A computer told running while a pane is open, after Try again was pressed on a stopped one, changes nothing: the pane opened
    /// meanwhile stays, and no ticket is asked; the sessions are listed again.
    @Test func aComputerToldRunningLeavesAnOpenPaneAlone() async throws {
        let (bench, door, stream) = try await Computer.opened()
        try Computer.press(bench, .terminal)
        try await Computer.opening(bench).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        stream.write(try Computer.told("stopped", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.stopped) }
        try #require(terminal.said?.action).press()
        #expect(terminal.saidTitle == ThreadWords.startingSandbox && terminal.waiting is MarkLoader && terminal.asking == nil)
        terminal.chose(0)
        let new = try await bench.asked(Computer.ticket)
        #expect(Self.body(new) == #"{"open":true}"#)
        Computer.answer(new, at: door)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        Computer.list(try await bench.asked(Computer.sessions), [Computer.row("app-new", attached: 1)])
        let pane = terminal.pane
        stream.write(try Computer.told("running", since: "2026-11-27T12:00:00.000Z", id: 25))
        Computer.list(try await bench.asked(Computer.sessions), [Computer.row("app-new", attached: 1)])
        #expect(await Support.until { terminal.current?.name == "app-new" })
        #expect(terminal.pane === pane && Computer.requests(bench).filter { $0 == Computer.ticket }.count == 2)
    }

    /// New terminal whose ticket failed: Try again opens as the drawer does, listing first and naming no new shell.
    @Test func tryAgainAfterAFailedNewTerminalOpensNoNewShell() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        terminal.chose(1)
        try await bench.asked(Computer.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await terminal.asking?.value
        let tickets = Computer.requests(bench).filter { $0 == Computer.ticket }.count
        try #require(terminal.said?.action).press()
        Computer.list(try await bench.asked(Computer.sessions), [Self.claude])
        #expect(await Support.until { terminal.pane?.name == "app-90ee3572" && terminal.pane?.isHidden == false }, "the kept session was not shown again")
        #expect(Computer.requests(bench).filter { $0 == Computer.ticket }.count == tickets && door.attaches(to: "app-90ee3572") == 1, "the kept pane was attached again")
    }

    /// New terminal opened lists the sessions once it attaches, so the menu holds it without being opened first.
    @Test func aNewTerminalIsListedOnceItAttaches() async throws {
        let (bench, door) = try await Self.opened(holding: ["app-90ee3572"])
        try Computer.press(bench, .terminal)
        Computer.answer(try await Computer.opening(bench, listing: [Self.claude]), at: door, attach: "app-90ee3572")
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true })
        terminal.chose(1)
        Computer.answer(try await bench.asked(Computer.ticket), at: door)
        Computer.list(try await bench.asked(Computer.sessions), [Computer.row("app-new", created: "2026-12-07T09:48:00.000Z", attached: 1), Self.claude])
        #expect(await Support.until { terminal.current?.name == "app-new" })
        #expect(Self.header(bench)?.said == ThreadWords.shell && Self.menu(terminal).first == "✓ Shell · 1 min")
    }
}
