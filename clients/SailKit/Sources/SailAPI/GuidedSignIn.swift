import Foundation

/// A server-driven guided sign-in flow (`POST /v1/agents/{harness}/sign-in`, WIRE.md §4zk, P6): the
/// server drives the harness CLI inside the caller's sign-in workspace and exposes each step as
/// structured data (`url`, optional one-time `user_code`, `code_required`, `code_hint`, `hint`,
/// `expires_at`) so clients never need to show a terminal unless the harness is terminal-only.
public struct GuidedSignIn: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Sendable {
        case starting
        case awaitingCode = "awaiting_code"
        case awaitingBrowser = "awaiting_browser"
        case completed
        case failed
        case expired
    }

    public let id: String
    public let harness: String
    public let state: Open<State>
    public let url: String?
    public let userCode: String?
    public let codeRequired: Bool
    public let codeHint: String?
    public let hint: String?
    public let error: String?
    public let expiresAt: Date?

    public init(
        id: String,
        harness: String,
        state: Open<State>,
        url: String? = nil,
        userCode: String? = nil,
        codeRequired: Bool,
        codeHint: String? = nil,
        hint: String? = nil,
        error: String? = nil,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.harness = harness
        self.state = state
        self.url = url
        self.userCode = userCode
        self.codeRequired = codeRequired
        self.codeHint = codeHint
        self.hint = hint
        self.error = error
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, harness, state, url, hint, error
        case userCode = "user_code"
        case codeRequired = "code_required"
        case codeHint = "code_hint"
        case expiresAt = "expires_at"
    }
}

private struct GuidedSignInCodeBody: Encodable {
    let code: String
}

extension Endpoint where Response == GuidedSignIn {
    /// Starts a server-driven guided sign-in flow for `harness` (`POST /v1/agents/{harness}/sign-in`).
    public static func startAgentSignIn(_ harness: String, thread: String? = nil) throws(SailError) -> Self {
        Self(.post, Route.agents + [harness, "sign-in"], body: try SailJSON.encode(SignInAsked(threadID: thread)))
    }

    /// Reads the current state of a guided sign-in flow (`GET /v1/agents/{harness}/sign-in/{id}`).
    public static func agentSignIn(_ harness: String, id: String) -> Self {
        Self(.get, Route.agents + [harness, "sign-in", id])
    }

    /// Submits a pasted authorization code for `id` (`POST /v1/agents/{harness}/sign-in/{id}/code`).
    public static func submitAgentSignInCode(_ harness: String, id: String, code: String) throws(SailError) -> Self {
        Self(.post, Route.agents + [harness, "sign-in", id, "code"], body: try SailJSON.encode(GuidedSignInCodeBody(code: code)))
    }
}

extension Endpoint where Response == NoContent {
    /// Cancels an active guided sign-in flow (`DELETE /v1/agents/{harness}/sign-in/{id}`).
    public static func cancelAgentSignIn(_ harness: String, id: String) -> Self {
        Self(.delete, Route.agents + [harness, "sign-in", id])
    }
}
