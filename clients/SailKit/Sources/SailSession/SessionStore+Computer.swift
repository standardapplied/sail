import Foundation
import SailAPI
import SailChat

/// A start of a thread's computer its owner asked for (Start Computer, and Try Again after a failure), kept until the server answers
/// it, or, failed, until the person asks it again. One that failed in words made nothing (``SailError/tookNothing``); any other failure
/// may follow a start the server began (`mayBeTaken`), and what the computer now is reaches the app as any change does. The start names
/// nothing and the thread names what it makes, so asked again it makes nothing twice: the store never sends one again by itself, and
/// the person's next press is a start of its own. Its failure is said only while the thread's computer is as it was when it was sent
/// (`on`): one that moved since says more than the failure did.
public struct ComputerStart: Equatable, Sendable {
    public let thread: String
    let on: ChannelThread.Computer?
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

/// A stop or a delete of a thread's computer its owner asked for (V8 rule 16), kept until the server answers it and then until the
/// thread is told its computer after that answer (`computer.changed`, which the server sends once the stop or delete is done, or
/// with the computer as it was when it could not be), or, failed, until the person asks it again or lets it go. A stop answered with
/// the computer stopped already was nothing to do. A failure in words did nothing (``SailError/tookNothing``); any other may follow
/// one the server began (`mayBeTaken`). Neither names anything a retry would make twice: a stop of a stopped computer stops nothing,
/// and a delete sends the word of the look its owner confirmed, which a computer started since, or holding something else since,
/// refuses.
public struct ComputerEnd: Equatable, Sendable {
    public enum Verb: Equatable, Sendable {
        case stop
        /// A delete, with the word of the look at what the computer holds its owner confirmed losing.
        case delete(confirm: String)
    }

    public let thread: String
    public let verb: Verb
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
    /// The cursor its answer was true at, once answered: the thread's computer told above it ends it.
    var answeredAt: Cursor?
    /// The newest cursor the thread's computer was told at before its answer came, which may already be what it waits for.
    var heard: Cursor?

    /// This stop or delete once everything was read again at `cursor`: done when it was answered below it, the reads saying the
    /// computer as it is; else kept, one not answered yet as told at that read, so its answer ends it should it come from below it.
    func readAgain(at cursor: Cursor) -> ComputerEnd? {
        guard let answeredAt else {
            var told = self
            told.heard = max(heard ?? cursor, cursor)
            return told
        }
        return answeredAt >= cursor ? self : nil
    }
}

/// A look at what deleting a thread's stopped computer would lose, its owner's, asked when they choose Delete Computer and shown
/// until they confirm or cancel: under way, what it found, or why it failed. One asked again answers for itself alone.
public struct ComputerLook: Equatable, Sendable {
    public let thread: String
    let asked: Int
    public internal(set) var holdings: ComputerHoldings?
    public internal(set) var failed: SailError?
}

/// Why a stop or delete of a thread's computer its owner asked did nothing (WIRE.md 4m, B3: the owner's read of the computer says the
/// last such end, `ended`, until the computer next moves): read once, as that end came back with the computer as it was, and said
/// while the computer stands as it did then, its state entered at `since`. No reason while it is read, or where the read gave none.
struct EndedWhy: Equatable, Sendable {
    let thread: String
    let state: Open<ChannelThread.Computer.State>
    let since: Date?
    var reason: String?

    /// Whether it is said of thread `id`'s computer as it stands now: the same state, entered at the same moment.
    func holds(for id: String, _ computer: ChannelThread.Computer) -> Bool {
        thread == id && state == computer.state && since == computer.since
    }
}

extension SessionStore {
    /// Starts thread `id`'s computer: makes it from its channel's template, or starts it. Nothing is sent while a start of it is on its
    /// way, or unless the store ``asks``. Its answer places the computer in the open thread, at the answer's `Seq`, as a command's answer
    /// places what it carries (the class's rule).
    public func startComputer(thread id: String) {
        guard asks, computerStarts[id].map({ $0.failed != nil }) ?? true else { return }
        computerStarts[id] = ComputerStart(thread: id, on: thread?.id == id ? thread?.computer : nil)
        onChange(.thread)
        spawn { [self] in
            do throws(SailError) {
                let (started, at) = try await answered(.startComputer(id))
                computerStarts[id] = nil
                place(started.computer, of: id, at: at)
                onChange(.held)
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = computerStarts[id] else { return }
                failing.failed = error
                failing.mayBeTaken = !error.tookNothing
                computerStarts[id] = failing
                onChange(.thread)
            }
        }
    }

    /// Stops thread `id`'s running computer, off the request: nothing is sent while a stop or delete of it is on its way, or unless
    /// the store ``asks``.
    public func stopComputer(thread id: String) {
        end(ComputerEnd(thread: id, verb: .stop))
    }

    /// Deletes thread `id`'s stopped computer, off the request, its owner having confirmed losing what the look whose word is
    /// `confirm` found; that thread's look is let go once it is sent, a look at another thread's computer kept.
    public func deleteComputer(thread id: String, confirm: String) {
        end(ComputerEnd(thread: id, verb: .delete(confirm: confirm)))
    }

    /// Sends again, as it was, the stop or delete of thread `id`'s computer that failed: a delete with the word its owner confirmed.
    public func retry(computerEnd id: String) {
        guard asks, let failed = computerEnds[id], failed.failed != nil else { return }
        end(ComputerEnd(thread: id, verb: failed.verb))
    }

    /// Lets go of the stop or delete of thread `id`'s computer that failed: nothing more is sent for it.
    public func discard(computerEnd id: String) {
        guard computerEnds[id]?.failed != nil else { return }
        computerEnds[id] = nil
        onChange(.thread)
    }

    /// Where the stop or delete of thread `id`'s computer stands: under way until the thread is told its computer after the answer;
    /// nil when none is asked or failed.
    public func outcome(ofComputerEnd id: String) -> CommandOutcome? {
        guard let end = computerEnds[id] else { return nil }
        guard let error = end.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return end.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// Looks at what deleting thread `id`'s stopped computer would lose, for its owner to confirm: a look asked before is let go, and
    /// its answer, should it come, said nowhere.
    public func lookAtComputer(thread id: String) {
        guard asks else { return }
        lookAsked += 1
        let asked = lookAsked
        computerLook = ComputerLook(thread: id, asked: asked)
        onChange(.thread)
        spawn { [self] in
            do throws(SailError) {
                let (holdings, _) = try await answered(.computerHoldings(id))
                guard computerLook?.asked == asked else { return }
                computerLook?.holdings = holdings
            } catch {
                guard !Task.isCancelled, !ends(error), computerLook?.asked == asked else { return }
                computerLook?.failed = error
            }
            onChange(.thread)
        }
    }

    /// The look at what a thread's computer holds let go: its owner cancelled, or confirmed.
    public func endLook() {
        guard computerLook != nil else { return }
        computerLook = nil
        onChange(.thread)
    }

    private func end(_ asked: ComputerEnd) {
        let id = asked.thread
        guard asks, computerEnds[id].map({ $0.failed != nil }) ?? true else { return }
        computerEnds[id] = asked
        if whyEnded?.thread == id { whyEnded = nil }
        if case .delete = asked.verb, computerLook?.thread == id { computerLook = nil }
        onChange(.thread)
        spawn { [self] in
            do throws(SailError) {
                let endpoint: Endpoint<ComputerAnswer> = switch asked.verb {
                case .stop: .stopComputer(id)
                case let .delete(confirm): try .deleteComputer(id, confirm: confirm)
                }
                let (answer, at) = try await answered(endpoint)
                place(answer.computer, of: id, at: at)
                if var end = computerEnds[id], end.failed == nil {
                    let done = asked.verb == .stop && answer.computer.state != .known(.running)
                    if done || end.heard.map({ $0 > at }) == true {
                        computerEnds[id] = nil
                        if !done, let held = self.thread, held.id == id { readWhyEnded(asked.verb, of: held.computer) }
                    } else {
                        end.answeredAt = at
                        computerEnds[id] = end
                    }
                }
                onChange(.held)
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = computerEnds[id] else { return }
                failing.failed = error
                failing.mayBeTaken = !error.tookNothing
                computerEnds[id] = failing
                onChange(.thread)
            }
        }
    }

    /// A `computer.changed`, told alone (WIRE.md section 4i), always said as ``SessionStore/Changed/computers``: the computer of the
    /// thread it names, in each piece that holds that thread (a list's row, the open thread, the board's card) and is not newer, the open thread's but where a start's answer above it placed
    /// its computer. One of a thread held nowhere makes no row. It ends a stop or delete of that computer answered below it, and is
    /// kept, until that answer comes, for one not answered yet.
    func apply(computer change: Change) throws(SailError) -> Changed {
        let told = try change.object(ChannelThread.Computer.self)
        guard let id = change.threadID, let channel = change.channelID else { return [] }
        var changed: Changed = .computers
        var ended: ComputerEnd.Verb?
        if var end = computerEnds[id], end.failed == nil {
            if let at = end.answeredAt {
                if change.id > at {
                    computerEnds[id] = nil
                    ended = end.verb
                    changed.insert(.thread)
                }
            } else {
                end.heard = max(end.heard ?? change.id, change.id)
                computerEnds[id] = end
            }
        }
        if let list = threads[channel], list.contains(where: { $0.id == id }), fresh(&listsAt[channel], change.id, .list(id)) {
            threads[channel] = list.map { $0.id == id ? $0.computed(told) : $0 }
            changed.insert(.threads)
        }
        if alter(child: id, at: change.id, { $0.computed(told) }) { changed.insert(.children) }
        if openThread == id, fresh(&threadAt, change.id, .thread(id)), !answered(.computer(id), after: change.id) {
            thread = thread?.computed(told)
            readWhy()
            changed.insert(.thread)
        }
        if let ended, openThread == id { readWhyEnded(ended, of: told) }
        if var board, board.scope.covers(channel), let held = board.threads.first(where: { $0.id == id }), fresh(&board.at, change.id, .card(id)) {
            board.place(held.computed(told))
            self.board = board
            changed.insert(.board)
        }
        let running = runningThreads
        computeRunning(told, of: id, at: change.id)
        if runningThreads != running { changed.insert(.running) }
        return changed
    }

    /// `thread`, read or told at `cursor`, keeping the open thread's computer that a start's answer above that cursor placed, which it
    /// does not show yet.
    func keepingStart(_ thread: ChannelThread, below cursor: Cursor) -> ChannelThread {
        guard answered(.computer(thread.id), after: cursor), let held = self.thread, held.id == thread.id else { return thread }
        return thread.computed(held.computer)
    }

    /// Why the open thread's computer failed, read once for that failure while its owner holds it failed (`GET …/computer`, which only
    /// its owner may read): a read that fails is unsaid and not asked again; a later failure, which enters `failed` anew, is read
    /// again, as it is once the thread is opened again. Never polled, never for anyone else, and let go once the computer is no
    /// longer failed.
    func readWhy() {
        guard let thread, thread.id == openThread, threadAt != nil else { return }
        let id = thread.id, since = thread.computer.since
        guard thread.owner == me?.person.id, thread.computer.state == .known(.failed) else {
            if whyFailed?.thread == id { whyFailed = nil }
            return
        }
        guard whyFailed.map({ $0.thread != id || $0.since != since }) ?? true else { return }
        whyFailed = (id, since, nil)
        fetch(
            .computer(id), failure: { _ in }, { [client] () async throws(SailError) in try await client.read(.threadComputer(id)) },
            still: { [self] in whyFailed?.thread == id && whyFailed?.since == since }
        ) { [self] computer, _ in
            whyFailed = (id, since, computer.reason)
        }
    }

    /// Why the owner's stop or delete (`verb`) of the open thread's computer did nothing, read once as that end is done with the
    /// computer, as `computer` tells it, unmoved by it (still running after a stop, still there after a delete): the owner's read of
    /// the computer (`GET …/computer`, its `ended`), which only they may make, said while it stands so. Never polled; quiet if the read
    /// fails; nothing is read for an end that did what it was asked.
    func readWhyEnded(_ verb: ComputerEnd.Verb, of computer: ChannelThread.Computer) {
        guard let thread, thread.id == openThread, thread.owner == me?.person.id else { return }
        let unmoved = switch verb {
        case .stop: computer.state == .known(.running)
        case .delete: computer.state != .known(.none)
        }
        guard unmoved else { return }
        let id = thread.id
        let asked = EndedWhy(thread: id, state: computer.state, since: computer.since)
        whyEnded = asked
        fetch(
            .computer(id), failure: { _ in }, { [client] () async throws(SailError) in try await client.read(.threadComputer(id)) },
            still: { [self] in whyEnded == asked }
        ) { [self] read, _ in
            whyEnded?.reason = read.ended?.reason
        }
    }

    /// The computer a start's answer at `cursor` tells, in thread `id` while it is open, as its object: but where a newer piece of it,
    /// or the thread a newer answer placed, holds it.
    private func place(_ computer: ChannelThread.Computer, of id: String, at cursor: Cursor) {
        guard openThread == id, !answered(.thread(id), after: cursor), fresh(&threadAt, cursor, .computer(id), answer: true) else { return }
        thread = thread?.computed(computer)
        readWhy()
    }
}
