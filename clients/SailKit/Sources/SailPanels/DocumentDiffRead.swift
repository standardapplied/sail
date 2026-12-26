import Foundation
import Observation
import SailAPI
import SailChat

/// The diffs a thread's files are read as (WIRE.md 4q, 4zr W6), each file's against a base (the last commit, or a checkpoint): one read
/// in flight a file, its answer kept while a page shows it. A file asked again against another base, asked again, or let go, counts a
/// new generation of it, and an answer of an earlier one is dropped, as ``ThreadFilesVisit`` drops a superseded open's. A file over the
/// server's size for a diff is said so in its words; any other failure in the server's words, with ``readAgain(_:)``.
@MainActor @Observable
public final class DocumentDiffRead {
    public enum State: Equatable, Sendable {
        case reading
        case read(DocumentDiff)
        /// Over the server's size for a diff, in its words: the file is opened whole instead.
        case tooLarge(String)
        case failed(String)
    }

    /// A file's diff as held: the base it is against (nil for the last commit) and where its read stands.
    public struct Held: Equatable, Sendable {
        public let base: String?
        public let state: State

        public init(base: String?, state: State) {
            self.base = base
            self.state = state
        }
    }

    public let thread: String
    /// Each file asked, by its path under the workspace.
    public private(set) var files: [String: Held] = [:]

    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var closed = false
    /// Every answer that came, taken or dropped: what a test waits on.
    @ObservationIgnored package private(set) var heard = 0

    /// `reach` is the server as the signed-in person, nil while no one is.
    public init(thread: String, reach: @escaping @MainActor () -> SailClient?) {
        self.thread = thread
        self.reach = reach
    }

    /// Reads file `path`'s diff against `base` (a checkpoint's id; nil, the last commit): not again while that one is read or held, and
    /// in place of a read of it against another base, whose answer is dropped.
    public func read(_ path: String, base: String? = nil) {
        if let held = files[path], held.base == base {
            switch held.state {
            case .reading, .read, .tooLarge: return
            case .failed: break
            }
        }
        ask(path, base: base)
    }

    /// Reads file `path`'s diff again against the base it was asked against.
    public func readAgain(_ path: String) {
        guard let held = files[path], held.state != .reading else { return }
        ask(path, base: held.base)
    }

    /// Lets go of file `path`'s diff: its read, if under way, is cancelled and its answer dropped.
    public func letGo(_ path: String) {
        generations[path, default: 0] += 1
        tasks.removeValue(forKey: path)?.cancel()
        files[path] = nil
    }

    /// Ends every read: an answer that comes after is not taken.
    public func close() {
        closed = true
        for task in tasks.values { task.cancel() }
        tasks = [:]
    }

    private func ask(_ path: String, base: String?) {
        guard !closed else { return }
        generations[path, default: 0] += 1
        let generation = generations[path] ?? 0
        tasks.removeValue(forKey: path)?.cancel()
        guard let client = reach() else {
            files[path] = Held(base: base, state: .failed(SailError.signIn(.signedOut).description))
            return
        }
        files[path] = Held(base: base, state: .reading)
        let endpoint: Endpoint<DocumentDiff> = .documentDiff(thread: thread, path: path, base: base)
        tasks[path] = Task { @MainActor [weak self] in
            let result: Result<DocumentDiff, SailError>
            do throws(SailError) {
                result = .success(try await client.send(endpoint))
            } catch {
                result = .failure(error)
            }
            self?.answered(path, base: base, generation: generation, result)
        }
    }

    private func answered(_ path: String, base: String?, generation: Int, _ result: Result<DocumentDiff, SailError>) {
        heard += 1
        guard !closed, generations[path] == generation else { return }
        tasks[path] = nil
        switch result {
        case let .success(diff):
            files[path] = Held(base: base, state: .read(diff))
        case let .failure(error):
            let words = ChatWords.refusal(error) ?? error.description
            if case let .refused(refusal) = error, refusal.code == .known(.requestTooLarge) {
                files[path] = Held(base: base, state: .tooLarge(words))
            } else {
                files[path] = Held(base: base, state: .failed(words))
            }
        }
    }
}
