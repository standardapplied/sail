import SailAPI

extension SessionStore {
    /// Creates a channel named `name`: it shows at once at the end of the sidebar, and the server's channel takes its place when it
    /// is answered, its id kept with the create until its screen lets it go (``discard(_:)``); a `channel.added` for it, heard first,
    /// does not show it twice. One the server did not take is sent again under its client id by ``retry(_:)``. Nil, none created,
    /// unless it ``asks``.
    @discardableResult
    public func createChannel(named name: String) -> ClientID? {
        asks ? send(Outgoing(clientID: ClientID(), text: name, into: .channels)) : nil
    }

    /// The server's answer to the channel created under `clientID`, placed by its id as a command's answer is; a create its screen
    /// let go is done with.
    func created(_ channel: Channel, as clientID: ClientID, at: Cursor) {
        if fresh(&meAt, at, .me(channel.id), answer: true) { place(channel) }
        guard let index = pending.firstIndex(where: { $0.clientID == clientID }) else { return }
        if pending[index].unattended { pending.remove(at: index) } else { pending[index].made = channel.id }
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
