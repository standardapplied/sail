/// Who the server takes the caller to be. `fde` is the caller's handle when its credential acts as
/// an FDE; `name` is the credential's name; `displayName` and `email` come with a passkey session.
/// A client gates what it offers on `capabilities`, never on a role it maps to powers itself.
public struct Whoami: Codable, Equatable, Sendable {
    public let fde: String?
    public let name: String?
    public let displayName: String?
    public let email: String?
    public let role: Open<Role>
    public let capabilities: [Open<Capability>]
    /// The control plane's own version, which an app built from a release follows.
    public let version: String?

    public init(
        fde: String? = nil, name: String? = nil, displayName: String? = nil, email: String? = nil,
        role: Open<Role>, capabilities: [Open<Capability>], version: String? = nil
    ) {
        self.fde = fde
        self.name = name
        self.displayName = displayName
        self.email = email
        self.role = role
        self.capabilities = capabilities
        self.version = version
    }

    private enum CodingKeys: String, CodingKey {
        case fde, name, role, capabilities, email, version
        case displayName = "display_name"
    }
}

public enum Role: String, CaseIterable, Sendable {
    case admin, member, viewer
}

public enum Capability: String, CaseIterable, Sendable {
    case read, write, admin, build
}

extension Endpoint where Response == Whoami {
    public static var whoami: Self {
        Self(.get, Route.whoami)
    }
}
