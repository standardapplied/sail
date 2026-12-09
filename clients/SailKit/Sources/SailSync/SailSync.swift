#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

/// Keeps a ``LocalCopy`` true: opens the one stream, applies every frame to the store, does the
/// reads the contract requires and sends what the person does. A screen asks it to open a channel
/// or a thread and paints from the copy; it never reads the network itself.
///
/// It takes the copy's `onChange` and forwards it to its own: a screen sets that one. What starts it must end it:
/// the engine holds itself until ``stop()`` is called (a sign-out, a quit, or the screen's owner going), and
/// every task it started ends then.
@MainActor
public final class SailSync {
    /// What the stream is doing, for the screen to say.
    public enum Connection: Equatable, Sendable {
        /// Connecting, or replaying the log, until the server says `live`.
        case catchingUp
        case live
        /// Waiting to ask again, and why.
        case reconnecting(Why)
        /// The server says the sign-in ended: nothing more is asked.
        case signedOut
        /// The server speaks a newer wire than this app reads: nothing more is asked.
        case needsUpdate
        /// What answered the request for the stream is not the stream, a proxy's page: nothing more is asked.
        case notAStream
        /// ``SailSync/stop()`` was called: nothing is asked until ``SailSync/start()``.
        case stopped
    }

    public enum Why: Equatable, Sendable {
        case unreachable
        /// Nothing came for 45 seconds, not even a heartbeat.
        case silent
        case closed
        /// The server has too many streams open.
        case busy
    }

    /// The seconds without a byte after which the connection is taken as lost (WIRE.md section 4).
    static let silence = Duration.seconds(45)

    public var onStatus: @MainActor (Connection) -> Void = { _ in }
    public var onChange: @MainActor (LocalCopy.Change) -> Void = { _ in }
    /// Told the thread whose spoken words changed; read them with ``spoken(in:)``.
    public var onSpoken: @MainActor (String) -> Void = { _ in }
    /// A frame or an answer this app could not read was skipped.
    public var onUnreadable: @MainActor (Undecodable) -> Void = { _ in }

    public private(set) var status = Connection.catchingUp

    let client: SailClient
    let copy: LocalCopy
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date
    let uptime: @Sendable () -> Duration
    let link = Link()
    let book: TaskBook
    var reads = ReadFlights()
    var sends = Flights<String>()
    var owing = Flights<String>()
    var starts = Flights<String>()
    var open = Open()
    var lane = WordsLane()
    var interrupted = Interrupted()

    var phase: Phase {
        link.phase
    }

    enum Phase: Equatable {
        case connecting, replaying, connected, waiting(Why), signedOut, needsUpdate, notAStream, stopped
    }

    /// Why the connection ended when the engine ended it: silence, or a reason to start again.
    enum Lost {
        case silent, restart
    }

    struct Open {
        var channels: Set<String> = []
        var threads: Set<String> = []
        /// The threads a screen has open that went with a channel that was removed, by the channel: asked for again if it is added again.
        var leftWith: [String: Set<String>] = [:]
    }

    public convenience init(client: SailClient, copy: LocalCopy) {
        let start = ContinuousClock.now
        self.init(client: client, copy: copy, sleep: { try await Task.sleep(for: $0) }, now: { Date() }, uptime: { start.duration(to: .now) })
    }

    /// With the waits and the clock handed in, as a test plays them, and an observer told of every task the engine starts.
    package init(client: SailClient, copy: LocalCopy, sleep: @escaping @Sendable (Duration) async throws -> Void, now: @escaping @Sendable () -> Date,
        uptime: @escaping @Sendable () -> Duration, observer: (any ChainObserver)? = nil
    ) {
        self.book = TaskBook(observer: observer)
        self.client = client
        self.copy = copy
        self.sleep = sleep
        self.now = now
        self.uptime = uptime
        copy.onChange = { [weak self] change in self?.heard(change) }
    }

    /// Opens the stream and keeps it, until ``stop()`` or the server ends the sign-in.
    public func start() {
        guard !link.isFollowing else { return }
        set(.connecting)
        link.follow { session in book.launch(.loop) { [self] in await follow(session) } }
    }

    /// Ends everything the engine does, and what was in flight is asked again at the next ``start()``. The copy is left as it is.
    public func stop() {
        interrupt(.stop)
        if !link.isOver { set(.stopped) }
    }

    /// What the agent has said so far in the turn the copy says is open in the thread, and nothing when none is: the copy is the one
    /// truth of whether a turn is open.
    public func spoken(in thread: String) -> [Spoken] {
        guard let turn = copy.thread(thread)?.value.turn?.turnID, let words = lane.words(of: turn, in: thread) else { return [] }
        return [words]
    }

    /// The copy told something: what the engine acts on, and then the screen's.
    private func heard(_ change: LocalCopy.Change) {
        switch change {
        case let .threadWanted(_, thread): read(.thread(thread))
        case .reopened: restart(after: .reopened)
        default: break
        }
        onChange(change)
    }

    func set(_ phase: Phase) {
        link.move(to: phase)
        refresh()
    }

    func refresh() {
        let next: Connection = switch phase {
        case .signedOut: .signedOut
        case .needsUpdate: .needsUpdate
        case .notAStream: .notAStream
        case .stopped: .stopped
        case let .waiting(why): .reconnecting(why)
        case .connecting, .replaying: .catchingUp
        case .connected: .live
        }
        guard next != status else { return }
        status = next
        onStatus(next)
    }

    /// A task of the engine's own, ended by ``stop()``.
    func spawn(_ kind: ChainKind, _ work: @escaping @MainActor (Int) async -> Void) -> Flight {
        book.spawn(kind, work)
    }

    /// An error that ends what the engine can do, said once: the sign-in ended, or the wire is newer.
    @discardableResult
    func ends(with error: SailError) -> Bool {
        switch error {
        case .signIn(.ended): halt(.signedOut)
        case .newerThanThisApp: halt(.needsUpdate)
        case .notAnEventStream: halt(.notAStream)
        default: return false
        }
        return true
    }

    private func halt(_ phase: Phase) {
        set(phase)
        stop()
    }
}
#endif
