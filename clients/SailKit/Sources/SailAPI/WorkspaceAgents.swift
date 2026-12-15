import Foundation

/// A harness's own sign-in, which the person makes inside its session and Sail never holds: the
/// name they know it by, how it goes in the server's words, what a person must do first that its
/// line cannot hold (`more`; nil for nothing), and whether the workspace holds it already; nil
/// where the server could not tell.
public struct AgentSignIn: Codable, Equatable, Sendable {
    public let name: String
    public let how: [RemedyPart]
    public let more: [RemedyPart]?
    public let signedIn: Bool?

    private enum CodingKeys: String, CodingKey {
        case name, how, more
        case signedIn = "signed_in"
    }

    /// How it goes as a sentence a person reads; nil when it names a command.
    public var said: String? {
        how.sentence
    }

}

/// A kind of login a harness takes: its name, what the harness calls it, and how to make one, as
/// words and the commands among them.
public struct AgentLoginKind: Codable, Equatable, Sendable {
    public let kind: String
    public let label: String
    public let how: [RemedyPart]

    /// How to make one as a sentence a person reads, its words alone; nil when it names a command,
    /// since a person is never shown one.
    public var said: String? {
        how.sentence
    }
}

extension [RemedyPart] {
    /// The parts as a sentence a person reads, their words alone; nil when they name a command or
    /// say nothing.
    var sentence: String? {
        var words = ""
        for part in self {
            guard case let .words(text) = part else { return nil }
            words += text
        }
        return words.isEmpty ? nil : Said.sentence(words)
    }
}

/// A harness as it declares itself wherever the server names it: its name, what it is called, and
/// the kinds of login it takes. A workspace's offer and the server's list of harnesses both carry
/// it, so whatever is built from it is the same from either.
public struct AgentDeclaration: Equatable, Sendable {
    public let harness: String
    public let display: String
    public let kinds: [AgentLoginKind]

    /// The kind a person stores from the app: the first the server names whose how names no
    /// command, so the app says how to make it and stores what is pasted; nil when every kind is
    /// made by running something.
    public var storable: AgentLoginKind? {
        kinds.first { $0.said != nil }
    }
}

/// A harness the server knows, as its list of harnesses names it: its declaration and its own
/// sign-in, which a person makes inside a session (none where it has no such way in).
public struct KnownAgent: Codable, Equatable, Sendable {
    public let name: String
    public let displayName: String
    public let kinds: [AgentLoginKind]
    public let signIn: AgentSignIn?

    private enum CodingKeys: String, CodingKey {
        case name, kinds
        case displayName = "display_name"
        case signIn = "sign_in"
    }

    public var declaration: AgentDeclaration {
        AgentDeclaration(harness: name, display: displayName, kinds: kinds)
    }
}

/// Every harness the server knows, in its order.
public struct KnownAgents: Codable, Equatable, Sendable {
    public let agents: [KnownAgent]
}

extension Endpoint where Response == KnownAgents {
    public static var knownAgents: Self {
        Self(.get, Route.agents)
    }
}

