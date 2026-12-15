import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailRenderer
import SailSession
@testable import SailShell
import SailTerminal
import SailChat
import Testing

/// The owner's Terminal and Files in a thread's computer, opened by the band's buttons as drawers beside the conversation (in its
/// place where the thread is narrow), over the store and a runner's door a test plays, in a window never ordered in: what each asks
/// of the server, counted, what each says, where it stands, what holds the keys, and when the terminal ends.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadComputerTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ticket = "POST /v1/threads/\(ThreadPaneTests.asking)/terminal:ticket", computer = "GET /v1/threads/\(ThreadPaneTests.asking)/computer"
    /// The working thread's start of its computer, its terminal ticket and its owner's read of its computer.
    static let start = "POST /v1/threads/\(ThreadPaneTests.turn)/computer:start", turnTicket = "POST /v1/threads/\(ThreadPaneTests.turn)/terminal:ticket"
    static let turnComputer = "GET /v1/threads/\(ThreadPaneTests.turn)/computer"
    /// The person's sessions in the asking thread's computer.
    static let sessions = "GET /v1/threads/\(ThreadPaneTests.asking)/terminal/sessions"

    /// Who is signed in, as a test changes it.
    final class SignedIn {
        var handle = "ada"
    }

    /// The agents channel read as `person`, its asking thread open: it has a computer; the terminal made with the store's own
    /// client as Ada's, so every request it asks is the desk's to count.
    static func opened(
        as person: String = ThreadPaneTests.ada, width: Double = ChannelsViewTests.card, view: ChannelsView? = nil
    ) async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened) {
        let bench = try Bench(width: width, view: view), door = try FakeRunnerDoor(person: "ada")
        let stream = try await ThreadPaneTests.launch(
            bench, as: person, channel: ThreadPaneTests.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next")
        )
        try await ThreadPaneTests.open(bench, ThreadPaneTests.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, ThreadPaneTests.askOpen)
        let client = SailClient(transport: bench.desk, token: "tok")
        bench.view.pane.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
            files: { ThreadFilesTests.supply }, reconnectWait: Support.unending
        )
        return (bench, door, stream)
    }

    /// A card wide enough for the thread to hold one drawer beside its conversation.
    static let wide = 1400.0

    /// The band's button of `part` clicked: its drawer opens, or closes where it shows, or comes forward where it is set aside.
    static func press(_ bench: Bench, _ part: ThreadPart) throws {
        let button = part == .files ? bench.view.pane.actions.files : bench.view.pane.actions.terminal
        try #require(!button.isHidden, "the band offers no \(part.said)")
        button.performClick(nil)
    }

    /// `part`'s drawer brought into sight by its button in the band, where it does not show already.
    static func tab(_ bench: Bench, _ part: ThreadPart) throws {
        guard !bench.view.pane.shows(part) else { return }
        try press(bench, part)
    }

    /// The header of the drawer in front, while one shows.
    static func side(_ bench: Bench) -> DrawerHeader? {
        bench.view.pane.front.flatMap { bench.view.pane.drawerHeaders[$0] }
    }

    /// The drawer in front closed by its Close, or every drawer by its Back where it stands in the conversation's place.
    static func close(_ bench: Bench) throws {
        let side = try #require(Self.side(bench))
        (side.inPlace ? side.back : side.close).performClick(nil)
    }

    /// What the drawer in front says in its place, and its title.
    static func said(_ bench: Bench) -> EmptyState? {
        bench.view.pane.front.flatMap { bench.view.pane.said(in: $0) }
    }

    static func stated(_ bench: Bench) -> String? {
        said(bench)?.title.stringValue
    }

    /// The drawer in front stands in the conversation's place.
    static func inPlace(_ bench: Bench) -> Bool {
        bench.view.pane.laid.inPlace != nil
    }

    /// `asked`, a thread's terminal ticket, answered as the server answers it, with a ticket of `door`'s: to `attach` when given,
    /// else to a new shell `app-new`, in workspace `try` of `acme`.
    static func answer(_ asked: StreamDesk.Asked, at door: FakeRunnerDoor, attach: String? = nil) {
        let issued = door.issue(for: attach.map { .attach(session: $0) } ?? .open(project: "acme", workspace: "try"))
        let body: [String: Any] = [
            "ticket": issued.ticket, "address": issued.address, "expires_at": "2030-01-01T00:00:00.000Z", "session": attach ?? "app-new",
            "start": attach == nil ? "open" : "attach", "place": ["project": "acme", "workspace": "try"], "schema_version": 1,
        ]
        asked.answer(HTTPResponse(status: 201, headers: ["Seq": "23"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data()))
    }

    /// `asked`, a listing of a thread's terminal sessions, answered with `rows`, its computer running.
    static func list(_ asked: StreamDesk.Asked, _ rows: [[String: Any]] = []) {
        let body: [String: Any] = ["computer": ["state": "running"], "sessions": rows, "schema_version": 1]
        asked.answer(HTTPResponse(status: 200, headers: ["Seq": "23"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data()))
    }

    /// A live session of Ada's as the thread's listing writes it: `harness`'s agent, else a shell; opened `created`; held by
    /// `attached` clients.
    static func row(_ name: String, harness: String? = nil, created: String = "2026-11-27T09:00:00.000Z", attached: Int = 0) -> [String: Any] {
        let agent: Any = harness.map { ["harness": $0, "display": "Claude Code", "mode": "bypassPermissions", "login": "inside", "sign_in": false] } ?? NSNull()
        let command = harness == nil ? ["bash", "-l"] : ["claude", "--permission-mode", "bypassPermissions"]
        return ["name": name, "opener": "ada", "attached": attached, "created_at": created, "command": command, "agent": agent]
    }

    /// Terminal opening on `thread`'s running computer (the asking thread's): the person's sessions there listed as `rows` (none),
    /// then, with none live, the thread's ticket asked naming none, which this returns.
    static func opening(_ bench: Bench, of thread: String = ThreadPaneTests.asking, listing rows: [[String: Any]] = []) async throws -> StreamDesk.Asked {
        list(try await bench.asked("GET /v1/threads/\(thread)/terminal/sessions"), rows)
        return try await bench.asked("POST /v1/threads/\(thread)/terminal:ticket")
    }

    /// The computer told newly running under a terminal waiting to reconnect: the thread's ticket to its session `app-new` and a
    /// listing of the person's sessions, asked together, answered, the listing with that session live.
    static func reconnectsAndLists(_ bench: Bench, _ door: FakeRunnerDoor) async throws {
        let asked = try await bench.asked(together: [ticket, sessions])
        let again = try #require(asked[ticket])
        #expect(String(decoding: again.request.body ?? Data(), as: UTF8.self) == #"{"session":"app-new"}"#)
        answer(again, at: door, attach: "app-new")
        list(try #require(asked[sessions]), [row("app-new", attached: 1)])
    }

    /// The working thread chosen and read at 23, its computer as `computer` says it.
    static func turn(_ bench: Bench, computer: [String: Any]) async throws {
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)").answer(try Wire.answer("thread-turn-open", seq: 23) { $0["computer"] = computer })
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 23, ThreadPaneTests.turnOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.turn && bench.view.pane.header != nil }
    }

    /// The button the drawer in front offers in place of its terminal or files, as its own control.
    static func offered(_ bench: Bench) throws -> SailButton {
        try #require(said(bench)?.actions.first)
    }

    /// The recorded `computer.changed` of `state`, at `id`, told of the working thread in the agents channel.
    static func changed(_ state: String, id: Int) throws -> [UInt8] {
        try Wire.frame("computer-changed-\(state)", id: id) { frame in (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.turn, ThreadPaneTests.agents) }
    }

    /// A `computer.changed` at `id` telling the asking thread's computer `state` since `since`.
    static func told(_ state: String, since: String, id: Int) throws -> [UInt8] {
        try Wire.frame("computer-changed-running", id: id) { frame in
            (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.asking, ThreadPaneTests.agents)
            frame["object"] = ["kind": "workspace", "state": state, "since": since, "template_version": "v4"]
        }
    }

    /// The asking thread's terminal, attached, whose connection is cut while its computer is told `state`: it waits to try again.
    static func cut(told state: String, _ bench: Bench, _ door: FakeRunnerDoor, _ stream: StreamDesk.Opened) async throws -> ThreadTerminal {
        let terminal = try await attached(bench, door)
        stream.write(try told(state, since: "2026-11-27T11:00:00.000Z", id: 24))
        try #require(await Support.until { bench.store.thread?.computer.state == .known(ChannelThread.Computer.State(rawValue: state) ?? .none) })
        door.cut("app-new")
        try #require(await Support.until { terminal.pane?.status.offers == ["Reconnect now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        return terminal
    }

    static func requests(_ bench: Bench) -> [String] {
        bench.desk.requests.withLock { $0 }
    }

    /// The thread's terminal, attached to a new shell of the door's.
    static func attached(_ bench: Bench, _ door: FakeRunnerDoor) async throws -> ThreadTerminal {
        try press(bench, .terminal)
        answer(try await opening(bench), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        try #require(await Support.until { terminal.pane?.attachedOnce == true && door.sessions.count == 1 }, "the door holds \(door.sessions)")
        return terminal
    }

    /// Terminal, opened in a thread with a running computer, says it connects while it lists the person's sessions there and, with
    /// none live, asks the thread for a ticket naming none, two requests in all, by the thread alone; the server's answer opens a new shell, which attaches; in a narrow thread it stands in the
    /// conversation's place, under its own header; closing it and opening it again asks nothing more, and Files opened ask their
    /// own ticket and nothing of the terminal's. The terminal is detached, its session left running, when the thread closes.
    @Test func terminalAsksTheThreadOnce() async throws {
        let (bench, door, _) = try await Self.opened()
        let before = Self.requests(bench).count
        try Self.press(bench, .terminal)
        let asked = try await Self.opening(bench)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(terminal.saidTitle == "Connecting to this thread’s computer on the runner" && terminal.pane == nil)
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == "{}")
        Self.answer(asked, at: door)
        #expect(await Support.until { door.sessions.count == 1 && terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(terminal.saidTitle == nil && terminal.pane?.name == "app-new" && Self.requests(bench).count - before == 2)
        #expect(door.create(of: "app-new")?.project == "acme" && door.create(of: "app-new")?.workspace == "try")
        bench.view.layoutSubtreeIfNeeded()
        let pane = bench.view.pane
        #expect(Self.inPlace(bench) && pane.conversation.isHidden && pane.composer.isHidden && Self.side(bench)?.inPlace == true)
        #expect(terminal.frame == pane.bounds.divided(atDistance: 2 * ThreadHeaderMeasure.height, from: .minYEdge).remainder, "the terminal at \(terminal.frame)")
        #expect(Self.side(bench)?.frame == NSRect(x: 0, y: ThreadHeaderMeasure.height, width: pane.bounds.width, height: ThreadHeaderMeasure.height))
        try Self.close(bench)
        #expect(terminal.isHidden && !pane.conversation.isHidden && Self.side(bench) == nil && pane.front == nil)
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        #expect(terminal.isHidden && Self.stated(bench) == nil && Self.requests(bench).count - before == 3)
        try Self.tab(bench, .terminal)
        #expect(!terminal.isHidden && bench.view.pane.computer?.terminal === terminal && Self.requests(bench).count - before == 3)
        let session = try #require(door.sessions.first)
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(await Support.until { door.left(session) == 1 }, "the terminal stayed attached")
        #expect(door.sessions == [session], "closing the thread ended its session")
    }

    /// A ticket the thread refuses opens nothing and says why, with Try Again, which asks again: a press for the terminal, which
    /// keeps the keys for it, held by no view while it is asked.
    @Test func aRefusedTicketOpensNothingAndSaysWhyWithTryAgain() async throws {
        let (bench, _, _) = try await Self.opened()
        try Self.press(bench, .terminal)
        try await Self.opening(bench).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.saidTitle == "Sail can’t open this thread’s terminal")
        let again = try #require(terminal.said?.actions.first)
        #expect(again.title == Said.tryAgain && Self.requests(bench).filter { $0 == Self.ticket }.count == 1)
        try #require(bench.window.makeFirstResponder(bench.view.threads.list))
        again.performClick(nil)
        #expect(!(bench.window.firstResponder is NSView), "Try Again left the keys with \(String(describing: bench.window.firstResponder))")
        try await Self.opening(bench).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        #expect(Self.requests(bench).filter { $0 == Self.ticket }.count == 2 && !Self.requests(bench).contains { $0.hasPrefix("POST /v1/terminal") })
    }

    /// A thread with no computer yet is no dead end: the band's Terminal and Files are on, saying nothing on hover, and pressed, or
    /// asked for as View ▸ Show Terminal and Show Files ask, their drawers open, each saying there is no computer yet and offering
    /// Start Computer, and ask nothing; the one in front pressed again closes, the other then in front.
    @Test func aThreadWithNoComputerOpensBothSayingSoAndAsksNothing() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        let before = Self.requests(bench).count, pane = bench.view.pane, actions = pane.actions
        #expect(actions.off == nil && [actions.files, actions.terminal].map { "\($0.isEnabled) \($0.why ?? "")" } == ["true ", "true "])
        #expect(pane.offers(.terminal) == (true, false, nil) && pane.offers(.files) == (true, false, nil))
        try Self.press(bench, .terminal)
        #expect(try pane.front == .terminal && Self.stated(bench) == ThreadWords.noComputer && Self.offered(bench).title == ThreadWords.startComputer)
        try Self.tab(bench, .files)
        #expect(try pane.front == .files && Self.stated(bench) == ThreadWords.noComputer && Self.offered(bench).title == ThreadWords.startComputer)
        #expect(pane.drawers == [.terminal, .files] && !pane.shows(.terminal), "narrow, Terminal is set aside")
        #expect(pane.toggle(.files) && pane.front == .terminal && Self.stated(bench) == ThreadWords.noComputer)
        #expect(pane.toggle(.terminal) && pane.front == nil && Self.side(bench) == nil && Self.stated(bench) == nil)
        #expect(pane.toggle(.terminal) && pane.front == .terminal && pane.offers(.terminal) == (true, true, nil))
        #expect(pane.computer?.terminal == nil && Self.requests(bench).count == before)
    }

    /// A thread with no computer says so in Terminal and Files and asks nothing, offering Start Computer, which starts it: busy from
    /// the press and while the computer starts, which makes no terminal; its Terminal asks its ticket once it runs, and takes the
    /// keys, which the press in it kept for it.
    @Test func aThreadWithNoComputerOffersStartComputerAndItsTerminalOpensOnceItRuns() async throws {
        let (bench, door, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        let before = Self.requests(bench).count
        try Self.press(bench, .files)
        #expect(try Self.stated(bench) == ThreadWords.noComputer && Self.offered(bench).title == ThreadWords.startComputer)
        try Self.tab(bench, .terminal)
        #expect(Self.stated(bench) == ThreadWords.noComputer && bench.view.pane.computer == nil && Self.requests(bench).count == before)
        try #require(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.offered(bench).performClick(nil)
        let asked = try await bench.asked(Self.start)
        #expect(try Self.offered(bench).busyWord == ThreadWords.startingWord)
        asked.answer(try Wire.answer("thread-computer-start", seq: 24))
        await bench.until { Self.stated(bench) == ThreadWords.startingComputer }
        #expect(try bench.view.pane.computer?.terminal == nil && Self.offered(bench).busyWord == ThreadWords.startingWord)
        stream.write(try Self.changed("running", id: 25))
        Self.answer(try await Self.opening(bench, of: ThreadPaneTests.turn), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(Self.stated(bench) == nil && Self.requests(bench).count - before == 3)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(bench.window.firstResponder === terminal.pane?.terminal, "the keys went to \(String(describing: bench.window.firstResponder))")
    }

    /// A computer that failed says so to its owner with why, read once, and Try Again, which starts it again; a refusal of that start
    /// is said in the server's words in place of why, and Try Again stays.
    @Test func aFailedComputerSaysWhyAndTryAgainSaysARefusalInTheServersWords() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "failed", "since": "2026-11-27T09:00:00.000Z"])
        try await bench.asked(Self.turnComputer).answer(try Wire.answer("thread-computer-failed", seq: 23))
        try Self.press(bench, .terminal)
        let why = "Incus could not clone the channel's template: the storage pool is full."
        await bench.until { Self.said(bench)?.body.stringValue == why }
        #expect(try Self.stated(bench) == ThreadWords.couldNotStart && Self.offered(bench).title == Said.tryAgain)
        try Self.offered(bench).performClick(nil)
        try await bench.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { Self.said(bench)?.body.stringValue == "You have 4 computers running, in “Fix the flaky upload test”, “Docs for the release”, “Bump the SDK” and “Try Postgres 17”. Stop one in its thread first." }
        #expect(try Self.stated(bench) == ThreadWords.couldNotStart && Self.offered(bench).title == Said.tryAgain && Self.offered(bench).busyWord == nil)
        #expect(Self.requests(bench).filter { $0 == Self.turnComputer }.count == 1 && !Self.requests(bench).contains(Self.turnTicket))
    }

    /// A stopped computer's Files offer Start Computer; its Terminal asks its ticket, which starts it, and stays while it starts.
    @Test func aStoppedComputersFilesOfferStartComputerAndItsTerminalStaysWhileItStarts() async throws {
        let (bench, door, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped"])
        try Self.press(bench, .files)
        #expect(try Self.stated(bench) == ThreadWords.computerStopped && Self.offered(bench).title == ThreadWords.startComputer)
        try Self.tab(bench, .terminal)
        Self.answer(try await bench.asked(Self.turnTicket), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        stream.write(try Self.changed("starting", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.starting) }
        #expect(bench.view.pane.computer?.terminal === terminal && Self.stated(bench) == nil && !terminal.isHidden)
        try Self.tab(bench, .files)
        #expect(Self.stated(bench) == ThreadWords.startingComputer && terminal.isHidden)
    }

    /// Someone who does not own the thread gets no Terminal or Files, though the thread names its computer, and asks nothing for it.
    @Test func aNonOwnerHasNoPartsAndAsksNoTicket() async throws {
        let (bench, _, _) = try await Self.opened(as: ThreadPaneTests.bob)
        let screen = try #require(bench.store.threadScreen(now: ChannelsViewTests.now))
        #expect(bench.store.thread?.computer.kind == .known(.workspace) && screen.computer == nil && bench.view.pane.actions.drawers.isEmpty && bench.view.pane.header?.controls == [bench.view.pane.actions.more])
        #expect(!bench.view.pane.toggle(.terminal) && bench.view.pane.offers(.files) == (false, false, nil) && bench.view.pane.drawers.isEmpty)
        #expect(!Self.requests(bench).contains { $0.hasSuffix("/terminal:ticket") || $0.hasSuffix("/files:ticket") || $0.hasSuffix("/computer") || $0.contains("/terminal/") })
    }

    /// A `computer.changed` of the working thread at `id`, its computer stopped, made from `own` and told `current` (rule 16), each
    /// absent where nil.
    static func versions(_ own: String?, current: String?, id: Int) throws -> [UInt8] {
        try Wire.frame("computer-changed-template-current", id: id) { frame in
            (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.turn, ThreadPaneTests.agents)
            var object: [String: Any] = ["kind": "workspace", "state": "stopped", "since": "2026-11-27T09:00:00.000Z"]
            (object["template_version"], object["template_current"]) = (own, current)
            frame["object"] = object
        }
    }

    /// What the header of the drawer in front says after its name, laid out: its words, and what they mean on hover; nil, nothing.
    static func standing(_ bench: Bench) -> String? {
        bench.view.layoutSubtreeIfNeeded()
        guard let words = side(bench)?.standingWords, !words.isHidden else { return nil }
        return words.stringValue + " / " + (words.tip ?? "")
    }

    /// To its owner, the drawer in front says the template version the thread's computer was made from while a newer
    /// one is current, as the thread says it, and as each `computer.changed` tells it again, asking nothing: hidden once the two are
    /// the same, and while either is not known.
    @Test func theOwnerIsToldTheirComputerWasMadeFromAnOlderVersionAsTheThreadTellsIt() async throws {
        let (bench, _, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "template_version": "v4", "template_current": "v5"])
        try Self.press(bench, .files)
        let before = Self.requests(bench).count, behind = "v4 · v5 is current / This thread’s computer was made from v4. New threads start from v5."
        #expect(bench.view.pane.standing == .behind(own: "v4", current: "v5") && Self.standing(bench) == behind)
        let told: [(own: String?, current: String?, said: String?)] = [
            ("v4", "v4", nil), ("v4", "v6", "v4 · v6 is current / This thread’s computer was made from v4. New threads start from v6."),
            ("v4", nil, nil), ("v4", "v5", behind), (nil, "v5", nil),
        ]
        for (index, (own, current, said)) in told.enumerated() {
            stream.write(try Self.versions(own, current: current, id: 24 + index))
            await bench.until { bench.store.thread?.computer.templateVersion == own && bench.store.thread?.computer.templateCurrent == current }
            #expect(Self.standing(bench) == said, "made from \(own ?? "none"), \(current ?? "none") current: it says \(Self.standing(bench) ?? "nothing")")
        }
        #expect(Self.requests(bench).count == before, "the versions moving asked \(Self.requests(bench).dropFirst(before))")
    }

    /// The versions the same, or either not known, neither drawer says anything of them, Terminal or Files.
    @Test(arguments: [["template_version": "v5", "template_current": "v5"], ["template_current": "v5"], ["template_version": "v4"]])
    func theOwnerIsToldNothingOfTheVersionWhereItIsCurrentOrNotKnown(_ versions: [String: String]) async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped"].merging(versions) { $1 })
        try Self.press(bench, .files)
        #expect(Self.side(bench) != nil && Self.standing(bench) == nil, "\(versions): it says \(Self.standing(bench) ?? "")")
        try Self.tab(bench, .terminal)
        #expect(bench.view.pane.front == .terminal && Self.standing(bench) == nil)
    }

    /// Someone who does not own the thread is never told which version its computer was made from, though the thread names both.
    @Test func aNonOwnerIsToldNothingOfTheVersion() async throws {
        let (bench, _, stream) = try await Self.opened(as: ThreadPaneTests.bob)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "template_version": "v4", "template_current": "v5"])
        #expect(bench.store.thread?.computer.standing == .behind(own: "v4", current: "v5"))
        #expect(bench.view.pane.standing == nil && Self.side(bench) == nil && !bench.view.pane.toggle(.files))
        stream.write(try Self.versions("v4", current: "v6", id: 24))
        await bench.until { bench.store.thread?.computer.templateCurrent == "v6" }
        #expect(bench.view.pane.standing == nil && Self.side(bench) == nil)
    }

    /// Once the store no longer asks (stopped, signed out) the thread's terminal is ended, its open place says Sail is not connected,
    /// never that there is no computer, though its computer runs, and asks nothing; closed, it cannot be opened again while Sail is
    /// not connected, and asks nothing.
    @Test func aStoreThatNoLongerAsksEndsTheTerminalAndAsksNothingMore() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        bench.store.stop()
        #expect(bench.store.thread?.computer.state == .known(.running) && bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(Self.stated(bench) == ThreadWords.notConnected(.terminal, nil) && Self.said(bench)?.actions.first == nil, "it says \(Self.stated(bench) ?? "nothing")")
        let before = Self.requests(bench).count
        try Self.close(bench)
        try Self.press(bench, .terminal)
        #expect(bench.view.pane.computer == nil && Self.requests(bench).count == before && bench.view.pane.front == nil)
    }

    /// A ticket answered once someone else signed in opens nothing and says so with Try Again, never left connecting.
    @Test func aTicketAnsweredForSomeoneElseOpensNothingAndOffersTryAgain() async throws {
        let (bench, door, _) = try await Self.opened()
        let client = SailClient(transport: bench.desk, token: "tok"), who = SignedIn()
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (who.handle, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
            reconnectWait: Support.unending
        )
        try Self.press(bench, .terminal)
        let asked = try await Self.opening(bench)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        who.handle = "bob"
        Self.answer(asked, at: door)
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.asking == nil && door.createsReceived == 0)
        #expect(terminal.saidTitle == "Sail can’t open this thread’s terminal" && terminal.said?.actions.first?.title == Said.tryAgain)
    }

    /// A ticket answered after the thread let go of its terminal opens nothing at the host.
    @Test func aTicketAnsweredAfterTheThreadClosedOpensNothing() async throws {
        let (bench, door, _) = try await Self.opened()
        try Self.press(bench, .terminal)
        let asked = try await Self.opening(bench)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        bench.view.pane.clear()
        Self.answer(asked, at: door)
        await terminal.asking?.value
        #expect(terminal.pane == nil && door.createsReceived == 0)
    }

    /// A change of the store's while the keys are elsewhere leaves them there; opening Terminal gives them to it.
    @Test func aStoreChangeTakesNoKeysChoosingTerminalDoes() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        let list = bench.view.threads.list
        #expect(bench.window.makeFirstResponder(list))
        bench.view.changed([.thread, .messages, .connection])
        #expect(bench.window.firstResponder === list, "the keys went to \(String(describing: bench.window.firstResponder))")
        try Self.close(bench)
        #expect(bench.window.makeFirstResponder(list))
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// In a narrow thread, where Terminal and Files take the conversation's place, a drawer not shown holds no keys, which no one
    /// would see it take: Files opened, the composer lets go of them; Files set in front of Terminal, the terminal does; Back closes
    /// every drawer, and the composer takes them where they were held in a drawer or by no view; the one drawer left closed by its
    /// button gives them to the composer too; the section hidden, or the thread let go of, leaves them with neither.
    @Test func aDrawerNotShownHoldsNoKeys() async throws {
        let (bench, door, _) = try await Self.opened()
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), view = try #require(terminal.pane?.terminal)
        #expect(bench.window.firstResponder === view && Self.inPlace(bench))
        try Self.tab(bench, .files)
        #expect(bench.window.firstResponder !== view && terminal.isHidden, "Files left the keys with the hidden terminal")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field) && pane.drawers.isEmpty, "Back took no keys, they are with \(String(describing: bench.window.firstResponder))")
        try Self.press(bench, .files)
        #expect(!KeyHolder.isFirst(field), "Files left the keys with the hidden composer")
        try Self.tab(bench, .terminal)
        #expect(bench.window.firstResponder === view)
        pane.close(.files)
        try Self.press(bench, .terminal)
        #expect(KeyHolder.isFirst(field) && pane.front == nil, "Terminal's held button did not close it and give the composer the keys")
        try Self.press(bench, .terminal)
        #expect(!KeyHolder.isFirst(field) && bench.window.firstResponder === view)
        bench.view.isHidden = true
        #expect(bench.window.firstResponder !== view, "the hidden section left the keys with its terminal")
        bench.view.isHidden = false
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field))
        bench.view.isHidden = true
        #expect(!KeyHolder.isFirst(field), "the hidden section left the keys with its composer")
        bench.view.isHidden = false
        #expect(pane.focusComposer())
        pane.clear()
        #expect(!KeyHolder.isFirst(field), "no thread left the keys with the hidden composer")
    }

    /// The thread's terminal whose session ended lists the person's sessions again; its Open Again asks the thread for a new shell,
    /// to its workspace as it is now, and makes a new pane, rather than opening again in the place it was first opened.
    @Test func openAgainOnTheThreadsTerminalAsksTheThreadForANewShell() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), ended = try #require(terminal.pane)
        let before = Self.requests(bench).filter { $0 == Self.ticket }.count
        door.exit("app-new", saying: "The shell exited.")
        Self.list(try await bench.asked(Self.sessions))
        #expect(await Support.until { ended.status.offers == ["Open again"] }, "the pane offers \(ended.status.offers)")
        #expect(ended.press("Open again"))
        let asked = try await bench.asked(Self.ticket)
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == #"{"open":true}"#, "it asked a ticket for the place it was opened in")
        #expect(terminal.pane == nil && Self.requests(bench).filter { $0 == Self.ticket }.count - before == 1)
        Self.answer(asked, at: door)
        #expect(await Support.until { terminal.pane != nil && terminal.pane !== ended }, "no new pane")
    }

    /// The read failing over the rows held says so in a banner over the conversation only: not while Files or Terminal take its
    /// place, and again where the person returns to it; beside them, it stays over the conversation.
    @Test func aFailedReadSaysItsBannerOverTheConversationOnly() async throws {
        let (bench, _, stream) = try await Self.opened()
        try await ThreadPaneTests.failRead(
            bench, stream, channel: ThreadPaneTests.agents, thread: ThreadPaneTests.asking, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next")
        )
        let pane = bench.view.pane
        #expect(pane.banner != nil)
        try Self.press(bench, .files)
        #expect(pane.banner == nil, "the banner stayed over Files")
        try Self.tab(bench, .terminal)
        #expect(pane.banner == nil)
        try Self.close(bench)
        #expect(pane.banner != nil && pane.drawers.isEmpty, "the banner did not come back")
        bench.window.setContentSize(NSSize(width: Self.wide, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        try Self.press(bench, .files)
        #expect(!Self.inPlace(bench) && pane.banner?.isHidden == false, "beside Files, the banner left the conversation")
        bench.window.setContentSize(NSSize(width: ChannelsViewTests.card, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(Self.inPlace(bench) && pane.banner == nil, "Files took the conversation's place with its banner still over it")
    }

    /// A terminal that lost its connection waits; the Mac reaching its network again has it read the thread's computer, which the
    /// store held running but may have heard of before the wake, and, running, ask the thread at once for a ticket to the session it
    /// holds, by the thread alone: two requests after a wake.
    @Test func reachingAgainHasAWaitingTerminalAskTheThreadForItsSession() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        door.cut("app-new")
        #expect(await Support.until { terminal.pane?.status.offers == ["Reconnect now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        bench.view.pane.reached()
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        let again = try await bench.asked(Self.ticket)
        #expect(String(decoding: again.request.body ?? Data(), as: UTF8.self) == #"{"session":"app-new"}"#)
        Self.answer(again, at: door, attach: "app-new")
        #expect(await Support.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(!Self.requests(bench).contains { $0.hasPrefix("POST /v1/terminal") || $0.hasPrefix("GET /v1/projects") })
    }

    /// The pane leaving its window ends its terminal.
    @Test func thePaneLeavingItsWindowEndsTheTerminal() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        let session = try #require(door.sessions.first)
        bench.window.contentView = nil
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(await Support.until { door.left(session) == 1 }, "the terminal stayed attached")
    }

    /// Where the thread has room (``ThreadDrawers/wants(_:)``), Terminal opens beside the conversation, which keeps showing with its
    /// composer: its drawer at the trailing side as wide as the room leaves it (``ThreadDrawers/laid(width:open:chosen:)``), its own
    /// header over it with Close and Expand and its divider on its leading edge, the thread's header line over the conversation alone;
    /// the band's Terminal held. Made narrow, the drawer takes the conversation's place with Back; wide again, it stands beside it.
    /// Right to left, it stands at the left.
    @Test(arguments: [false, true])
    func terminalStandsBesideTheConversationWhereThereIsRoom(rightToLeft: Bool) async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        if rightToLeft { ThreadPaneTests.direct(bench.view) }
        let pane = bench.view.pane
        let terminal = try await Self.attached(bench, door)
        bench.view.layoutSubtreeIfNeeded()
        let width = Double(pane.bounds.width), top = ThreadHeaderMeasure.height, laid = ThreadDrawers.laid(width: width, open: [.terminal])
        #expect(width >= ThreadDrawers.wants([.terminal])[0] && !Self.inPlace(bench) && pane.conversationShows && pane.front == .terminal && pane.laid == laid)
        let side = try #require(pane.drawerFrame(.terminal)), header = try #require(pane.header), drawer = try #require(Self.side(bench)), divider = try #require(pane.dividers[.terminal])
        #expect(near(side.width, laid.drawers[0].width) && near(rightToLeft ? side.minX : side.maxX, rightToLeft ? 0 : width), "the drawer at \(side)")
        #expect(!pane.conversation.isHidden && !pane.composer.isHidden && pane.conversation.frame.intersection(side).width < 0.5 && pane.composer.frame.intersection(side).width < 0.5)
        #expect(near(header.frame.width, laid.conversation) && near(rightToLeft ? header.frame.minX : header.frame.maxX, rightToLeft ? side.maxX : side.minX) && drawer.frame == side.divided(atDistance: top, from: .minYEdge).slice)
        #expect(terminal.frame == side.divided(atDistance: top, from: .minYEdge).remainder && !terminal.isHidden)
        #expect(!divider.isHidden && near(divider.frame.midX, rightToLeft ? side.maxX - 0.5 : side.minX + 0.5) && near(divider.frame.width, DividerMeasure.hit))
        #expect(!drawer.inPlace && !drawer.close.isHidden && drawer.back.isHidden && drawer.expand?.isHidden == false && pane.actions.terminal.held && pane.actions.shown == [.terminal])
        bench.window.setContentSize(NSSize(width: ChannelsViewTests.card, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(Self.inPlace(bench) && pane.conversation.isHidden && pane.composer.isHidden && drawer.inPlace && !drawer.back.isHidden && drawer.close.isHidden && divider.isHidden)
        #expect(terminal.frame == pane.bounds.divided(atDistance: 2 * top, from: .minYEdge).remainder && header.frame.width == pane.bounds.width)
        bench.window.setContentSize(NSSize(width: Self.wide, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(!Self.inPlace(bench) && !pane.conversation.isHidden && !pane.composer.isHidden && !drawer.inPlace && !divider.isHidden)
        let passes = LayoutPasses.ran
        bench.view.layoutSubtreeIfNeeded()
        #expect(LayoutPasses.said(since: passes) == nil, "\(LayoutPasses.said(since: passes) ?? "")")
    }

    /// Beside the conversation the conversation's keys keep working: the composer takes them while Terminal shows; Files opened,
    /// set in front of Terminal where there is room for one drawer beside it, give them to their tree, kept on no view until it
    /// comes; Files closed, Terminal stands beside again and the keys go back to the composer; Terminal opened again by its button
    /// takes them, Files again give them to their tree, Terminal brought forward takes them back; Terminal closed by its button
    /// gives them to the composer, and leaves keys held elsewhere there.
    @Test func besideTheConversationItsKeysKeepWorking() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), view = try #require(terminal.pane?.terminal)
        bench.view.layoutSubtreeIfNeeded()
        #expect(bench.window.firstResponder === view && !Self.inPlace(bench))
        #expect(pane.focusComposer() && KeyHolder.isFirst(field) && !terminal.isHidden, "the composer beside the terminal took no keys")
        ThreadFilesTests.holding(door)
        try Self.tab(bench, .files)
        #expect(!(bench.window.firstResponder is NSView) && terminal.isHidden, "Files left the keys with \(String(describing: bench.window.firstResponder))")
        ThreadFilesTests.answer(try await bench.asked(ThreadFilesTests.ticket), at: door)
        let tree = try #require(await Support.until(10) { pane.files?.stage?.panel != nil } ? pane.files?.stage?.panel?.list : nil)
        #expect(bench.window.firstResponder === tree, "the tree that came took no keys")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field) && pane.front == .terminal && !terminal.isHidden)
        try Self.press(bench, .terminal)
        #expect(KeyHolder.isFirst(field) && pane.front == nil)
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder === view)
        try Self.tab(bench, .files)
        #expect(bench.window.firstResponder === tree, "Files left the keys with the hidden terminal")
        try Self.tab(bench, .terminal)
        #expect(bench.window.firstResponder === view, "Terminal brought forward took no keys")
        #expect(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder === bench.view.threads.list, "the terminal closed by its button took keys held elsewhere")
        try Self.press(bench, .files)
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder === view)
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder !== view && KeyHolder.isFirst(field), "the terminal closed by its button kept the keys")
    }

    /// The keys held elsewhere, the threads' list, stay there as Files' tree comes and as the pane closes; the store's changes
    /// leave them too.
    @Test func keysHeldElsewhereStayAsThePaneChanges() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let list = bench.view.threads.list
        try Self.press(bench, .files)
        #expect(bench.window.makeFirstResponder(list))
        ThreadFilesTests.answer(try await bench.asked(ThreadFilesTests.ticket), at: door)
        #expect(await Support.until(10) { bench.view.pane.files?.stage?.panel != nil })
        bench.view.changed([.thread])
        #expect(bench.window.firstResponder === list)
        try Self.close(bench)
        #expect(bench.window.firstResponder === list)
    }

    /// View ▸ Show Terminal and Show Files do what the band's buttons do: open the drawer, or close it where it shows, saying which,
    /// for the owner of a thread read with its computer; nothing in a new thread or with no thread.
    @Test func theMenusItemsOpenAndCloseAsTheButtonsDo() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        #expect(pane.offers(.terminal) == (true, false, nil) && pane.offers(.conversation) == (false, false, nil))
        #expect(pane.toggle(.files) && pane.front == .files && pane.offers(.files) == (true, true, nil) && pane.actions.shown == [.files])
        #expect(pane.toggle(.terminal) && pane.front == .terminal && Self.side(bench)?.part == .terminal && pane.offers(.files).open == false)
        #expect(pane.toggle(.terminal) && pane.front == .files && pane.actions.shown == [.files])
        #expect(pane.toggle(.files) && pane.front == nil && Self.side(bench) == nil && pane.actions.shown.isEmpty)
        #expect(!pane.toggle(.conversation))
        pane.compose(in: ThreadPaneTests.agents)
        #expect(pane.offers(.terminal) == (false, false, nil) && !pane.toggle(.terminal))
        pane.clear()
        #expect(!pane.toggle(.files) && pane.front == nil)
    }

    /// Opening another thread, or none, closes the drawers, their headers hidden.
    @Test func anotherThreadClosesThePane() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        let side = try #require(Self.side(bench))
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.drawers.isEmpty && Self.side(bench) == nil && side.isHidden)
    }

    /// In the conversation's place the pane stands under the banner of a task's write that failed, which stays in sight and clear of
    /// the pane's header and its part, however the banner and the pane come and go.
    @Test func inPlaceThePaneStandsUnderATaskWritesBanner() async throws {
        let (bench, door, _) = try await Self.opened()
        let pane = bench.view.pane
        let terminal = try await Self.attached(bench, door)
        let menu = try #require(pane.actions.more.menu)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Add to Board" }))
        try await bench.asked("PUT /v1/threads/\(ThreadPaneTests.asking)/task").answer(try Wire.answer("refusal-read-only-credential", in: "http", seq: 24) { body in
            body["error"] = ["code": "read_only_credential", "field_errors": [], "message": "This credential is read-only."]
        })
        await bench.until { pane.taskNote != nil }
        bench.view.layoutSubtreeIfNeeded()
        let note = try #require(pane.taskNote), side = try #require(Self.side(bench))
        #expect(Self.inPlace(bench) && note.frame.minY >= ThreadHeaderMeasure.height && side.frame.minY >= note.frame.maxY, "the note \(note.frame), the pane's header \(side.frame)")
        #expect(terminal.frame.minY >= side.frame.maxY - 0.5 && terminal.frame.intersection(note.frame).height < 0.5)
        note.action?.performClick(nil)
        await bench.until { pane.taskNote == nil }
        bench.view.layoutSubtreeIfNeeded()
        #expect(side.frame.minY == ThreadHeaderMeasure.height && terminal.frame.minY == 2 * ThreadHeaderMeasure.height)
    }

    /// Nothing opens a drawer the band's buttons would not: once they are off (Sail not connected), Terminal's button and View ▸
    /// Show Terminal leave Files in front; the drawer still closes.
    @Test func nothingOpensWhatTheButtonsWouldNot() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        try Self.press(bench, .files)
        bench.store.stop()
        try Self.tab(bench, .terminal)
        #expect(!pane.toggle(.terminal) && pane.front == .files && pane.drawers == [.files] && pane.computer?.terminal == nil)
        try Self.close(bench)
        #expect(pane.front == nil)
    }

    /// Made narrow while Files stand beside the conversation, the composer that held the keys hides and holds them no more; the pane
    /// closed, the composer has them again.
    @Test func narrowedTheHiddenComposerLetsGoOfTheKeys() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        try Self.press(bench, .files)
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.focusComposer() && KeyHolder.isFirst(field))
        bench.window.setContentSize(NSSize(width: ChannelsViewTests.card, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(Self.inPlace(bench) && pane.composer.isHidden && !KeyHolder.isFirst(field), "the hidden composer kept the keys")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field) && !pane.composer.isHidden)
    }

    /// Asked for while its ticket is asked, the terminal is promised the keys: they go to no view at once; if the person gives them to
    /// the composer beside it meanwhile, the terminal that comes takes nothing from it.
    @Test func aLateTerminalTakesNoKeysTheComposerWasGiven() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        #expect(pane.focusComposer())
        try Self.press(bench, .terminal)
        let asked = try await Self.opening(bench)
        #expect(!KeyHolder.isFirst(field) && !(bench.window.firstResponder is NSView), "asking for the terminal left the keys with \(String(describing: bench.window.firstResponder))")
        #expect(pane.focusComposer() && !Self.inPlace(bench))
        Self.answer(asked, at: door)
        let terminal = try #require(pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the terminal never attached")
        #expect(KeyHolder.isFirst(field), "the terminal took the keys from the composer: \(String(describing: bench.window.firstResponder))")
    }

    /// Asked for and left alone while its ticket is asked, the terminal takes the keys kept for it when it comes.
    @Test func aLateTerminalTakesTheKeysKeptForIt() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        #expect(pane.focusComposer())
        try Self.press(bench, .terminal)
        Self.answer(try await Self.opening(bench), at: door)
        let terminal = try #require(pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the terminal never attached")
        #expect(bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// A terminal made again by Open Again on its ended session, a press that keeps the keys for it, takes none the person gave the
    /// composer beside it while its ticket was asked.
    @Test func aTerminalMadeAgainTakesNoKeysHeldElsewhere() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), ended = try #require(terminal.pane)
        door.exit("app-new", saying: "The shell exited.")
        Self.list(try await bench.asked(Self.sessions))
        #expect(await Support.until { ended.status.offers == ["Open again"] }, "the pane offers \(ended.status.offers)")
        #expect(ended.press("Open again"))
        let asked = try await bench.asked(Self.ticket)
        #expect(pane.focusComposer())
        Self.answer(asked, at: door)
        #expect(await Support.until { terminal.pane != nil && terminal.pane !== ended }, "no new pane")
        #expect(KeyHolder.isFirst(field), "the terminal made again took the keys from the composer")
    }

    /// Made narrow while the composer holds the keys beside Terminal, the terminal shown in its place takes them; wide again, the
    /// composer has them back.
    @Test func theComposersKeysComeBackAsTheThreadWidensAgain() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door)
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.focusComposer())
        bench.window.setContentSize(NSSize(width: ChannelsViewTests.card, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(Self.inPlace(bench) && bench.window.firstResponder === terminal.pane?.terminal)
        bench.window.setContentSize(NSSize(width: Self.wide, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(!Self.inPlace(bench) && KeyHolder.isFirst(field), "widened, the composer did not get its keys back")
    }

    /// The thread no longer the person's (its owner changed), its drawers close with nothing left to open them; Terminal filling the
    /// canvas gives it back, the conversation, the channel's header and the threads showing again.
    @Test(arguments: [false, true])
    func aThreadNoLongerOwnedClosesItsPane(expanded: Bool) async throws {
        let (bench, door, stream) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        if expanded {
            _ = try await Self.attached(bench, door)
            pane.toggleExpanded()
            bench.view.layoutSubtreeIfNeeded()
            try #require(pane.expanded && bench.view.threads.isHidden)
        } else {
            try Self.press(bench, .files)
        }
        let side = try #require(Self.side(bench))
        let response = try #require(try Goldens.object("wire/thread-ask-open.json")["response"] as? [String: Any])
        var thread = try #require(response["body"] as? [String: Any])
        thread["owner"] = ThreadPaneTests.bob
        stream.write(try Wire.frame("thread-changed", id: 24) { data in
            data["object"] = thread
            data["thread_id"] = ThreadPaneTests.asking
            data["channel_id"] = ThreadPaneTests.agents
        })
        await bench.until { pane.actions.drawers.isEmpty }
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.drawers.isEmpty && Self.side(bench) == nil && side.isHidden && pane.actions.files.isHidden)
        #expect(pane.offers(.files) == (false, false, nil))
        #expect(!pane.expanded && pane.conversationShows && !pane.conversation.isHidden && !pane.composer.isHidden && !bench.view.threads.isHidden && bench.view.header?.isHidden == false)
    }

    /// Files closed beside Terminal where the thread has room for one drawer beside its conversation (the drive's
    /// `k-the-composer-kept-them-after`): the thread is as narrow as the threads left it for the two until they give way again, so
    /// for that moment Terminal stands in the conversation's place and takes the keys the composer would have had; standing beside
    /// again, it gives them to the composer.
    @Test func filesClosedBesideTerminalGiveTheKeysToTheComposer() async throws {
        let card = SidePanel.width.standard + ChannelsView.threadsWidth.least + ThreadDrawers.wants([.terminal])[0]
        let (bench, door, _) = try await Self.opened(width: card)
        let pane = bench.view.pane
        let terminal = try await Self.attached(bench, door)
        bench.view.layoutSubtreeIfNeeded()
        try #require(!Self.inPlace(bench) && pane.focusComposer())
        try Self.press(bench, .files)
        bench.view.layoutSubtreeIfNeeded()
        try #require(pane.front == .files && terminal.isHidden && Double(pane.bounds.width) < ThreadDrawers.wants([.terminal])[0], "the thread is \(pane.bounds.width) pt")
        try Self.close(bench)
        try #require(Self.inPlace(bench) && pane.front == .terminal, "Terminal did not stand in the conversation's place for a moment")
        bench.view.layoutSubtreeIfNeeded()
        #expect(!Self.inPlace(bench) && KeyHolder.isFirst(pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }

    /// A drawer set aside and never made, coming into sight as the window widens, is made after the layout pass that sizes the
    /// thread, not inside it (AGENTS.md, "Tests"): its terminal is made and asks its ticket once the pass is over.
    @Test func aDrawerComingIntoSightIsMadeAfterTheLayoutPass() async throws {
        let (bench, _, _) = try await Self.opened()
        let pane = bench.view.pane
        try Self.press(bench, .terminal)
        _ = try await bench.asked(Self.sessions)
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "running"])
        bench.view.threads.list.choose(ThreadPaneTests.asking)
        let read = "GET /v1/threads/\(ThreadPaneTests.asking)", asked = try await bench.asked(together: [read, ThreadFilesTests.ticket])
        try #require(asked[read]).answer(try Wire.answer("thread-ask-open", seq: 23))
        try await bench.asked("\(read)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 23, ThreadPaneTests.askOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.asking && !bench.store.messages.isEmpty }
        bench.view.layoutSubtreeIfNeeded()
        try #require(pane.drawers == [.terminal, .files] && pane.front == .files && !pane.shows(.terminal) && pane.computer?.terminal == nil)
        bench.window.setContentSize(NSSize(width: 1800, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.shows(.terminal) && pane.computer?.terminal == nil, "the terminal was made inside the layout pass")
        _ = try await bench.asked(Self.sessions)
        #expect(await Support.until { pane.computer?.terminal.map { !$0.isHidden } == true })
    }

    /// The store stopped, Terminal and Files say Sail is not connected, not that there is no computer, and open nothing.
    @Test func aStoppedStoreTurnsTheButtonsOffSayingSo() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        bench.store.stop()
        let actions = bench.view.pane.actions
        #expect(actions.off == .notConnected(nil) && actions.terminal.why == "Terminal: not connected")
        try Self.press(bench, .terminal)
        #expect(bench.view.pane.front == nil)
    }

    /// While a drawer is open, the threads give way down to their least before the thread is too narrow to hold it beside the
    /// conversation, and keep their width where even that leaves too little; with nothing open they keep it as before. Terminal at
    /// the sidebar's standard width stands beside from 232 + 260 + 720 pt; at its least, 1180. Both open, the threads give way for
    /// the two where that makes room, else for the one opened last alone.
    @Test func theThreadsGiveWaySoTheDrawersCanStandBeside() {
        let least = ChannelsView.threadsWidth.least, standard = ChannelsView.threadsWidth.standard, wants = ThreadDrawers.wants([.terminal]), beside = wants[0]
        for sidebar in [SidePanel.width.standard, 200.0] {
            let starts = sidebar + least + beside
            let at = ChannelsView.columns(starts, sidebar: sidebar, wants: wants), under = ChannelsView.columns(starts - 1, sidebar: sidebar, wants: wants)
            #expect(at == (sidebar, least, beside), "\(sidebar): at \(starts) the columns are \(at)")
            #expect(under.threads == min(standard, starts - 1 - sidebar - ThreadPane.least) && under.rest < beside, "\(sidebar): under \(starts) the columns are \(under)")
            let roomy = ChannelsView.columns(sidebar + standard + beside, sidebar: sidebar, wants: wants)
            #expect(roomy == (sidebar, standard, beside))
            let between = ChannelsView.columns(sidebar + 330 + beside, sidebar: sidebar, wants: wants)
            #expect(between == (sidebar, 330, beside))
            for width in stride(from: 900.0, through: 1600, by: 10) {
                let open = ChannelsView.columns(width, sidebar: sidebar, wants: wants), shut = ChannelsView.columns(width, sidebar: sidebar)
                #expect(open.sidebar == shut.sidebar && open.threads >= least && open.threads <= shut.threads && open.sidebar + open.threads + open.rest == width)
                #expect((open.rest >= beside) == (width >= starts), "\(width) pt: the thread is \(open.rest)")
                if open.rest < beside { #expect(open == shut, "\(width) pt: in place, the threads kept less than their width") }
            }
            let both = ThreadDrawers.wants([.files, .terminal])
            #expect(ChannelsView.columns(sidebar + least + both[0], sidebar: sidebar, wants: both) == (sidebar, least, both[0]), "both stand beside")
            let one = ChannelsView.columns(sidebar + standard + both[1], sidebar: sidebar, wants: both)
            #expect(one == (sidebar, standard, both[1]), "the one opened last stands beside, the threads at their width: \(one)")
        }
        #expect(SidePanel.width.standard + least + beside == 1212 && 200 + least + beside == 1180)
    }

    /// The threads keep the width the person dragged them to, within their own, where the card has room for it, and give way as
    /// before where it has not.
    @Test func theThreadsKeepTheirDraggedWidth() {
        let least = ChannelsView.threadsWidth.least
        #expect(ChannelsView.columns(1600, sidebar: 236, threads: 520) == (236, 520, 844))
        #expect(ChannelsView.columns(1600, sidebar: 236, threads: 5000) == (236, 600, 764), "never over their most")
        #expect(ChannelsView.columns(1600, sidebar: 236, threads: 10) == (236, least, 1600 - 236 - least), "never under their least")
        #expect(ChannelsView.columns(1000, sidebar: 236, threads: 520) == (236, 1000 - 236 - ThreadPane.least, ThreadPane.least), "the thread keeps its least")
        #expect(ChannelsView.columns(1600, sidebar: 236, threads: 520, wants: [1000, 720]) == (236, 364, 1000), "they give way for both drawers")
    }

    /// In a section just wide enough, opening Files narrows the threads to their least and stands Files beside the conversation;
    /// closing them gives the threads their width back; a second pass lays nothing out again. Right to left, the
    /// thread stands at the threads' left.
    @Test(arguments: [false, true])
    func openingAPartNarrowsTheThreadsAndClosingGivesThemBack(rightToLeft: Bool) async throws {
        let card = SidePanel.width.standard + ChannelsView.threadsWidth.least + ThreadDrawers.wants([.files])[0]
        let (bench, _, _) = try await Self.opened(width: card)
        if rightToLeft { ThreadPaneTests.direct(bench.view) }
        let view = bench.view, pane = view.pane
        view.layoutSubtreeIfNeeded()
        #expect(near(view.threads.frame.width, ChannelsView.threadsWidth.standard))
        try Self.press(bench, .files)
        view.layoutSubtreeIfNeeded()
        #expect(near(view.threads.frame.width, ChannelsView.threadsWidth.least) && near(pane.frame.width, ThreadDrawers.wants([.files])[0]) && !Self.inPlace(bench))
        #expect(rightToLeft ? pane.frame.maxX <= view.threads.frame.minX + 0.5 : pane.frame.minX >= view.threads.frame.maxX - 0.5)
        let passes = LayoutPasses.ran
        view.layoutSubtreeIfNeeded()
        #expect(LayoutPasses.said(since: passes) == nil, "\(LayoutPasses.said(since: passes) ?? "")")
        try Self.close(bench)
        view.layoutSubtreeIfNeeded()
        #expect(near(view.threads.frame.width, ChannelsView.threadsWidth.standard) && pane.front == nil)
    }

    /// A terminal whose computer the store tells stopped (an idle stop, a sleep) asks no ticket when the Mac wakes, which would
    /// start it: Terminal says the computer is stopped with Start Computer, the terminal hidden. Pressed, the start alone is asked,
    /// and once the computer is told running the terminal asks for its session and takes the keys, which the press asked for.
    @Test func aTerminalWhoseComputerStoppedAsksNoTicketOnWakeAndStartComputerReconnectsIt() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        let before = Self.requests(bench)
        #expect(Self.stated(bench) == ThreadWords.computerStopped && terminal.isHidden)
        #expect(try Self.offered(bench).title == ThreadWords.startComputer && Self.said(bench)?.body.stringValue == ThreadWords.computerStoppedTerminalBody)
        bench.view.pane.reached()
        #expect(await Support.until { terminal.watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
        #expect(Self.requests(bench) == before)
        let list = bench.view.threads.list
        try #require(bench.window.makeFirstResponder(list))
        try Self.offered(bench).performClick(nil)
        let start = "POST /v1/threads/\(ThreadPaneTests.asking)/computer:start"
        try await bench.asked(start).answer(try Wire.answer("thread-computer-start", seq: 25) { body in
            body["thread_id"] = ThreadPaneTests.asking
            body["computer"] = ["kind": "workspace", "state": "starting", "since": "2026-11-27T12:00:00.000Z"]
        })
        stream.write(try Self.told("running", since: "2026-11-27T12:01:00.000Z", id: 26))
        try await Self.reconnectsAndLists(bench, door)
        #expect(await Support.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Self.requests(bench).dropFirst(before.count).sorted() == [start, Self.ticket, Self.sessions].sorted(), "a computer told running is read again")
        #expect(Self.stated(bench) == nil && !terminal.isHidden && bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// A reconnect while the computer starts asks no ticket, which the server refuses while it starts: it waits for the computer to
    /// be told running, and then asks for its session once, at once.
    @Test func aTerminalWaitsForItsStartingComputerToRunBeforeAskingAgain() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "starting", bench, door, stream)
        let before = Self.requests(bench)
        bench.view.pane.reached()
        #expect(await Support.until { terminal.watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
        #expect(Self.requests(bench) == before)
        stream.write(try Self.told("running", since: "2026-11-27T11:01:00.000Z", id: 25))
        try await Self.reconnectsAndLists(bench, door)
        #expect(await Support.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Self.requests(bench).dropFirst(before.count).sorted() == [Self.ticket, Self.sessions].sorted())
    }

    /// The store's word may be stale after a wake: a computer held running is read before the reconnect the wake rings asks a ticket,
    /// and one read stopped asks none; the stream telling it running later than that read has the terminal ask for its session, read no more.
    @Test func aComputerHeldRunningIsReadBeforeAReconnectAndOneReadStoppedAsksNoTicket() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        door.cut("app-new")
        try #require(await Support.until { terminal.pane?.status.offers == ["Reconnect now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        let before = Self.requests(bench)
        bench.view.pane.reached()
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23) { body in
            (body["state"], body["since"]) = ("stopped", "2026-11-27T11:00:00.000Z")
        })
        #expect(await Support.until { terminal.watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
        #expect(Self.requests(bench).dropFirst(before.count) == [Self.computer])
        stream.write(try Self.told("running", since: "2026-11-27T10:00:00.000Z", id: 24))
        Self.list(try await bench.asked(Self.sessions), [Self.row("app-new")])
        #expect(terminal.watch.waits, "a running told no later than the read ended the wait")
        stream.write(try Self.told("running", since: "2026-11-27T12:00:00.000Z", id: 25))
        try await Self.reconnectsAndLists(bench, door)
        #expect(await Support.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Self.requests(bench).dropFirst(before.count).sorted() == [Self.computer, Self.sessions, Self.ticket, Self.sessions].sorted())
    }

    /// A computer told stopped while Terminal is shown with no terminal made in it (it had failed) makes none and asks no ticket,
    /// which would start it: Terminal says it is stopped and offers Start Computer.
    @Test func aComputerToldStoppedMakesNoTerminalWithoutAPress() async throws {
        let (bench, _, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "failed", "since": "2026-11-27T09:00:00.000Z"])
        try await bench.asked(Self.turnComputer).answer(try Wire.answer("thread-computer-failed", seq: 23))
        try Self.press(bench, .terminal)
        await bench.until { Self.stated(bench) == ThreadWords.couldNotStart }
        stream.write(try Wire.frame("computer-changed-running", id: 24) { frame in
            (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.turn, ThreadPaneTests.agents)
            frame["object"] = ["kind": "workspace", "state": "stopped", "since": "2026-11-27T11:00:00.000Z"]
        })
        await bench.until { bench.store.thread?.computer.state == .known(.stopped) }
        #expect(Self.stated(bench) == ThreadWords.computerStopped && bench.view.pane.computer?.terminal == nil)
        #expect(try Self.offered(bench).title == ThreadWords.startComputer && !Self.requests(bench).contains(Self.turnTicket))
    }

    /// A terminal the pane makes because the computer was told running, Terminal chosen before it had one, takes no keys from
    /// where the person left them.
    @Test func aTerminalMadeWhenTheComputerRunsTakesNoKeys() async throws {
        let (bench, door, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        try Self.press(bench, .terminal)
        #expect(Self.stated(bench) == ThreadWords.noComputer)
        let list = bench.view.threads.list
        try #require(bench.window.makeFirstResponder(list))
        stream.write(try Self.changed("starting", id: 24))
        stream.write(try Self.changed("running", id: 25))
        Self.answer(try await Self.opening(bench, of: ThreadPaneTests.turn), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(bench.window.firstResponder === list, "the keys went to \(String(describing: bench.window.firstResponder))")
    }

    /// A reconnect while the store's stream has been live with no gap, and the Mac has not woken, takes the store's running computer
    /// as the server's word and asks its ticket alone: one request (WIRE.md section 4e).
    @Test func aReconnectOnALiveStreamAsksItsTicketAlone() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), pane = try #require(terminal.pane)
        door.cut("app-new")
        try #require(await Support.until { pane.status.offers == ["Reconnect now"] }, "the pane says \(pane.status.says)")
        let before = Self.requests(bench)
        #expect(bench.store.liveWithoutGap && pane.press("Reconnect now"))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await Support.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.ticket])
    }

    /// A reconnect after a gap in the store's stream (it ended and waits to reconnect) reads the computer the store held running
    /// before it asks its ticket: two requests.
    @Test func aReconnectAfterAGapInTheStreamReadsTheComputerFirst() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), pane = try #require(terminal.pane)
        door.cut("app-new")
        try #require(await Support.until { pane.status.offers == ["Reconnect now"] }, "the pane says \(pane.status.says)")
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        let before = Self.requests(bench)
        #expect(!bench.store.liveWithoutGap && pane.press("Reconnect now"))
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await Support.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.computer, Self.ticket])
    }

    /// Terminal chosen again on a computer that stopped under the terminal made in it (an idle stop while the Mac slept) starts it,
    /// a press as choosing it on a stopped computer with no terminal is: the start is asked, Terminal shows its terminal through the
    /// start and gives it the keys; told running, the terminal asks for its session, on the live stream with no read first.
    @Test func choosingTerminalAgainOnAComputerThatStoppedStartsIt() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        try Self.close(bench)
        let before = Self.requests(bench), list = bench.view.threads.list
        try #require(bench.window.makeFirstResponder(list))
        try Self.press(bench, .terminal)
        try #require(Self.stated(bench) == nil && !terminal.isHidden, "Terminal says \(Self.stated(bench) ?? "nothing")")
        #expect(bench.window.firstResponder === terminal.pane?.terminal, "the keys went to \(String(describing: bench.window.firstResponder))")
        let start = "POST /v1/threads/\(ThreadPaneTests.asking)/computer:start"
        try await bench.asked(start).answer(try Wire.answer("thread-computer-start", seq: 25) { body in
            body["thread_id"] = ThreadPaneTests.asking
            body["computer"] = ["kind": "workspace", "state": "starting", "since": "2026-11-27T12:00:00.000Z"]
        })
        await bench.until { bench.store.thread?.computer.state == .known(.starting) }
        #expect(Self.stated(bench) == nil && !terminal.isHidden)
        stream.write(try Self.told("running", since: "2026-11-27T12:01:00.000Z", id: 26))
        try await Self.reconnectsAndLists(bench, door)
        #expect(await Support.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Self.requests(bench).dropFirst(before.count).sorted() == [start, Self.ticket, Self.sessions].sorted())
    }

    /// Start Computer pressed in Terminal keeps the keys for the terminal to come, on no view; the start refused (over the cap),
    /// none comes, and the keys go to the composer.
    @Test func keysKeptForATerminalWhoseStartIsRefusedGoToTheComposer() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        try Self.press(bench, .terminal)
        try #require(Self.stated(bench) == ThreadWords.noComputer && !Self.inPlace(bench))
        try Self.offered(bench).performClick(nil)
        #expect(!(bench.window.firstResponder is NSView), "Start Computer left the keys with \(String(describing: bench.window.firstResponder))")
        try await bench.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { Self.said(bench)?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }

    /// Terminal chosen while the computer starts keeps the keys for the terminal to come, on no view; the start failing, none comes,
    /// and the keys go to the composer.
    @Test func keysKeptForATerminalWhoseStartFailsGoToTheComposer() async throws {
        let (bench, _, stream) = try await Self.opened(width: Self.wide)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "starting", "since": "2026-11-27T09:00:00.000Z"])
        try #require(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.press(bench, .terminal)
        try #require(Self.stated(bench) == ThreadWords.startingComputer && !Self.inPlace(bench))
        #expect(!(bench.window.firstResponder is NSView), "Terminal left the keys with \(String(describing: bench.window.firstResponder))")
        stream.write(try Self.changed("failed", id: 24))
        await bench.until { Self.stated(bench) == ThreadWords.couldNotStart }
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }

    /// A reconnect waiting in the watch for its computer to run is let go when the thread lets go of its terminal: it asks nothing
    /// and waits no more.
    @Test func aReconnectWaitingForItsComputerIsLetGoWhenTheThreadCloses() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        let before = Self.requests(bench)
        bench.view.pane.reached()
        try #require(await Support.until { terminal.watch.waits }, "the reconnect never waited")
        bench.view.pane.clear()
        #expect(await Support.until { !terminal.watch.waits }, "the wait outlived the terminal")
        #expect(Self.requests(bench) == before)
    }

    /// The open thread whose read again failed after a break is held at no cursor and takes no `computer.changed`: though the stream
    /// is live again, a reconnect reads the computer before it asks its ticket.
    @Test func aReconnectReadsTheComputerOfAThreadWhoseReadAgainFailed() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), pane = try #require(terminal.pane)
        door.cut("app-new")
        try #require(await Support.until { pane.status.offers == ["Reconnect now"] }, "the pane says \(pane.status.says)")
        try await ThreadPaneTests.failRead(
            bench, stream, channel: ThreadPaneTests.agents, thread: ThreadPaneTests.asking, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next")
        )
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 7))
        await bench.until { bench.store.connection == .live }
        let before = Self.requests(bench)
        #expect(bench.store.liveWithoutGap && !bench.store.holdsCurrent(thread: ThreadPaneTests.asking) && pane.press("Reconnect now"))
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await Support.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.computer, Self.ticket])
    }

    /// A start refused before the person chose Terminal (Files' Start Computer, over the cap) does not hide the Terminal they then
    /// chose, whose ticket starts the computer.
    @Test func aStartRefusedBeforeTerminalWasChosenDoesNotHideIt() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped"])
        try Self.press(bench, .files)
        try Self.offered(bench).performClick(nil)
        try await bench.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { Self.said(bench)?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        try Self.tab(bench, .terminal)
        _ = try await bench.asked(Self.turnTicket)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        bench.view.changed([.thread])
        #expect(Self.stated(bench) == nil && !terminal.isHidden, "Terminal says \(Self.stated(bench) ?? "nothing")")
    }

    /// Terminal chosen again on a stopped computer gives the keys to its terminal; the start that choice asked refused, the terminal
    /// hides behind the refusal and the keys it held go to the composer beside it, never to whatever view AppKit picks next.
    @Test func aRefusedRestartGivesTheTerminalsKeysToTheComposer() async throws {
        let (bench, door, stream) = try await Self.opened(width: Self.wide)
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        try Self.close(bench)
        try Self.press(bench, .terminal)
        try #require(bench.window.firstResponder === terminal.pane?.terminal && !Self.inPlace(bench))
        let start = "POST /v1/threads/\(ThreadPaneTests.asking)/computer:start"
        try await bench.asked(start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { Self.said(bench)?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        #expect(Self.stated(bench) == ThreadWords.computerStopped && terminal.isHidden)
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }

    /// Keys kept for a terminal whose start is refused while the section is hidden go to no view there: the hidden composer takes
    /// none.
    @Test func keysKeptWhileTheSectionIsHiddenGoToNoHiddenComposer() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        try Self.press(bench, .terminal)
        try Self.offered(bench).performClick(nil)
        let asked = try await bench.asked(Self.start)
        bench.view.isHidden = true
        asked.answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { Self.said(bench)?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        #expect(!KeyHolder.isFirst(bench.view.pane.composer.field), "the hidden composer took the keys")
    }

    /// Terminal chosen again on a stopped computer whose terminal has no session view (its ticket failed, offering Try Again) starts
    /// the computer and says it connects, asking no ticket; once the computer is told running it asks its ticket and opens.
    @Test func aRestartOfATerminalWithNoSessionOpensItOnceItRuns() async throws {
        let (bench, door, stream) = try await Self.opened()
        try Self.press(bench, .terminal)
        try await Self.opening(bench).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        try #require(terminal.said?.actions.first?.title == Said.tryAgain)
        stream.write(try Self.told("stopped", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { Self.stated(bench) == ThreadWords.computerStopped }
        try Self.close(bench)
        let before = Self.requests(bench)
        try Self.press(bench, .terminal)
        let start = "POST /v1/threads/\(ThreadPaneTests.asking)/computer:start"
        try await bench.asked(start).answer(try Wire.answer("thread-computer-start", seq: 25) { body in
            body["thread_id"] = ThreadPaneTests.asking
            body["computer"] = ["kind": "workspace", "state": "starting", "since": "2026-11-27T12:00:00.000Z"]
        })
        #expect(terminal.saidTitle == RunnerLine.connecting(to: "this thread’s computer") && terminal.asking == nil)
        stream.write(try Self.told("running", since: "2026-11-27T12:01:00.000Z", id: 26))
        Self.answer(try await Self.opening(bench), at: door)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [start, Self.sessions, Self.ticket])
    }

    /// Try Again on a terminal with no session view while its computer starts asks no ticket, which the server refuses while it
    /// starts: it says it connects and asks once the computer is told running.
    @Test func tryAgainWhileTheComputerStartsWaitsForItToRun() async throws {
        let (bench, door, stream) = try await Self.opened()
        try Self.press(bench, .terminal)
        try await Self.opening(bench).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        stream.write(try Self.told("starting", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.starting) }
        let before = Self.requests(bench)
        try #require(terminal.said?.actions.first).performClick(nil)
        #expect(terminal.saidTitle == RunnerLine.connecting(to: "this thread’s computer") && terminal.asking == nil && Self.requests(bench) == before)
        stream.write(try Self.told("running", since: "2026-11-27T11:01:00.000Z", id: 25))
        Self.answer(try await Self.opening(bench), at: door)
        #expect(await Support.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.sessions, Self.ticket])
    }

    /// Expand on Terminal's header, a person's gesture for it, makes the thread fill the canvas right of the sidebar, over the
    /// channel's header and the threads, which hide, Terminal over all of the pane under its own header, the conversation, its header
    /// line and its composer hidden: the same terminal, no ticket asked, the keys in it. Collapse gives it all back, the keys where they
    /// were. Files opened meanwhile give the canvas back first, and another thread ends it.
    @Test func expandMakesTheTerminalFillTheCanvasAndCollapseGivesItBack() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let terminal = try await Self.attached(bench, door), view = bench.view, pane = view.pane
        let tickets = Self.requests(bench).filter { $0 == Self.ticket }.count, expand = try #require(pane.drawerHeaders[.terminal]?.expand)
        view.layoutSubtreeIfNeeded()
        #expect(pane.focusComposer() && pane.expands == (true, false))
        expand.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let canvas = NSRect(x: view.homePanel.frame.maxX, y: 0, width: view.bounds.width - view.homePanel.frame.maxX, height: view.bounds.height)
        #expect(pane.expanded && pane.expands == (true, true) && view.header?.isHidden == true && view.threads.isHidden && view.threadsDivider.isHidden)
        #expect(pane.frame == canvas && terminal.frame == pane.bounds.divided(atDistance: ThreadHeaderMeasure.height, from: .minYEdge).remainder && !terminal.isHidden)
        #expect(pane.conversation.isHidden && pane.composer.isHidden && pane.header?.isHidden == true && pane.drawerHeaders[.terminal]?.expanded == true && pane.dividers[.terminal]?.isHidden == true)
        #expect(bench.window.firstResponder === terminal.pane?.terminal && pane.computer?.terminal === terminal && Self.requests(bench).filter { $0 == Self.ticket }.count == tickets)
        expand.performClick(nil)
        view.layoutSubtreeIfNeeded()
        #expect(!pane.expanded && view.header?.isHidden == false && !view.threads.isHidden && !pane.conversation.isHidden && pane.frame.minX >= view.threads.frame.maxX - 0.5)
        #expect(KeyHolder.isFirst(pane.composer.field), "Collapse left the keys with \(String(describing: bench.window.firstResponder))")
        pane.toggleExpanded()
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        view.layoutSubtreeIfNeeded()
        #expect(!pane.expanded && pane.front == .files && !view.threads.isHidden && view.header?.isHidden == false)
        pane.toggleExpanded()
        #expect(!pane.expanded && pane.expands == (false, false), "Terminal set aside took the canvas")
        try Self.tab(bench, .terminal)
        pane.toggleExpanded()
        #expect(pane.expanded)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "running"])
        view.layoutSubtreeIfNeeded()
        #expect(!pane.expanded && !view.threads.isHidden && pane.drawers.isEmpty, "another thread kept the canvas")
    }

    /// Terminal closed while it fills the canvas gives the canvas back with it.
    @Test func closingTheExpandedTerminalGivesTheCanvasBack() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        _ = try await Self.attached(bench, door)
        let pane = bench.view.pane
        pane.toggleExpanded()
        try #require(pane.expanded)
        try Self.close(bench)
        bench.view.layoutSubtreeIfNeeded()
        #expect(!pane.expanded && pane.drawers.isEmpty && !bench.view.threads.isHidden && KeyHolder.isFirst(pane.composer.field))
    }

    /// Which drawers are open is each thread's own for this launch: another thread opens with none of them; back, the thread opens
    /// with its own again as the person left them as soon as it knows the thread is theirs (from its row, before its read answers),
    /// its Files asking their ticket anew, the keys left where they were.
    @Test func eachThreadKeepsItsDrawersForTheLaunch() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "running"])
        #expect(pane.drawers.isEmpty && pane.front == nil && pane.actions.shown.isEmpty)
        #expect(bench.window.makeFirstResponder(bench.view.threads.list))
        bench.view.threads.list.choose(ThreadPaneTests.asking)
        let read = "GET /v1/threads/\(ThreadPaneTests.asking)", asked = try await bench.asked(together: [read, ThreadFilesTests.ticket])
        try #require(asked[read]).answer(try Wire.answer("thread-ask-open", seq: 23))
        try await bench.asked("\(read)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 23, ThreadPaneTests.askOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.asking && !bench.store.messages.isEmpty }
        #expect(pane.drawers == [.files] && pane.front == .files && pane.actions.shown == [.files] && bench.window.firstResponder === bench.view.threads.list)
    }

    /// Both drawers open where there is room stand beside the conversation, Files nearer it and Terminal at the far edge whichever
    /// was opened first, edge to edge, each with its divider on its leading edge and its header; the one opened first gives way first
    /// so the conversation keeps its least. A nudge of Files' divider widens it, kept for this person, Terminal giving way.
    @Test func bothDrawersStandBesideFilesNearerTheConversation() async throws {
        let suite = "ThreadComputerTests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let made = ChannelsView(look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts), terminals: try ChannelsViewTests.terminals(.light), defaults: defaults)
        let (bench, _, _) = try await Self.opened(width: 1800, view: made)
        let pane = bench.view.pane
        try Self.press(bench, .terminal)
        _ = try await bench.asked(Self.sessions)
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        bench.view.layoutSubtreeIfNeeded()
        let width = Double(pane.bounds.width), height = Double(pane.bounds.height)
        #expect(width == 1168 && pane.laid == ThreadLaid(conversation: 360, drawers: [.init(.files, 360), .init(.terminal, 448)]))
        #expect(pane.drawerFrame(.files) == NSRect(x: 360, y: 0, width: 360, height: height) && pane.drawerFrame(.terminal) == NSRect(x: 720, y: 0, width: 448, height: height))
        #expect(pane.dividers[.files]?.frame == PaneDivider.strip(at: 360.5, height: height) && pane.dividers[.terminal]?.frame == PaneDivider.strip(at: 720.5, height: height))
        #expect(pane.drawerHeaders.values.allSatisfy { !$0.isHidden && !$0.inPlace } && pane.header?.frame.width == 360 && pane.actions.shown == [.files, .terminal])
        #expect(pane.dividers[.files]?.accessibilityPerformIncrement() == true)
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.laid == ThreadLaid(conversation: 360, drawers: [.init(.files, 376), .init(.terminal, 432)]) && defaults.double(forKey: "thread.files.width") == 376)
    }

    /// The working thread's stop, look and delete of its computer, as its owner sends them.
    static let stop = "POST /v1/threads/\(ThreadPaneTests.turn)/computer:stop", holdings = "GET /v1/threads/\(ThreadPaneTests.turn)/computer/holdings"
    static let delete = "POST /v1/threads/\(ThreadPaneTests.turn)/computer:delete"

    /// The band's ⋯ item titled `title` chosen, as the menu does when it is picked.
    static func choose(_ bench: Bench, _ title: String) throws {
        let menu = try #require(bench.view.pane.actions.more.menu)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == title }))
    }

    /// The titles of the computer's items on the band's ⋯, each with whether it is on.
    static func items(_ bench: Bench) -> [String] {
        bench.view.pane.actions.computer.map { "\($0.title) \($0.enabled ? "on" : "off")" }
    }

    /// V8 rule 16: its owner stops the running computer from the band's ⋯, sent at once with no question; the item says it is
    /// stopping, off, until the thread is told it stopped after the stop's answer, and then Delete computer is offered.
    @Test func theOwnerStopsTheComputerFromMoreAndItIsOffUntilItIsToldStopped() async throws {
        let (bench, _, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "running", "since": "2026-11-27T09:00:00.000Z", "template_version": "v4"])
        #expect(Self.items(bench) == ["Stop computer on"])
        try Self.choose(bench, "Stop computer")
        let stop = try await bench.asked(Self.stop)
        #expect(stop.request.body == nil && bench.window.attachedSheet == nil, "a stop loses nothing, so nothing is asked")
        await bench.until { Self.items(bench) == ["Stopping computer off"] }
        stop.answer(try Wire.answer("thread-computer-stop", seq: 30))
        stream.write(try Self.changed("stopped", id: 31))
        await bench.until { Self.items(bench) == ["Delete computer on"] }
        #expect(bench.view.pane.actions.more.menu?.items.last?.title == "Delete computer")
    }

    /// Delete computer asks first in a sheet over the look at what the stopped computer holds: Delete computer is off until it
    /// answered, and Cancel, the default, deletes nothing and lets the look go. Confirmed, the delete sends the look's word, the item
    /// says it is deleting until the thread is told it has none, and the computer offers nothing more.
    @Test func deleteAsksFirstOverWhatTheComputerHoldsAndCancelDeletesNothing() async throws {
        let (bench, _, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "since": "2026-11-27T09:00:00.000Z", "template_version": "v4"])
        try Self.choose(bench, "Delete computer")
        let look = try await bench.asked(Self.holdings)
        let sheet = try #require(bench.window.attachedSheet, "Delete was not asked")
        let confirm = try #require(ThreadFilesTests.button("Delete computer", in: sheet.contentView))
        #expect(!confirm.isEnabled && ThreadFilesTests.says("Delete this thread’s computer?", in: sheet.contentView) && bench.view.pane.deleting?.asked.list.words.stringValue == "Looking at what it holds")
        look.answer(try Wire.answer("thread-computer-holdings", seq: 30))
        await bench.until { confirm.isEnabled }
        let listed = try #require(bench.view.pane.deleting?.asked.list.words.stringValue)
        #expect(listed.hasPrefix("Deleting it loses this work:\n\nworkspace/app\n2 uncommitted changes\nsrc/upload.ts\nsrc/upload.test.ts\n"))
        try #require(ThreadFilesTests.button("Cancel", in: sheet.contentView)).performClick(nil)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(bench.store.computerLook == nil && bench.view.pane.deleting == nil && !Self.requests(bench).contains(Self.delete), "Cancel deleted nothing")

        try Self.choose(bench, "Delete computer")
        try await bench.asked(Self.holdings).answer(try Wire.answer("thread-computer-holdings", seq: 30))
        let again = try #require(bench.window.attachedSheet)
        let deleting = try #require(ThreadFilesTests.button("Delete computer", in: again.contentView))
        await bench.until { deleting.isEnabled }
        deleting.performClick(nil)
        let delete = try await bench.asked(Self.delete)
        let body = try JSONSerialization.jsonObject(with: delete.request.body ?? Data()) as? [String: String]
        #expect(body == ["confirm": "3e4322307d4994c99db1a4a2b26c2767536778519f14f30d96c7431fc269b9c5"] && bench.store.computerLook == nil)
        await bench.until { Self.items(bench) == ["Deleting computer off"] }
        delete.answer(try Wire.answer("thread-computer-delete", seq: 31))
        stream.write(try Self.changed("none", id: 32))
        await bench.until { Self.items(bench).isEmpty }
        #expect(bench.window.attachedSheet == nil)
    }

    /// A look refused says so in the sheet with Look again, which asks another. The pane let go of the thread, the sheet is withdrawn
    /// once the pane says to choose one, drawing no change of the store's on the way, and the look goes as the thread is no longer
    /// the store's open one; the pane still says to choose a thread.
    @Test func aRefusedLookIsSaidWithLookAgainAndLeavingTheThreadLetsItGo() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "since": "2026-11-27T09:00:00.000Z"])
        try Self.choose(bench, "Delete computer")
        try await bench.asked(Self.holdings).answer(try Wire.answer("refusal-thread-computer-not-owner", seq: 0))
        let asked = try #require(bench.view.pane.deleting?.asked)
        await bench.until { !asked.list.again.isHidden }
        #expect(!asked.sheet.confirm.isEnabled && asked.list.words.stringValue.hasPrefix("Sail could not look at what it holds. "))
        #expect(asked.list.again.sendAction(asked.list.again.action, to: asked.list.again.target), "a click on Look again, without AppKit's tracking of a press in an attached sheet")
        _ = try await bench.asked(Self.holdings)
        #expect(asked.list.again.isHidden && asked.list.words.stringValue == "Looking at what it holds")
        let pane = bench.view.pane
        pane.clear()
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(pane.deleting == nil && pane.showing == .none && pane.header == nil && pane.stated == ChannelsView.chooseAThread)
        bench.store.closeThread()
        #expect(pane.showing == .none && pane.stated == ChannelsView.chooseAThread && bench.store.computerLook == nil)
    }

    /// A look whose failure ends the store (the sign-in ended) does not leave the sheet looking: it says the connection's word in the
    /// look's place, Delete computer off.
    @Test func aLookThatEndsTheStoreSaysTheConnectionsWord() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "since": "2026-11-27T09:00:00.000Z"])
        try Self.choose(bench, "Delete computer")
        let asked = try #require(bench.view.pane.deleting?.asked)
        try await bench.asked(Self.holdings).answer(try Wire.answer("refusal-invalid-bearer-token", in: "http", seq: 0))
        await bench.until { bench.store.connection == .signedOut }
        #expect(asked.list.words.stringValue == ComputerWords.lookFailed("Signed out.") && !asked.sheet.confirm.isEnabled)
    }

    /// Delete computer confirmed over a look while the store no longer asks the server, which sends nothing: the look is let go and
    /// the connection's word is said under the header line, until Discard. Discard is sent its action rather than pressed: here,
    /// `performClick` of a button whose action takes its own banner away ends the test process's main run loop.
    @Test func aDeleteConfirmedOnceSailNoLongerAsksSaysTheConnectionsWord() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "since": "2026-11-27T09:00:00.000Z"])
        try Self.choose(bench, "Delete computer")
        try await bench.asked(Self.holdings).answer(try Wire.answer("thread-computer-holdings", seq: 30))
        let asked = try #require(bench.view.pane.deleting?.asked)
        await bench.until { asked.sheet.confirm.isEnabled }
        let drawn = bench.store.onChange
        bench.store.onChange = { _ in }
        bench.store.stop()
        bench.store.onChange = drawn
        asked.sheet.confirm.performClick(nil)
        #expect(await Support.until { bench.window.attachedSheet == nil }, "Delete computer, pressed as the store stopped before that was drawn, did not end the sheet")
        let note = try #require(bench.view.pane.taskNote)
        #expect(note.accessibilityLabel() == "The computer was not deleted: signed out" && note.action?.title == ThreadWords.discard)
        #expect(bench.store.computerLook == nil && bench.store.computerEnds.isEmpty && !Self.requests(bench).contains(Self.delete))
        let discard = try #require(note.action)
        #expect(discard.sendAction(discard.action, to: discard.target))
        #expect(bench.view.pane.taskNote == nil)
    }

    /// A stop refused is said in the server's words under the header line until Discard lets it go, and Stop is offered again.
    @Test func aRefusedStopIsSaidUnderTheHeaderUntilDiscarded() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "running", "since": "2026-11-27T09:00:00.000Z"])
        try Self.choose(bench, "Stop computer")
        try await bench.asked(Self.stop).answer(try Wire.answer("refusal-computer-stop-not-owner", seq: 0))
        await bench.until { bench.view.pane.taskNote != nil }
        let note = try #require(bench.view.pane.taskNote)
        #expect(note.tone == .error && note.accessibilityLabel() == "Only this thread's owner stops its computer." && note.action?.title == ThreadWords.discard)
        note.action?.performClick(nil)
        await bench.until { bench.view.pane.taskNote == nil }
        #expect(Self.items(bench) == ["Stop computer on"] && bench.store.computerEnds.isEmpty)
    }

    /// A delete refused because what the computer holds changed since its owner looked is said in the server's words with Look
    /// again, which lets the refusal go and asks the sheet again over a new look.
    @Test func aDeleteRefusedBecauseWhatItHoldsChangedLooksAgain() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "since": "2026-11-27T09:00:00.000Z"])
        try Self.choose(bench, "Delete computer")
        try await bench.asked(Self.holdings).answer(try Wire.answer("thread-computer-holdings", seq: 30))
        let sheet = try #require(bench.window.attachedSheet), confirm = try #require(ThreadFilesTests.button("Delete computer", in: sheet.contentView))
        await bench.until { confirm.isEnabled }
        confirm.performClick(nil)
        try await bench.asked(Self.delete).answer(try Wire.answer("refusal-computer-delete-holds-work", seq: 0))
        await bench.until { bench.view.pane.taskNote != nil }
        let note = try #require(bench.view.pane.taskNote)
        #expect(note.tone == .error && note.action?.title == "Look again" && note.accessibilityLabel()?.hasPrefix("This thread's computer is not deleted: ") == true)
        note.action?.performClick(nil)
        _ = try await bench.asked(Self.holdings)
        #expect(bench.store.computerEnds.isEmpty && bench.window.attachedSheet != nil && bench.view.pane.deleting?.asked.facts == .looking)
        await bench.until { bench.view.pane.taskNote == nil }
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil } && bench.store.computerLook == nil)
    }

    /// Anyone but the computer's owner gets none of its items on the band's ⋯.
    @Test func onlyTheOwnerGetsTheComputersItems() async throws {
        let (bench, _, _) = try await Self.opened()
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)").answer(try Wire.answer("thread-turn-open", seq: 23) { thread in
            (thread["owner"], thread["computer"]) = (ThreadPaneTests.bob, ["kind": "workspace", "state": "running"])
        })
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 23, ThreadPaneTests.turnOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.turn && bench.view.pane.header != nil }
        #expect(Self.items(bench).isEmpty && bench.view.pane.actions.more.menu?.items.contains { $0.title.hasSuffix("computer") } != true)
    }

    /// The header line says what the thread is doing: its agent's state and its agent, as the store holds them.
    @Test func theHeaderLineSaysTheAgentsStateAndTheAgent() async throws {
        let (bench, _, _) = try await Self.opened()
        #expect(bench.view.pane.header?.said == "Needs you · Claude Code, for Ada Lovelace")
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "running"])
        #expect(bench.view.pane.header?.said == "Working · Claude Code, for Ada Lovelace" && bench.view.pane.header?.status?.glyph == .working)
    }

    /// A drawer opening slides in 16 pt from its trailing side, its header and what it holds, over the slide's time on the design's
    /// curve, mirrored right to left; where the person asked for less motion it stands there at once.
    @Test(arguments: [false, true])
    func aDrawerOpeningSlidesInUnlessMotionIsReduced(rightToLeft: Bool) async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        if rightToLeft { ThreadPaneTests.direct(bench.view) }
        let pane = bench.view.pane
        pane.motion = Motion(reduced: false)
        try Self.press(bench, .files)
        // Read before anything is awaited: a finished slide is taken off its layer, and a wait under load outlasts it.
        let slide = try #require(pane.drawerHeaders[.files]?.layer?.animation(forKey: Motion.slideKey) as? CABasicAnimation)
        let slid = pane.files?.layer?.animation(forKey: Motion.slideKey) != nil && pane.conversation.layer?.animation(forKey: Motion.slideKey) == nil
        _ = try await bench.asked(ThreadFilesTests.ticket)
        var start = [Float](repeating: 0, count: 2), end = [Float](repeating: 0, count: 2)
        slide.timingFunction?.getControlPoint(at: 1, values: &start)
        slide.timingFunction?.getControlPoint(at: 2, values: &end)
        #expect(slide.keyPath == "transform.translation.x" && slide.fromValue as? Double == (rightToLeft ? -16 : 16) && slide.toValue as? Double == 0 && slide.duration == Look.Timing.slide)
        #expect(start == [0.2, 0.8] && end == [0.2, 1], "the curve is \(start) \(end)")
        #expect(slid)
        try Self.press(bench, .files)
        pane.motion = Motion(reduced: true)
        pane.drawerHeaders[.files]?.layer?.removeAllAnimations()
        try Self.press(bench, .files)
        #expect(pane.front == .files && pane.drawerHeaders[.files]?.layer?.animation(forKey: Motion.slideKey) == nil)
    }

    /// A drawer closed while the keys wait on no view for what it was opened for gives them to the composer.
    @Test func closingADrawerTheKeysWaitedForGivesThemToTheComposer() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        try Self.press(bench, .terminal)
        _ = try await bench.asked(Self.sessions)
        try #require(!(bench.window.firstResponder is NSView), "the keys are with \(String(describing: bench.window.firstResponder))")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }
}
