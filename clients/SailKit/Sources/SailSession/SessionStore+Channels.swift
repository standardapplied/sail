import SailAPI

extension SessionStore {
    /// Creates a channel named `name`: it shows at once at the end of the sidebar, and the server's channel takes its place when it
    /// is answered, its id kept with the create until its screen lets it go (``discard(_:)``); a `channel.added` for it, heard first,
    /// does not show it twice. One the server did not take is sent again under its client id by ``retry(_:)``. Nil, none created,
    /// unless it ``asks``.
    @discardableResult
    public func createChannel(named name: String) -> ClientID? {
        asks ? send(Outgoing(clientID: ClientID(), text: name, into: .channels, sent: uptime())) : nil
    }

    /// Adds the person `person` to `channel`: the member joins the channel's list when the server answers or its `member.added` is
    /// heard, once, and their id is kept with the add until its screen lets it go (``discard(_:)``). One the server did not take is
    /// sent again by ``retry(_:)`` alone, when the person asks: never by the store, as an add sent again later would add again
    /// someone who had since left. One whose answer never came is done once the channel's members hold the person
    /// (``settleAdds(to:)``); let go, it is let go, and the members say what came of it. Nil, none added, unless it ``asks``.
    @discardableResult
    public func add(_ person: String, to channel: String) -> ClientID? {
        asks ? send(Outgoing(clientID: ClientID(), text: person, into: .member(channel), sent: uptime())) : nil
    }

    /// Each add to `channel` of a person its members now hold is done, whatever its own answer said or never said.
    func settleAdds(to channel: String) {
        let here = Set((members[channel] ?? []).filter { !$0.left }.map(\.id))
        for index in pending.indices where pending[index].into == .member(channel) && here.contains(pending[index].text) {
            (pending[index].made, pending[index].failed) = (pending[index].text, nil)
        }
    }

    /// Add People shows over `channel`: who can be added is read, once, and held until ``closeCandidates()``; a read that failed is
    /// asked again. Only the read asked last is held: the answer of one let go since, or of one asked again, is not. It is the
    /// server's answer at its `Seq` and no event keeps it true, so it is held at no cursor and a break in the stream does not void
    /// it: ``addable(to:)`` takes out of it whoever the channel's members now hold. Nothing unless it ``asks``.
    public func readCandidates(of channel: String) {
        let failed = if case .failed? = candidates?.list { true } else { false }
        guard asks, candidates?.channel != channel || failed else { return }
        candidates = (channel, .reading)
        candidatesAsked += 1
        let asked = candidatesAsked
        onChange(.threads)
        spawn { [self] in
            let list: Roster
            do throws(SailError) {
                list = .read(try await client.read(.candidates(channel: channel)).response.candidates)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                list = .failed(error)
            }
            guard !Task.isCancelled, asked == candidatesAsked, candidates != nil else { return }
            candidates = (channel, list)
            onChange(.threads)
        }
    }

    /// Add People shows no more: who could be added is let go.
    public func closeCandidates() {
        candidates = nil
    }

    /// The server's answer to the channel created under `clientID`, placed by its id as a command's answer is.
    func created(_ channel: Channel, as clientID: ClientID, at: Cursor) {
        if fresh(&meAt, at, .me(channel.id), answer: true) { place(channel) }
        made(channel.id, as: clientID)
    }

    /// What the server made under `clientID`, by its id, kept with what asked for it; one its screen let go is done with, and
    /// so is one no longer held.
    func made(_ id: String, as clientID: ClientID) {
        guard let index = pending.firstIndex(where: { $0.clientID == clientID }) else { return }
        if pending[index].unattended { pending.remove(at: index) } else { pending[index].made = id }
    }

    /// Each new thread or channel that may be the server's and whose screen let it go, sent again under its client id: at a
    /// reconnect, from the first of the reconnect's waits.
    func resendUnattended() {
        for index in pending.indices where pending[index].unattended && pending[index].failed != nil && pending[index].mayBeTaken {
            pending[index].resends = 0
            retry(pending[index].clientID)
        }
    }

    /// The unattended create at `index` failed with `error`. One that may be the server's, failed in a way that passes, is sent
    /// again after its next wait, while the stream stays up and unless it was sent, attended to or the stream read again
    /// meanwhile; a channel that made nothing is let go, and a thread that made nothing keeps its row, as the class's rule says.
    func leftFailed(at index: Int, with error: SailError) {
        let clientID = pending[index].clientID
        guard pending[index].mayBeTaken else {
            if pending[index].into == .channels { pending.remove(at: index) }
            return
        }
        guard connection == .live, error.passes else { return }
        let asked = generation, backoff = ReconnectWaits.standard.wait(after: pending[index].resends, ceiling: Self.resendCeiling)
        let wait = if case let .refused(refusal) = error, let seconds = refusal.retryAfter { max(backoff, .seconds(seconds)) } else { backoff }
        pending[index].resends += 1
        let turn = pending[index].resends
        spawn { [self] in
            guard (try? await sleep(wait)) != nil, asked == generation, connection == .live else { return }
            if let left = pending.first(where: { $0.clientID == clientID }), left.unattended, left.resends == turn { retry(clientID) }
        }
    }
}
