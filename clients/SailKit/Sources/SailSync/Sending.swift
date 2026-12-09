#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

extension SailSync {
    /// Shows `text` in the thread at once, as not yet confirmed, and sends it with its `ClientID`. The
    /// server's message with that `client_id` comes on the stream and takes its place.
    @discardableResult
    public func send(_ text: String, in thread: String, when delivery: Delivery = .now) throws -> ClientID {
        let clientID = ClientID()
        try copy.write { try $0.send(text, in: thread, clientID: clientID, delivery: delivery, at: now()) }
        deliver(thread: thread)
        return clientID
    }

    /// A message marked not sent is sent again as it was, under the same `client_id`.
    public func retry(_ clientID: ClientID, in thread: String) throws {
        try copy.write { try $0.retry(clientID, in: thread) }
        deliver(thread: thread)
    }

    public func discard(_ clientID: ClientID, in thread: String) throws {
        try copy.write { try $0.discard(clientID, in: thread) }
        sends.cancel(thread)
        deliver(thread: thread)
    }

    /// One task a thread sends its messages, one at a time in the order they were sent, so two never overtake each other.
    func deliver(thread: String) {
        guard !link.stopped, !sends.has(thread) else { return }
        sends.keep(spawn(.send) { [self] number in
            await sendInOrder(thread)
            sends.finish(thread, number: number)
        }, for: thread)
    }

    private func sendInOrder(_ thread: String) async {
        var done: Set<ClientID> = []
        while !Task.isCancelled, let message = copy.pending(in: thread).first(where: { $0.notSent == nil && !done.contains($0.clientID) }) {
            guard await post(message, in: thread) else { return }
            done.insert(message.clientID)
        }
    }

    /// Sends the message until it is answered or given up on, with the wait growing after each failure; false when the
    /// engine ended or was stopped meanwhile.
    private func post(_ message: PendingMessage, in thread: String) async -> Bool {
        var failures = 0
        var waited = Duration.zero
        while !Task.isCancelled, copy.pending(in: thread).contains(where: { $0.clientID == message.clientID && $0.notSent == nil }) {
            var asked: Duration?
            do {
                try await place(message)
                return true
            } catch let error as SailError {
                guard !ends(with: error) else { return false }
                guard error.isTransientForTheEngine, !ReconnectWaits.standard.parks(after: failures, waited: waited) else {
                    refused(message.clientID, in: thread, error)
                    return true
                }
                asked = error.askedToWait
            } catch {}
            guard await backoff(failures, asked: asked) else { return false }
            waited += asked ?? ReconnectWaits.standard.wait(after: failures)
            failures += 1
        }
        return !Task.isCancelled
    }

    /// The post is placed whole from the answer, at the cursor of its own `message.added`, whether the server made it now or
    /// had made it before; the echo that follows is the same fact. The channel's `unread` is as the answer leaves it.
    private func place(_ message: PendingMessage) async throws {
        let (answer, at) = try await client.read(.postMessage(message.text, thread: message.threadID, clientID: message.clientID, when: message.delivery))
        try Task.checkCancellation()
        try copy.write {
            try $0.messageAdded(answer.message, in: answer.channel.id, at: Cursor(answer.message.event))
            try $0.setUnread(channel: answer.channel.id, to: answer.channel.unread, at: at)
        }
    }

    /// The server's words if it refused; Sail's own when it could not be reached for long.
    private func refused(_ id: ClientID, in thread: String, _ error: SailError) {
        let words = if case let .refused(refusal) = error { refusal.message } else { error.description }
        try? copy.write { try $0.failed(id, because: words, in: thread) }
    }

    /// The person has read the thread through `seq`: held at once, and owed to the server until it answers, sent again
    /// after a failure and after a launch. The store's mark only rises.
    public func markRead(thread id: String, through seq: Int) {
        guard let held = copy.thread(id), (held.value.lastReadSeq ?? 0) < seq else { return }
        guard (try? copy.write { try $0.readOwed(thread: id, through: seq, at: position(of: held.cursor)) }) != nil else { return }
        deliver(.thread(id, through: seq))
    }

    public func markRead(channel id: String) {
        guard let held = copy.channel(id), held.value.unread != false else { return }
        let upTo = Cursor(max(link.cursor ?? held.cursor, held.cursor).value)
        guard let owed = try? copy.write({ try $0.readOwed(channel: id, upTo: upTo) }) else { return }
        deliver(owed)
    }

    /// Where a mark made now is true until the answer says where it was: the server stores it as a change of its
    /// own, after every one the stream has told.
    private func position(of held: Cursor) -> Cursor {
        Cursor(max(link.cursor ?? held, held).value + 1)
    }

    func deliver(_ owed: Owed) {
        let key = owed.key
        guard !link.stopped, !owing.has(key) else { return }
        owing.keep(spawn(.owed) { [self] number in
            await sendOwed(owed)
            owing.finish(key, number: number)
        }, for: key)
    }

    /// Sends what is owed for this thread or channel until it is answered, and again for what was read meanwhile, with
    /// the wait growing after each failure to send or to keep the answer.
    private func sendOwed(_ first: Owed) async {
        var failures = 0
        while !Task.isCancelled, let owed = copy.owed().first(where: { $0.key == first.key }) {
            var asked: Duration?
            do {
                try await answer(owed)
                failures = 0
                continue
            } catch let error as SailError {
                guard !ends(with: error) else { return }
                guard error.isTransientForTheEngine else { return gaveUp(owed, because: error) }
                asked = error.askedToWait
            } catch {}
            guard await backoff(failures, asked: asked) else { return }
            failures += 1
        }
    }

    /// The answer places the read at the cursor it is true at, and what was sent is owed no more.
    private func answer(_ owed: Owed) async throws {
        switch owed {
        case let .thread(id, seq):
            let (thread, at) = try await client.read(.readThread(id, through: seq))
            try Task.checkCancellation()
            try Self.personal(thread, route: "POST /v1/threads/\(id):read")
            guard let channel = thread.channel else { throw Self.missing("channel", of: thread.id, route: "POST /v1/threads/\(id):read") }
            try copy.write {
                try $0.put(thread, at: at)
                try $0.setUnread(channel: channel.id, to: channel.unread, at: at)
                try $0.settle(owed)
            }
        case let .channel(id, upTo):
            let route = "POST /v1/channels/\(id):read"
            let (channel, at) = try await client.read(.readChannel(id, upTo: Cursor(upTo)))
            try Task.checkCancellation()
            guard let mark = channel.readUpTo else { throw Self.missing("read_up_to", of: id, route: route) }
            guard let unread = channel.unread else { throw Self.missing("unread", of: id, route: route) }
            try copy.write { writer in
                try writer.readChannel(id, at: Cursor(mark), inclusive: true)
                try writer.setUnread(channel: id, to: unread, at: at)
                try writer.settle(owed)
            }
            if unread { askForThreadsStillUnread(in: id) }
        }
    }

    /// A read that left something newer unread (`unread: true`) says only where the person's mark stands, not which threads it read: a
    /// thread the copy learned from a list or a read, not from its own message events, knows its newest message only as old as
    /// the read that brought it, so the mark cannot be laid on it. Each thread shown unread is read again, and its own
    /// `last_read_seq` says. (A thread whose message events the copy heard needs none: the mark reads it by their cursors.)
    private func askForThreadsStillUnread(in channel: String) {
        for thread in copy.threads(in: channel)?.threads ?? [] where thread.isUnread { read(.thread(thread.id)) }
    }

    /// The server refused it: the thread or channel is not the person's to read. It is owed no more, and what the
    /// server holds is read again.
    private func gaveUp(_ owed: Owed, because error: SailError) {
        report(error)
        try? copy.write { try $0.settle(owed) }
        switch owed {
        case let .thread(id, _): read(.thread(id))
        case .channel: read(.me)
        }
    }

    /// Starts a thread in the channel and answers its id once the server has it, and its row and
    /// messages are on their way: the copy has no pending thread, so nothing shows before. A screen
    /// that asks again after a failure passes the same `clientID`.
    public func startThread(
        in channel: String, title: String? = nil, text: String, visibility: ChannelThread.Visibility? = nil, clientID: ClientID = ClientID()
    ) async throws -> String {
        let answer = StartedThread()
        let flight = spawn(.send) { [self] number in
            defer { starts.finish(clientID.rawValue, number: number) }
            do {
                let (thread, at) = try await client.read(.startThread(channel: channel, clientID: clientID, title: title, text: text, visibility: visibility))
                try Task.checkCancellation()
                try Self.personal(thread, route: "POST /v1/channels/\(channel)/threads")
                try copy.write { try $0.put(thread, at: at) }
                read(.openingThread(thread.id))
                answer.result = .success(thread.id)
            } catch let error as SailError {
                ends(with: error)
                answer.result = .failure(error)
            } catch {
                answer.result = .failure(error)
            }
        }
        starts.keep(flight, for: clientID.rawValue)
        await flight.task.value
        return try (answer.result ?? .failure(CancellationError())).get()
    }
}

/// What the task that starts a thread answers.
@MainActor
final class StartedThread {
    var result: Result<String, any Error>?
}

extension Owed {
    var key: String {
        switch self {
        case let .thread(id, _): "thread:\(id)"
        case let .channel(id, _): "channel:\(id)"
        }
    }
}
#endif
