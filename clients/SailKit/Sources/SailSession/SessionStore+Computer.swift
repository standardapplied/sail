import Foundation
import SailAPI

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

    /// A `computer.changed`, told alone (WIRE.md section 4i): the computer of the thread it names, in each piece that holds that thread
    /// (a list's row, the open thread, the board's card) and is not newer, the open thread's but where a start's answer above it placed
    /// its computer. One of a thread held nowhere makes no row.
    func apply(computer change: Change) throws(SailError) -> Changed {
        let told = try change.object(ChannelThread.Computer.self)
        guard let id = change.threadID, let channel = change.channelID else { return [] }
        var changed: Changed = []
        if let list = threads[channel], list.contains(where: { $0.id == id }), fresh(&listsAt[channel], change.id, .list(id)) {
            threads[channel] = list.map { $0.id == id ? $0.computed(told) : $0 }
            changed.insert(.threads)
        }
        if openThread == id, fresh(&threadAt, change.id, .thread(id)), !answered(.computer(id), after: change.id) {
            thread = thread?.computed(told)
            readWhy()
            changed.insert(.thread)
        }
        if var board, board.channel == channel, let held = board.threads.first(where: { $0.id == id }), fresh(&board.at, change.id, .card(id)) {
            board.place(held.computed(told))
            self.board = board
            changed.insert(.board)
        }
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

    /// The computer a start's answer at `cursor` tells, in thread `id` while it is open, as its object: but where a newer piece of it,
    /// or the thread a newer answer placed, holds it.
    private func place(_ computer: ChannelThread.Computer, of id: String, at cursor: Cursor) {
        guard openThread == id, !answered(.thread(id), after: cursor), fresh(&threadAt, cursor, .computer(id), answer: true) else { return }
        thread = thread?.computed(computer)
        readWhy()
    }
}
