import SailAPI

/// The keys a connector's write is held by in ``SessionStore/connectorWrites``: a connector's id; ``new`` for one being made; an OAuth
/// app's.
public enum ConnectorWrites {
    /// A connector being made: one at a time.
    public static let new = "new"

    /// The OAuth app of `provider`.
    public static func app(_ provider: Connector.Provider) -> String {
        "oauth-app:" + provider.rawValue
    }
}

/// The person's writes to connectors (WIRE.md 4y, 4x, AE5): one at a time a connector, each answered to its caller, which says what
/// came of it where it was asked. What a write answers is held at once in the list it belongs to (the person's own, or the company's
/// and its channels'), so a page shows it before the stream's `foundations.changed` reads the list again; a connector deleted leaves
/// its list; a read of the list from before the answer, landing after it, takes nothing back (``FoundationAt``). Nothing is sent unless the store ``asks``, nor while another write of the same connector is on its way: then nil. No
/// credential, state or code is kept here: each goes out in its request and nowhere else.
extension SessionStore {
    /// Whether a write of `key` (a connector's id, or a key of ``ConnectorWrites``) is on its way.
    public func writing(connector key: String) -> Bool {
        connectorWrites.contains(key)
    }

    /// Makes `create`: the company's or a channel's, or the person's own where `personal`.
    public func createConnector(_ create: ConnectorCreate, personal: Bool) async -> Result<Connector, SailError>? {
        await placedWrite(ConnectorWrites.new) { [client] () async throws(SailError) -> (Connector, Cursor) in
            try await client.read(try .createConnector(create, personal: personal))
        } landed: { made, at in self.hold(made, at: at) }
    }

    /// Changes connector `id` by `change`, only what changed; nothing where nothing did. One refused because someone else wrote the
    /// connector since (WIRE.md 4zze AG10) has the connectors a page shows read again.
    public func changeConnector(_ id: String, _ change: ConnectorChange, personal: Bool) async -> Result<Connector, SailError>? {
        guard !change.isEmpty else { return nil }
        let answer = await placedWrite(id) { [client] () async throws(SailError) -> (Connector, Cursor) in
            try await client.read(try .changeConnector(id, change, personal: personal))
        } landed: { changed, at in self.hold(changed, at: at) }
        if case let .failure(error)? = answer, error.moved != nil { foundationsChanged(.connectors) }
        return answer
    }

    /// Deletes connector `id`.
    public func deleteConnector(_ id: String, personal: Bool) async -> Result<NoContent, SailError>? {
        await placedWrite(id) { [client] () async throws(SailError) -> (NoContent, Cursor) in
            try await client.read(.deleteConnector(id, personal: personal))
        } landed: { _, at in self.letGo(connector: id, personal: personal, at: at) }
    }

    /// Tests connector `id`: always answered, whether it worked or not, with the connector as it stands after.
    public func testConnector(_ id: String, personal: Bool) async -> Result<ConnectorTest, SailError>? {
        await placedWrite(id) { [client] () async throws(SailError) -> (ConnectorTest, Cursor) in
            try await client.read(.testConnector(id, personal: personal))
        } landed: { tested, at in self.hold(tested.connector, at: at) }
    }

    /// Starts a native sign-in by `start` (a new connector's, held as ``ConnectorWrites/new``, or connector `connector_id`'s again):
    /// what it answers is the caller's alone and is never held here.
    public func startOAuth(_ start: OAuthStart, personal: Bool) async -> Result<OAuthStarted, SailError>? {
        await connectorWrite(start.connectorID ?? ConnectorWrites.new) { [client] () async throws(SailError) -> OAuthStarted in
            try await client.send(try .startOAuth(start, personal: personal))
        }
    }

    /// Ends a native sign-in with the state and code its callback carried, held as `key` (the connector signed in to again, or
    /// ``ConnectorWrites/new``): the connector it made or signed in again is held.
    public func completeOAuth(_ completion: OAuthCompletion, personal: Bool, key: String) async -> Result<Connector, SailError>? {
        await placedWrite(key) { [client] () async throws(SailError) -> (Connector, Cursor) in
            try await client.read(try .completeOAuth(completion, personal: personal))
        } landed: { made, at in self.hold(made, at: at) }
    }

    /// What can be connected, read for the page that offers it.
    public func readCatalog() async -> Result<PluginCatalog, SailError>? {
        guard asks else { return nil }
        return await Self.result { [client] () async throws(SailError) -> PluginCatalog in try await client.send(.pluginCatalog) }
    }

    /// The server's OAuth apps, read for the page that sets one (an admin's alone).
    public func readOAuthApps() async -> Result<OAuthApps, SailError>? {
        guard asks else { return nil }
        return await Self.result { [client] () async throws(SailError) -> OAuthApps in try await client.send(.oauthApps) }
    }

    /// Sets the OAuth app of `provider` by `change`.
    public func setOAuthApp(_ provider: Connector.Provider, _ change: OAuthAppChange) async -> Result<OAuthApp, SailError>? {
        await connectorWrite(ConnectorWrites.app(provider)) { [client] () async throws(SailError) -> OAuthApp in
            try await client.send(try .setOAuthApp(provider, change))
        }
    }

    /// Deletes the OAuth app of `provider`.
    public func deleteOAuthApp(_ provider: Connector.Provider) async -> Result<NoContent, SailError>? {
        await connectorWrite(ConnectorWrites.app(provider)) { [client] () async throws(SailError) -> NoContent in
            try await client.send(.deleteOAuthApp(provider))
        }
    }

    /// Sends `send` as ``connectorWrite(_:_:landed:)`` does; `landed` holds what it answered, at the answer's cursor.
    private func placedWrite<Value: Sendable>(
        _ key: String, _ send: @MainActor () async throws(SailError) -> (Value, Cursor), landed: @MainActor (Value, Cursor) -> Void
    ) async -> Result<Value, SailError>? {
        await connectorWrite(key, send, landed: landed)?.map { (answer: (Value, Cursor)) in answer.0 }
    }

    /// Sends `send` as the one write of `key` on its way, told while it goes and as it ends; `landed` holds what it answered.
    private func connectorWrite<Value: Sendable>(
        _ key: String, _ send: @MainActor () async throws(SailError) -> Value, landed: @MainActor (Value) -> Void = { _ in }
    ) async -> Result<Value, SailError>? {
        guard asks, !connectorWrites.contains(key) else { return nil }
        connectorWrites.insert(key)
        onChange(.connectors)
        let answer = await Self.result(send)
        connectorWrites.remove(key)
        if case let .success(value) = answer { landed(value) }
        onChange(.connectors)
        return answer
    }

    /// What `send` answered, or why it did not.
    static func result<Value: Sendable>(_ send: @MainActor () async throws(SailError) -> Value) async -> Result<Value, SailError> {
        do throws(SailError) {
            return .success(try await send())
        } catch {
            return .failure(error)
        }
    }

    /// `connector` as the server answered it at `cursor`, in place of what its list held of it, or added to that list; a list not read
    /// yet, or read as late, is left.
    private func hold(_ connector: Connector, at cursor: Cursor) {
        place(personal: connector.personal, at: cursor) { list in
            if let index = list.firstIndex(where: { $0.id == connector.id }) { list[index] = connector } else { list.append(connector) }
        }
    }

    /// Connector `id` deleted at `cursor`: out of its list.
    private func letGo(connector id: String, personal: Bool, at cursor: Cursor) {
        place(personal: personal, at: cursor) { list in list.removeAll { $0.id == id } }
    }

    /// What a write answered at `cursor` placed by `change` in the person's own list, or the company's.
    private func place(personal: Bool, at cursor: Cursor, _ change: (inout [Connector]) -> Void) {
        guard foundationsHold.at[personal ? .personalConnectors : .connectors, default: FoundationAt()].place(cursor),
              var list = (personal ? foundations.personalConnectors : foundations.connectors)?.value else { return }
        change(&list)
        if personal { foundations.personalConnectors = .read(list) } else { foundations.connectors = .read(list) }
    }
}
