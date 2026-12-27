import SailAPI
import SailChat
import SailDesign

/// A write to a thread's task the person asked for, kept until the server answers it, or, failed, until the person asks it again, asks
/// another of the same task, or lets it go. One that failed in words made nothing (``SailError/tookNothing``); any other failure may
/// follow a write the server did (`mayBeTaken`), and what the task now is reaches the app as any change does. The store never sends
/// one again by itself: it is sent again only when the person asks, as it was, and a claim under the client id it was first sent
/// under, which the server answers with the same claim while it holds; a refusal of that send says only that it made nothing, but for
/// a claim's conflict, which the server finds only after finding no claim of the person's under that client id. A person's claim is
/// theirs, by who they are, until they move it on, give it back or the accountable person takes it: the app holds no token for it,
/// and there is nothing to renew.
public struct TaskWrite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Puts the thread on the board, or changes its task: its stage, who is accountable, whom it waits on, what it waits for.
        case change(TaskChange)
        /// Takes it off the board.
        case takeOff
        /// Claims it, or takes it over from its claimant, under the client id the server knows the claim by.
        case claim(ClientID, takeOver: Bool)
        /// Gives the person's claim back.
        case release
    }

    public let thread: String
    public let kind: Kind
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

extension SessionStore {
    /// Puts thread `id` on its channel's board, or changes its task, as `change` asks. Nothing is sent while another write of the task
    /// is on its way, or unless the store ``asks``; this one and each below.
    public func change(task id: String, _ change: TaskChange) {
        write(.change(change), on: id)
    }

    /// Takes thread `id`'s task off its board.
    public func takeOff(task id: String) {
        write(.takeOff, on: id)
    }

    /// Claims thread `id`'s task: under the client id of a claim of it that failed, which the server may hold, else a new one.
    public func claim(task id: String) {
        write(.claim(claimID(of: id), takeOver: false), on: id)
    }

    /// Takes thread `id`'s task over from its claimant, as its accountable person, under a client id as ``claim(task:)`` names it.
    public func takeOver(task id: String) {
        write(.claim(claimID(of: id), takeOver: true), on: id)
    }

    /// Gives back the person's claim on thread `id`'s task.
    public func release(task id: String) {
        write(.release, on: id)
    }

    /// What `offer` asks of thread `id`'s task, sent as the store sends a write of a task: the Mac's menus and the phone's task sheet
    /// alike.
    public func act(_ offer: TaskOffer, on id: String) {
        switch offer {
        case .claim: claim(task: id)
        case .release: release(task: id)
        case .takeOver: takeOver(task: id)
        case .takeOff: takeOff(task: id)
        case .addToBoard, .moveToReview, .moveToDone, .sendBack, .reopen, .drop:
            if let asked = offer.change { change(task: id, asked) }
        }
    }

    /// Sends again, as it was, the write of thread `id`'s task that failed.
    public func retry(task id: String) {
        guard asks, var again = taskWrites[id], again.failed != nil else { return }
        again.failed = nil
        send(again)
    }

    /// Lets go of the write of thread `id`'s task that failed: nothing more is sent for it.
    public func discard(task id: String) {
        guard taskWrites[id]?.failed != nil else { return }
        taskWrites[id] = nil
        onChange(Self.tasks)
    }

    /// Where the write of thread `id`'s task stands; nil when none is under way or failed.
    public func outcome(ofTask id: String) -> CommandOutcome? {
        guard let write = taskWrites[id] else { return nil }
        guard let error = write.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return write.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// What a write of a task touches: the board, a list's row, the open thread.
    static let tasks: Changed = [.board, .threads, .thread]

    /// The client id of the failed claim of thread `id`'s task, or a new one.
    private func claimID(of id: String) -> ClientID {
        if case let .claim(clientID, _)? = taskWrites[id]?.kind { clientID } else { ClientID() }
    }

    private func write(_ kind: TaskWrite.Kind, on id: String) {
        guard asks, taskWrites[id].map({ $0.failed != nil }) ?? true else { return }
        send(TaskWrite(thread: id, kind: kind))
    }

    private func send(_ write: TaskWrite) {
        let id = write.thread
        taskWrites[id] = write
        onChange(Self.tasks)
        spawn { [self] in
            do throws(SailError) {
                let (thread, at) = try await answered(try Self.endpoint(of: write.kind, on: id))
                taskWrites[id] = nil
                place(thread, at: at, answer: true)
                onChange(.held)
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = taskWrites[id] else { return }
                let claiming = if case .claim = write.kind { true } else { false }
                failing.failed = error
                failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken && !(claiming && error.settlesARetry) : true
                taskWrites[id] = failing
                onChange(Self.tasks)
            }
        }
    }

    /// The request of the write `kind` of thread `id`'s task: each answers the thread.
    private static func endpoint(of kind: TaskWrite.Kind, on id: String) throws(SailError) -> Endpoint<ChannelThread> {
        switch kind {
        case let .change(change): try .changeTask(id, change)
        case .takeOff: .removeTask(id)
        case let .claim(clientID, takeOver): try .claimTask(id, clientID: clientID, takeOver: takeOver)
        case .release: try .releaseClaim(id)
        }
    }
}
