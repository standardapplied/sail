import SailAPI

/// A channel's Environment as the store holds it while a screen shows it (``SessionStore/open(environment:)``): read, and then kept
/// true by `environment.changed` as every piece the store holds is, at a cursor; at none while its first read is on its way or its
/// read again failed. What its reader may do comes with a read alone, and goes with it. A template build seen running while it is held and seen ready since is kept as `built`, until the screen lets
/// the Environment go, another build begins, or the template is no longer as that build left it: an edit of it is told, or its
/// version moved with no build seen, as a save's does.
public struct HeldEnvironment: Equatable, Sendable {
    public let channel: String
    public internal(set) var environment: ChannelEnvironment?
    /// The build that finished while the Environment was held.
    public internal(set) var built: ChannelEnvironment.Template.Build?
    var at: Cursor?

    init(channel: String) {
        self.channel = channel
    }

    /// Whether it is held at a cursor: read, and not failed since.
    public var isRead: Bool {
        at != nil
    }

    /// `told` in place of what is held: a build held running that `told` says is ready is kept as built, with what `told` says of
    /// it where it says anything; a template in any other state, with an edit, or at another version than the one held lets a
    /// build kept as built go, so the version a save leaves is never said built.
    mutating func hold(_ told: ChannelEnvironment) {
        let was = environment?.template, now = told.template
        if now?.state == .known(.ready), was?.state == .known(.building) {
            built = now?.build ?? was?.build
        } else if now?.state != .known(.ready) || now?.editing != nil || now?.version != was?.version {
            built = nil
        }
        environment = told
    }
}

/// A change of a channel's Environment the person asked for, over the Environment read with `tag`, kept until its screen lets it
/// go (``SessionStore/settleEnvironmentWrite()``): under way; changed, the Environment it answered placed where it is held; refused
/// in the server's words, which made nothing; not confirmed, when no answer came, which may follow a change the server made; or
/// stale, when the Environment changed since it was read, with theirs as read again. The store never sends one again by itself:
/// sent again over a tag the server no longer holds, a change is refused as stale, so it changes nothing twice.
public struct EnvironmentWrite: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case underWay
        case changed(ChannelEnvironment)
        case refused(SailError)
        case unconfirmed(SailError)
        case stale(theirs: ChannelEnvironment)
    }

    public let channel: String
    public let change: EnvironmentChange
    public let tag: String
    public internal(set) var outcome = Outcome.underWay
}

extension SessionStore {
    /// A screen shows `channel`'s Environment: it is read unless it is held at a cursor, and held in place of any other channel's,
    /// what failed of the other let go with it. It is kept true by the stream, and read again after a break as the open board is.
    public func open(environment channel: String) {
        guard asks else { return }
        if environment?.channel != channel {
            environment.map { failed[.environment($0.channel)] = nil }
            environment = HeldEnvironment(channel: channel)
        }
        onChange(.environment)
        guard environment?.at == nil else { return }
        opens[.environment(channel), default: 0] += 1
        fetch(.environment(channel), { [self] () async throws(SailError) in try await readEnvironment(channel) }, still: { [self] in environment?.channel == channel }) {
            [self] read, at in
            hold(read, of: channel, at: at)
        }
    }

    /// A screen shows no Environment: what was held of it is let go, and what failed of it, so one opened again says only its own
    /// reads.
    public func closeEnvironment() {
        guard let held = environment else { return }
        failed[.environment(held.channel)] = nil
        environment = nil
        onChange(.environment)
    }

    /// Changes `channel`'s Environment as `change` asks, over the Environment read with `tag`. Nothing is sent while a change is under
    /// way, or unless the store ``asks``. Its answer places the Environment where it is held, at the answer's `Seq`, as a command's
    /// answer places what it carries (the class's rule). Refused as stale, the Environment is read again, held where it is held,
    /// and the outcome carries it; a read again that fails leaves the refusal as it was said.
    public func change(environment channel: String, _ change: EnvironmentChange, tag: String) {
        guard asks, environmentWrite?.outcome != .underWay else { return }
        environmentWrite = EnvironmentWrite(channel: channel, change: change, tag: tag)
        onChange(.environment)
        spawn { [self] in
            let outcome: EnvironmentWrite.Outcome
            do throws(SailError) {
                let (changed, at) = try await answered(try .changeEnvironment(channel: channel, change, tag: tag))
                place(changed, at: at, answer: true)
                outcome = .changed(changed)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                outcome = await self.outcome(of: error, in: channel)
                guard !Task.isCancelled else { return }
            }
            guard environmentWrite?.channel == channel, environmentWrite?.outcome == .underWay else { return }
            environmentWrite?.outcome = outcome
            onChange(.environment)
        }
    }

    /// The change's outcome, its screen having said it: nothing more is said of it.
    public func settleEnvironmentWrite() {
        guard let write = environmentWrite, write.outcome != .underWay else { return }
        environmentWrite = nil
        onChange(.environment)
    }

    /// A change that failed with `error`: stale, with the Environment read again, when the server found it changed since it was read
    /// and the read again answers; refused in its words when it took nothing; not confirmed otherwise.
    private func outcome(of error: SailError, in channel: String) async -> EnvironmentWrite.Outcome {
        guard case let .refused(refusal) = error, refusal.code == .known(.preconditionFailed) else { return error.tookNothing ? .refused(error) : .unconfirmed(error) }
        do throws(SailError) {
            let (theirs, at) = try await answered(.environment(channel: channel))
            if var held = environment, held.channel == channel {
                if fresh(&held.at, at, .environment(channel)) { held.hold(theirs) }
                environment = held
            }
            return .stale(theirs: theirs)
        } catch {
            _ = ends(error)
            return .refused(.refused(refusal))
        }
    }

    /// An `environment.changed`, told alone (WIRE.md section 4): the Environment of the channel it names, where it is held and the
    /// event is newer, but where a change's answer at or above it placed it. An event says nothing of its reader, so what they may do,
    /// which of their own workspaces kept their old size and why a verb of the template's failed stay as last read; when it tells
    /// what only a read says for them (``tells(_:moreThan:)``), the Environment is read again, quietly, for the reader's own.
    func apply(environment change: Change) throws(SailError) -> Changed {
        let told = try change.object(ChannelEnvironment.self)
        guard var held = environment, held.channel == change.channelID else { return [] }
        let news = fresh(&held.at, change.id, .environment(held.channel))
        let reads = news && Self.tells(told, moreThan: held.environment)
        if news { held.hold(told.keeping(held.environment)) }
        environment = held
        if reads { readAgain(environment: held.channel) }
        return news ? .environment : []
    }

    /// Whether an event's `told` says that something of its reader's own, which only a read carries, is no longer what `held` holds:
    /// the channel set up or no longer set up (what they may do turns on it), a new size being applied or another count of workspaces
    /// that kept their old size (which of their own did), or, to one who builds and edits the template, a failure of a verb that is
    /// not the one held, or is the one held without why it failed: a read again for why that failed is asked again by the next
    /// event that tells the failure, and by none once why is held. What they may do of the template does not turn on its state, so
    /// an edit or a build that moves asks nothing.
    private static func tells(_ told: ChannelEnvironment, moreThan held: ChannelEnvironment?) -> Bool {
        let was = held?.computer
        let sized = told.computer?.keptOldSize != was?.keptOldSize || told.computer?.applying == true && was?.applying != true
        let why = held?.template?.failed
        let failed = held?.may?.template == true && told.template?.failed.map { !$0.isSame(as: why) || why?.reason == nil } == true
        return told.setUp != held?.setUp || sized || failed
    }

    /// `channel`'s Environment read again while it is held, its failure unsaid: the next event that asks reads it again.
    private func readAgain(environment channel: String) {
        fetch(.environment(channel), failure: { _ in }, { [self] () async throws(SailError) in try await readEnvironment(channel) }, still: { [self] in environment?.channel == channel }) {
            [self] read, at in
            hold(read, of: channel, at: at)
        }
    }

    /// The Environment a command's answer at `cursor` tells, where it is held, as its object: but where a newer piece holds it.
    func place(_ told: ChannelEnvironment, at cursor: Cursor, answer: Bool) {
        guard var held = environment, held.channel == told.channelID else { return }
        if fresh(&held.at, cursor, .environment(held.channel), answer: answer) { held.hold(told) }
        environment = held
    }

    func readEnvironment(_ channel: String) async throws(SailError) -> (ChannelEnvironment, Cursor) {
        try await client.read(.environment(channel: channel))
    }

    /// A read of the Environment in place of what is held, but where a change's answer above it placed it, which the read does not
    /// show yet (the class's rule).
    func hold(_ read: ChannelEnvironment, of channel: String, at: Cursor) {
        guard var held = environment, held.channel == channel else { return }
        if !answered(.environment(channel), after: at) { held.hold(read) }
        held.at = at
        environment = held
    }
}
