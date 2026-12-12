import AppKit
import Foundation
import SailAPI
import SailKitTestSupport
import SailLook
import SailRenderer
@testable import SailShell
import SailTerminal
import SailTerminalWire
import SailTestPasskey
import SailVT
import SailWorkbench
import Synchronization
import Testing

/// Tickets as a control plane that refuses or cannot be reached hands them out: every request kept.
final class RecordingTickets: TicketSource {
    private let asked = Mutex<[TicketRequest]>([])
    private let answer: SailError

    init(answering answer: SailError) {
        self.answer = answer
    }

    var requests: [TicketRequest] {
        asked.withLock { $0 }
    }

    func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        asked.withLock { $0.append(request) }
        throw answer
    }
}

/// Tickets as the API hands them out for a runner's door: one the door issues for each request,
/// every request kept; an attach ticket for a session the door no longer holds is refused as not
/// found, in the API's words, as the API refuses it.
final class DoorTickets: TicketSource {
    let door: FakeRunnerDoor
    private let asked = Mutex<[TicketRequest]>([])
    private let silent = Mutex<(on: Bool, held: [CheckedContinuation<Void, Never>])>((false, []))

    init(_ door: FakeRunnerDoor) {
        self.door = door
    }

    var requests: [TicketRequest] {
        asked.withLock { $0 }
    }

    /// The control plane answers no ticket from now on, as one behind a dead network does, until
    /// ``answerAgain()``.
    func silence() {
        silent.withLock { $0.on = true }
    }

    /// The tickets held go out, and the next are answered at once.
    func answerAgain() {
        let held = silent.withLock { silent in
            silent.on = false
            defer { silent.held = [] }
            return silent.held
        }
        held.forEach { $0.resume() }
    }

    func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        asked.withLock { $0.append(request) }
        await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
            let now = silent.withLock { silent -> Bool in
                guard silent.on else { return true }
                silent.held.append(held)
                return false
            }
            if now { held.resume() }
        }
        if case let .attach(session) = request, !door.sessions.contains(session) {
            throw .refused(Refusal(code: .known(.notFound), message: "There is no session '\(session)' on this box that you may attach."))
        }
        return door.issue(for: request)
    }

    func sessions(in _: String, workspace _: String) async throws(SailError) -> RunnerSessions {
        door.listing
    }
}

/// A control plane behind a proxy that answers `failing` with a 502 of its own, as a proxy does
/// while sail-api restarts: no refusal of the server's, so the client has only the status.
actor Proxied: Transport {
    private let server: RecordedServer
    private let failing: String?

    init(_ server: RecordedServer, failing: String?) {
        self.server = server
        self.failing = failing
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        guard request.route != failing else { throw .unexpected(route: request.route, status: 502) }
        return try await server.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await server.open(request)
    }
}

/// What a quit was told to do, in order.
@MainActor final class Replies {
    var given: [Bool] = []
}

/// A terminal in a workspace: a tab like any other whose session's ticket names the tab's
/// workspace, at the first open and at Open Again; refused, it says the server's words and what
/// the person can do; closed or quit, its session is ended at the runner, and what could not be
/// ended is said.
@MainActor @Suite struct RunnerTabTests {
    init() {
        ExitWatch.install()
    }

    static let notYours = Refusal(
        code: .known(.forbiddenNotAssignee), message: "Workspace 'dock' belongs to 'uday', not you.",
        action: "Ask uday to enter it, or have an admin do it."
    )

    static func until(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
        return true
    }

    static func pane(
        _ place: Place, runner: (any TicketSource)?, start: TerminalPane.Start = .open, session: String? = nil, person: String = "",
        wait: @escaping @Sendable (Duration) async throws -> Void = Door.wallClock
    ) throws -> TerminalPane {
        let shell = try WorkbenchLookTests.shell(.light)
        var bench = Workbench()
        let id = bench.newTab(session: session ?? place.newSessionName, place: place)
        return try TerminalPane(
            try #require(bench.panes[id]), start: start, host: shell.thisMac.host, runner: runner, person: person,
            fonts: TerminalFonts(directory: LookTests.fonts), points: 15, look: .light, reconnectWait: wait
        )
    }

    /// A3, A5, A13: the session asks a ticket naming the tab's project and workspace; refused, the
    /// banner says the server's sentence and the fix in words, no spinner; Open Again asks a new
    /// ticket for the same workspace.
    @Test func aRunnerTabsTicketNamesItsWorkspaceAtEveryOpen() async throws {
        let tickets = RecordingTickets(answering: .refused(Self.notYours))
        let pane = try Self.pane(.workspace(project: "acme", name: "try"), runner: tickets)
        #expect(pane.status.says == nil)
        pane.begin()
        #expect(await Self.until { pane.status.says == "Workspace 'dock' belongs to 'uday', not you. Ask uday to enter it, or have an admin do it." },
                "the banner says \(pane.status.says ?? "nothing")")
        #expect(!pane.statusWorking, "a refusal turns the spinner")
        pane.openAgain()
        #expect(await Self.until { tickets.requests.count == 2 })
        #expect(tickets.requests == [.open(project: "acme", workspace: "try"), .open(project: "acme", workspace: "try")])
    }

    /// Q2: while a runner tab's session keeps trying, the banner names where it is going back to,
    /// its spinner turning, and still offers Reconnect Now, which asks a ticket at once, where its
    /// own wait would have kept it.
    @Test func aRunnerTabSaysWhereItIsReconnectingAndOffersReconnectNow() async throws {
        let tickets = RecordingTickets(answering: .unreachable("the runner does not answer"))
        let pane = try Self.pane(.workspace(project: "harbor", name: "dock"), runner: tickets, wait: Self.unending)
        pane.begin()
        #expect(await Self.until { pane.status.says == "Reconnecting to harbor · dock…" }, "the banner says \(pane.status.says ?? "nothing")")
        #expect(pane.statusWorking, "the reconnecting card shows no spinner")
        #expect(pane.status.offers == ["Reconnect Now"] && tickets.requests.count == 1, "offers \(pane.status.offers), asked \(tickets.requests.count) tickets")
        #expect(pane.press("Reconnect Now"))
        #expect(await Self.until { tickets.requests.count == 2 }, "asked \(tickets.requests.count) tickets after Reconnect Now")
        pane.detach()
    }

    /// A wait no clock ends: only a ring, which cancels it, does.
    static let unending: @Sendable (Duration) async throws -> Void = { _ in for await _ in AsyncStream<Void> { _ in } {} }

    /// The Mac woke, or its network came back: every terminal waiting to try again asks its ticket
    /// now, each once, where its own wait would have kept it.
    @Test func everyTerminalWaitingToReconnectTriesWhenTheMacCanReachAgain() async throws {
        let shell = try WorkbenchLookTests.shell(.light), bench = shell.thisMac
        let tickets = RecordingTickets(answering: .unreachable("the runner does not answer"))
        bench.signedIn = { ("uday", tickets) }
        bench.terminalReconnectWait = Self.unending
        for session in ["uday-dock-1", "uday-dock-2"] {
            let id = bench.model.newTab(session: session, place: .workspace(project: "harbor", name: "dock"))
            bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        }
        bench.apply()
        #expect(await Self.until { tickets.requests.count == 2 }, "asked \(tickets.requests.count) tickets at the start")
        bench.reached()
        #expect(await Self.until { tickets.requests.count == 4 }, "asked \(tickets.requests.count) tickets once it could reach again")
        let again = tickets.requests.suffix(2)
        #expect(again.contains(.attach(session: "uday-dock-1")) && again.contains(.attach(session: "uday-dock-2")), "each once: \(again)")
        bench.detachAll()
    }

    /// A wake is the Mac reaching again, and so is an unlock, after which the Keychain gives the
    /// sign-in up again; the network's first report is where it stands, a later one that reaches
    /// nowhere is no reason to try, and one that reaches somewhere is.
    @Test func aWakeAnUnlockAndANetworkThatReachesAgainAreSaidOnce() {
        let center = NotificationCenter(), unlocks = NotificationCenter()
        var said = 0
        let reach = Reach(center: center, unlocks: unlocks, network: nil) { said += 1 }
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(said == 1, "a wake said \(said) times")
        unlocks.post(name: Reach.unlocked, object: nil)
        #expect(said == 2, "an unlock said \(said - 1) times")
        reach.heard(reaches: true)
        #expect(said == 2, "the network's first report said it")
        reach.heard(reaches: false)
        #expect(said == 2, "a network that reaches nowhere said it")
        reach.heard(reaches: true)
        #expect(said == 3, "a network that reaches again said \(said - 2) times")
    }

    /// A tab in a workspace is made only for a person signed in: its tickets are theirs.
    @Test func aWorkspaceTabNeedsSomeoneSignedIn() throws {
        #expect(throws: ShellError.host("Sign in to open a terminal in a workspace.")) {
            try Self.pane(.workspace(project: "acme", name: "try"), runner: nil)
        }
    }

    /// N2: a runner tab whose session was never made (its ticket never came) leaves nothing at the
    /// runner: its end is gone at once, asking no ticket to end what does not exist, and the quit
    /// does not count it.
    @Test func aRunnerTabWhoseSessionWasNeverMadeEndsAsGone() async throws {
        let tickets = RecordingTickets(answering: .unreachable("the runner does not answer"))
        let runner = try Self.pane(.workspace(project: "acme", name: "try"), runner: tickets)
        runner.begin()
        #expect(await Self.until { !tickets.requests.isEmpty })
        let ending = try #require(runner.end(within: .seconds(2)))
        #expect(await ending.value == .gone)
        #expect(!tickets.requests.contains(.attach(session: runner.name)), "\(tickets.requests)")
    }

    /// The text field reading `text`, wherever it is in `view`.
    static func label(_ text: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == text { return field }
        return view.subviews.lazy.compactMap { label(text, in: $0) }.first
    }
}
