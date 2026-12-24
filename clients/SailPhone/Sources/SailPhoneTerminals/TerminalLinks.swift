import SailAPI
import SailSurface
import SailTerminal
import SailTerminalWire
import SailVT
import Synchronization

/// Who the person is and the API as them, as a terminal's tickets ask for them at each connection.
public struct Reach: Sendable {
    public let handle: String
    public let client: SailClient

    public init(handle: String, client: SailClient) {
        self.handle = handle
        self.client = client
    }
}

/// How the Terminals destination gets a session to show: an existing one attached, a new one opened. The real one reaches a runner's
/// door with the person's tickets; the demo's plays a scripted shell.
@MainActor
public protocol TerminalLinks: AnyObject {
    /// Session `session` of thread `thread`'s computer, attached (not yet started).
    func attach(thread: String, session: String, reach: Reach) async throws(SailError) -> any SessionLink
    /// A new session in thread `thread`'s computer, opened (not yet started), and the name the server gave it.
    func open(thread: String, reach: Reach) async throws(SailError) -> (session: String, link: any SessionLink)
    /// A new session signing the person in to `harness` (WIRE.md 4u), in thread `thread`'s computer where it names one, else in one
    /// the server finds or makes for it; opened (not yet started), and the name the server gave it.
    func signIn(to harness: String, thread: String?, reach: Reach) async throws(SailError) -> (session: String, link: any SessionLink)
    /// Which threads' computers run now, as the list read them: a connection waiting for a stopped one asks again when it runs. Answers
    /// the threads whose computer newly runs while no connection waited for it, whose sessions then connect at once.
    func computers(running: Set<String>) -> Set<String>
}

/// A session reached through a runner's door, as the Mac reaches a thread's: its ticket asked of the thread alone, as the person who
/// signed in, at each connection.
@MainActor
public final class LiveTerminalLinks: TerminalLinks {
    private let current: @MainActor @Sendable () -> Reach?
    /// Each thread's one watch of its computer, which its sessions' reconnects wait on.
    private var watches: [String: ComputerWatch] = [:]

    /// `current` is who is signed in now, nil when no one is.
    public init(current: @escaping @MainActor @Sendable () -> Reach?) {
        self.current = current
    }

    public func attach(thread: String, session: String, reach: Reach) async throws(SailError) -> any SessionLink {
        let answer = try await reach.client.send(try .threadTerminalTicket(thread, session: session))
        return try make(answer, thread: thread, reach: reach)
    }

    public func open(thread: String, reach: Reach) async throws(SailError) -> (session: String, link: any SessionLink) {
        let answer = try await reach.client.send(try .threadTerminalTicket(thread, open: true))
        return (answer.session, try make(answer, thread: thread, reach: reach))
    }

    public func signIn(to harness: String, thread: String?, reach: Reach) async throws(SailError) -> (session: String, link: any SessionLink) {
        let answer = try await reach.client.send(try .agentSignInTicket(harness, thread: thread))
        let screen = try Self.screen()
        let door = Door.runner(SignInTickets(answer.terminal))
        switch answer.start {
        case .attach:
            return (answer.session, TerminalSession(attach: answer.session, write: true, door: door, screen: screen))
        case .open:
            let size = TerminalSize(columns: Int32(Self.firstSize.columns), rows: Int32(Self.firstSize.rows))
            var create = Place.workspace(project: answer.place.project, name: answer.place.workspace).sessionCreate(session: answer.session, size: size)
            create.agent = .signIn(answer.harness)
            return (answer.session, TerminalSession(open: create, door: door, screen: screen))
        }
    }

    public func computers(running: Set<String>) -> Set<String> {
        var woken: Set<String> = []
        for (thread, watch) in watches {
            let state: ChannelThread.Computer.State = running.contains(thread) ? .running : .stopped
            if watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(state))) { woken.insert(thread) }
        }
        return woken
    }

    /// The session `answer` is a ticket to, its screen the phone's first size (the view fits it as it is shown), its door the runner's
    /// through the thread's tickets.
    private func make(_ answer: ThreadTerminalTicket, thread: String, reach: Reach) throws(SailError) -> any SessionLink {
        let watch = watches[thread] ?? ComputerWatch(current: { false })
        watches[thread] = watch
        let tickets = ThreadTickets(
            thread: thread, handle: reach.handle, first: answer.terminal, files: false, watch: watch,
            current: { [current] in current().map { (handle: $0.handle, client: $0.client) } }
        )
        let screen = try Self.screen()
        switch answer.start {
        case .attach:
            return TerminalSession(attach: answer.session, write: true, door: .runner(tickets), screen: screen)
        case .open:
            let size = TerminalSize(columns: Int32(Self.firstSize.columns), rows: Int32(Self.firstSize.rows))
            let create = Place.workspace(project: answer.place.project, name: answer.place.workspace).sessionCreate(session: answer.session, size: size)
            return TerminalSession(open: create, door: .runner(tickets), screen: screen)
        }
    }

    /// A screen of the phone's first size, which the view fits as it is shown.
    private static func screen() throws(SailError) -> Screen {
        do {
            return try Screen(size: firstSize, scrollbackBytes: TerminalSession.historyBytes, palette: .dark)
        } catch {
            throw .unsendable("The terminal screen could not be made: \(error)")
        }
    }

    static let firstSize = GridSize(columns: 80, rows: 24)
}

/// The tickets of a sign-in session: the one its ticket was asked with, presented once. A sign-in's ticket is asked by the harness, not
/// by a thread or a session, and asked again it opens another sign-in (WIRE.md 4u names no ticket that reaches one already open); so a
/// connection that drops asks nothing, and the session says the sign-in must be asked again. The ticket is never written anywhere.
final class SignInTickets: TicketSource {
    private let first: Mutex<TerminalTicket?>

    init(_ first: TerminalTicket) {
        self.first = Mutex(first)
    }

    func ticket(for _: TicketRequest) async throws(SailError) -> TerminalTicket {
        guard let ticket = first.withLock({ held -> TerminalTicket? in
            defer { held = nil }
            return held
        }) else { throw .refused(Self.lost) }
        return ticket
    }

    /// Why a sign-in whose connection dropped is not reached again.
    static let lost = Refusal(code: .known(.conflict), message: "This sign-in’s connection was lost. Sign in again from the agent’s row.")
}
