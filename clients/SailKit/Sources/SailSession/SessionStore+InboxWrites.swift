import SailAPI
import SailChat

/// A write to an inbox item the person asked for, kept until the server answers it, or, failed, until the person asks it again, asks
/// another of the same item, or lets it go. One that failed in words made nothing (``SailError/tookNothing``); any other failure may
/// follow a write the server did (`mayBeTaken`), and what the item now is reaches the app as any change does. The store never sends one
/// again by itself: it is sent again only when the person asks, as it was, which the server takes as the same: a snooze it already has
/// writes nothing, a `:done` on an already-done item answers it as it is, one refused as not found is taken as done, and a reopen of
/// an open item answers it as it is.
public struct InboxWrite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Puts the item away until an instant or the next reply in its thread.
        case snooze(InboxItem.Until)
        /// Takes it out of the inbox, into the items done.
        case done
        /// Puts a done item back in the inbox, open.
        case reopen
        /// Answers the agent's ask the item is for (`ask`, a message of `thread`) with `answer`, from the inbox: the item leaves it. Sent
        /// again after a failure under the same `clientID`, which the server takes as the same answer.
        case answer(ChatAnswer, ask: String, thread: String, clientID: ClientID)
    }

    public let item: String
    public let kind: Kind
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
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

    /// Answers the agent's ask that inbox item `id` is for, from the inbox, with no thread open: the item leaves the inbox at once, as
    /// one marked done does, and comes back as the server last told it if the answer is refused. Nothing is sent while another write of
    /// the item is on its way, unless the store ``asks``, or for an item the open inbox does not hold or that holds no ask (a mention).
    public func answer(item id: String, with answer: ChatAnswer) {
        guard let item = inbox?.items.first(where: { $0.id == id }), let ask = item.message, item.kind == .known(.ask) || item.kind == .known(.approval) else { return }
        // The same answer asked again after a failure is the same request: sent under the client id it was, as the thread's card does.
        let clientID: ClientID = if case let .answer(failed, _, _, earlier)? = inboxWrites[id]?.kind, failed == answer { earlier } else { ClientID() }
        write(.answer(answer, ask: ask, thread: item.threadID, clientID: clientID), on: id)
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

    private func write(_ kind: InboxWrite.Kind, on id: String) {
        guard asks, inboxWrites[id].map({ $0.failed != nil }) ?? true else { return }
        send(InboxWrite(item: id, kind: kind))
    }

    /// Sends `write`; its answer places what it tells in the open inbox, and the count of open items it carries, as a command's answer
    /// does (the class's rule).
    private func send(_ write: InboxWrite) {
        let id = write.item
        inboxWrites[id] = write
        onChange(.inbox)
        spawn { [self] in
            do throws(SailError) {
                if case let .answer(answer, ask, thread, clientID) = write.kind {
                    let (posted, at) = try await answered(try .answer(ask: ask, thread: thread, clientID: clientID, with: answer))
                    inboxWrites[id] = nil
                    placed(posted, at: at)
                    takeOut(id, at: at)
                } else {
                    let (counted, at) = try await answered(try Self.endpoint(of: write.kind, on: id))
                    inboxWrites[id] = nil
                    place(counted.item, at: at)
                    count(counted.inboxOpen, needsYou: counted.inboxNeedsYou, at: at)
                }
                onChange(.inbox)
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = inboxWrites[id] else { return }
                if write.kind == .done, error.isNotFound {
                    inboxWrites[id] = nil
                    takeOut(id)
                } else {
                    failing.failed = error
                    failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                    inboxWrites[id] = failing
                }
                onChange(.inbox)
            }
        }
    }
}

extension SessionStore {
    /// The request of the write `kind` of inbox item `id`: each answers the item as it now is, with the open count after it.
    private static func endpoint(of kind: InboxWrite.Kind, on id: String) throws(SailError) -> Endpoint<InboxItem.Counted> {
        switch kind {
        case let .snooze(until): try .snooze(item: id, until: until)
        case .done: .done(item: id)
        case .reopen: .reopen(item: id)
        case .answer: throw .unsendable("an answer is sent as the ask's own")
        }
    }
}

private extension SailError {
    /// Whether the server answered that what was asked of is not there: for a `:done`, the item is out of the inbox already.
    var isNotFound: Bool {
        if case let .refused(refusal) = self { refusal.code == .known(.notFound) } else { false }
    }
}
