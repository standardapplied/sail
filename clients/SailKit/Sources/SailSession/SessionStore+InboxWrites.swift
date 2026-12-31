import SailAPI
import SailChat

/// A write to an inbox item the person asked for, kept until the server answers it, or, failed, until the person asks it again, asks
/// another of the same item, or lets it go, or its item leaves the inbox held. One that failed in words made nothing (``SailError/tookNothing``); any other failure may
/// follow a write the server did (`mayBeTaken`), and what the item now is reaches the app as any change does. The store never sends one
/// again by itself: it is sent again only when the person asks, as it was, which the server takes as the same: a snooze it already has
/// writes nothing, a `:done` on an already-done item answers it as it is, one refused as not found is taken as done, and a reopen of
/// an open item answers it as it is.
///
/// An answer or a resume settles what the item asks: the item stays where it is while it is on its way, and once the server takes it
/// (`taken`) until the server's own event takes the item out (`inbox.removed`), the write held so nothing more is sent for it.
public struct InboxWrite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Puts the item away until an instant or the next reply in its thread.
        case snooze(InboxItem.Until)
        /// Takes it out of the inbox, into the items done.
        case done
        /// Puts a done item back in the inbox, open.
        case reopen
        /// Answers the agent's ask the item is for (`ask`, a message of `thread`) with `answer`, from the inbox. Sent again after a
        /// failure under the same `clientID`, which the server takes as the same answer.
        case answer(ChatAnswer, ask: String, thread: String, clientID: ClientID)
        /// Resumes the company agent an `agent_paused` item is about, its `routine`.
        case resume(routine: String)
    }

    public let item: String
    public let kind: Kind
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
    /// The server took it: the item waits for its own end, and nothing more is sent for it.
    public internal(set) var taken = false

    /// It waits on nothing more from the server: taken, or failed.
    var settled: Bool {
        taken || failed != nil
    }
}

extension SessionStore {
    /// Snoozes inbox item `id` until `until`. Nothing is sent while another write of the item is on its way, or unless the store
    /// ``asks``.
    public func snooze(item id: String, until: InboxItem.Until) {
        write(.snooze(until), on: id)
    }

    /// Marks inbox item `id` done: it leaves the inbox, and nothing else changes. The server refuses an agent's question or approval
    /// (``InboxKind/canBeMarkedDone``), which is said in its words as any refusal is. Nothing is sent while another write of the item is
    /// on its way, or unless the store ``asks``.
    public func done(item id: String) {
        write(.done, on: id)
    }

    /// Puts done item `id` back in the inbox, open. The server refuses one snoozed, or whose cause has ended (`409`), said in its words
    /// as any refusal is. Nothing is sent while another write of the item is on its way, or unless the store ``asks``.
    public func reopen(item id: String) {
        write(.reopen, on: id)
    }

    /// Answers the agent's ask that inbox item `id` is for, from the inbox, with no thread open, as the ask's card in its thread does
    /// (the same request): the item stays, nothing more offered on it, until the server's `inbox.removed` takes it out; a refusal is
    /// said on it. Nothing is sent while another write of the item is on its way or taken, unless the store ``asks``, or for an item the
    /// open inbox does not hold or that holds no ask (a mention). Whether it was sent; `ended` is told, once, what the server made
    /// of it: nil where it took it, else why not, the item gone by then or not.
    @discardableResult
    public func answer(item id: String, with answer: ChatAnswer, ended: (@MainActor (SailError?) -> Void)? = nil) -> Bool {
        guard let item = inbox?.items.first(where: { $0.id == id }), let ask = item.message, item.kind == .known(.ask) || item.kind == .known(.approval) else { return false }
        // The same answer asked again after a failure is the same request: sent under the client id it was, as the thread's card does.
        let clientID: ClientID = if case let .answer(failed, _, _, earlier)? = inboxWrites[id]?.kind, failed == answer { earlier } else { ClientID() }
        guard write(.answer(answer, ask: ask, thread: item.threadID, clientID: clientID), on: id) else { return false }
        inboxAnswered[id] = ended
        return true
    }

    /// Resumes the company agent `agent_paused` item `id` is about: the item stays, nothing more offered on it, until the server's
    /// `inbox.removed` takes it out; a refusal (only its owner or an admin may) is said on it. Nothing is sent while another write of
    /// the item is on its way or taken, unless the store ``asks``, or for an item that names no paused agent.
    public func resume(item id: String) {
        guard let routine = inbox?.items.first(where: { $0.id == id })?.paused?.routineID else { return }
        write(.resume(routine: routine), on: id)
    }

    /// Sends again, as it was, the write of inbox item `id` that failed.
    public func retry(item id: String) {
        guard asks, var again = inboxWrites[id], again.failed != nil else { return }
        again.failed = nil
        send(again)
    }

    /// Lets go of the write of inbox item `id` that failed: nothing more is sent for it.
    public func discard(item id: String) {
        guard inboxWrites[id]?.failed != nil else { return }
        inboxWrites[id] = nil
        onChange(.inbox)
    }

    /// Where the write of inbox item `id` stands; nil when none is under way or failed.
    public func outcome(ofItem id: String) -> CommandOutcome? {
        guard let write = inboxWrites[id] else { return nil }
        guard let error = write.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return write.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    @discardableResult
    private func write(_ kind: InboxWrite.Kind, on id: String) -> Bool {
        guard asks, inboxWrites[id].map({ $0.failed != nil }) ?? true else { return false }
        send(InboxWrite(item: id, kind: kind))
        return true
    }

    /// Sends `write`; its answer places what it tells in the open inbox, and the count of open items it carries, as a command's answer
    /// does (the class's rule).
    private func send(_ write: InboxWrite) {
        let id = write.item
        inboxWrites[id] = write
        onChange(.inbox)
        spawn { [self] in
            do throws(SailError) {
                switch write.kind {
                case let .answer(answer, ask, thread, clientID):
                    let (posted, at) = try await answered(try .answer(ask: ask, thread: thread, clientID: clientID, with: answer))
                    placed(posted, at: at)
                    taken(id)
                    inboxAnswered.removeValue(forKey: id)?(nil)
                case let .resume(routine):
                    try await resumed(routine: routine, in: inbox?.items.first { $0.id == id }?.channelID)
                    taken(id)
                case .snooze, .done, .reopen:
                    let (counted, at) = try await answered(try Self.endpoint(of: write.kind, on: id))
                    inboxWrites[id] = nil
                    place(counted.item, at: at)
                    count(counted.inboxOpen, needsYou: counted.inboxNeedsYou, at: at)
                }
                onChange(.inbox)
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = inboxWrites[id] else { return }
                inboxAnswered.removeValue(forKey: id)?(error)
                if write.kind == .done, error.isNotFound {
                    inboxWrites[id] = nil
                    takeOut(id)
                } else {
                    failing.failed = error
                    failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                    inboxWrites[id] = failing
                    letGoSettled()
                }
                onChange(.inbox)
            }
        }
    }
}

extension SessionStore {
    /// The write that settles item `id` taken by the server: held until the item's own end, or let go where that came first.
    private func taken(_ id: String) {
        if inbox?.items.contains(where: { $0.id == id }) == true { inboxWrites[id]?.taken = true } else { inboxWrites[id] = nil }
    }

    /// Lets go of each write that waits on nothing more from the server, taken or failed, whose item has left the inbox held (its own
    /// end, a read again without it, the inbox closed or another list chosen): nothing outlives its item. One on its way waits for
    /// its answer, which lets it go where its item is gone by then.
    func letGoSettled() {
        guard inboxWrites.values.contains(where: \.settled) else { return }
        let held = Set(inbox?.items.map(\.id) ?? [])
        inboxWrites = inboxWrites.filter { !$0.value.settled || held.contains($0.key) }
    }

    /// The request of the write `kind` of inbox item `id`: each answers the item as it now is, with the open count after it.
    private static func endpoint(of kind: InboxWrite.Kind, on id: String) throws(SailError) -> Endpoint<InboxItem.Counted> {
        switch kind {
        case let .snooze(until): try .snooze(item: id, until: until)
        case .done: .done(item: id)
        case .reopen: .reopen(item: id)
        case .answer, .resume: throw .unsendable("an answer or a resume is sent as its own")
        }
    }
}

extension SailError {
    /// Whether the server answered that what was asked of is not there: for a `:done`, the item is out of the inbox already; for a
    /// channel's setup, the channel is gone for the person.
    public var isNotFound: Bool {
        if case let .refused(refusal) = self { refusal.code == .known(.notFound) } else { false }
    }
}
