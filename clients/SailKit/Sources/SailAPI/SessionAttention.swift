import Foundation

/// What a terminal session asks of its person, as the host saw it while no client showed the session (WIRE.md 4t): `attention` of a
/// session in `GET /v1/terminals` and `GET /v1/threads/{t}/terminal/sessions`, omitted while it asks nothing. A client that attaches
/// shown clears it at the host.
public struct SessionAttention: Codable, Equatable, Sendable {
    /// What it was: a bell, a notification (`title`, `body`), or what the program said of its own work (`done`, `error`, `blocked`
    /// with `why`).
    public enum Kind: String, CaseIterable, Sendable {
        case bell, notification, blocked, done, error
    }

    /// What a blocked program needs of the person.
    public enum Why: String, CaseIterable, Sendable {
        case permission, question, auth
    }

    public let kind: Open<Kind>
    public let why: Open<Why>?
    public let title: String?
    public let body: String?
    public let at: Date

    public init(kind: Open<Kind>, why: Open<Why>? = nil, title: String? = nil, body: String? = nil, at: Date) {
        self.kind = kind
        self.why = why
        self.title = title
        self.body = body
        self.at = at
    }
}
