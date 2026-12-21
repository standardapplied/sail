import SailAPI
import SailChat
import SailDesign

/// What the person asked of an agent that waits behind a thread's open turn (WIRE.md section 4s, K1c): its run now, or its
/// removal from the queue, kept until the server answers it, or, failed, until the person asks again, the agent no longer
/// waits, or another thread is opened. One that failed in words did nothing (``SailError/tookNothing``); any other failure may follow one the server did
/// (`mayBeTaken`), and what the queue now is reaches the app as any change of the thread does. The store never sends one again
/// by itself: the same ask pressed again is sent under the client id it was first sent under, which the server answers as the
/// same ask and does nothing twice; another ask of the agent is sent under a new one.
public struct QueueWrite: Equatable, Sendable {
    /// Whose place in which thread's queue.
    public struct Key: Hashable, Sendable {
        public let thread: String
        public let agent: String

        public init(thread: String, agent: String) {
            self.thread = thread
            self.agent = agent
        }
    }

    public let key: Key
    public let offer: QueueOffer
    public let clientID: ClientID
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

extension SessionStore {
    /// Asks `offer` of `agent`, queued in the open thread. Nothing is sent while another ask of that agent there is on its way,
    /// or while the thread is not ``writable``.
    public func queue(_ offer: QueueOffer, agent: String) {
        guard writable, let thread = openThread else { return }
        let key = QueueWrite.Key(thread: thread, agent: agent), held = queueWrites[key]
        guard held.map({ $0.failed != nil }) ?? true else { return }
        var write = QueueWrite(key: key, offer: offer, clientID: held.flatMap { $0.offer == offer ? $0.clientID : nil } ?? ClientID())
        write.mayBeTaken = held.map { $0.offer == offer && $0.mayBeTaken } ?? false
        send(write)
    }

    /// `text`, a message's words or the start of them, as a preview shows it in `channel`: each mention's token as `@` and the
    /// name the channel's members give its id now, one that names no member as typed. Every place that shows a message's words
    /// outside its conversation says them through this: a thread's row, a new thread's row, a queued agent's row, an inbox item.
    public func preview(_ text: String, in channel: String) -> String {
        guard let members = members[channel] else { return text }
        return MentionTokens.named(text) { id in members.first { $0.id == id }?.name }
    }

    /// The asks that failed of agents `thread` no longer queues, let go: their rows are gone, and nothing says them.
    func settleQueueWrites(of thread: ChannelThread) {
        let waiting = Set((thread.queue ?? []).map(\.agent))
        queueWrites = queueWrites.filter { $0.key.thread != thread.id || $0.value.failed == nil || waiting.contains($0.key.agent) }
    }

    private func send(_ write: QueueWrite) {
        let key = write.key
        queueWrites[key] = write
        onChange(.thread)
        spawn { [self] in
            do throws(SailError) {
                let (thread, at) = try await answered(try Self.endpoint(of: write))
                queueWrites[key] = nil
                place(thread, at: at, answer: true)
                onChange([.threads, .thread])
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = queueWrites[key] else { return }
                failing.failed = error
                failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                queueWrites[key] = failing
                if let thread, thread.id == key.thread { settleQueueWrites(of: thread) } else if openThread != key.thread { queueWrites[key] = nil }
                onChange(.thread)
            }
        }
    }

    private static func endpoint(of write: QueueWrite) throws(SailError) -> Endpoint<ChannelThread> {
        switch write.offer {
        case .runNow: try .runNow(agent: write.key.agent, thread: write.key.thread, clientID: write.clientID)
        case .remove: .removeQueued(agent: write.key.agent, thread: write.key.thread, clientID: write.clientID)
        }
    }
}
