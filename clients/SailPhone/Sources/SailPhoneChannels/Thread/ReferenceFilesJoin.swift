import Observation
import SailAPI
import SailPanels
import SailSession

/// How a thread's `@` list reaches the thread's files, given by the app's composition (its one visit to each thread's files, shared
/// with the computer's pages): a visit held open for the list, and let go.
public struct ThreadFilesReach {
    public var hold: @MainActor (_ thread: String) -> any ReferenceFilesVisit
    public var letGo: @MainActor (_ thread: String) -> Void

    public init(hold: @escaping @MainActor (String) -> any ReferenceFilesVisit, letGo: @escaping @MainActor (String) -> Void) {
        self.hold = hold
        self.letGo = letGo
    }
}

/// The thread's files a composer's `@` list offers its owner (WIRE.md 4zg: a file is expanded only for the thread's owner, while its
/// computer runs). While the computer runs, its files are held open only while the list is open with words typed, and found for
/// them once its connection is open: each change of the words cancels the find before it, and a find the connection cut off is asked
/// again as it opens.
/// The list closed, the composer gone or the computer stopped, the files are let go. Where it does not run, the list offers Start
/// (``ReferenceFiles/offered(facts:connection:found:)``), and fills by itself once the store says it runs.
@MainActor @Observable
final class ReferenceFilesJoin {
    /// The most files a find asks for: the list shows a few of them, narrowed as the words grow before the next find answers.
    static let cap = 20

    @ObservationIgnored private let thread: String
    @ObservationIgnored private let reach: ThreadFilesReach
    @ObservationIgnored private let facts: @MainActor () -> ThreadComputerFacts?
    /// What is typed after the `@`, trimmed; nil while the list is closed.
    @ObservationIgnored private var typed: String?
    /// The words the newest find is for, nil where none is under way or answered for the visit as it is.
    @ObservationIgnored private var asked: String?
    @ObservationIgnored private var finding: Task<Void, Never>?
    /// How many times a visit was held: the connection of the one held now is the one followed.
    @ObservationIgnored private var holding = 0
    private var visit: (any ReferenceFilesVisit)?
    /// What the newest find over an open connection found; nil until one did.
    private var found: [ReferenceFile]?

    /// `facts` is the thread's computer as its owner's pages say it, nil for anyone else (``SessionStore/computerFacts(of:)``).
    init(thread: String, reach: ThreadFilesReach, facts: @escaping @MainActor () -> ThreadComputerFacts?) {
        self.thread = thread
        self.reach = reach
        self.facts = facts
    }

    /// What the list offers of the files now.
    var offer: ReferenceFiles {
        ReferenceFiles.offered(facts: facts(), connection: visit?.connection, found: found)
    }

    /// Whether a visit is held for the list.
    var holds: Bool {
        visit != nil
    }

    /// What is typed after the `@` changed; nil, the list closed or the composer went.
    func typing(_ words: String?) {
        typed = words?.trimmingCharacters(in: .whitespaces)
        settle()
    }

    /// The store's word of the thread's computer changed: told to the visit held, which opens again a connection the stop ended,
    /// and the files held or let go as it runs or not.
    func computerMoved(_ computer: ChannelThread.Computer?) {
        visit?.told(computer)
        settle()
    }

    private func settle() {
        guard let words = typed, !words.isEmpty, facts()?.state == .running else { return letGo() }
        let held = visit ?? hold()
        // Nothing is found while the connection is not open: the words are found as it opens.
        guard words != asked, held.connection == .open else { return }
        find(words, in: held)
    }

    private func hold() -> any ReferenceFilesVisit {
        let held = reach.hold(thread)
        visit = held
        holding += 1
        watch()
        return held
    }

    private func letGo() {
        finding?.cancel()
        (finding, asked, found) = (nil, nil, nil)
        guard visit != nil else { return }
        visit = nil
        reach.letGo(thread)
    }

    private func find(_ words: String, in held: any ReferenceFilesVisit) {
        finding?.cancel()
        asked = words
        finding = Task { [weak self] in
            let hits = await held.findReferences(words, cap: Self.cap)
            guard !Task.isCancelled, let self, self.visit === held, self.asked == words else { return }
            // Cut off as the connection dropped: found again as it opens.
            guard held.connection == .open else {
                self.asked = nil
                return
            }
            self.found = hits
        }
    }

    /// Follows the held visit's connection: as it opens, what is typed is found again. A word of a visit let go since is not heard.
    private func watch() {
        guard let held = visit else { return }
        let round = holding
        withObservationTracking {
            _ = held.connection
        } onChange: {
            Task { @MainActor [weak self] in self?.connectionMoved(round) }
        }
    }

    private func connectionMoved(_ round: Int) {
        guard round == holding, visit != nil else { return }
        watch()
        settle()
    }
}
