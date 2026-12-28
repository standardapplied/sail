import Foundation

/// A terminal ticket the terminal host issued for the caller: presented within its life as the
/// `hello` token of one TCP connection to the host at `address`, it admits that connection once, for
/// what it was asked for and nothing else.
public struct TerminalTicket: Codable, Equatable, Sendable {
    public let ticket: String
    /// Where to present it: `host:port`, an IPv6 host in brackets.
    public let address: String
    public let expiresAt: Date
    /// Where to present it over a binary WebSocket (`wss://host/v1/terminal/ws`) when the server sits behind public HTTPS, where
    /// a raw TCP `address` cannot go: nil when the server sent none, and the ticket is presented at `address`.
    public let wsURL: String?

    public init(ticket: String, address: String, expiresAt: Date, wsURL: String? = nil) {
        self.ticket = ticket
        self.address = address
        self.expiresAt = expiresAt
        self.wsURL = wsURL
    }

    private enum CodingKeys: String, CodingKey {
        case ticket, address
        case expiresAt = "expires_at"
        case wsURL = "ws_url"
    }
}

extension Endpoint where Response == TerminalTicket {
    /// A ticket to open a session in `project`, and attach to it.
    public static func terminalTicket(open project: String, workspace: String = "") throws(SailError) -> Self {
        let asked = workspace.isEmpty
            ? ["action": "open", "project": project]
            : ["action": "open", "project": project, "workspace": workspace]
        return Self(.post, Route.terminalTickets, body: try SailJSON.encode(asked))
    }

    /// A ticket to read the files of workspace `workspace` of `project`; refused `workspace_stopped`
    /// when it is stopped, which the ticket never starts.
    public static func terminalTicket(files project: String, workspace: String) throws(SailError) -> Self {
        Self(
            .post, Route.terminalTickets,
            body: try SailJSON.encode(["action": "files", "project": project, "workspace": workspace])
        )
    }

    /// A ticket to attach to `session`.
    public static func terminalTicket(attach session: String) throws(SailError) -> Self {
        Self(.post, Route.terminalTickets, body: try SailJSON.encode(["action": "attach", "session": session]))
    }
}

/// The harness a runner session runs, by the host's name for it, in one of its own modes, and
/// whether it was signed in with its person's stored login (`stored`) or signs in inside (`inside`).
public struct RunnerAgent: Codable, Equatable, Sendable {
    public let harness: String
    /// The harness's name as a person reads it ("Claude Code"), which titles its tab.
    public let display: String
    public let mode: String
    public let login: String
    /// Whether it runs the harness's own sign-in, a chat's, which is never a terminal of the
    /// person's.
    public let signIn: Bool

    public init(harness: String, display: String, mode: String, login: String, signIn: Bool = false) {
        self.harness = harness
        self.display = display
        self.mode = mode
        self.login = login
        self.signIn = signIn
    }

    private enum CodingKeys: String, CodingKey {
        case harness, display, mode, login
        case signIn = "sign_in"
    }
}
