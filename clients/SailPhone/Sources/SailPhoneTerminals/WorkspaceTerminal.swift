import Observation
import SailAPI
import SailChat
import SailPanels
import SailPhoneSession
import SailSession

/// The terminal of a workspace just created, until its first session is held. The server answers the create while the sandbox is still
/// starting, and refuses a terminal's ticket until it runs (WIRE.md 4i), so the sandbox is read (`GET …/computer`, which starts
/// nothing) as this begins and each time the stream tells that one changed, never on a clock; once it starts no more, a session is
/// asked for in it, and its row's id said by `opened`. One that could not start is said with the server's reason, and Try again starts
/// it once more.
@MainActor @Observable
final class WorkspaceTerminal {
    enum Stage: Equatable {
        case starting, opening, failed(String)
    }

    let thread: String
    private(set) var stage = Stage.starting
    @ObservationIgnored private let hub: TerminalsHub
    @ObservationIgnored private let opened: @MainActor (String) -> Void
    @ObservationIgnored private var subscription: Subscription?
    /// The sandbox as last read, and the count of the reads and starts asked: only the newest's answer is taken.
    @ObservationIgnored private var sandbox: ThreadComputer?
    @ObservationIgnored private var asked = 0

    init(thread: String, hub: TerminalsHub, session: PhoneSession, opened: @escaping @MainActor (String) -> Void) {
        self.thread = thread
        self.hub = hub
        self.opened = opened
        subscription = session.subscribe(to: [.computers, .connection]) { [weak self] _ in self?.read() }
        read()
    }

    /// Lets go of the sandbox: its page is gone.
    func stop() {
        subscription?.cancel()
        subscription = nil
        asked += 1
    }

    /// Try again: a sandbox that failed is started once more; else it is read again, and a session asked for.
    func again() {
        guard case .failed = stage else { return }
        stage = .starting
        guard sandbox?.state == .known(.failed) else { return read() }
        ask { client async throws(SailError) in
            _ = try await client.read(try .startComputer(self.thread))
            return nil
        }
    }

    /// The hub may start a session now, where it was starting another.
    func hubIsFree() {
        look()
    }

    private func read() {
        guard stage == .starting else { return }
        ask(reads: true) { client async throws(SailError) in try await client.read(.threadComputer(self.thread)).0 }
    }

    /// A read whose answer never came waits for the connection, which reads again; a start's says so.
    private func ask(reads: Bool = false, _ send: @escaping @MainActor (SailClient) async throws(SailError) -> ThreadComputer?) {
        guard let client = hub.reach()?.client else { return }
        asked += 1
        let number = asked
        Task {
            let answer: Result<ThreadComputer?, SailError>
            do throws(SailError) {
                answer = .success(try await send(client))
            } catch {
                answer = .failure(error)
            }
            guard number == asked, stage == .starting else { return }
            switch answer {
            case .success(nil): read()
            case let .success(computer?):
                sandbox = computer
                look()
            case let .failure(error):
                if reads, case .unreachable = error { return }
                stage = .failed(ChatWords.refusal(error) ?? error.description)
            }
        }
    }

    private func look() {
        guard stage == .starting, let sandbox, sandbox.state != .known(.starting) else { return }
        if sandbox.state == .known(.failed) {
            stage = .failed(sandbox.reason ?? Self.couldNotStart)
        } else if hub.creating == nil {
            stage = .opening
            hub.startSession(in: thread, shown: opened, refused: { [weak self] in self?.stage = .failed($0) })
        }
    }

    static let couldNotStart = "The sandbox couldn’t start. " + SandboxPageWords.failedBody

    isolated deinit {
        subscription?.cancel()
    }
}
