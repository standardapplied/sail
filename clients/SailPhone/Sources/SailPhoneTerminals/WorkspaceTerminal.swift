import Observation
import SailAPI
import SailChat
import SailPanels
import SailPhoneSession
import SailSession

/// The terminal of a workspace just created, until its first session is held. The server answers the create while the sandbox is still
/// starting, and refuses a terminal's ticket until it runs (WIRE.md 4i), so the sandbox is read (`GET …/computer`, which starts
/// nothing) as this begins and each time the stream tells that one changed, never on a clock; once it starts no more, a session is
/// asked for in it, and its row's id said by `opened`.
///
/// What went wrong is said with Try again, and the stream is still followed: a sandbox that runs after all opens by itself. Only a
/// refused session waits for the person, as asking for it again is theirs. Try again starts a sandbox that failed, or that is gone,
/// and else reads it again. While a start is on its way nothing is read, so its answer is never lost to a read's.
@MainActor @Observable
final class WorkspaceTerminal {
    enum Stage: Equatable {
        case starting, opening, failed(String)
    }

    /// What the server last said of the sandbox: where it stands, with why it could not start; or, in its words, that the thread has
    /// none (deleted from elsewhere).
    enum Said: Equatable {
        case stands(Open<ChannelThread.Computer.State>, reason: String?)
        case gone(Refusal)
    }

    let thread: String
    private(set) var stage = Stage.starting
    @ObservationIgnored private(set) var said: Said?
    @ObservationIgnored private weak var hub: TerminalsHub?
    @ObservationIgnored private let session: PhoneSession
    /// The machine the workspace was asked on, where a sandbox that is gone is made again.
    @ObservationIgnored private let runner: String?
    @ObservationIgnored private let opened: @MainActor (String) -> Void
    @ObservationIgnored private var subscription: Subscription?
    /// The count of the reads and starts asked: only the newest's answer is taken.
    @ObservationIgnored private var asked = 0
    /// The newest of them: what a test awaits.
    @ObservationIgnored private(set) var underWay: Task<Void, Never>?
    /// A start is on its way, and whether the stream told of a change meanwhile.
    @ObservationIgnored private var starts = false
    @ObservationIgnored private(set) var told = false
    /// What failed is the session, which only Try again asks for again.
    @ObservationIgnored private var refusedSession = false

    init(thread: String, runner: String?, hub: TerminalsHub, session: PhoneSession, opened: @escaping @MainActor (String) -> Void) {
        self.thread = thread
        self.runner = runner
        self.hub = hub
        self.session = session
        self.opened = opened
        subscription = session.subscribe(to: [.computers, .connection]) { [weak self] _ in self?.read() }
        read()
    }

    /// Lets go of the sandbox: its page is gone, and a session on its way is shown nowhere.
    func stop() {
        subscription?.cancel()
        subscription = nil
        asked += 1
    }

    /// Try again.
    func again() {
        guard failed, let client = hub?.reach()?.client else { return }
        (stage, refusedSession) = (.starting, false)
        switch said {
        case .stands(.known(.failed), _)?: start(client) { thread throws(SailError) in try .startComputer(thread) }
        case .gone?: start(client) { [runner] thread throws(SailError) in try .startComputer(thread, on: runner, kept: true) }
        case .stands?, nil: read()
        }
    }

    private var failed: Bool {
        if case .failed = stage { true } else { false }
    }

    /// Whether what the server says of the sandbox changes anything now.
    private var follows: Bool {
        subscription != nil && stage != .opening && !refusedSession
    }

    private func start(_ client: SailClient, _ start: (String) throws(SailError) -> Endpoint<ComputerAnswer>) {
        let asks: Endpoint<ComputerAnswer>
        do throws(SailError) {
            asks = try start(thread)
        } catch {
            stage = .failed(Self.words(error))
            return
        }
        asked += 1
        (starts, told) = (true, false)
        let number = asked
        underWay = Task {
            var refused: SailError?
            do throws(SailError) {
                _ = try await client.read(asks)
            } catch {
                refused = error
            }
            guard number == asked else { return }
            starts = false
            if let refused { stage = .failed(Self.words(refused)) } else { said = nil }
            if refused == nil || told { read() }
        }
    }

    private func read() {
        guard follows else { return }
        guard !starts else {
            told = true
            return
        }
        guard let client = hub?.reach()?.client else { return }
        asked += 1
        let number = asked
        underWay = Task {
            let answer: Result<ThreadComputer, SailError>
            do throws(SailError) {
                answer = .success(try await client.read(.threadComputer(thread)).0)
            } catch {
                answer = .failure(error)
            }
            guard number == asked, follows else { return }
            took(answer)
        }
    }

    /// A read that was not answered says nothing while the connection is down, which reads again as it comes back; nor over what is
    /// already said.
    private func took(_ answer: Result<ThreadComputer, SailError>) {
        switch answer {
        case let .success(computer): heard(.stands(computer.state, reason: computer.reason))
        case let .failure(.refused(refusal)) where refusal.code == .known(.conflict): heard(.gone(refusal))
        case let .failure(error):
            if case .unreachable = error, session.store.connection != .live { return }
            if !failed { stage = .failed(Self.words(error)) }
        }
    }

    /// The sandbox said to have failed or gone as it was before leaves what is said: why a start of it was refused is said over that.
    private func heard(_ now: Said) {
        let changed = now != said
        said = now
        switch now {
        case let .stands(.known(.failed), reason): if changed || !failed { stage = .failed(reason ?? Self.couldNotStart) }
        case let .gone(refusal): if changed || !failed { stage = .failed(Self.words(.refused(refusal))) }
        case .stands(.known(.starting), _): stage = .starting
        case .stands: open()
        }
    }

    /// A session asked for in the sandbox, once the hub starts no other.
    private func open() {
        guard follows, case .stands? = said, let hub, hub.reach() != nil else { return }
        guard hub.creating == nil else {
            stage = .starting
            return waitForHub(hub)
        }
        stage = .opening
        hub.startSession(in: thread, shown: { [weak self] in self?.shown($0) }, refused: { [weak self] in self?.refused($0) })
    }

    private func waitForHub(_ hub: TerminalsHub) {
        withObservationTracking {
            _ = hub.creating
        } onChange: { [weak self] in
            Task { @MainActor in self?.hubChanged() }
        }
    }

    private func hubChanged() {
        guard stage == .starting, case let .stands(state, _)? = said, state != .known(.starting), state != .known(.failed) else { return }
        open()
    }

    private func shown(_ id: String) {
        guard subscription != nil else { return }
        opened(id)
    }

    private func refused(_ why: String) {
        (stage, refusedSession) = (.failed(why), true)
    }

    private static func words(_ error: SailError) -> String {
        ChatWords.refusal(error) ?? error.description
    }

    static let couldNotStart = "The sandbox couldn’t start. " + SandboxPageWords.failedBody

    isolated deinit {
        subscription?.cancel()
    }
}
