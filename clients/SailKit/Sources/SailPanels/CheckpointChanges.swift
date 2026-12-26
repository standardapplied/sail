import Foundation
import Observation
import SailAPI
import SailChat
import SailTerminalWire

/// The files of a thread's computer changed since one of its kept points, as the point's sheet and its page say them (WIRE.md 4zt Y1):
/// each file's name over the folder holding it and the mark of how it changed, as Files' Changed marks it; how many changed in all,
/// which may be more than are listed; and whether the list is partial (`truncated`: more changed than the server lists, or it looked
/// through no more files than its bound).
public struct ChangedSince: Equatable, Sendable {
    public struct File: Equatable, Identifiable, Sendable {
        /// Its path under the workspace, as a diff asks it.
        public let path: String
        public let name: String
        /// The folder holding it under the workspace, "" at its top.
        public let folder: String
        /// One letter, as Files' Changed marks it: A, M, D.
        public let mark: String
        /// How it changed, in words: "Added", "Modified", "Deleted".
        public let said: String

        public var id: String {
            path
        }

        public init(_ document: ThreadDocument) {
            path = document.path
            (name, folder) = DiffFacts.split(document.path)
            (mark, said) = ChangedFile.mark(Self.state(document.status))
        }

        /// How a document changed, in the states Files' Changed marks.
        static func state(_ status: Open<DocumentDiff.Status>?) -> Open<ChangeState> {
            switch status {
            case .known(.added)?: .known(.added)
            case .known(.modified)?: .known(.modified)
            case .known(.deleted)?: .known(.deleted)
            case .known(.unchanged)?, .unknown?, nil: .unknown("changed")
            }
        }
    }

    public let files: [File]
    /// How many files changed in all: the server's count, which a cut list does not lower.
    public let count: Int
    public let partial: Bool

    public init(_ answer: ThreadDocuments) {
        files = answer.documents.map(File.init)
        count = answer.changedCount ?? answer.documents.count
        partial = answer.truncated
    }

    /// Whether nothing changed since the point: never said of a partial list, whose count covers only what the server looked through.
    public var isEmpty: Bool {
        count == 0 && files.isEmpty && !partial
    }

    /// How many changed, after when the point was kept: "12 files changed since"; of a partial list, a floor, "12+ files changed
    /// since" (WIRE.md does not say the count is whole when the list is cut); nil for a partial list that counted none.
    public var said: String? {
        guard partial else { return CheckpointWords.changed(count) }
        return count == 0 ? nil : CheckpointWords.changed(atLeast: count)
    }

    /// The count a list's head says: "12", or "12+" of a partial list.
    public var counted: String {
        partial ? count.formatted() + "+" : count.formatted()
    }
}

/// What changed since a thread's kept points (WIRE.md 4zt Y1), each point's read once while a sheet or a page of it shows: one read in
/// flight a point, its answer kept until the point is let go (``letGo(_:)``), which cancels a read under way. Told the thread's
/// checkpoints changed (``refresh()``), every point held is read again, what it held shown until the answer: a point whose read is
/// under way is read once more when it answers, never two at once. A failure is said in the server's words, with ``readAgain(_:)``;
/// a point read again that the server no longer has (`not_found`) is gone (``State/gone``), and not read again.
@MainActor @Observable
public final class CheckpointChangesRead {
    public enum State: Equatable, Sendable {
        case reading
        case read(ChangedSince)
        case failed(String)
        /// The server no longer has the point (deleted elsewhere): nothing to read since it.
        case gone
    }

    public let thread: String
    /// Each point asked, by its id.
    public private(set) var points: [String: State] = [:]

    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// The points told changed while their read was under way: read once more as it answers.
    @ObservationIgnored private var owed: Set<String> = []
    @ObservationIgnored private var closed = false
    /// Every answer that came, taken or dropped: what a test waits on.
    @ObservationIgnored package private(set) var heard = 0

    /// `reach` is the server as the signed-in person, nil while no one is.
    public init(thread: String, reach: @escaping @MainActor () -> SailClient?) {
        self.thread = thread
        self.reach = reach
    }

    /// Reads what changed since point `point`: not again while it is read or held.
    public func read(_ point: String) {
        switch points[point] {
        case .reading?, .read?, .gone?: return
        case .failed?, nil: ask(point)
        }
    }

    /// Reads point `point` again after its read failed.
    public func readAgain(_ point: String) {
        guard case .failed? = points[point] else { return }
        ask(point)
    }

    /// The thread's checkpoints changed (a restore, a point kept or deleted): every point held is read again, quietly.
    public func refresh() {
        for (point, state) in points where state != .gone {
            if tasks[point] != nil {
                owed.insert(point)
            } else {
                ask(point, quietly: true)
            }
        }
    }

    /// Lets go of point `point`: its read, if under way, is cancelled and its answer dropped.
    public func letGo(_ point: String) {
        generations[point, default: 0] += 1
        tasks.removeValue(forKey: point)?.cancel()
        owed.remove(point)
        points[point] = nil
    }

    /// Ends every read: an answer that comes after is not taken.
    public func close() {
        closed = true
        for task in tasks.values { task.cancel() }
        tasks = [:]
        owed = []
    }

    /// Whether a read of point `point` is on its way, which a test reads.
    package func asking(_ point: String) -> Bool {
        tasks[point] != nil
    }

    /// Whether the server answered that it has no such point.
    static func gone(_ error: SailError) -> Bool {
        if case let .refused(refusal) = error { refusal.code == .known(.notFound) } else { false }
    }

    private func ask(_ point: String, quietly: Bool = false) {
        guard !closed else { return }
        generations[point, default: 0] += 1
        let generation = generations[point] ?? 0
        tasks.removeValue(forKey: point)?.cancel()
        guard let client = reach() else {
            points[point] = .failed(SailError.signIn(.signedOut).description)
            return
        }
        if !quietly || points[point] == nil { points[point] = .reading }
        let endpoint: Endpoint<ThreadDocuments> = .documents(thread: thread, changedSince: point)
        tasks[point] = Task { @MainActor [weak self] in
            let result: Result<ThreadDocuments, SailError>
            do throws(SailError) {
                result = .success(try await client.send(endpoint))
            } catch {
                result = .failure(error)
            }
            self?.answered(point, generation: generation, result)
        }
    }

    private func answered(_ point: String, generation: Int, _ result: Result<ThreadDocuments, SailError>) {
        heard += 1
        guard !closed, generations[point] == generation else { return }
        tasks[point] = nil
        switch result {
        case let .success(answer):
            let read = State.read(ChangedSince(answer))
            if points[point] != read { points[point] = read }
        case let .failure(error):
            if case .read? = points[point] {
                // Read again, the point the server no longer has is gone; any other failure leaves what was read standing.
                guard Self.gone(error) else { break }
                points[point] = .gone
                owed.remove(point)
                return
            }
            points[point] = .failed(ChatWords.refusal(error) ?? error.description)
        }
        if owed.remove(point) != nil { ask(point, quietly: true) }
    }
}
