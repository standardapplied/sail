import Foundation

/// A ticket to sign in to a harness (`POST /v1/agents/{harness}:sign-in-ticket`, WIRE.md section 4u, K2d): the ticket, the session
/// the server named, that it is to be opened, where it runs, and the harness it signs in to. The session is opened running the
/// harness's own sign-in (`SessionAgent.signIn`), never a shell; it is the caller's alone, and kept out of every list of terminals.
/// The ticket is a credential: it is presented once and never written anywhere else.
public struct AgentSignInTicket: Codable, Equatable, Sendable {
    public let ticket: String
    public let address: String
    public let expiresAt: Date
    public let session: String
    public let start: ThreadTerminalTicket.Start
    public let place: ThreadPlace
    public let harness: String
    /// Where to present it over a WebSocket when the server sent one (see ``TerminalTicket/wsURL``).
    public let wsURL: String?

    public init(
        ticket: String, address: String, expiresAt: Date, session: String, start: ThreadTerminalTicket.Start = .open, place: ThreadPlace,
        harness: String, wsURL: String? = nil
    ) {
        self.ticket = ticket
        self.address = address
        self.expiresAt = expiresAt
        self.session = session
        self.start = start
        self.place = place
        self.harness = harness
        self.wsURL = wsURL
    }

    /// The ticket as a terminal's door presents it.
    public var terminal: TerminalTicket {
        TerminalTicket(ticket: ticket, address: address, expiresAt: expiresAt, wsURL: wsURL)
    }

    private enum CodingKeys: String, CodingKey {
        case ticket, address, session, start, place, harness
        case expiresAt = "expires_at"
        case wsURL = "ws_url"
    }
}

/// What a sign-in ticket names: the thread whose computer it signs in in, none for any computer of the caller's.
struct SignInAsked: Encodable {
    let threadID: String?

    private enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

extension Endpoint where Response == AgentSignInTicket {
    /// A ticket to sign in to `harness` as the caller: in thread `thread`'s computer, which only its owner may ask (refused
    /// `forbidden` otherwise, and in words where the thread runs on a Mac or a remote runner); with no thread, in a warm computer of
    /// the caller's that offers the harness, else in one of their own the server makes for it. An unknown harness is refused
    /// `not_found`.
    public static func agentSignInTicket(_ harness: String, thread: String? = nil) throws(SailError) -> Self {
        Self(.post, Route.agents + [harness], action: "sign-in-ticket", body: try SailJSON.encode(SignInAsked(threadID: thread)))
    }
}
