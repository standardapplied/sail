import Foundation
import SailAPI

extension ConnectorPageModel {
    /// The connector's facts, a row a fact, none drawn that says nothing: its state in words (but that it needs the person, which
    /// its page says over them, with what to do), what it reaches, the hosts an HTTP API may reach or an MCP server's address, and who
    /// it is signed in as. Nothing of its credential is among them: the wire sends none.
    public var facts: [PageFact] {
        guard let connector else { return [] }
        let rows: [(title: String, value: String?)] = [
            (ConnectorWords.status, needsYou ? nil : FoundationWords.status(connector.status) ?? ConnectorWords.connected),
            (ConnectorWords.kind, FoundationWords.provider(connector.provider)),
            (ConnectorWords.hosts, (connector.config.allowedHosts ?? []).joined(separator: ", ")),
            (ConnectorWords.address, connector.config.url),
            (ConnectorWords.signedInAs, signedInAs),
        ]
        return rows.compactMap { row in row.value.flatMap { $0.isEmpty ? nil : PageFact(title: row.title, value: $0) } }
    }
}

extension ConnectorDraft {
    /// What the key's field says while empty: Set where one is held (never its value), else the preset's hint.
    public var keyPrompt: String {
        if keySet { return ConnectorWords.keySet + ". " + ConnectorWords.keyNew }
        return keyHint ?? ConnectorWords.keyPrompt
    }

    /// Whose it is is asked: of one made new, where more than one may be chosen or it is not the person's own.
    public var asksWhose: Bool {
        editing == nil && (offered.count > 1 || whose != .yours)
    }
}

extension ConnectorSignInSetup {
    /// Whose it will be is asked: where more than one may be chosen, or it is a channel's, which asks which.
    public var asksWhose: Bool {
        offered.count > 1 || whose.kind == .channel(nil)
    }
}

extension OAuthAppDraft {
    /// What the secret's field says while empty: Set where one is held (never its value).
    public var secretPrompt: String {
        secretSet ? ConnectorWords.secretSet + ". " + ConnectorWords.secretNew : ConnectorWords.secretPrompt
    }
}
