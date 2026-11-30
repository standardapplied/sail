import Foundation

/// What can start in a workspace for the person asking: whose it is and whether it runs (a start
/// starts a stopped one), whether the runner opens a terminal at all (`terminal`), and either why no
/// agent starts in it (`refusal`, with nothing offered) or each harness the runner knows. Every word
/// is the server's; a client branches on no harness's or mode's name.
public struct WorkspaceAgents: Codable, Equatable, Sendable {
    public let project: String
    public let workspace: String
    /// Whose it is; nil for no one's.
    public let owner: String?
    public let running: Bool
    /// Whether the runner opens a terminal, for what is no offer (a Shell, a shell beside a chat); an
    /// older server, which does not say, opened one.
    public let terminal: Bool
    public let refusal: Refusal?
    public let offered: [AgentOffer]

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        project = try fields.decode(String.self, forKey: .project)
        workspace = try fields.decode(String.self, forKey: .workspace)
        owner = try fields.decodeIfPresent(String.self, forKey: .owner)
        running = try fields.decode(Bool.self, forKey: .running)
        terminal = try fields.decodeIfPresent(Bool.self, forKey: .terminal) ?? true
        refusal = try fields.decodeIfPresent(Refusal.self, forKey: .refusal)
        offered = try fields.decode([AgentOffer].self, forKey: .offered)
    }

    private enum CodingKeys: String, CodingKey {
        case project, workspace, owner, running, terminal, refusal, offered
    }
}

/// One harness as a workspace offers it: its modes in its own words, the first the one it starts in
/// until a person chooses (`modeDefault`); its two ways in, the
/// default key the person stored (`login`, of the `kinds` it takes) and its own sign-in inside the
/// session (`signIn`, when a person may start it so: `inside`); and why it does not start at all
/// (`refusal`), with the few words a row says of that (`unavailable`). The forms it opens in, and,
/// when one is a chat, how it chats (`chat`).
public struct AgentOffer: Codable, Equatable, Sendable {
    public let harness: String
    public let display: String
    public let modes: [AgentMode]
    public let modeDefault: String
    public let login: AgentLogin?
    public let kinds: [AgentLoginKind]
    public let inside: Bool
    public let signIn: AgentSignIn?
    public let refusal: Refusal?
    public let unavailable: String?
    public let forms: [Open<SessionForm>]
    public let chat: AgentChat?

    private enum CodingKeys: String, CodingKey {
        case harness, display, modes, login, kinds, inside, refusal, unavailable, forms, chat
        case modeDefault = "mode_default"
        case signIn = "sign_in"
    }
}

/// How a harness chats: its chat modes, the one a chat starts in until a person chooses
/// (`modeDefault`), whether a chat may sign in inside instead of with a stored key, and how a chat
/// signs a person in (`signIn`), nil where this runner cannot: no terminal door to run the
/// harness's own sign-in in.
public struct AgentChat: Codable, Equatable, Sendable {
    public let modes: [AgentMode]
    public let modeDefault: String
    public let inside: Bool
    public let signIn: ChatSignIn?

    private enum CodingKeys: String, CodingKey {
        case modes, inside
        case modeDefault = "mode_default"
        case signIn = "sign_in"
    }
}

/// How a chat signs a person in: the word typed in the harness to sign in (`/login`), which a chat
/// never sends; the one line New Session says of it, and the one its sheet says beside the
/// sign-in's terminal (`line`), in the server's words; and the hosts the harness's sign-in prints
/// its page's link on, the only ones such a link is opened on.
public struct ChatSignIn: Codable, Equatable, Sendable {
    public let word: String
    public let how: [RemedyPart]
    public let line: [RemedyPart]
    public let hosts: [String]

    /// The line as a sentence a person reads; nil when it names a command.
    public var said: String? {
        how.sentence
    }

    /// The sheet's line as a sentence a person reads; nil when it names a command.
    public var lineSaid: String? {
        line.sentence
    }

    /// `address` as a sign-in's sheet opens it in the person's browser: `https`, on one of
    /// ``hosts`` exactly, no other case, no trailing dot, no port and no name or password before
    /// its host; nil for any other, since the workspace's own profile prints into the sign-in's
    /// terminal before the harness does.
    public func opens(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address), parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil, let host = parts.percentEncodedHost, hosts.contains(host)
        else { return nil }
        return parts.url
    }
}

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

    /// What a person must do first as a sentence a person reads; nil for nothing or a command.
    public var moreSaid: String? {
        more?.sentence
    }
}

/// A mode a harness starts in: its name as a start asks for it, what the harness calls it and does
/// in it, and whether it skips the harness's own permission checks (`risky`).
public struct AgentMode: Codable, Hashable, Sendable {
    public let mode: String
    public let label: String
    public let about: String
    public let risky: Bool
}

/// The stored login a harness starts signed in with: its name and kind, never its value.
public struct AgentLogin: Codable, Equatable, Sendable {
    public let name: String
    public let kind: String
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

extension AgentOffer {
    public var declaration: AgentDeclaration {
        AgentDeclaration(harness: harness, display: display, kinds: kinds)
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

extension Endpoint where Response == WorkspaceAgents {
    /// What can start in workspace `name` of `project` for the caller, its owner or an admin;
    /// refused another member, as every workspace door is, and not found where the runner holds no
    /// such workspace. Whether the workspace holds each harness's own sign-in is said only where
    /// `signIns` asks it, since reading it runs each harness's status there: the quick answer New
    /// session opens on says nothing of it.
    public static func agents(workspace name: String, project: String, signIns: Bool = false) -> Self {
        Self(.get, Route.workspace(name, project: project) + ["agents"], query: signIns ? [("sign_ins", "true")] : [])
    }
}
