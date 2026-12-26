import Foundation
import Observation
import SailAPI
import SailDesign
import SailPanels
import SailSession

/// How a thread's `@` list finds the thread's files, given by the app's composition: the server's find (WIRE.md 4zr W5), the files of
/// thread `thread` whose paths hold every one of `words`, closest first, at most `limit`.
public struct ThreadFilesReach {
    public var find: @MainActor (_ thread: String, _ words: String, _ limit: Int) async throws(SailError) -> ThreadDocuments

    public init(find: @escaping @MainActor (String, String, Int) async throws(SailError) -> ThreadDocuments) {
        self.find = find
    }
}

/// The thread's files a composer's `@` list offers its owner (WIRE.md 4zg: a file is expanded only for the thread's owner, while its
/// computer runs). While the computer runs, what is typed after the `@` is found by the server a moment after the last key: each
/// change of the words cancels the wait and the find before it, and an answer to words no longer typed is dropped; a find that failed
/// is asked again at the next key or move of the computer, the words cut to the wire's longest. The list closed,
/// the composer gone or the computer stopped, the find is let go. Where it does not run, the list offers Start
/// (``ReferenceFiles/offered(facts:found:failed:)``), and finds by itself once the store says it runs.
@MainActor @Observable
final class ReferenceFilesJoin {
    /// The most files a find asks for: the list shows a few of them, narrowed as the words grow before the next find answers.
    static let cap = 20

    @ObservationIgnored private let thread: String
    @ObservationIgnored private let reach: ThreadFilesReach
    @ObservationIgnored private let facts: @MainActor () -> ThreadComputerFacts?
    @ObservationIgnored private let pause: @MainActor () async -> Void
    /// What is typed after the `@`, trimmed; nil while the list is closed.
    @ObservationIgnored private var typed: String?
    /// The words the newest find is for, nil where none is under way or answered.
    @ObservationIgnored private var asked: String?
    @ObservationIgnored private var finding: Task<Void, Never>?
    /// What the newest find found, nil until one did; and why the newest was refused.
    private var found: [ReferenceFile]?
    private var failed: String?

    /// `facts` is the thread's computer as its owner's pages say it, nil for anyone else (``SessionStore/computerFacts(of:)``);
    /// `pause` the wait after a key before the words are found.
    init(
        thread: String, reach: ThreadFilesReach, facts: @escaping @MainActor () -> ThreadComputerFacts?,
        pause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(Look.Timing.skeletonDelay)) }
    ) {
        self.thread = thread
        self.reach = reach
        self.facts = facts
        self.pause = pause
    }

    /// What the list offers of the files now.
    var offer: ReferenceFiles {
        ReferenceFiles.offered(facts: facts(), found: found, failed: failed)
    }

    /// Whether a find is under way or waiting out its pause.
    var finds: Bool {
        finding != nil
    }

    /// What is typed after the `@` changed; nil, the list closed or the composer went.
    func typing(_ words: String?) {
        typed = words.map { (said: String) -> String in ThreadDocuments.findable(said.trimmingCharacters(in: .whitespaces)) }
        settle()
    }

    /// The store's word of the thread's computer changed: the files are found or let go as it runs or not.
    func computerMoved(_: ChannelThread.Computer?) {
        settle()
    }

    private func settle() {
        guard let words = typed, !words.isEmpty, facts()?.state == .running else { return letGo() }
        guard words != asked else { return }
        find(words)
    }

    private func letGo() {
        finding?.cancel()
        (finding, asked, found, failed) = (nil, nil, nil, nil)
    }

    private func find(_ words: String) {
        finding?.cancel()
        asked = words
        let reach = reach, thread = thread, pause = pause
        finding = Task { [weak self] in
            await pause()
            guard !Task.isCancelled else { return }
            let result: Result<ThreadDocuments, SailError>
            do throws(SailError) {
                result = .success(try await reach.find(thread, words, Self.cap))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.asked == words else { return }
            self.finding = nil
            switch result {
            case let .success(answer):
                self.found = answer.documents.compactMap(ReferenceFile.init(document:))
                self.failed = nil
            case let .failure(error):
                self.failed = ThreadFilesVisit.words(failing: error)
                self.asked = nil
            }
        }
    }
}
