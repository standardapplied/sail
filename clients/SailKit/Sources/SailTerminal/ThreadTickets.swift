import Foundation
import SailAPI
import Synchronization

/// A thread's tickets, asked by the thread alone as the person who opened what asks them, never by a project or a workspace: its
/// Terminal's (a reconnect's to the session it holds, a new one's when it opens again) and its Files' (a files connection's, each
/// upload's and each download's). The first, the one the Terminal or the Files opened on, is handed to the first ask of its kind;
/// every other is asked only once the thread's computer runs (``ComputerWatch``): a terminal ticket starts a stopped computer, which
/// only a person's press may, and a files ticket is refused on one, so neither is asked of a computer that does not run. A files
/// ticket answered for another place than the one asked (the thread's computer made again since) is refused here, so a files
/// panel never reads another workspace under the one it shows.
public final class ThreadTickets: TicketSource {
    public let thread: String
    public let handle: String
    private let current: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    private let first: Mutex<(files: Bool, ticket: TerminalTicket)?>
    /// The watch of the thread's computer its asks wait on: the thread's one, which every place showing the thread tells, so a
    /// wait under way wakes whichever place the store's word reaches.
    private let watch: ComputerWatch

    /// `first` is the ticket the Terminal or the Files opened on, handed to the first ask of its kind (`files` or a terminal's).
    public init(
        thread: String, handle: String, first: TerminalTicket, files: Bool, watch: ComputerWatch,
        current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) {
        self.thread = thread
        self.handle = handle
        self.first = Mutex((files, first))
        self.watch = watch
        self.current = current
    }

    public func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        if let first = first.withLock({ held -> TerminalTicket? in
            guard let kept = held, kept.files == request.isFiles else { return nil }
            held = nil
            return kept.ticket
        }) { return first }
        guard let signedIn = await current() else { throw .signIn(.signedOut) }
        guard signedIn.handle == handle else { throw .signIn(.another(owner: handle, signedIn: signedIn.handle)) }
        try await watch.runs(thread, client: signedIn.client)
        switch request {
        case let .attach(session): return try await signedIn.client.send(try .threadTerminalTicket(thread, session: session)).terminal
        case .open: return try await signedIn.client.send(try .threadTerminalTicket(thread, open: true)).terminal
        case let .files(project, workspace):
            let answer = try await signedIn.client.send(.threadFilesTicket(thread))
            guard answer.place == ThreadPlace(project: project, workspace: workspace) else { throw .refused(Self.moved) }
            return answer.terminal
        }
    }

    /// Why a files ticket answered for another place is not used.
    public static let moved = Refusal(code: .known(.conflict), message: "This thread’s computer is another one now: open its Files again.")
}

extension TicketRequest {
    /// Whether it asks for a workspace's files, not a terminal.
    var isFiles: Bool {
        if case .files = self { true } else { false }
    }
}

/// A thread's computer as the store last told it, which its terminal's reconnects and its files' tickets wait on: a ticket is asked
/// only once the computer runs, never by itself on a stopped one (an idle stop, a wake after one) nor into a start under way, which
/// the server refuses. What it asks is counted (WIRE.md section 4e, "a reconnect asks one more"): a reconnect while the computer is
/// held running and the store's stream has been live with no gap, and the Mac has not woken or reached its network again since the
/// computer was last read, asks its ticket alone, the store's word being the server's as it stands; after a gap or a wake that word
/// may be stale (a stop told while the Mac slept, not heard yet), so the thread is read first (`GET …/computer`, which starts
/// nothing), and the reconnect asks two. A running told since a wait began is newer than what the wait saw and is taken as it is.
/// A wait ends only on a computer told running since later than what was seen, so it never asks again for the same word: it waits
/// on the stream, never on a clock. A thread has one watch, shared by everything of the thread that asks (its terminals, the app's
/// one pane of each of its sessions), told by whoever holds the store.
@MainActor
public final class ComputerWatch {
    private var held: ChannelThread.Computer?
    private var waiting: [Int: (after: Date?, resume: CheckedContinuation<Void, Never>)] = [:] {
        didSet { if waiting.isEmpty != oldValue.isEmpty { onWaits() } }
    }

    /// An ask began waiting for the computer to run, or none waits any more (``waits``): what asked can say why it waits.
    public var onWaits: @MainActor () -> Void = {}
    private var made = 0
    /// Whether the store's stream is live now with no gap, and holds the thread at a cursor.
    private let current: @MainActor () -> Bool
    /// How many times the Mac woke or reached its network again, and how many of those a read of the computer begun after them
    /// has answered: a wake while a read is in flight is not answered by it.
    private var wakes = 0, readThrough = 0

    public init(current: @escaping @MainActor () -> Bool) {
        self.current = current
    }

    /// Whether an ask waits for the computer to run.
    public var waits: Bool {
        !waiting.isEmpty
    }

    /// The store tells the thread's computer as it holds it now; nil, it holds none. Answers whether it is newly running with no
    /// ask waiting for it: one that waited asks its ticket now, so a ring of the session as well would only have a failure of that
    /// ticket ask again at once, outside the session's waits.
    @discardableResult
    public func tell(_ computer: ChannelThread.Computer?) -> Bool {
        let was = held
        held = computer
        var resumed = false
        for (id, wait) in waiting where Self.runs(computer, after: wait.after) {
            waiting[id] = nil
            wait.resume.resume()
            resumed = true
        }
        return !resumed && computer?.state == .known(.running) && (was?.state != .known(.running) || was?.since != computer?.since)
    }

    /// The Mac woke or reaches its network again: the next ask reads the computer before it trusts the store's word.
    public func reached() {
        wakes += 1
    }

    /// The thread's computer as the store last told it.
    public var told: ChannelThread.Computer? {
        held
    }

    /// Whether the store last told it running.
    public var running: Bool {
        held?.state == .known(.running)
    }

    /// Returns once thread `id`'s computer runs, as the store's live word, `client`'s read or the store's telling says; thrown, the
    /// read's failure (the asker tries again as its waits say) or that the wait was let go. Where the store has told it nothing of
    /// the computer (a thread it does not hold), the computer is read once before any wait, so an ask never waits in silence on a
    /// word that may never come.
    public func runs(_ id: String, client: SailClient) async throws(SailError) {
        var told = false
        while true {
            guard !Task.isCancelled else { throw .unsendable("The thread let go of its computer.") }
            let known = held
            var after = known?.since
            let unknown = known == nil && !told
            if known?.state == .known(.running) || unknown {
                if !unknown, told || wakes == readThrough && current() { return }
                let seen = wakes
                let read: ThreadComputer?
                do throws(SailError) {
                    read = try await client.send(.threadComputer(id))
                } catch let .refused(refusal) where refusal.code == .known(.conflict) {
                    read = nil
                }
                readThrough = max(readThrough, seen)
                if read?.state == .known(.running) { return }
                after = read?.since ?? known?.since
            }
            await wait(after: after)
            told = true
        }
    }

    /// Waits until the computer is told running since later than `after`; at once when it is so already.
    private func wait(after: Date?) async {
        guard !Self.runs(held, after: after) else { return }
        made += 1
        let id = made
        await withTaskCancellationHandler {
            await withCheckedContinuation { resume in
                if Task.isCancelled { resume.resume() } else { waiting[id] = (after, resume) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.letGo(id) }
        }
    }

    private func letGo(_ id: Int) {
        waiting.removeValue(forKey: id)?.resume.resume()
    }

    private static func runs(_ computer: ChannelThread.Computer?, after: Date?) -> Bool {
        guard let computer, computer.state == .known(.running) else { return false }
        guard let after else { return true }
        return computer.since.map { $0 > after } ?? false
    }
}
