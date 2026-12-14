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

/// The owner's Terminal and Files in a thread's computer, opened by the header's buttons in the pane beside the conversation (in
/// its place where the thread is narrow), over the store and a runner's door a test plays, in a window never ordered in: what each
/// asks of the server, counted, what each says, where it stands, what holds the keys, and when the terminal ends.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadComputerTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ticket = "POST /v1/threads/\(ThreadPaneTests.asking)/terminal:ticket", computer = "GET /v1/threads/\(ThreadPaneTests.asking)/computer"
    /// The working thread's start of its computer, its terminal ticket and its owner's read of its computer.
    static let start = "POST /v1/threads/\(ThreadPaneTests.turn)/computer:start", turnTicket = "POST /v1/threads/\(ThreadPaneTests.turn)/terminal:ticket"
    static let turnComputer = "GET /v1/threads/\(ThreadPaneTests.turn)/computer"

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
            files: { ThreadFilesTests.supply }, reconnectWait: RunnerTabTests.unending
        )
        return (bench, door, stream)
    }

    /// A card wide enough for the thread to hold its Terminal and Files beside its conversation.
    static let wide = 1400.0

    /// The header's button of `part` clicked: the pane beside the conversation opens on it, or closes where it is open.
    static func press(_ bench: Bench, _ part: ThreadPart) throws {
        try #require(bench.view.pane.header?.openers.first { $0.part == part }?.button).performClick(nil)
    }

    /// The tab of `part` in the pane beside the conversation chosen, as a click on it chooses it.
    static func tab(_ bench: Bench, _ part: ThreadPart) throws {
        let tabs = try #require(bench.view.pane.sideHeader?.tabs)
        let at = try #require(tabs.choices.firstIndex(of: part)), now = try #require(tabs.chosen.flatMap(tabs.choices.firstIndex(of:)))
        tabs.step(at - now)
    }

    /// The pane beside the conversation closed by its Close, or by its Back where it stands in the conversation's place.
    static func close(_ bench: Bench) throws {
        let side = try #require(bench.view.pane.sideHeader)
        (side.inPlace ? side.back : side.close).performClick(nil)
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

    /// The working thread chosen and read at 23, its computer as `computer` says it.
    static func turn(_ bench: Bench, computer: [String: Any]) async throws {
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)").answer(try Wire.answer("thread-turn-open", seq: 23) { $0["computer"] = computer })
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 23, ThreadPaneTests.turnOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.turn && bench.view.pane.header != nil }
    }

    /// The button the pane offers in place of its part, as its own control.
    static func offered(_ bench: Bench) throws -> SailButton {
        try #require(bench.view.pane.stateAction as? SailButton)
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
        try #require(await RunnerTabTests.until { bench.store.thread?.computer.state == .known(ChannelThread.Computer.State(rawValue: state) ?? .none) })
        door.cut("app-new")
        try #require(await RunnerTabTests.until { terminal.pane?.status.offers == ["Reconnect Now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        return terminal
    }

    static func requests(_ bench: Bench) -> [String] {
        bench.desk.requests.withLock { $0 }
    }

    /// The thread's terminal, attached to a new shell of the door's.
    static func attached(_ bench: Bench, _ door: FakeRunnerDoor) async throws -> ThreadTerminal {
        try press(bench, .terminal)
        answer(try await bench.asked(ticket), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        try #require(await RunnerTabTests.until { terminal.pane?.attachedOnce == true && door.sessions.count == 1 }, "the door holds \(door.sessions)")
        return terminal
    }

    /// Terminal, opened in a thread with a computer, says it connects while it asks the thread for a ticket, one request in all,
    /// naming no project or workspace; the server's answer opens a new shell, which attaches; in a narrow thread it stands in the
    /// conversation's place, under its own header; closing it and opening it again asks nothing more, and Files beside it asks
    /// its own ticket and nothing of the terminal's. The terminal is detached, its session left running, when the thread closes.
    @Test func terminalAsksTheThreadOnce() async throws {
        let (bench, door, _) = try await Self.opened()
        let before = Self.requests(bench).count
        try Self.press(bench, .terminal)
        let asked = try await bench.asked(Self.ticket)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(terminal.saidTitle == "Connecting to this thread’s computer on the runner" && terminal.pane == nil)
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == "{}")
        Self.answer(asked, at: door)
        #expect(await RunnerTabTests.until { door.sessions.count == 1 && terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(terminal.saidTitle == nil && terminal.pane?.name == "app-new" && Self.requests(bench).count - before == 1)
        #expect(door.create(of: "app-new")?.project == "acme" && door.create(of: "app-new")?.workspace == "try")
        bench.view.layoutSubtreeIfNeeded()
        let pane = bench.view.pane
        #expect(pane.inPlace && pane.conversation.isHidden && pane.composer.isHidden && pane.sideHeader?.inPlace == true)
        #expect(terminal.frame == pane.bounds.divided(atDistance: 2 * ThreadHeaderMeasure.height, from: .minYEdge).remainder, "the terminal at \(terminal.frame)")
        #expect(pane.sideHeader?.frame == NSRect(x: 0, y: ThreadHeaderMeasure.height, width: pane.bounds.width, height: ThreadHeaderMeasure.height))
        try Self.close(bench)
        #expect(terminal.isHidden && !pane.conversation.isHidden && pane.sideHeader == nil && pane.part == .conversation)
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        #expect(terminal.isHidden && pane.stated == nil && Self.requests(bench).count - before == 2)
        try Self.tab(bench, .terminal)
        #expect(!terminal.isHidden && bench.view.pane.computer?.terminal === terminal && Self.requests(bench).count - before == 2)
        let session = try #require(door.sessions.first)
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(await RunnerTabTests.until { door.left(session) == 1 }, "the terminal stayed attached")
        #expect(door.sessions == [session], "closing the thread ended its session")
    }

    /// A ticket the thread refuses opens nothing and says why, with Try Again, which asks again: a press for the terminal, which
    /// keeps the keys for it, held by no view while it is asked.
    @Test func aRefusedTicketOpensNothingAndSaysWhyWithTryAgain() async throws {
        let (bench, _, _) = try await Self.opened()
        try Self.press(bench, .terminal)
        try await bench.asked(Self.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.saidTitle == "Sail can’t open this thread’s terminal")
        let again = try #require(terminal.said?.actions.first)
        #expect(again.title == ChatWords.tryAgain && Self.requests(bench).filter { $0 == Self.ticket }.count == 1)
        try #require(bench.window.makeFirstResponder(bench.view.threads.list))
        again.performClick(nil)
        #expect(!(bench.window.firstResponder is NSView), "Try Again left the keys with \(String(describing: bench.window.firstResponder))")
        try await bench.asked(Self.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        #expect(Self.requests(bench).filter { $0 == Self.ticket }.count == 2 && !Self.requests(bench).contains { $0.hasPrefix("POST /v1/terminal") })
    }

    /// A thread with no computer yet is no dead end: its header's Terminal and Files are on, saying nothing on hover, and pressed, or
    /// asked for as View ▸ Show Terminal and Show Files ask, they open beside the conversation, each saying there is no computer yet
    /// and offering Start Computer, and ask nothing; pressed again, the pane closes.
    @Test func aThreadWithNoComputerOpensBothSayingSoAndAsksNothing() async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        let before = Self.requests(bench).count, pane = bench.view.pane, header = try #require(pane.header)
        #expect(header.off == nil && header.openers.map { "\($0.button.isEnabled) \($0.button.why ?? "")" } == ["true ", "true "])
        #expect(pane.offers(.terminal) == (true, false, nil) && pane.offers(.files) == (true, false, nil))
        try Self.press(bench, .terminal)
        #expect(try pane.part == .terminal && pane.stated == ThreadWords.noComputer && Self.offered(bench).title == ThreadWords.startComputer)
        try Self.tab(bench, .files)
        #expect(try pane.part == .files && pane.stated == ThreadWords.noComputer && Self.offered(bench).title == ThreadWords.startComputer)
        #expect(pane.toggle(.files) && pane.part == .conversation && pane.sideHeader == nil && pane.stated == nil)
        #expect(pane.toggle(.terminal) && pane.part == .terminal && pane.offers(.terminal) == (true, true, nil))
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
        #expect(try bench.view.pane.stated == ThreadWords.noComputer && Self.offered(bench).title == ThreadWords.startComputer)
        try Self.tab(bench, .terminal)
        #expect(bench.view.pane.stated == ThreadWords.noComputer && bench.view.pane.computer == nil && Self.requests(bench).count == before)
        try #require(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.offered(bench).performClick(nil)
        let asked = try await bench.asked(Self.start)
        #expect(try Self.offered(bench).busyWord == ThreadWords.startingWord)
        asked.answer(try Wire.answer("thread-computer-start", seq: 24))
        await bench.until { bench.view.pane.stated == ThreadWords.startingComputer }
        #expect(try bench.view.pane.computer?.terminal == nil && Self.offered(bench).busyWord == ThreadWords.startingWord)
        stream.write(try Self.changed("running", id: 25))
        Self.answer(try await bench.asked(Self.turnTicket), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(bench.view.pane.stated == nil && Self.requests(bench).count - before == 2)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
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
        await bench.until { bench.view.pane.state?.body.stringValue == why }
        #expect(try bench.view.pane.stated == ThreadWords.couldNotStart && Self.offered(bench).title == ThreadWords.tryAgain)
        try Self.offered(bench).performClick(nil)
        try await bench.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { bench.view.pane.state?.body.stringValue == "You have 4 computers running, in “Fix the flaky upload test”, “Docs for the release”, “Bump the SDK” and “Try Postgres 17”. Stop one in its thread first." }
        #expect(try bench.view.pane.stated == ThreadWords.couldNotStart && Self.offered(bench).title == ThreadWords.tryAgain && Self.offered(bench).busyWord == nil)
        #expect(Self.requests(bench).filter { $0 == Self.turnComputer }.count == 1 && !Self.requests(bench).contains(Self.turnTicket))
    }

    /// A stopped computer's Files offer Start Computer; its Terminal asks its ticket, which starts it, and stays while it starts.
    @Test func aStoppedComputersFilesOfferStartComputerAndItsTerminalStaysWhileItStarts() async throws {
        let (bench, door, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped"])
        try Self.press(bench, .files)
        #expect(try bench.view.pane.stated == ThreadWords.computerStopped && Self.offered(bench).title == ThreadWords.startComputer)
        try Self.tab(bench, .terminal)
        Self.answer(try await bench.asked(Self.turnTicket), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        stream.write(try Self.changed("starting", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.starting) }
        #expect(bench.view.pane.computer?.terminal === terminal && bench.view.pane.stated == nil && !terminal.isHidden)
        try Self.tab(bench, .files)
        #expect(bench.view.pane.stated == ThreadWords.startingComputer && terminal.isHidden)
    }

    /// Someone who does not own the thread gets no Terminal or Files, though the thread names its computer, and asks nothing for it.
    @Test func aNonOwnerHasNoPartsAndAsksNoTicket() async throws {
        let (bench, _, _) = try await Self.opened(as: ThreadPaneTests.bob)
        let screen = try #require(bench.store.threadScreen(now: ChannelsViewTests.now))
        #expect(bench.store.thread?.computer.kind == .known(.workspace) && screen.computer == nil && bench.view.pane.header?.openers.isEmpty == true)
        #expect(!bench.view.pane.toggle(.terminal) && bench.view.pane.offers(.files) == (false, false, nil) && bench.view.pane.part == .conversation)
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

    /// What the pane beside the conversation's header says after its tabs, laid out: its words, and what they mean on hover; nil,
    /// nothing.
    static func standing(_ bench: Bench) -> String? {
        bench.view.layoutSubtreeIfNeeded()
        guard let words = bench.view.pane.sideHeader?.standingWords, !words.isHidden else { return nil }
        return words.stringValue + " / " + (words.tip ?? "")
    }

    /// To its owner, the pane beside the conversation says the template version the thread's computer was made from while a newer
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

    /// The versions the same, or either not known, the pane beside the conversation says nothing of them, Terminal or Files.
    @Test(arguments: [["template_version": "v5", "template_current": "v5"], ["template_current": "v5"], ["template_version": "v4"]])
    func theOwnerIsToldNothingOfTheVersionWhereItIsCurrentOrNotKnown(_ versions: [String: String]) async throws {
        let (bench, _, _) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped"].merging(versions) { $1 })
        try Self.press(bench, .files)
        #expect(bench.view.pane.sideHeader != nil && Self.standing(bench) == nil, "\(versions): it says \(Self.standing(bench) ?? "")")
        try Self.tab(bench, .terminal)
        #expect(bench.view.pane.part == .terminal && Self.standing(bench) == nil)
    }

    /// Someone who does not own the thread is never told which version its computer was made from, though the thread names both.
    @Test func aNonOwnerIsToldNothingOfTheVersion() async throws {
        let (bench, _, stream) = try await Self.opened(as: ThreadPaneTests.bob)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "stopped", "template_version": "v4", "template_current": "v5"])
        #expect(bench.store.thread?.computer.standing == .behind(own: "v4", current: "v5"))
        #expect(bench.view.pane.standing == nil && bench.view.pane.sideHeader == nil && !bench.view.pane.toggle(.files))
        stream.write(try Self.versions("v4", current: "v6", id: 24))
        await bench.until { bench.store.thread?.computer.templateCurrent == "v6" }
        #expect(bench.view.pane.standing == nil && bench.view.pane.sideHeader == nil)
    }

    /// Once the store no longer asks (stopped, signed out) the thread's terminal is ended, its open place says Sail is not connected,
    /// never that there is no computer, though its computer runs, and asks nothing; closed, it cannot be opened again while Sail is
    /// not connected, and asks nothing.
    @Test func aStoreThatNoLongerAsksEndsTheTerminalAndAsksNothingMore() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        bench.store.stop()
        #expect(bench.store.thread?.computer.state == .known(.running) && bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(bench.view.pane.stated == ThreadWords.notConnected(.terminal, nil) && bench.view.pane.stateAction == nil, "it says \(bench.view.pane.stated ?? "nothing")")
        let before = Self.requests(bench).count
        try Self.close(bench)
        try Self.press(bench, .terminal)
        #expect(bench.view.pane.computer == nil && Self.requests(bench).count == before && bench.view.pane.part == .conversation)
    }

    /// A ticket answered once someone else signed in opens nothing and says so with Try Again, never left connecting.
    @Test func aTicketAnsweredForSomeoneElseOpensNothingAndOffersTryAgain() async throws {
        let (bench, door, _) = try await Self.opened()
        let client = SailClient(transport: bench.desk, token: "tok"), who = SignedIn()
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (who.handle, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
            reconnectWait: RunnerTabTests.unending
        )
        try Self.press(bench, .terminal)
        let asked = try await bench.asked(Self.ticket)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        who.handle = "bob"
        Self.answer(asked, at: door)
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.asking == nil && door.createsReceived == 0)
        #expect(terminal.saidTitle == "Sail can’t open this thread’s terminal" && terminal.said?.actions.first?.title == ChatWords.tryAgain)
    }

    /// A ticket answered after the thread let go of its terminal opens nothing at the host.
    @Test func aTicketAnsweredAfterTheThreadClosedOpensNothing() async throws {
        let (bench, door, _) = try await Self.opened()
        try Self.press(bench, .terminal)
        let asked = try await bench.asked(Self.ticket)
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

    /// In a narrow thread, where Terminal and Files take the conversation's place, a part not shown holds no keys, which no one
    /// would see it take: Files opened, the composer lets go of them; Files taking Terminal's place, the terminal does; the pane
    /// closed, the composer takes them where they were held in it or by no view; the section hidden, or the thread let go of,
    /// leaves them with neither.
    @Test func aPartNotShownHoldsNoKeys() async throws {
        let (bench, door, _) = try await Self.opened()
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), view = try #require(terminal.pane?.terminal)
        #expect(bench.window.firstResponder === view && pane.inPlace)
        try Self.tab(bench, .files)
        #expect(bench.window.firstResponder !== view, "Files left the keys with the hidden terminal")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field), "closing took no keys, they are with \(String(describing: bench.window.firstResponder))")
        try Self.press(bench, .files)
        #expect(!KeyHolder.isFirst(field), "Files left the keys with the hidden composer")
        try Self.tab(bench, .terminal)
        #expect(bench.window.firstResponder === view)
        try Self.press(bench, .terminal)
        #expect(KeyHolder.isFirst(field) && pane.part == .conversation, "Terminal's held button did not close it and give the composer the keys")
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

    /// Open Again on the thread's terminal whose session ended asks the thread for a ticket as at first, to its workspace as it is
    /// now, and makes a new pane, rather than opening again in the place it was first opened.
    @Test func openAgainOnTheThreadsTerminalAsksTheThreadAsAtFirst() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), ended = try #require(terminal.pane)
        let before = Self.requests(bench).filter { $0 == Self.ticket }.count
        door.exit("app-new", saying: "The shell exited.")
        #expect(await RunnerTabTests.until { ended.status.offers == ["Open Again"] }, "the pane offers \(ended.status.offers)")
        #expect(ended.press("Open Again"))
        let asked = try await bench.asked(Self.ticket)
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == "{}", "it asked a ticket for the place it was opened in")
        #expect(terminal.pane == nil && Self.requests(bench).filter { $0 == Self.ticket }.count - before == 1)
        Self.answer(asked, at: door)
        #expect(await RunnerTabTests.until { terminal.pane != nil && terminal.pane !== ended }, "no new pane")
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
        #expect(pane.banner != nil, "the banner did not come back")
        bench.window.setContentSize(NSSize(width: Self.wide, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        try Self.press(bench, .files)
        #expect(!pane.inPlace && pane.banner?.isHidden == false, "beside Files, the banner left the conversation")
        bench.window.setContentSize(NSSize(width: ChannelsViewTests.card, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.inPlace && pane.banner == nil, "Files took the conversation's place with its banner still over it")
    }

    /// A terminal that lost its connection waits; the Mac reaching its network again has it read the thread's computer, which the
    /// store held running but may have heard of before the wake, and, running, ask the thread at once for a ticket to the session it
    /// holds, by the thread alone: two requests after a wake.
    @Test func reachingAgainHasAWaitingTerminalAskTheThreadForItsSession() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        door.cut("app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.status.offers == ["Reconnect Now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        bench.view.pane.reached()
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        let again = try await bench.asked(Self.ticket)
        #expect(String(decoding: again.request.body ?? Data(), as: UTF8.self) == #"{"session":"app-new"}"#)
        Self.answer(again, at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(!Self.requests(bench).contains { $0.hasPrefix("POST /v1/terminal") || $0.hasSuffix("/sessions") })
    }

    /// The pane leaving its window ends its terminal.
    @Test func thePaneLeavingItsWindowEndsTheTerminal() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        let session = try #require(door.sessions.first)
        bench.window.contentView = nil
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(await RunnerTabTests.until { door.left(session) == 1 }, "the terminal stayed attached")
    }

    /// Where the thread has room (``ThreadPane/besideLeast``), Terminal opens beside the conversation, which keeps showing with its
    /// composer: the pane at the trailing side, half the thread and at least ``ThreadPane/sideLeast``, its own header over it with
    /// Close and the thread's header over the conversation alone; the header's Terminal held. Made narrow, the pane takes the
    /// conversation's place with Back; wide again, it stands beside it. Right to left, it stands at the left.
    @Test(arguments: [false, true])
    func terminalStandsBesideTheConversationWhereThereIsRoom(rightToLeft: Bool) async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        if rightToLeft { ThreadPaneTests.direct(bench.view) }
        let pane = bench.view.pane
        let terminal = try await Self.attached(bench, door)
        bench.view.layoutSubtreeIfNeeded()
        let width = Double(pane.bounds.width), top = ThreadHeaderMeasure.height
        #expect(width >= ThreadPane.besideLeast && !pane.inPlace && pane.conversationShows && pane.part == .terminal)
        let side = try #require(pane.places.side), header = try #require(pane.header), sideHeader = try #require(pane.sideHeader)
        #expect(near(side.width, max(ThreadPane.sideLeast, (width / 2).rounded())) && near(rightToLeft ? side.minX : side.maxX, rightToLeft ? 0 : width), "the pane beside at \(side)")
        #expect(!pane.conversation.isHidden && !pane.composer.isHidden && pane.conversation.frame.intersection(side).width < 0.5 && pane.composer.frame.intersection(side).width < 0.5)
        #expect(header.frame == pane.places.talk.divided(atDistance: top, from: .minYEdge).slice && sideHeader.frame == side.divided(atDistance: top, from: .minYEdge).slice)
        #expect(terminal.frame == side.divided(atDistance: top, from: .minYEdge).remainder && !terminal.isHidden)
        #expect(!sideHeader.inPlace && !sideHeader.close.isHidden && sideHeader.back.isHidden && header.openers.first?.button.held == true && header.open == .terminal)
        bench.window.setContentSize(NSSize(width: ChannelsViewTests.card, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.inPlace && pane.conversation.isHidden && pane.composer.isHidden && sideHeader.inPlace && !sideHeader.back.isHidden && sideHeader.close.isHidden)
        #expect(terminal.frame == pane.bounds.divided(atDistance: 2 * top, from: .minYEdge).remainder && header.frame.width == pane.bounds.width)
        bench.window.setContentSize(NSSize(width: Self.wide, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(!pane.inPlace && !pane.conversation.isHidden && !pane.composer.isHidden && !sideHeader.inPlace)
        let passes = LayoutPasses.ran
        bench.view.layoutSubtreeIfNeeded()
        #expect(LayoutPasses.said(since: passes) == nil, "\(LayoutPasses.said(since: passes) ?? "")")
    }

    /// Beside the conversation the conversation's keys keep working: the composer takes them while Terminal shows; Files chosen
    /// in Terminal's place give them to their tree, kept on no view until it comes; the pane closed, they go back to the composer;
    /// Terminal chosen again, by its tab or its button, takes them, and Files again give them to their tree.
    @Test func besideTheConversationItsKeysKeepWorking() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), view = try #require(terminal.pane?.terminal)
        bench.view.layoutSubtreeIfNeeded()
        #expect(bench.window.firstResponder === view && !pane.inPlace)
        #expect(pane.focusComposer() && KeyHolder.isFirst(field) && !terminal.isHidden, "the composer beside the terminal took no keys")
        ThreadFilesTests.holding(door)
        try Self.tab(bench, .files)
        #expect(!(bench.window.firstResponder is NSView), "Files left the keys with \(String(describing: bench.window.firstResponder))")
        ThreadFilesTests.answer(try await bench.asked(ThreadFilesTests.ticket), at: door)
        let tree = try #require(await RunnerTabTests.until(10) { pane.files?.stage?.panel != nil } ? pane.files?.stage?.panel?.list : nil)
        #expect(bench.window.firstResponder === tree, "the tree that came took no keys")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field) && pane.part == .conversation)
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder === view)
        try Self.tab(bench, .files)
        #expect(bench.window.firstResponder === tree, "Files left the keys with the hidden terminal")
        try Self.tab(bench, .terminal)
        #expect(bench.window.firstResponder === view, "choosing Terminal's tab gave it no keys")
        try Self.close(bench)
        #expect(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.press(bench, .terminal)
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
        #expect(await RunnerTabTests.until(10) { bench.view.pane.files?.stage?.panel != nil })
        bench.view.changed([.thread])
        #expect(bench.window.firstResponder === list)
        try Self.close(bench)
        #expect(bench.window.firstResponder === list)
    }

    /// View ▸ Show Terminal and Show Files do what the header's buttons do: open the part, or close it where it is open, saying
    /// which, for the owner of a thread read with its computer; nothing in a new thread or with no thread.
    @Test func theMenusItemsOpenAndCloseAsTheButtonsDo() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        #expect(pane.offers(.terminal) == (true, false, nil) && pane.offers(.conversation) == (false, false, nil))
        #expect(pane.toggle(.files) && pane.part == .files && pane.offers(.files) == (true, true, nil) && pane.header?.open == .files)
        #expect(pane.toggle(.terminal) && pane.part == .terminal && pane.sideHeader?.part == .terminal && pane.offers(.files).open == false)
        #expect(pane.toggle(.terminal) && pane.part == .conversation && pane.sideHeader == nil && pane.header?.open == nil)
        #expect(!pane.toggle(.conversation))
        pane.compose(in: ThreadPaneTests.agents)
        #expect(pane.offers(.terminal) == (false, false, nil) && !pane.toggle(.terminal))
        pane.clear()
        #expect(!pane.toggle(.files) && pane.part == .conversation)
    }

    /// Opening another thread, or none, closes the pane beside the conversation and lets go of its header.
    @Test func anotherThreadClosesThePane() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        try Self.press(bench, .files)
        _ = try await bench.asked(ThreadFilesTests.ticket)
        let side = try #require(bench.view.pane.sideHeader)
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.part == .conversation && bench.view.pane.sideHeader == nil && side.superview == nil)
    }

    /// In the conversation's place the pane stands under the banner of a task's write that failed, which stays in sight and clear of
    /// the pane's header and its part, however the banner and the pane come and go.
    @Test func inPlaceThePaneStandsUnderATaskWritesBanner() async throws {
        let (bench, door, _) = try await Self.opened()
        let pane = bench.view.pane
        let terminal = try await Self.attached(bench, door)
        let menu = try #require(pane.header?.more.menu)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Add to Board" }))
        try await bench.asked("PUT /v1/threads/\(ThreadPaneTests.asking)/task").answer(try Wire.answer("refusal-read-only-credential", in: "http", seq: 24) { body in
            body["error"] = ["code": "read_only_credential", "field_errors": [], "message": "This credential is read-only."]
        })
        await bench.until { pane.taskNote != nil }
        bench.view.layoutSubtreeIfNeeded()
        let note = try #require(pane.taskNote), side = try #require(pane.sideHeader)
        #expect(pane.inPlace && note.frame.minY >= ThreadHeaderMeasure.height && side.frame.minY >= note.frame.maxY, "the note \(note.frame), the pane's header \(side.frame)")
        #expect(terminal.frame.minY >= side.frame.maxY - 0.5 && terminal.frame.intersection(note.frame).height < 0.5)
        note.action?.performClick(nil)
        await bench.until { pane.taskNote == nil }
        bench.view.layoutSubtreeIfNeeded()
        #expect(side.frame.minY == ThreadHeaderMeasure.height && terminal.frame.minY == 2 * ThreadHeaderMeasure.height)
    }

    /// The pane's tabs open nothing the header's buttons would not: once they are off (Sail not connected), Terminal's tab leaves
    /// Files where they are, and the tab chosen says so; the pane still closes.
    @Test func theTabsOpenNothingTheButtonsWouldNot() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        try Self.press(bench, .files)
        pane.header?.off = .notConnected(nil)
        try Self.tab(bench, .terminal)
        #expect(pane.part == .files && pane.sideHeader?.tabs.chosen == .files && pane.computer?.terminal == nil)
        try Self.close(bench)
        #expect(pane.part == .conversation)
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
        #expect(pane.inPlace && pane.composer.isHidden && !KeyHolder.isFirst(field), "the hidden composer kept the keys")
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
        let asked = try await bench.asked(Self.ticket)
        #expect(!KeyHolder.isFirst(field) && !(bench.window.firstResponder is NSView), "asking for the terminal left the keys with \(String(describing: bench.window.firstResponder))")
        #expect(pane.focusComposer() && !pane.inPlace)
        Self.answer(asked, at: door)
        let terminal = try #require(pane.computer?.terminal)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the terminal never attached")
        #expect(KeyHolder.isFirst(field), "the terminal took the keys from the composer: \(String(describing: bench.window.firstResponder))")
    }

    /// Asked for and left alone while its ticket is asked, the terminal takes the keys kept for it when it comes.
    @Test func aLateTerminalTakesTheKeysKeptForIt() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        #expect(pane.focusComposer())
        try Self.press(bench, .terminal)
        Self.answer(try await bench.asked(Self.ticket), at: door)
        let terminal = try #require(pane.computer?.terminal)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the terminal never attached")
        #expect(bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// A terminal made again by Open Again on its ended session, a press that keeps the keys for it, takes none the person gave the
    /// composer beside it while its ticket was asked.
    @Test func aTerminalMadeAgainTakesNoKeysHeldElsewhere() async throws {
        let (bench, door, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), ended = try #require(terminal.pane)
        door.exit("app-new", saying: "The shell exited.")
        #expect(await RunnerTabTests.until { ended.status.offers == ["Open Again"] }, "the pane offers \(ended.status.offers)")
        #expect(ended.press("Open Again"))
        let asked = try await bench.asked(Self.ticket)
        #expect(pane.focusComposer())
        Self.answer(asked, at: door)
        #expect(await RunnerTabTests.until { terminal.pane != nil && terminal.pane !== ended }, "no new pane")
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
        #expect(pane.inPlace && bench.window.firstResponder === terminal.pane?.terminal)
        bench.window.setContentSize(NSSize(width: Self.wide, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        #expect(!pane.inPlace && KeyHolder.isFirst(field), "widened, the composer did not get its keys back")
    }

    /// The thread no longer the person's (its owner changed), what was open beside its conversation closes with nothing left
    /// to open it.
    @Test func aThreadNoLongerOwnedClosesItsPane() async throws {
        let (bench, _, stream) = try await Self.opened(width: Self.wide)
        try Self.press(bench, .files)
        let side = try #require(bench.view.pane.sideHeader)
        let response = try #require(try Goldens.object("wire/thread-ask-open.json")["response"] as? [String: Any])
        var thread = try #require(response["body"] as? [String: Any])
        thread["owner"] = ThreadPaneTests.bob
        stream.write(try Wire.frame("thread-changed", id: 24) { data in
            data["object"] = thread
            data["thread_id"] = ThreadPaneTests.asking
            data["channel_id"] = ThreadPaneTests.agents
        })
        await bench.until { bench.view.pane.header?.openers.isEmpty == true }
        #expect(bench.view.pane.part == .conversation && bench.view.pane.sideHeader == nil && side.superview == nil)
        #expect(bench.view.pane.offers(.files) == (false, false, nil))
    }

    /// The store stopped, Terminal and Files say Sail is not connected, not that there is no computer, and open nothing.
    @Test func aStoppedStoreTurnsTheButtonsOffSayingSo() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        bench.store.stop()
        let header = try #require(bench.view.pane.header)
        #expect(header.off == .notConnected(nil) && header.openers.first?.button.why == "Terminal: not connected")
        try Self.press(bench, .terminal)
        #expect(bench.view.pane.part == .conversation)
    }

    /// While a part is open, the threads give way down to their least before the thread is too narrow to hold it beside the
    /// conversation, and keep their width where even that leaves too little; with nothing open they keep it as before. At the
    /// sidebar's standard width, beside starts at 236 + 260 + 720 pt; at its least, 1180.
    @Test func theThreadsGiveWaySoThePartCanStandBeside() {
        let least = ChannelsView.threadsWidth.least, standard = ChannelsView.threadsWidth.standard, beside = ThreadPane.besideLeast
        for sidebar in [236.0, 200.0] {
            let starts = sidebar + least + beside
            let at = ChannelsView.columns(starts, sidebar: sidebar, beside: true), under = ChannelsView.columns(starts - 1, sidebar: sidebar, beside: true)
            #expect(at == (sidebar, least, beside), "\(sidebar): at \(starts) the columns are \(at)")
            #expect(under.threads == min(standard, starts - 1 - sidebar - ThreadPane.least) && under.rest < beside, "\(sidebar): under \(starts) the columns are \(under)")
            let roomy = ChannelsView.columns(sidebar + standard + beside, sidebar: sidebar, beside: true)
            #expect(roomy == (sidebar, standard, beside))
            let between = ChannelsView.columns(sidebar + 330 + beside, sidebar: sidebar, beside: true)
            #expect(between == (sidebar, 330, beside))
            for width in stride(from: 900.0, through: 1600, by: 10) {
                let open = ChannelsView.columns(width, sidebar: sidebar, beside: true), shut = ChannelsView.columns(width, sidebar: sidebar)
                #expect(open.sidebar == shut.sidebar && open.threads >= least && open.threads <= shut.threads && open.sidebar + open.threads + open.rest == width)
                #expect((open.rest >= beside) == (width >= starts), "\(width) pt: the thread is \(open.rest)")
                if open.rest < beside { #expect(open == shut, "\(width) pt: in place, the threads kept less than their width") }
            }
        }
        #expect(236 + least + beside == 1216 && 200 + least + beside == 1180)
    }

    /// In a section just wide enough, opening Files narrows the threads to their least and stands the files beside the
    /// conversation; closing them gives the threads their width back; a second pass lays nothing out again. Right to left, the
    /// thread stands at the threads' left.
    @Test(arguments: [false, true])
    func openingAPartNarrowsTheThreadsAndClosingGivesThemBack(rightToLeft: Bool) async throws {
        let card = 236 + ChannelsView.threadsWidth.least + ThreadPane.besideLeast
        let (bench, _, _) = try await Self.opened(width: card)
        if rightToLeft { ThreadPaneTests.direct(bench.view) }
        let view = bench.view, pane = view.pane
        view.layoutSubtreeIfNeeded()
        #expect(near(view.threads.frame.width, ChannelsView.threadsWidth.standard))
        try Self.press(bench, .files)
        view.layoutSubtreeIfNeeded()
        #expect(near(view.threads.frame.width, ChannelsView.threadsWidth.least) && near(pane.frame.width, ThreadPane.besideLeast) && !pane.inPlace)
        #expect(rightToLeft ? pane.frame.maxX <= view.threads.frame.minX + 0.5 : pane.frame.minX >= view.threads.frame.maxX - 0.5)
        let passes = LayoutPasses.ran
        view.layoutSubtreeIfNeeded()
        #expect(LayoutPasses.said(since: passes) == nil, "\(LayoutPasses.said(since: passes) ?? "")")
        try Self.close(bench)
        view.layoutSubtreeIfNeeded()
        #expect(near(view.threads.frame.width, ChannelsView.threadsWidth.standard) && pane.part == .conversation)
    }

    /// A terminal whose computer the store tells stopped (an idle stop, a sleep) asks no ticket when the Mac wakes, which would
    /// start it: Terminal says the computer is stopped with Start Computer, the terminal hidden. Pressed, the start alone is asked,
    /// and once the computer is told running the terminal asks for its session and takes the keys, which the press asked for.
    @Test func aTerminalWhoseComputerStoppedAsksNoTicketOnWakeAndStartComputerReconnectsIt() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        let before = Self.requests(bench)
        #expect(bench.view.pane.stated == ThreadWords.computerStopped && terminal.isHidden)
        #expect(try Self.offered(bench).title == ThreadWords.startComputer && bench.view.pane.state?.body.stringValue == ThreadWords.computerStoppedTerminalBody)
        bench.view.pane.reached()
        #expect(await RunnerTabTests.until { terminal.watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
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
        let again = try await bench.asked(Self.ticket)
        #expect(String(decoding: again.request.body ?? Data(), as: UTF8.self) == #"{"session":"app-new"}"#)
        Self.answer(again, at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [start, Self.ticket], "a computer told running is read again")
        #expect(bench.view.pane.stated == nil && !terminal.isHidden && bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// A reconnect while the computer starts asks no ticket, which the server refuses while it starts: it waits for the computer to
    /// be told running, and then asks for its session once, at once.
    @Test func aTerminalWaitsForItsStartingComputerToRunBeforeAskingAgain() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "starting", bench, door, stream)
        let before = Self.requests(bench)
        bench.view.pane.reached()
        #expect(await RunnerTabTests.until { terminal.watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
        #expect(Self.requests(bench) == before)
        stream.write(try Self.told("running", since: "2026-11-27T11:01:00.000Z", id: 25))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.ticket])
    }

    /// The store's word may be stale after a wake: a computer held running is read before the reconnect the wake rings asks a ticket,
    /// and one read stopped asks none; the stream telling it running later than that read has the terminal ask for its session, read no more.
    @Test func aComputerHeldRunningIsReadBeforeAReconnectAndOneReadStoppedAsksNoTicket() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        door.cut("app-new")
        try #require(await RunnerTabTests.until { terminal.pane?.status.offers == ["Reconnect Now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        let before = Self.requests(bench)
        bench.view.pane.reached()
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23) { body in
            (body["state"], body["since"]) = ("stopped", "2026-11-27T11:00:00.000Z")
        })
        #expect(await RunnerTabTests.until { terminal.watch.waits }, "the reconnect asked \(Self.requests(bench).dropFirst(before.count))")
        #expect(Self.requests(bench).dropFirst(before.count) == [Self.computer])
        stream.write(try Self.told("running", since: "2026-11-27T10:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.since == ISO8601DateFormatter().date(from: "2026-11-27T10:00:00Z") }
        #expect(terminal.watch.waits, "a running told no later than the read ended the wait")
        stream.write(try Self.told("running", since: "2026-11-27T12:00:00.000Z", id: 25))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.computer, Self.ticket])
    }

    /// A computer told stopped while Terminal is shown with no terminal made in it (it had failed) makes none and asks no ticket,
    /// which would start it: Terminal says it is stopped and offers Start Computer.
    @Test func aComputerToldStoppedMakesNoTerminalWithoutAPress() async throws {
        let (bench, _, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "failed", "since": "2026-11-27T09:00:00.000Z"])
        try await bench.asked(Self.turnComputer).answer(try Wire.answer("thread-computer-failed", seq: 23))
        try Self.press(bench, .terminal)
        await bench.until { bench.view.pane.stated == ThreadWords.couldNotStart }
        stream.write(try Wire.frame("computer-changed-running", id: 24) { frame in
            (frame["thread_id"], frame["channel_id"]) = (ThreadPaneTests.turn, ThreadPaneTests.agents)
            frame["object"] = ["kind": "workspace", "state": "stopped", "since": "2026-11-27T11:00:00.000Z"]
        })
        await bench.until { bench.store.thread?.computer.state == .known(.stopped) }
        #expect(bench.view.pane.stated == ThreadWords.computerStopped && bench.view.pane.computer?.terminal == nil)
        #expect(try Self.offered(bench).title == ThreadWords.startComputer && !Self.requests(bench).contains(Self.turnTicket))
    }

    /// A terminal the pane makes because the computer was told running, Terminal chosen before it had one, takes no keys from
    /// where the person left them.
    @Test func aTerminalMadeWhenTheComputerRunsTakesNoKeys() async throws {
        let (bench, door, stream) = try await Self.opened()
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        try Self.press(bench, .terminal)
        #expect(bench.view.pane.stated == ThreadWords.noComputer)
        let list = bench.view.threads.list
        try #require(bench.window.makeFirstResponder(list))
        stream.write(try Self.changed("starting", id: 24))
        stream.write(try Self.changed("running", id: 25))
        Self.answer(try await bench.asked(Self.turnTicket), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(bench.window.firstResponder === list, "the keys went to \(String(describing: bench.window.firstResponder))")
    }

    /// A reconnect while the store's stream has been live with no gap, and the Mac has not woken, takes the store's running computer
    /// as the server's word and asks its ticket alone: one request (WIRE.md section 4e).
    @Test func aReconnectOnALiveStreamAsksItsTicketAlone() async throws {
        let (bench, door, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), pane = try #require(terminal.pane)
        door.cut("app-new")
        try #require(await RunnerTabTests.until { pane.status.offers == ["Reconnect Now"] }, "the pane says \(pane.status.says)")
        let before = Self.requests(bench)
        #expect(bench.store.liveWithoutGap && pane.press("Reconnect Now"))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.ticket])
    }

    /// A reconnect after a gap in the store's stream (it ended and waits to reconnect) reads the computer the store held running
    /// before it asks its ticket: two requests.
    @Test func aReconnectAfterAGapInTheStreamReadsTheComputerFirst() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), pane = try #require(terminal.pane)
        door.cut("app-new")
        try #require(await RunnerTabTests.until { pane.status.offers == ["Reconnect Now"] }, "the pane says \(pane.status.says)")
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        let before = Self.requests(bench)
        #expect(!bench.store.liveWithoutGap && pane.press("Reconnect Now"))
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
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
        try #require(bench.view.pane.stated == nil && !terminal.isHidden, "Terminal says \(bench.view.pane.stated ?? "nothing")")
        #expect(bench.window.firstResponder === terminal.pane?.terminal, "the keys went to \(String(describing: bench.window.firstResponder))")
        let start = "POST /v1/threads/\(ThreadPaneTests.asking)/computer:start"
        try await bench.asked(start).answer(try Wire.answer("thread-computer-start", seq: 25) { body in
            body["thread_id"] = ThreadPaneTests.asking
            body["computer"] = ["kind": "workspace", "state": "starting", "since": "2026-11-27T12:00:00.000Z"]
        })
        await bench.until { bench.store.thread?.computer.state == .known(.starting) }
        #expect(bench.view.pane.stated == nil && !terminal.isHidden)
        stream.write(try Self.told("running", since: "2026-11-27T12:01:00.000Z", id: 26))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [start, Self.ticket])
    }

    /// Start Computer pressed in Terminal keeps the keys for the terminal to come, on no view; the start refused (over the cap),
    /// none comes, and the keys go to the composer.
    @Test func keysKeptForATerminalWhoseStartIsRefusedGoToTheComposer() async throws {
        let (bench, _, _) = try await Self.opened(width: Self.wide)
        try await Self.turn(bench, computer: ["kind": "none", "state": "none"])
        try Self.press(bench, .terminal)
        try #require(bench.view.pane.stated == ThreadWords.noComputer && !bench.view.pane.inPlace)
        try Self.offered(bench).performClick(nil)
        #expect(!(bench.window.firstResponder is NSView), "Start Computer left the keys with \(String(describing: bench.window.firstResponder))")
        try await bench.asked(Self.start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { bench.view.pane.state?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }

    /// Terminal chosen while the computer starts keeps the keys for the terminal to come, on no view; the start failing, none comes,
    /// and the keys go to the composer.
    @Test func keysKeptForATerminalWhoseStartFailsGoToTheComposer() async throws {
        let (bench, _, stream) = try await Self.opened(width: Self.wide)
        try await Self.turn(bench, computer: ["kind": "workspace", "state": "starting", "since": "2026-11-27T09:00:00.000Z"])
        try #require(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.press(bench, .terminal)
        try #require(bench.view.pane.stated == ThreadWords.startingComputer && !bench.view.pane.inPlace)
        #expect(!(bench.window.firstResponder is NSView), "Terminal left the keys with \(String(describing: bench.window.firstResponder))")
        stream.write(try Self.changed("failed", id: 24))
        await bench.until { bench.view.pane.stated == ThreadWords.couldNotStart }
        #expect(KeyHolder.isFirst(bench.view.pane.composer.field), "the keys are with \(String(describing: bench.window.firstResponder))")
    }

    /// A reconnect waiting in the watch for its computer to run is let go when the thread lets go of its terminal: it asks nothing
    /// and waits no more.
    @Test func aReconnectWaitingForItsComputerIsLetGoWhenTheThreadCloses() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        let before = Self.requests(bench)
        bench.view.pane.reached()
        try #require(await RunnerTabTests.until { terminal.watch.waits }, "the reconnect never waited")
        bench.view.pane.clear()
        #expect(await RunnerTabTests.until { !terminal.watch.waits }, "the wait outlived the terminal")
        #expect(Self.requests(bench) == before)
    }

    /// The open thread whose read again failed after a break is held at no cursor and takes no `computer.changed`: though the stream
    /// is live again, a reconnect reads the computer before it asks its ticket.
    @Test func aReconnectReadsTheComputerOfAThreadWhoseReadAgainFailed() async throws {
        let (bench, door, stream) = try await Self.opened()
        let terminal = try await Self.attached(bench, door), pane = try #require(terminal.pane)
        door.cut("app-new")
        try #require(await RunnerTabTests.until { pane.status.offers == ["Reconnect Now"] }, "the pane says \(pane.status.says)")
        try await ThreadPaneTests.failRead(
            bench, stream, channel: ThreadPaneTests.agents, thread: ThreadPaneTests.asking, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next")
        )
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 7))
        await bench.until { bench.store.connection == .live }
        let before = Self.requests(bench)
        #expect(bench.store.liveWithoutGap && !bench.store.holdsCurrent(thread: ThreadPaneTests.asking) && pane.press("Reconnect Now"))
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        Self.answer(try await bench.asked(Self.ticket), at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { pane.attaches == 2 }, "attached \(pane.attaches) times")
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
        await bench.until { bench.view.pane.state?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        try Self.tab(bench, .terminal)
        _ = try await bench.asked(Self.turnTicket)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        bench.view.changed([.thread])
        #expect(bench.view.pane.stated == nil && !terminal.isHidden, "Terminal says \(bench.view.pane.stated ?? "nothing")")
    }

    /// Terminal chosen again on a stopped computer gives the keys to its terminal; the start that choice asked refused, the terminal
    /// hides behind the refusal and the keys it held go to the composer beside it, never to whatever view AppKit picks next.
    @Test func aRefusedRestartGivesTheTerminalsKeysToTheComposer() async throws {
        let (bench, door, stream) = try await Self.opened(width: Self.wide)
        let terminal = try await Self.cut(told: "stopped", bench, door, stream)
        try Self.close(bench)
        try Self.press(bench, .terminal)
        try #require(bench.window.firstResponder === terminal.pane?.terminal && !bench.view.pane.inPlace)
        let start = "POST /v1/threads/\(ThreadPaneTests.asking)/computer:start"
        try await bench.asked(start).answer(try Wire.answer("refusal-computer-start-over-cap", seq: 0))
        await bench.until { bench.view.pane.state?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        #expect(bench.view.pane.stated == ThreadWords.computerStopped && terminal.isHidden)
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
        await bench.until { bench.view.pane.state?.body.stringValue.hasPrefix("You have 4 computers running") == true }
        #expect(!KeyHolder.isFirst(bench.view.pane.composer.field), "the hidden composer took the keys")
    }

    /// Terminal chosen again on a stopped computer whose terminal has no session view (its ticket failed, offering Try Again) starts
    /// the computer and says it connects, asking no ticket; once the computer is told running it asks its ticket and opens.
    @Test func aRestartOfATerminalWithNoSessionOpensItOnceItRuns() async throws {
        let (bench, door, stream) = try await Self.opened()
        try Self.press(bench, .terminal)
        try await bench.asked(Self.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        try #require(terminal.said?.actions.first?.title == ChatWords.tryAgain)
        stream.write(try Self.told("stopped", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.view.pane.stated == ThreadWords.computerStopped }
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
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [start, Self.ticket])
    }

    /// Try Again on a terminal with no session view while its computer starts asks no ticket, which the server refuses while it
    /// starts: it says it connects and asks once the computer is told running.
    @Test func tryAgainWhileTheComputerStartsWaitsForItToRun() async throws {
        let (bench, door, stream) = try await Self.opened()
        try Self.press(bench, .terminal)
        try await bench.asked(Self.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        stream.write(try Self.told("starting", since: "2026-11-27T11:00:00.000Z", id: 24))
        await bench.until { bench.store.thread?.computer.state == .known(.starting) }
        let before = Self.requests(bench)
        try #require(terminal.said?.actions.first).performClick(nil)
        #expect(terminal.saidTitle == RunnerLine.connecting(to: "this thread’s computer") && terminal.asking == nil && Self.requests(bench) == before)
        stream.write(try Self.told("running", since: "2026-11-27T11:01:00.000Z", id: 25))
        Self.answer(try await bench.asked(Self.ticket), at: door)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(Array(Self.requests(bench).dropFirst(before.count)) == [Self.ticket])
    }
}
