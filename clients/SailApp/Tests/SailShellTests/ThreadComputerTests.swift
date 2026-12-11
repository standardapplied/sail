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

/// The owner's Terminal and Files in a thread's computer, over the store and a runner's door a test plays, in a window never ordered
/// in: what each asks of the server, counted, what each says, and when the terminal ends.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadComputerTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ticket = "POST /v1/threads/\(ThreadPaneTests.asking)/terminal:ticket", computer = "GET /v1/threads/\(ThreadPaneTests.asking)/computer"

    /// What Open in Sessions opened, as "project · workspace".
    final class Opened {
        var places: [String] = []
    }

    /// Who is signed in, as a test changes it.
    final class SignedIn {
        var handle = "ada"
    }

    /// The agents channel read as `person`, its asking thread open: it has a computer; the terminal made with the store's own
    /// client as Ada's, so every request it asks is the desk's to count; what Open in Sessions opened kept in `opened`.
    static func opened(as person: String = ThreadPaneTests.ada) async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened, opened: Opened) {
        let bench = try Bench(), door = try FakeRunnerDoor(person: "ada"), opened = Opened()
        let stream = try await ThreadPaneTests.launch(
            bench, as: person, channel: ThreadPaneTests.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next")
        )
        try await ThreadPaneTests.open(bench, ThreadPaneTests.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, ThreadPaneTests.askOpen)
        let client = SailClient(transport: bench.desk, token: "tok")
        bench.view.pane.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
            openInSessions: { project, name in opened.places.append("\(project) · \(name)") }, reconnectWait: RunnerTabTests.unending
        )
        return (bench, door, stream, opened)
    }

    /// The header's part `by` steps from the one chosen, as a click on it chooses it.
    static func step(_ bench: Bench, _ by: Int) throws {
        try #require(bench.view.pane.header?.parts).step(by)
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

    static func requests(_ bench: Bench) -> [String] {
        bench.desk.requests.withLock { $0 }
    }

    /// The thread's terminal, attached to a new shell of the door's.
    static func attached(_ bench: Bench, _ door: FakeRunnerDoor) async throws -> ThreadTerminal {
        try step(bench, 1)
        answer(try await bench.asked(ticket), at: door)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        try #require(await RunnerTabTests.until { terminal.pane?.attachedOnce == true && door.sessions.count == 1 }, "the door holds \(door.sessions)")
        return terminal
    }

    /// Terminal, chosen in a thread with a computer, says it connects while it asks the thread for a ticket, one request in all,
    /// naming no project or workspace; the server's answer opens a new shell, which attaches; Conversation and Terminal again ask
    /// nothing more. Files says they are in Sessions and asks nothing; its button asks the thread which workspace its computer is
    /// and opens that in Sessions. The terminal is detached, its session left running, when the thread closes.
    @Test func terminalAsksTheThreadOnceAndFilesOpenTheComputerInSessions() async throws {
        let (bench, door, _, opened) = try await Self.opened()
        let before = Self.requests(bench).count
        try Self.step(bench, 1)
        let asked = try await bench.asked(Self.ticket)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        #expect(terminal.saidTitle == "Connecting to this thread’s computer on the runner" && terminal.pane == nil)
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == "{}")
        Self.answer(asked, at: door)
        #expect(await RunnerTabTests.until { door.sessions.count == 1 && terminal.pane?.attachedOnce == true }, "the door holds \(door.sessions)")
        #expect(terminal.saidTitle == nil && terminal.pane?.name == "app-new" && Self.requests(bench).count - before == 1)
        #expect(door.create(of: "app-new")?.project == "acme" && door.create(of: "app-new")?.workspace == "try")
        #expect(terminal.frame == terminal.superview?.bounds.divided(atDistance: ThreadHeaderMeasure.height, from: .minYEdge).remainder)
        try Self.step(bench, -1)
        #expect(terminal.isHidden && !bench.view.pane.conversation.isHidden)
        try Self.step(bench, 2)
        #expect(terminal.isHidden && bench.view.pane.stated == ThreadWords.filesInSessions && Self.requests(bench).count - before == 1)
        try #require(bench.view.pane.stateAction).performClick(nil)
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        await bench.view.pane.filesAsking?.value
        #expect(opened.places == ["acme · try"] && Self.requests(bench).count - before == 2)
        try Self.step(bench, -1)
        #expect(!terminal.isHidden && bench.view.pane.computer?.terminal === terminal && Self.requests(bench).count - before == 2)
        let session = try #require(door.sessions.first)
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(await RunnerTabTests.until { door.left(session) == 1 }, "the terminal stayed attached")
        #expect(door.sessions == [session], "closing the thread ended its session")
    }

    /// A ticket the thread refuses opens nothing and says why, with Try Again, which asks again.
    @Test func aRefusedTicketOpensNothingAndSaysWhyWithTryAgain() async throws {
        let (bench, _, _, _) = try await Self.opened()
        try Self.step(bench, 1)
        try await bench.asked(Self.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        let terminal = try #require(bench.view.pane.computer?.terminal)
        await terminal.asking?.value
        #expect(terminal.pane == nil && terminal.saidTitle == "Sail can’t open this thread’s terminal")
        let again = try #require(terminal.said?.actions.first)
        #expect(again.title == ChatWords.tryAgain && Self.requests(bench).filter { $0 == Self.ticket }.count == 1)
        again.performClick(nil)
        try await bench.asked(Self.ticket).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        #expect(Self.requests(bench).filter { $0 == Self.ticket }.count == 2 && !Self.requests(bench).contains { $0.hasPrefix("POST /v1/terminal") })
    }

    /// Open in Sessions answered once the person left Files opens nothing.
    @Test func openInSessionsAnsweredAfterFilesWereLeftOpensNothing() async throws {
        let (bench, _, _, opened) = try await Self.opened()
        try Self.step(bench, 2)
        try #require(bench.view.pane.stateAction).performClick(nil)
        let asked = try await bench.asked(Self.computer)
        try Self.step(bench, -2)
        let task = bench.view.pane.filesAsking
        asked.answer(try Wire.answer("thread-computer", seq: 23))
        await task?.value
        #expect(opened.places.isEmpty)
    }

    /// A thread with no computer says so in Terminal and Files, and asks nothing.
    @Test func aThreadWithNoComputerSaysSoAndAsksNothing() async throws {
        let (bench, _, _, _) = try await Self.opened()
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)").answer(try Wire.answer("thread-turn-open", seq: 23) { $0["computer"] = ["kind": "none", "state": "none"] })
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 23, ThreadPaneTests.turnOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.turn && bench.view.pane.header != nil }
        let before = Self.requests(bench).count
        try Self.step(bench, 1)
        #expect(bench.view.pane.stated == ThreadWords.noComputer && bench.view.pane.computer == nil)
        try Self.step(bench, 1)
        #expect(bench.view.pane.stated == ThreadWords.noComputer && Self.requests(bench).count == before)
    }

    /// Someone who does not own the thread gets no Terminal or Files, though the thread names its computer, and asks nothing for it.
    @Test func aNonOwnerHasNoPartsAndAsksNoTicket() async throws {
        let (bench, _, _, _) = try await Self.opened(as: ThreadPaneTests.bob)
        let screen = try #require(bench.store.threadScreen(now: ChannelsViewTests.now))
        #expect(bench.store.thread?.computer.kind == .known(.workspace) && !screen.computer && bench.view.pane.header?.parts == nil)
        #expect(!Self.requests(bench).contains { $0.hasSuffix("/terminal:ticket") || $0.hasSuffix("/computer") || $0.contains("/terminal/") })
    }

    /// Once the store no longer asks (stopped, signed out) the thread's terminal is ended, and choosing Terminal again asks nothing.
    @Test func aStoreThatNoLongerAsksEndsTheTerminalAndAsksNothingMore() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        bench.store.stop()
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        let before = Self.requests(bench).count
        try Self.step(bench, -1)
        try Self.step(bench, 1)
        #expect(bench.view.pane.computer == nil && Self.requests(bench).count == before && bench.view.pane.stated == ThreadWords.noComputer)
    }

    /// A ticket answered once someone else signed in opens nothing and says so with Try Again, never left connecting.
    @Test func aTicketAnsweredForSomeoneElseOpensNothingAndOffersTryAgain() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let client = SailClient(transport: bench.desk, token: "tok"), who = SignedIn()
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (who.handle, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
            openInSessions: { _, _ in }, reconnectWait: RunnerTabTests.unending
        )
        try Self.step(bench, 1)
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
        let (bench, door, _, _) = try await Self.opened()
        try Self.step(bench, 1)
        let asked = try await bench.asked(Self.ticket)
        let terminal = try #require(bench.view.pane.computer?.terminal)
        bench.view.pane.clear()
        Self.answer(asked, at: door)
        await terminal.asking?.value
        #expect(terminal.pane == nil && door.createsReceived == 0)
    }

    /// A change of the store's while the keys are elsewhere leaves them there; choosing Terminal gives them to it.
    @Test func aStoreChangeTakesNoKeysChoosingTerminalDoes() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        let list = bench.view.threads.list
        #expect(bench.window.makeFirstResponder(list))
        bench.view.changed([.thread, .messages, .connection])
        #expect(bench.window.firstResponder === list, "the keys went to \(String(describing: bench.window.firstResponder))")
        try Self.step(bench, -1)
        #expect(bench.window.makeFirstResponder(list))
        try Self.step(bench, 1)
        #expect(bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// A part not shown holds no keys, which no one would see it take: leaving Conversation for Files, its composer lets go of
    /// them; leaving Terminal, the terminal does, and Conversation's composer takes them; the section hidden, or the thread let go
    /// of, leaves them with neither.
    @Test func aPartNotShownHoldsNoKeys() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), view = try #require(terminal.pane?.terminal)
        #expect(bench.window.firstResponder === view)
        try Self.step(bench, 1)
        #expect(bench.window.firstResponder !== view, "Files left the keys with the hidden terminal")
        try Self.step(bench, -2)
        #expect(KeyHolder.isFirst(field), "Conversation took no keys, they are with \(String(describing: bench.window.firstResponder))")
        try Self.step(bench, 2)
        #expect(!KeyHolder.isFirst(field), "Files left the keys with the hidden composer")
        try Self.step(bench, -1)
        #expect(bench.window.firstResponder === view)
        try Self.step(bench, -1)
        #expect(KeyHolder.isFirst(field))
        try Self.step(bench, 1)
        #expect(!KeyHolder.isFirst(field) && bench.window.firstResponder === view)
        bench.view.isHidden = true
        #expect(bench.window.firstResponder !== view, "the hidden section left the keys with its terminal")
        bench.view.isHidden = false
        try Self.step(bench, -1)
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
        let (bench, door, _, _) = try await Self.opened()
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

    /// The read failing over the rows held says so in a banner over the conversation only: not over Files or Terminal, and again
    /// where the person returns to the conversation.
    @Test func aFailedReadSaysItsBannerOverTheConversationOnly() async throws {
        let (bench, _, stream, _) = try await Self.opened()
        try await ThreadPaneTests.failRead(
            bench, stream, channel: ThreadPaneTests.agents, thread: ThreadPaneTests.asking, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next")
        )
        let pane = bench.view.pane
        #expect(pane.banner != nil)
        try Self.step(bench, 2)
        #expect(pane.banner == nil, "the banner stayed over Files")
        try Self.step(bench, -1)
        #expect(pane.banner == nil)
        try Self.step(bench, -1)
        #expect(pane.banner != nil, "the banner did not come back")
    }

    /// A terminal that lost its connection waits; the Mac reaching its network again has it ask the thread at once for a ticket
    /// to the session it holds, by the thread alone.
    @Test func reachingAgainHasAWaitingTerminalAskTheThreadForItsSession() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        door.cut("app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.status.offers == ["Reconnect Now"] }, "the pane says \(terminal.pane?.status.says ?? "nothing")")
        bench.view.pane.reached()
        let again = try await bench.asked(Self.ticket)
        #expect(String(decoding: again.request.body ?? Data(), as: UTF8.self) == #"{"session":"app-new"}"#)
        Self.answer(again, at: door, attach: "app-new")
        #expect(await RunnerTabTests.until { terminal.pane?.attaches == 2 }, "attached \(terminal.pane?.attaches ?? 0) times")
        #expect(!Self.requests(bench).contains { $0.hasPrefix("POST /v1/terminal") || $0.hasSuffix("/sessions") })
    }

    /// The pane leaving its window ends its terminal.
    @Test func thePaneLeavingItsWindowEndsTheTerminal() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        let session = try #require(door.sessions.first)
        bench.window.contentView = nil
        #expect(bench.view.pane.computer == nil && terminal.superview == nil)
        #expect(await RunnerTabTests.until { door.left(session) == 1 }, "the terminal stayed attached")
    }
}
