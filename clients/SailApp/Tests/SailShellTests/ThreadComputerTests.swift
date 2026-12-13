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
    static func opened(
        as person: String = ThreadPaneTests.ada, width: Double = ChannelsViewTests.card, view: ChannelsView? = nil
    ) async throws -> (bench: Bench, door: FakeRunnerDoor, stream: StreamDesk.Opened, opened: Opened) {
        let bench = try Bench(width: width, view: view), door = try FakeRunnerDoor(person: "ada"), opened = Opened()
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
    /// conversation's place, under its own header; closing it and opening it again asks nothing more. Files says they are in
    /// Sessions and asks nothing; its button asks the thread which workspace its computer is and opens that in Sessions. The
    /// terminal is detached, its session left running, when the thread closes.
    @Test func terminalAsksTheThreadOnceAndFilesOpenTheComputerInSessions() async throws {
        let (bench, door, _, opened) = try await Self.opened()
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
        #expect(terminal.isHidden && pane.stated == ThreadWords.filesInSessions && Self.requests(bench).count - before == 1)
        try #require(bench.view.pane.stateAction).performClick(nil)
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer", seq: 23))
        await bench.view.pane.filesAsking?.value
        #expect(opened.places == ["acme · try"] && Self.requests(bench).count - before == 2)
        try Self.tab(bench, .terminal)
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
        try Self.press(bench, .terminal)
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
        try Self.press(bench, .files)
        try #require(bench.view.pane.stateAction).performClick(nil)
        let asked = try await bench.asked(Self.computer)
        try Self.close(bench)
        let task = bench.view.pane.filesAsking
        asked.answer(try Wire.answer("thread-computer", seq: 23))
        await task?.value
        #expect(opened.places.isEmpty)
    }

    /// A thread with no computer has its header's Terminal and Files off, each saying why; pressed, or asked for as View ▸ Show
    /// Terminal and Show Files ask, they open nothing and ask nothing.
    @Test func aThreadWithNoComputerOpensNeitherAndAsksNothing() async throws {
        let (bench, _, _, _) = try await Self.opened()
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)").answer(try Wire.answer("thread-turn-open", seq: 23) { $0["computer"] = ["kind": "none", "state": "none"] })
        try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 23, ThreadPaneTests.turnOpen))
        await bench.until { bench.store.thread?.id == ThreadPaneTests.turn && bench.view.pane.header != nil }
        let before = Self.requests(bench).count, pane = bench.view.pane, header = try #require(pane.header)
        #expect(header.off == .noComputer && header.openers.map { "\($0.button.isEnabled) \($0.button.why ?? "")" } == ["false Terminal: no computer yet", "false Files: no computer yet"])
        try Self.press(bench, .terminal)
        try Self.press(bench, .files)
        #expect(!pane.toggle(.terminal) && !pane.toggle(.files))
        #expect(pane.offers(.terminal) == (false, false, "Terminal: no computer yet") && pane.offers(.files) == (false, false, "Files: no computer yet"))
        #expect(pane.part == .conversation && pane.sideHeader == nil && pane.computer == nil && pane.stated == nil && Self.requests(bench).count == before)
    }

    /// Someone who does not own the thread gets no Terminal or Files, though the thread names its computer, and asks nothing for it.
    @Test func aNonOwnerHasNoPartsAndAsksNoTicket() async throws {
        let (bench, _, _, _) = try await Self.opened(as: ThreadPaneTests.bob)
        let screen = try #require(bench.store.threadScreen(now: ChannelsViewTests.now))
        #expect(bench.store.thread?.computer.kind == .known(.workspace) && !screen.computer && bench.view.pane.header?.openers.isEmpty == true)
        #expect(!bench.view.pane.toggle(.terminal) && bench.view.pane.offers(.files) == (false, false, nil) && bench.view.pane.part == .conversation)
        #expect(!Self.requests(bench).contains { $0.hasSuffix("/terminal:ticket") || $0.hasSuffix("/computer") || $0.contains("/terminal/") })
    }

    /// Once the store no longer asks (stopped, signed out) the thread's terminal is ended, its open place says there is no computer
    /// to reach, and asks nothing; closed, it cannot be opened again while Sail is not connected, and asks nothing.
    @Test func aStoreThatNoLongerAsksEndsTheTerminalAndAsksNothingMore() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let terminal = try await Self.attached(bench, door)
        bench.store.stop()
        #expect(bench.view.pane.computer == nil && terminal.superview == nil && bench.view.pane.stated == ThreadWords.noComputer)
        let before = Self.requests(bench).count
        try Self.close(bench)
        try Self.press(bench, .terminal)
        #expect(bench.view.pane.computer == nil && Self.requests(bench).count == before && bench.view.pane.part == .conversation)
    }

    /// A ticket answered once someone else signed in opens nothing and says so with Try Again, never left connecting.
    @Test func aTicketAnsweredForSomeoneElseOpensNothingAndOffersTryAgain() async throws {
        let (bench, door, _, _) = try await Self.opened()
        let client = SailClient(transport: bench.desk, token: "tok"), who = SignedIn()
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (who.handle, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts),
            openInSessions: { _, _ in }, reconnectWait: RunnerTabTests.unending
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
        let (bench, door, _, _) = try await Self.opened()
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
        let (bench, door, _, _) = try await Self.opened()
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
        let (bench, door, _, _) = try await Self.opened()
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

    /// The read failing over the rows held says so in a banner over the conversation only: not while Files or Terminal take its
    /// place, and again where the person returns to it; beside them, it stays over the conversation.
    @Test func aFailedReadSaysItsBannerOverTheConversationOnly() async throws {
        let (bench, _, stream, _) = try await Self.opened()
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

    /// Where the thread has room (``ThreadPane/besideLeast``), Terminal opens beside the conversation, which keeps showing with its
    /// composer: the pane at the trailing side, half the thread and at least ``ThreadPane/sideLeast``, its own header over it with
    /// Close and the thread's header over the conversation alone; the header's Terminal held. Made narrow, the pane takes the
    /// conversation's place with Back; wide again, it stands beside it. Right to left, it stands at the left.
    @Test(arguments: [false, true])
    func terminalStandsBesideTheConversationWhereThereIsRoom(rightToLeft: Bool) async throws {
        let (bench, door, _, _) = try await Self.opened(width: Self.wide)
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

    /// Beside the conversation the conversation's keys keep working: the composer takes them while Terminal shows, and keeps them
    /// as Files take Terminal's place and as the pane closes; Files taking the place of a terminal that held them gives them to the
    /// composer; Terminal chosen again, by its tab or its button, takes them.
    @Test func besideTheConversationItsKeysKeepWorking() async throws {
        let (bench, door, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane, field = pane.composer.field
        let terminal = try await Self.attached(bench, door), view = try #require(terminal.pane?.terminal)
        bench.view.layoutSubtreeIfNeeded()
        #expect(bench.window.firstResponder === view && !pane.inPlace)
        #expect(pane.focusComposer() && KeyHolder.isFirst(field) && !terminal.isHidden, "the composer beside the terminal took no keys")
        try Self.tab(bench, .files)
        #expect(KeyHolder.isFirst(field), "Files took the keys from the composer")
        try Self.close(bench)
        #expect(KeyHolder.isFirst(field) && pane.part == .conversation)
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder === view)
        try Self.tab(bench, .files)
        #expect(KeyHolder.isFirst(field), "Files left the keys with the hidden terminal, not the composer beside it")
        try Self.tab(bench, .terminal)
        #expect(bench.window.firstResponder === view, "choosing Terminal's tab gave it no keys")
        try Self.close(bench)
        #expect(bench.window.makeFirstResponder(bench.view.threads.list))
        try Self.press(bench, .terminal)
        try Self.press(bench, .terminal)
        #expect(bench.window.firstResponder !== view && KeyHolder.isFirst(field), "the terminal closed by its button kept the keys")
    }

    /// The keys held elsewhere, the threads' list, stay there as the pane closes or Files open; the store's changes leave them too.
    @Test func keysHeldElsewhereStayAsThePaneChanges() async throws {
        let (bench, _, _, _) = try await Self.opened(width: Self.wide)
        let list = bench.view.threads.list
        #expect(bench.window.makeFirstResponder(list))
        try Self.press(bench, .files)
        #expect(bench.window.firstResponder === list)
        try Self.close(bench)
        #expect(bench.window.firstResponder === list)
    }

    /// View ▸ Show Terminal and Show Files do what the header's buttons do: open the part, or close it where it is open, saying
    /// which, for the owner of a thread read with its computer; nothing in a new thread or with no thread.
    @Test func theMenusItemsOpenAndCloseAsTheButtonsDo() async throws {
        let (bench, _, _, _) = try await Self.opened(width: Self.wide)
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
        let (bench, _, _, _) = try await Self.opened(width: Self.wide)
        try Self.press(bench, .files)
        let side = try #require(bench.view.pane.sideHeader)
        bench.view.threads.list.choose(ThreadPaneTests.turn)
        _ = try await bench.asked("GET /v1/threads/\(ThreadPaneTests.turn)")
        #expect(bench.view.pane.part == .conversation && bench.view.pane.sideHeader == nil && side.superview == nil)
    }

    /// In the conversation's place the pane stands under the banner of a task's write that failed, which stays in sight and clear of
    /// the pane's header and its part, however the banner and the pane come and go.
    @Test func inPlaceThePaneStandsUnderATaskWritesBanner() async throws {
        let (bench, door, _, _) = try await Self.opened()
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

    /// The pane's tabs open nothing the header's buttons would not: once the thread has no computer, Terminal's tab leaves Files
    /// where they are, and the tab chosen says so; the pane still closes.
    @Test func theTabsOpenNothingTheButtonsWouldNot() async throws {
        let (bench, _, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        try Self.press(bench, .files)
        pane.header?.off = .noComputer
        try Self.tab(bench, .terminal)
        #expect(pane.part == .files && pane.sideHeader?.tabs.chosen == .files && pane.computer?.terminal == nil)
        try Self.close(bench)
        #expect(pane.part == .conversation)
    }

    /// Made narrow while Files stand beside the conversation, the composer that held the keys hides and holds them no more; the pane
    /// closed, the composer has them again.
    @Test func narrowedTheHiddenComposerLetsGoOfTheKeys() async throws {
        let (bench, _, _, _) = try await Self.opened(width: Self.wide)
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
        let (bench, door, _, _) = try await Self.opened(width: Self.wide)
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
        let (bench, door, _, _) = try await Self.opened(width: Self.wide)
        let pane = bench.view.pane
        #expect(pane.focusComposer())
        try Self.press(bench, .terminal)
        Self.answer(try await bench.asked(Self.ticket), at: door)
        let terminal = try #require(pane.computer?.terminal)
        #expect(await RunnerTabTests.until { terminal.pane?.attachedOnce == true }, "the terminal never attached")
        #expect(bench.window.firstResponder === terminal.pane?.terminal)
    }

    /// A terminal made again with no one asking for it (Open Again on its ended session, the pane left open) takes no keys the
    /// person gave the composer beside it.
    @Test func aTerminalMadeAgainTakesNoKeysHeldElsewhere() async throws {
        let (bench, door, _, _) = try await Self.opened(width: Self.wide)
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
        let (bench, door, _, _) = try await Self.opened(width: Self.wide)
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
        let (bench, _, stream, _) = try await Self.opened(width: Self.wide)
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
        let (bench, _, _, _) = try await Self.opened(width: Self.wide)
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
        let (bench, _, _, _) = try await Self.opened(width: card)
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
}
