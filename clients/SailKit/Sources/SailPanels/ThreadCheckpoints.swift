import Foundation
import Observation
import SailAPI
import SailChat

/// One visit to a thread's checkpoints, its owner's (WIRE.md 4q, 4zr W6): the list read once as the visit starts, newest first, and
/// the person's acts on it, each said where it stands (under way, done, refused in the server's words, or not known), one of a kind
/// at a time. What an act the server answers makes or takes away is placed in the list at once (the checkpoint kept, the one the
/// server kept of the present before a restore, the one deleted), so nothing is read again for it; a list read that an act's answer
/// overtook is not taken but asked again, and an act whose answer never came reads the list once more. Told the checkpoints changed elsewhere (`checkpoints.changed`,
/// 4zt Y2: an agent's turn kept one, another device deleted one), ``refresh()`` reads the list again, what it holds shown until the
/// answer; one read at a time, a change told while a read is on its way read once more after it. A computer the server keeps no points
/// of (a Mac's own, 4zt Y4: `409 conflict`) is said so in its words (``List/unkept(_:)``), with nothing to try again.
///
/// A restore refused while an agent's turn is open says so (``Outcome/turnOpen(_:)``) for the person to restore with `interrupt`,
/// which stops the turn first. A checkpoint the server no longer has leaves the list.
@MainActor @Observable
public final class ThreadCheckpointsVisit {
    public enum List: Equatable, Sendable {
        /// Read for the first time: the page draws its rows' shape.
        case reading
        case listed([Checkpoint])
        /// The read failed, in the server's words; ``tryAgain()`` reads again.
        case failed(String)
        /// The server keeps no points of this computer (a Mac's own), in its words: nothing to try again.
        case unkept(String)
    }

    /// What the person asks of the checkpoints: keep one of the workspace now, put one back, delete one.
    public enum Act: Hashable, Sendable {
        case keep
        case restore(String)
        case delete(String)
    }

    /// Where an act stands.
    public enum Outcome: Equatable, Sendable {
        case underWay
        case done
        /// A restore refused while an agent's turn is open in the thread, in the server's words: asked again with `interrupt`, it stops
        /// the turn first.
        case turnOpen(String)
        /// Refused, in the server's words: nothing was done.
        case refused(String)
        /// Its answer never came, in words of why: it may have been done.
        case unconfirmed(String)
    }

    public let thread: String
    public private(set) var list = List.reading
    /// Each act asked, until ``dismiss(_:)`` lets it go or the same act is asked again.
    public private(set) var outcomes: [Act: Outcome] = [:]

    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private let restored: @MainActor () -> Void
    @ObservationIgnored private var tasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextTask = 0
    @ObservationIgnored private var closed = false
    /// The read under way, and how many of the person's own acts had changed the list when it was asked: an act answered since
    /// overtakes it, and its answer is not taken (the list stands as the act left it) but read again.
    @ObservationIgnored private var reading: (task: Int, acts: Int)?
    @ObservationIgnored private var acts = 0
    /// The checkpoints were told changed elsewhere while the read under way was asked: one more read follows it. Apart from the
    /// person's acts, so changes told again and again never keep an answer from being taken.
    @ObservationIgnored private var owed = false
    /// Every answer that came, taken or dropped: what a test waits on.
    @ObservationIgnored package private(set) var heard = 0

    /// `reach` is the server as the signed-in person, nil while no one is; `restored` is told when a restore was done, or may have
    /// been (its answer never came): the thread's files are not what they were.
    public init(thread: String, reach: @escaping @MainActor () -> SailClient?, restored: @escaping @MainActor () -> Void = {}) {
        self.thread = thread
        self.reach = reach
        self.restored = restored
    }

    /// Whether any act is under way.
    public var busy: Bool {
        outcomes.values.contains(.underWay)
    }

    /// Where act `act` stands, nil where it was not asked or was let go.
    public func outcome(_ act: Act) -> Outcome? {
        outcomes[act]
    }

    /// Reads the list, once for the visit.
    public func start() {
        guard case .reading = list, reading == nil else { return }
        read()
    }

    /// Reads again a list whose read failed.
    public func tryAgain() {
        guard case .failed = list, reading == nil else { return }
        list = .reading
        read()
    }

    /// The thread's checkpoints changed elsewhere: the list is read again, what it holds standing until the answer; a read on its way
    /// is taken, then followed by one more. A list of a computer that keeps none is not read again.
    public func refresh() {
        guard !closed else { return }
        if case .unkept = list { return }
        if reading == nil { read() } else { owed = true }
    }

    /// Keeps a checkpoint of the workspace as it is now, named `label` where one is given (trimmed; none when blank).
    public func keep(label: String? = nil) {
        let named = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let given = named?.isEmpty == false ? named : nil
        ask(.keep) { (client: SailClient, thread: String) async throws(SailError) -> Answer in
            let endpoint: Endpoint<CheckpointMade> = try .keepCheckpoint(thread: thread, label: given)
            let made = try await client.send(endpoint)
            return .kept(made.checkpoint)
        }
    }

    /// Puts the workspace back to checkpoint `id`; with `interrupt`, an agent's turn open in the thread is stopped first.
    public func restore(_ id: String, interrupt: Bool = false) {
        ask(.restore(id)) { (client: SailClient, thread: String) async throws(SailError) -> Answer in
            let endpoint: Endpoint<CheckpointRestored> = try .restoreCheckpoint(id, thread: thread, interrupt: interrupt)
            let restored = try await client.send(endpoint)
            return .restored(restored.safetyCheckpoint)
        }
    }

    /// Deletes checkpoint `id`.
    public func delete(_ id: String) {
        ask(.delete(id)) { (client: SailClient, thread: String) async throws(SailError) -> Answer in
            let endpoint: Endpoint<CheckpointDeleted> = .deleteCheckpoint(id, thread: thread)
            _ = try await client.send(endpoint)
            return .deleted(id)
        }
    }

    /// Lets go of act `act` once it is not under way: the page has said how it ended.
    public func dismiss(_ act: Act) {
        guard let held = outcomes[act], held != .underWay else { return }
        outcomes[act] = nil
    }

    /// Ends the visit: every read and act under way is let go, and an answer that comes after is not taken.
    public func close() {
        closed = true
        for task in tasks.values { task.cancel() }
        tasks = [:]
        reading = nil
    }

    // MARK: Asking

    /// What an act's answer places in the list.
    enum Answer {
        case kept(Checkpoint)
        case restored(Checkpoint)
        case deleted(String)
    }

    private func read() {
        guard !closed, let client = reach() else {
            if !closed, case .reading = list { list = .failed(SailError.signIn(.signedOut).description) }
            return
        }
        let endpoint: Endpoint<ThreadCheckpoints> = .checkpoints(thread: thread)
        let id = spawn { [weak self] in
            let result: Result<ThreadCheckpoints, SailError>
            do throws(SailError) {
                result = .success(try await client.send(endpoint))
            } catch {
                result = .failure(error)
            }
            self?.readAnswered(result)
        }
        reading = (id, acts)
        owed = false
    }

    private func readAnswered(_ result: Result<ThreadCheckpoints, SailError>) {
        heard += 1
        guard !closed, let asked = reading else { return }
        tasks[asked.task] = nil
        reading = nil
        switch result {
        case let .success(answer):
            // An act of the person's answered since the read was asked: the list holds what it placed, which this answer may not.
            guard asked.acts == acts else { return read() }
            list = .listed(answer.checkpoints)
            if owed { read() }
        case let .failure(error):
            guard !Task.isCancelled else { return }
            if case .listed = list { return }
            list = Self.unkept(error) ? .unkept(Self.words(error)) : .failed(Self.words(error))
        }
    }

    /// Whether a read was refused as the server keeps no points of the computer (WIRE.md 4zt Y4: `409 conflict` on a Mac's own).
    static func unkept(_ error: SailError) -> Bool {
        if case let .refused(refusal) = error { refusal.code == .known(.conflict) } else { false }
    }

    private func ask(_ act: Act, _ send: @escaping @MainActor (SailClient, String) async throws(SailError) -> Answer) {
        guard !closed, outcomes[act] != .underWay else { return }
        guard let client = reach() else {
            outcomes[act] = .refused(SailError.signIn(.signedOut).description)
            return
        }
        outcomes[act] = .underWay
        let thread = thread
        spawn { [weak self] in
            let result: Result<Answer, SailError>
            do throws(SailError) {
                result = .success(try await send(client, thread))
            } catch {
                result = .failure(error)
            }
            self?.answered(act, result)
        }
    }

    private func answered(_ act: Act, _ result: Result<Answer, SailError>) {
        heard += 1
        guard !closed else { return }
        switch result {
        case let .success(answer):
            place(answer)
            outcomes[act] = .done
        case let .failure(error):
            outcomes[act] = failed(act, error)
        }
        guard case .restore = act else { return }
        switch outcomes[act] {
        case .done?, .unconfirmed?: restored()
        case .underWay?, .turnOpen?, .refused?, nil: break
        }
    }

    /// Where a failed act stands: a restore refused for an open turn says so; a checkpoint the server no longer has leaves the list,
    /// its delete done; one whose answer never came may have been done, so the list is read once more.
    private func failed(_ act: Act, _ error: SailError) -> Outcome {
        let words = Self.words(error)
        if case let .refused(refusal) = error {
            // The server's action names its wire (`interrupt: true`): the page offers Stop and restore for it.
            if refusal.code == .known(.turnOpen) { return .turnOpen(refusal.message) }
            if refusal.code == .known(.notFound) {
                switch act {
                case let .delete(id):
                    place(.deleted(id))
                    return .done
                case let .restore(id):
                    place(.deleted(id))
                case .keep:
                    break
                }
            }
            return .refused(words)
        }
        guard !error.tookNothing else { return .refused(words) }
        acts += 1
        if reading == nil { read() }
        return .unconfirmed(words)
    }

    private func place(_ answer: Answer) {
        acts += 1
        guard case var .listed(held) = list else { return }
        switch answer {
        case let .kept(made), let .restored(made):
            guard !held.contains(where: { $0.id == made.id }) else { return }
            held.insert(made, at: 0)
        case let .deleted(id):
            held.removeAll { $0.id == id }
        }
        list = .listed(held)
    }

    @discardableResult
    private func spawn(_ work: @escaping @MainActor () async -> Void) -> Int {
        nextTask += 1
        let id = nextTask
        tasks[id] = Task { @MainActor [weak self] in
            await work()
            self?.tasks[id] = nil
        }
        return id
    }

    static func words(_ error: SailError) -> String {
        ChatWords.refusal(error) ?? error.description
    }
}
