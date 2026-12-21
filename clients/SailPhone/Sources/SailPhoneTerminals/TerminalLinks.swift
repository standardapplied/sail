import SailAPI
import SailSurface
import SailTerminal
import SailTerminalWire
import SailVT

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
        let screen: Screen
        do {
            screen = try Screen(size: Self.firstSize, scrollbackBytes: TerminalSession.historyBytes, palette: .dark)
        } catch {
            throw .unsendable("The terminal screen could not be made: \(error)")
        }
        switch answer.start {
        case .attach:
            return TerminalSession(attach: answer.session, write: true, door: .runner(tickets), screen: screen)
        case .open:
            let size = TerminalSize(columns: Int32(Self.firstSize.columns), rows: Int32(Self.firstSize.rows))
            let create = Place.workspace(project: answer.place.project, name: answer.place.workspace).sessionCreate(session: answer.session, size: size)
            return TerminalSession(open: create, door: .runner(tickets), screen: screen)
        }
    }

    static let firstSize = GridSize(columns: 80, rows: 24)
}
