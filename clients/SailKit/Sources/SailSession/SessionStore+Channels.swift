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

    /// Each new channel whose outcome is not known and whose screen let it go, sent again under its client id: at a reconnect.
    func resendUnattended() {
        for outgoing in pending where outgoing.unattended && outgoing.failed != nil {
            retry(outgoing.clientID)
        }
    }
}
