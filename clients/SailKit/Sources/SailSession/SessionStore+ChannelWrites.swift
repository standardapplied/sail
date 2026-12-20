import SailAPI
import SailChat

/// A write to one of the person's channels they asked for (I20), kept until the server answers it, or, failed, until the person
/// asks it again or lets it go; while it is on its way the channel is shown as it asks (``SidebarChannel``). One that failed in
/// words made nothing (``SailError/tookNothing``); any other failure may follow a write the server did (`mayBeTaken`), and what the
/// channel now is reaches the app as any change does, by `channel.changed` or `channel.removed`. The store never sends one again by
/// itself: a rename, a default agent, a read, a level or a pin sent again is the same; an archive or a leave sent again after one the server took
/// is refused (`404`), and by then `channel.removed` has let the channel and its write go.
public struct ChannelWrite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The channel named anew, for everyone in it.
        case rename(String)
        /// The agent its new threads start with where their first message names none, for everyone in it; nil, none.
        case defaultAgent(String?)
        /// Every thread of it read up to now (Mark all read).
        case readAll
        /// What of it notifies the person.
        case notify(Channel.Notifications)
        /// Pinned to the top of the person's channels, or not.
        case pin(Bool)
        /// Archived, an admin's act.
        case archive
        /// The person leaves it.
        case leave
    }

    public let channel: String
    public let kind: Kind
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false

    /// Whether it is on its way: shown as it asks.
    public var underWay: Bool {
        failed == nil
    }
}

/// The person's mark of a thread done for them alone, or open again (I20), kept as a channel's write is.
public struct ThreadDoneWrite: Equatable, Sendable {
    public let thread: String
    public let done: Bool
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

extension SessionStore {
    /// Asks the server for `kind` of channel `id`. Nothing is sent while another write of the channel is on its way, or unless the
    /// store ``asks``; a rename to the name it holds, or a default agent it has, sends nothing.
    public func write(_ kind: ChannelWrite.Kind, channel id: String) {
        guard asks, channelWrites[id].map({ $0.failed != nil }) ?? true, let held = me?.channels.first(where: { $0.id == id }) else { return }
        if case let .rename(name) = kind, name == held.name { return }
        if case let .defaultAgent(agent) = kind, agent == held.defaultAgent { return }
        send(ChannelWrite(channel: id, kind: kind))
    }

    /// Sends again, as it was, the write of channel `id` that failed.
    public func retry(channel id: String) {
        guard asks, var again = channelWrites[id], again.failed != nil else { return }
        again.failed = nil
        send(again)
    }

    /// Lets go of the write of channel `id` that failed: the channel is shown as the server holds it.
    public func discard(channel id: String) {
        guard channelWrites[id]?.failed != nil else { return }
        channelWrites[id] = nil
        onChange(.me)
    }

    /// Where the write of channel `id` stands; nil when none is under way or failed.
    public func outcome(ofChannel id: String) -> CommandOutcome? {
        guard let write = channelWrites[id] else { return nil }
        return Self.outcome(failed: write.failed, mayBeTaken: write.mayBeTaken)
    }

    /// Marks thread `id` done for the person, or open again. Nothing is sent while another mark of it is on its way, or unless the
    /// store ``asks``.
    public func mark(thread id: String, done: Bool) {
        guard asks, threadDoneWrites[id].map({ $0.failed != nil }) ?? true else { return }
        send(ThreadDoneWrite(thread: id, done: done))
    }

    /// Where the mark of thread `id` stands; nil when none is under way or failed.
    public func outcome(ofDone id: String) -> CommandOutcome? {
        guard let write = threadDoneWrites[id] else { return nil }
        return Self.outcome(failed: write.failed, mayBeTaken: write.mayBeTaken)
    }

    /// Sends again, as it was, the mark of thread `id` that failed.
    public func retry(done id: String) {
        guard asks, var again = threadDoneWrites[id], again.failed != nil else { return }
        again.failed = nil
        send(again)
    }

    /// Lets go of the mark of thread `id` that failed.
    public func discard(done id: String) {
        guard threadDoneWrites[id]?.failed != nil else { return }
        threadDoneWrites[id] = nil
        onChange(.threads)
    }

    private static func outcome(failed: SailError?, mayBeTaken: Bool) -> CommandOutcome {
        guard let failed else { return .underWay }
        let words = ChatWords.refusal(failed) ?? failed.description
        return mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// Sends `write`; a channel answered is placed as a command's answer is, one archived or left is forgotten.
    private func send(_ write: ChannelWrite) {
        let id = write.channel
        channelWrites[id] = write
        onChange(.me)
        spawn { [self] in
            do throws(SailError) {
                if let endpoint = try Self.endpoint(of: write.kind, on: id) {
                    let (channel, at) = try await answered(endpoint)
                    channelWrites[id] = nil
                    read(threadsOf: channel, at: at)
                    if fresh(&meAt, at, .me(id), answer: true) { place(channel) }
                    onChange(channel.readUpTo == nil ? .me : .held)
                } else {
                    let (_, at) = try await answered(write.kind == .archive ? .archiveChannel(id) : .leaveChannel(id))
                    channelWrites[id] = nil
                    if fresh(&meAt, at, .me(id), answer: true) { forget(channel: id) }
                    onChange(Changed.held.union(.agents))
                }
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = channelWrites[id] else { return }
                failing.failed = error
                failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                channelWrites[id] = failing
                onChange(.me)
            }
        }
    }

    private func send(_ write: ThreadDoneWrite) {
        let id = write.thread
        threadDoneWrites[id] = write
        onChange(.threads)
        spawn { [self] in
            do throws(SailError) {
                let (thread, at) = try await answered(write.done ? .markDone(thread: id) : .reopen(thread: id))
                threadDoneWrites[id] = nil
                place(thread, at: at, answer: true)
                onChange([.threads, .thread, .children])
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = threadDoneWrites[id] else { return }
                failing.failed = error
                failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                threadDoneWrites[id] = failing
                onChange(.threads)
            }
        }
    }

    /// The request of `kind` of channel `id` that answers the channel; none for an archive or a leave, which answer nothing.
    private static func endpoint(of kind: ChannelWrite.Kind, on id: String) throws(SailError) -> Endpoint<Channel>? {
        switch kind {
        case let .rename(name): try .renameChannel(id, to: name)
        case let .defaultAgent(agent): try .defaultAgent(agent, channel: id)
        case .readAll: try .readEveryThread(of: id)
        case let .notify(level): try .notify(level, channel: id)
        case let .pin(pinned): try .pin(pinned, channel: id)
        case .archive, .leave: nil
        }
    }
}
